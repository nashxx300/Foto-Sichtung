import AppKit
import FotoSichtungCore
import SwiftUI

/// Dialog „Grüne Auswahl als Session kopieren“. Planen und Kopieren laufen im Hintergrund, die ursprüngliche Session
/// wird nur gelesen (Regeln in `SessionCopy`).
@MainActor @Observable
final class SessionCopyModel: Identifiable {
    enum Phase {
        case planning
        /// Planen ging nicht (z.B. Session nicht lesbar)
        case failed(String)
        case ready
        case copying(FolderComparison.Progress)
        case done(SessionCopyResult)
    }

    /// Alles, was von der Auswahl abhängt. Fragt jede Datei auf der Platte ab, deshalb im Hintergrund berechnet.
    struct Summary: Sendable {
        let photos: String
        let hasPhotos: Bool
        let exports: Int
        let files: Int
        let bytes: Int64
        let withoutExport: [PhotoSet]
        let changed: [PhotoSet]
        let blocker: String?

        init(_ plan: SessionCopyPlan) {
            let todo = plan.photosToCopy.map(\.set)
            photos = MediaCount.text(todo)
            hasPhotos = !todo.isEmpty
            exports = plan.exportsToCopy
            files = plan.fileCount
            bytes = plan.bytes
            withoutExport = plan.withoutExport.map(\.set)
            changed = plan.changed.map(\.set)
            blocker = plan.blocker
        }
    }

    let session: URL
    private(set) var phase = Phase.planning
    private(set) var plan: SessionCopyPlan?
    private(set) var summary: Summary?
    /// Zusammenfassung passt noch nicht zur Auswahl
    private(set) var isChecking = false
    /// Sichere Exporte je Foto
    private(set) var exportCounts: [String: Int] = [:]

    /// Vom Nutzer gewählter Ort, nil = in der Session
    private(set) var folder: URL?
    private(set) var wantsDate = false
    /// Am gewählten Ort gibt es schon eine Auswahl dieser Session: ergänzen oder neue mit Datum
    private(set) var canExtend = false
    /// Meldung nach Abbruch, Fehler oder unpassendem Ziel
    private(set) var message: String?
    /// `message` stammt vom Kopieren: Vielleicht hat sich etwas geändert, dann hilft neu prüfen
    private(set) var copyFailed = false
    private(set) var isCancelling = false

    @ObservationIgnored private var planning: Task<(plan: SessionCopyPlan, isDated: Bool), Error>?
    @ObservationIgnored private var copying: Task<SessionCopyResult, Error>?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var planGeneration = 0
    @ObservationIgnored private var checkGeneration = 0

    init(session: URL) { self.session = session }

    var isCopying: Bool { if case .copying = phase { true } else { false } }
    var canCopy: Bool {
        guard case .ready = phase, let summary else { return false }
        return !isChecking && summary.blocker == nil
    }

    // MARK: Planen

    func start(lib: Library) {
        let mine = planGeneration
        Task {
            await lib.ratingsWritten()
            // Dialog inzwischen geschlossen
            guard mine == planGeneration else { return }
            replan()
        }
    }

    func replan() { replan(folder: folder, wantsDate: wantsDate) }

    func use(folder: URL?) { replan(folder: folder, wantsDate: false) }
    func use(date: Bool) { if date != wantsDate { replan(folder: folder, wantsDate: date) } }

    /// Passt das neue Ziel nicht, bleibt die bisherige Vorschau samt Ziel stehen
    private func replan(folder: URL?, wantsDate: Bool) {
        stopPlanning()
        let mine = planGeneration
        let session = session
        message = nil
        copyFailed = false
        phase = .planning
        let task = Task.detached(priority: .userInitiated) { () throws -> (plan: SessionCopyPlan, isDated: Bool) in
            let plain = SessionCopy.destination(for: session, in: folder)
            // Gleichnamige Auswahl einer anderen Session an diesem Ort: gleich einen eigenen Namen mit Datum nehmen
            let taken = folder != nil && FileManager.default.fileExists(atPath: plain.path) && SessionCopy.problem(destination: plain, session: session) != nil
            let dated = wantsDate || taken
            let dest = dated ? SessionCopy.destination(for: session, in: folder, date: Date()) : plain
            return (try SessionCopy.plan(session: session, destination: dest), dated)
        }
        planning = task
        Task {
            let result = await task.result
            guard mine == planGeneration else { return }
            planning = nil
            switch result {
            case .success(let found):
                var new = found.plan
                // Nur behalten, was der Nutzer selbst an- oder abgewählt hat; neue Vorgaben des Plans (z.B. unsichere
                // Exporte nicht vorausgewählt) gelten weiter
                if let old = plan {
                    let known = Set(new.photos.map(\.id) + new.versions.map(\.id) + new.orphans.map(\.id))
                    for (id, on) in old.choices where known.contains(id) { new.setSelected(on, id) }
                    new.includeSessionFile = old.includeSessionFile
                }
                self.folder = folder
                self.wantsDate = found.isDated
                canExtend = wantsDate || new.destinationExists
                exportCounts = new.versions.filter { $0.isExport && !$0.isUncertain }
                    .reduce(into: [:]) { counts, v in for o in v.owners { counts[o, default: 0] += 1 } }
                plan = new
                phase = .ready
                check()
            case .failure(let error):
                if plan == nil {
                    phase = .failed(error.localizedDescription)
                } else {
                    message = error.localizedDescription
                    phase = .ready
                }
            }
        }
    }

    func stopPlanning() {
        planGeneration += 1
        planning?.cancel()
        planning = nil
    }

    // MARK: Auswahl

    func isSelected(_ id: String) -> Bool { plan?.isSelected(id) ?? false }

    func toggle(_ id: String) { change { $0.setSelected(!$0.isSelected(id), id) } }

    func selectAll(_ on: Bool, _ ids: [String]) { change { p in for id in ids { p.setSelected(on, id) } } }

    var includeSessionFile: Bool {
        get { plan?.includeSessionFile ?? false }
        set { change { $0.includeSessionFile = newValue } }
    }

    private func change(_ body: (inout SessionCopyPlan) -> Void) {
        guard case .ready = phase, var p = plan else { return }
        body(&p)
        plan = p
        message = nil
        check()
    }

    private func check() {
        guard let plan else { return }
        checkGeneration += 1
        let mine = checkGeneration
        isChecking = true
        Task {
            let s = await Task.detached(priority: .userInitiated) { Summary(plan) }.value
            guard mine == checkGeneration else { return }
            summary = s
            isChecking = false
        }
    }

    // MARK: Kopieren

    func copy(lib: Library) {
        guard canCopy, !lib.isBusy, let plan else { return }
        message = nil
        isCancelling = false
        phase = .copying(.init(text: String(localized: "Bereite das Kopieren vor …"), fraction: 0))
        lib.beginSessionCopy()
        // Der Mac soll dabei nicht einschlafen
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Session wird kopiert")
        let task = Task.detached(priority: .userInitiated) {
            try SessionCopy.execute(plan) { p in
                Task { @MainActor in if self.isCopying { self.phase = .copying(p) } }
            }
        }
        copying = task
        running = Task {
            let result = await task.result
            copying = nil
            ProcessInfo.processInfo.endActivity(activity)
            switch result {
            case .success(let r):
                phase = .done(r)
            case .failure(let error):
                phase = .ready
                copyFailed = !(error is CancellationError)
                message = error is CancellationError
                    ? String(localized: "Abgebrochen. Es wurde nichts kopiert.")
                    : String(localized: "Nicht kopiert: \(error.localizedDescription)")
            }
            isCancelling = false
            lib.endSessionCopy()
        }
    }

    func cancelCopy() {
        isCancelling = true
        copying?.cancel()
    }

    /// Für das Beenden der App: wartet, bis der Zwischenordner entfernt ist
    func cancelAndWait() async {
        cancelCopy()
        await running?.value
    }
}

// MARK: - Dialog

struct SessionCopySheet: View {
    @Environment(Library.self) private var lib
    let model: SessionCopyModel

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s3) {
            header
            switch model.phase {
            case .planning:
                waiting(String(localized: "Suche grüne Fotos und ihre Exporte …"), fraction: nil)
                footer { Button("Abbrechen") { close() }.keyboardShortcut(.cancelAction) }
            case .failed(let text):
                ContentUnavailableView("Das geht hier nicht", systemImage: "exclamationmark.triangle", description: Text(text))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                footer { Button("Schließen") { close() }.keyboardShortcut(.cancelAction) }
            case .ready:
                if let plan = model.plan { preview(plan) }
            case .copying(let p):
                waiting(model.isCancelling ? String(localized: "Wird abgebrochen …") : p.text, fraction: p.fraction)
                footer(note: String(localized: "Die ursprüngliche Session wird nur gelesen.")) {
                    // Bewusst ohne Esc, damit man nicht aus Versehen abbricht
                    Button("Kopieren abbrechen") { model.cancelCopy() }.disabled(model.isCancelling)
                }
            case .done(let r):
                finished(r)
            }
        }
        .padding(Theme.s5)
        .frame(width: 780, height: 640)
        .interactiveDismissDisabled(model.isCopying)
        .onDisappear { model.stopPlanning() }
    }

    private func close() {
        guard !model.isCopying else { return }
        model.stopPlanning()
        lib.sessionCopy = nil
    }

    private var header: some View {
        HStack(spacing: Theme.s3) {
            Image(systemName: "flag.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Theme.green)
                .frame(width: 44, height: 44)
                .background(Circle().fill(Theme.green.opacity(0.14)))
            VStack(alignment: .leading, spacing: 2) {
                Text("Grüne Auswahl als Session kopieren").font(.title2.bold())
                Text("Aus „\(model.session.lastPathComponent)“").font(.subheadline).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
    }

    private func waiting(_ text: String, fraction: Double?) -> some View {
        VStack(spacing: Theme.s3) {
            if let fraction {
                ProgressView(value: min(max(fraction, 0), 1)).frame(width: 380)
            } else {
                ProgressView()
            }
            Text(text).monospacedDigit()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func footer(note: String? = nil, @ViewBuilder _ buttons: () -> some View) -> some View {
        HStack {
            if let note { Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            Spacer(minLength: Theme.s3)
            buttons()
        }
        .controlSize(.large)
    }

    // MARK: Vorschau

    @ViewBuilder
    private func preview(_ plan: SessionCopyPlan) -> some View {
        if plan.photos.isEmpty && plan.orphans.isEmpty {
            ContentUnavailableView {
                Label("Keine grünen Fotos zum Kopieren", systemImage: "flag.slash")
            } description: {
                Text("Markiere Fotos in \(Erweiterungen.fotoprogramme) grün und öffne diesen Dialog dann noch einmal.")
                ForEach(leftOut(plan), id: \.text) { Text($0.text) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            footer { Button("Schließen") { close() }.keyboardShortcut(.cancelAction) }
        } else {
            metrics(plan)
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.s3) {
                    hints(plan)
                    if !plan.photos.isEmpty {
                        group(String(localized: "Grüne Fotos"), String(localized: "Ihre Exporte kommen automatisch mit."), ids: plan.photos.map(\.id)) {
                            ForEach(plan.photos) { item in
                                cell(item, caption: exportText(model.exportCounts[item.id] ?? 0))
                            }
                        }
                    }
                    if !plan.uncertain.isEmpty {
                        group(String(localized: "Gehört das dazu?"), String(localized: "Der Name passt, die Aufnahmezeit nicht sicher. Hake an, was mitkommen soll."), ids: plan.uncertain.map(\.id)) {
                            ForEach(plan.uncertain) { v in
                                cell(v.item, caption: v.isExport ? String(localized: "Export") : String(localized: "andere Version"), blocked: !v.owners.contains { plan.isSelected($0) })
                            }
                        }
                    }
                    if !plan.orphans.isEmpty {
                        group(String(localized: "Grüne Exporte ohne grünes Original"), String(localized: "Hake an, was mitkommen soll."), ids: plan.orphans.map(\.id)) {
                            ForEach(plan.orphans) { cell($0, caption: String(localized: "Export")) }
                        }
                    }
                }
                .padding(Theme.s3)
            }
            .frame(maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))

            target(plan)
            if let m = model.message {
                HStack {
                    HintRow(systemImage: "exclamationmark.triangle.fill", tint: .orange, text: m)
                    if model.copyFailed { Button("Neu prüfen") { model.replan() } }
                }
            }
            footer(note: model.summary?.blocker) {
                Button("Abbrechen") { close() }.keyboardShortcut(.cancelAction)
                Button(copyTitle(plan)) { model.copy(lib: lib) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canCopy || lib.isBusy)
            }
        }
    }

    private func copyTitle(_ plan: SessionCopyPlan) -> String {
        let add = plan.destinationExists
        guard let s = model.summary, s.files > 0 else { return add ? String(localized: "Ergänzen") : String(localized: "Kopieren") }
        let what = s.hasPhotos ? s.photos : s.files == 1 ? String(localized: "1 Datei") : String(localized: "\(s.files) Dateien")
        return add ? String(localized: "\(what) ergänzen") : String(localized: "\(what) kopieren")
    }

    private func exportText(_ n: Int) -> String { n == 0 ? String(localized: "ohne Export") : (n == 1 ? String(localized: "1 Export") : String(localized: "\(n) Exporte")) }

    private func metrics(_ plan: SessionCopyPlan) -> some View {
        HStack(spacing: Theme.s2) {
            MetricTile(value: model.summary.map { $0.hasPhotos ? $0.photos : String(localized: "0 Fotos") } ?? "…", label: plan.destinationExists ? String(localized: "dazu in die Auswahl") : String(localized: "zu kopieren"))
            MetricTile(value: model.summary.map { "\($0.exports)" } ?? "…", label: model.summary?.exports == 1 ? String(localized: "Export") : String(localized: "Exporte"))
            MetricTile(value: model.summary.map { formatBytes($0.bytes) } ?? "…", label: String(localized: "Größe"))
            if let d = plan.disk { MetricTile(value: formatBytes(d.free), label: String(localized: "frei auf „\(d.name)“"), tint: d.isTight ? Theme.reject : .primary) }
        }
    }

    private struct Hint {
        let icon: String
        let tint: Color
        let text: String
        var sets: [PhotoSet] = []
    }

    /// Satz in Ein- oder Mehrzahl, `$0` ist „3 Fotos“. Immer ganze Sätze, damit sie sich übersetzen lassen.
    private func count(_ sets: [PhotoSet], _ one: (String) -> String, _ many: (String) -> String) -> String {
        (sets.count == 1 ? one : many)(MediaCount.text(sets))
    }

    /// Grün, wird aber nicht kopiert
    private func leftOut(_ plan: SessionCopyPlan) -> [Hint] {
        var out: [Hint] = []
        if !plan.rejected.isEmpty {
            out.append(Hint(icon: "trash.slash", tint: .orange, text: count(plan.rejected, { String(localized: "\($0) ist grün, aber aussortiert. Es kommt nicht mit.") },
                                                                            { String(localized: "\($0) sind grün, aber aussortiert. Sie kommen nicht mit.") }), sets: plan.rejected))
        }
        if !plan.outside.isEmpty {
            out.append(Hint(icon: "folder.badge.questionmark", tint: .orange,
                            text: count(plan.outside, { String(localized: "\($0) ist grün, liegt aber nicht in Capture, Selects oder Output. Es kommt nicht mit.") },
                                        { String(localized: "\($0) sind grün, liegen aber nicht in Capture, Selects oder Output. Sie kommen nicht mit.") }), sets: plan.outside))
        }
        return out
    }

    private func hints(_ plan: SessionCopyPlan) -> some View {
        var list: [Hint] = []
        if let changed = model.summary?.changed, !changed.isEmpty {
            list.append(Hint(icon: "pencil.and.outline", tint: .orange,
                             text: count(changed, { String(localized: "\($0) ist in der vorhandenen Auswahl anders als hier. Dort wird nichts überschrieben.") },
                                         { String(localized: "\($0) sind in der vorhandenen Auswahl anders als hier. Dort wird nichts überschrieben.") })
                                 + " " + String(localized: "Willst du den Stand von hier, nimm „Neue Auswahl mit Datum“."), sets: changed))
        }
        if !plan.noLongerGreen.isEmpty {
            list.append(Hint(icon: "flag.slash", tint: Theme.original,
                             text: count(plan.noLongerGreen, { String(localized: "\($0) in der Auswahl ist hier nicht mehr grün und bleibt dort.") },
                                         { String(localized: "\($0) in der Auswahl sind hier nicht mehr grün und bleiben dort.") }), sets: plan.noLongerGreen))
        }
        if let w = model.summary?.withoutExport, !w.isEmpty {
            list.append(Hint(icon: "square.and.arrow.up.trianglebadge.exclamationmark", tint: .orange,
                             text: count(w, { String(localized: "\($0) hat noch keinen Export. Es kommt trotzdem mit.") },
                                         { String(localized: "\($0) haben noch keinen Export. Sie kommen trotzdem mit.") }), sets: w))
        }
        let conflicts = plan.conflicts.map(\.set)
        if !conflicts.isEmpty {
            list.append(Hint(icon: "flag.2.crossed", tint: .orange,
                             text: count(conflicts, { String(localized: "\($0) ist nicht in allen Programmen grün. Wähle ab, was nicht mitsoll.") },
                                         { String(localized: "\($0) sind nicht in allen Programmen grün. Wähle ab, was nicht mitsoll.") }), sets: conflicts))
        }
        list += leftOut(plan)
        if plan.sharesStorage {
            list.append(Hint(icon: "internaldrive", tint: Theme.original,
                             text: String(localized: "Auf diesem Laufwerk braucht die Kopie zuerst fast keinen zusätzlichen Platz. In einer Sicherung, zum Beispiel auf dem NAS, zählt sie voll.")))
        }
        // Eine gemeinsame, kompakte Liste - die Fotos sollen im Vordergrund stehen
        return VStack(alignment: .leading, spacing: 5) {
            ForEach(list, id: \.text) { h in
                HStack(alignment: .firstTextBaseline, spacing: Theme.s2) {
                    Image(systemName: h.icon).foregroundStyle(h.tint).frame(width: 20)
                    Text(h.text).fixedSize(horizontal: false, vertical: true)
                }
                .help(h.sets.prefix(30).map { s in s.displayName + (s.color.conflict.map { " – \($0)" } ?? "") }.joined(separator: "\n")
                      + (h.sets.count > 30 ? "\n… " + String(localized: "und \(h.sets.count - 30) weitere") : ""))
            }
        }
        .font(.callout)
    }

    private func group(_ title: String, _ detail: String, ids: [String], @ViewBuilder _ cells: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.s2) {
                Text("\(title) (\(ids.count))").font(.headline)
                Text(detail).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: Theme.s2)
                Button("Alle") { model.selectAll(true, ids) }
                Button("Keine") { model.selectAll(false, ids) }
            }
            .buttonStyle(.link)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 124), spacing: Theme.s2)], spacing: Theme.s2) { cells() }
        }
    }

    private func cell(_ item: SessionCopyPlan.Item, caption: String, blocked: Bool = false) -> some View {
        SessionCopyCell(set: item.set, status: item.status, caption: caption, on: model.isSelected(item.id) && !blocked, blocked: blocked) {
            model.toggle(item.id)
        }
    }

    // MARK: Ziel

    private func target(_ plan: SessionCopyPlan) -> some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            HStack(spacing: Theme.s2) {
                Text("Ziel").font(.headline)
                VStack(alignment: .leading, spacing: 1) {
                    Text(plan.destination.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Text(model.folder == nil ? "in dieser Session, Ordner „\(FileKinds.greenSelectionName)“" : "in \(plan.destination.deletingLastPathComponent().path)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                .help(plan.destination.path)
                Spacer(minLength: Theme.s2)
                if model.folder != nil { Button("In der Session") { model.use(folder: nil) } }
                Button("Ändern …") { chooseFolder() }
            }
            if model.canExtend {
                Picker("Auswahl", selection: Binding(get: { model.wantsDate }, set: { model.use(date: $0) })) {
                    Text("Vorhandene Auswahl ergänzen").tag(false)
                    Text("Neue Auswahl mit Datum").tag(true)
                }
                .pickerStyle(.radioGroup)
                .horizontalRadioGroupLayout()
                .labelsHidden()
            }
            if plan.sessionFile != nil, let datei = Erweiterungen.sessiondatei {
                Toggle("Session-Datei für \(datei.programm) mitkopieren (noch nicht erprobt)",
                       isOn: Binding(get: { model.includeSessionFile }, set: { model.includeSessionFile = $0 }))
                    .help([String(localized: "Damit sollte sich die Kopie direkt in \(datei.programm) öffnen lassen. Die Datei kennt aber alle Fotos der Session, auch die nicht kopierten."),
                           datei.hinweis].filter { !$0.isEmpty }.joined(separator: " "))
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Hierhin kopieren")
        panel.message = String(localized: "Dort entsteht der Ordner „\(FileKinds.greenSelectionName)“ mit der neuen Session.")
        panel.directoryURL = model.folder ?? model.session.deletingLastPathComponent()
        if panel.runModal() == .OK, let url = panel.url { model.use(folder: url) }
    }

    // MARK: Fertig

    @ViewBuilder
    private func finished(_ r: SessionCopyResult) -> some View {
        ContentUnavailableView {
            Label("\(r.photoCount == 0 ? (r.fileCount == 1 ? String(localized: "1 Datei") : String(localized: "\(r.fileCount) Dateien")) : MediaCount.text(photos: r.photoCount, videos: 0)) kopiert",
                  systemImage: "checkmark.circle")
        } description: {
            Text("„\(r.destination.lastPathComponent)“ ist fertig (\(formatBytes(r.bytes))). Jede Datei wurde mit dem Original verglichen. Die ursprüngliche Session ist unverändert.")
            Text("Ab jetzt sind es zwei getrennte Stände: Was du in der Kopie änderst, ändert das Original nicht.")
        } actions: {
            HStack(spacing: Theme.s3) {
                Button("Im Finder zeigen") { NSWorkspace.shared.activateFileViewerSelecting([r.destination]) }
                Button("In Foto-Sichtung öffnen") {
                    close()
                    lib.open(r.destination)
                }
            }
            .controlSize(.large)
            .fixedSize()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        footer {
            Button("Fertig") { close() }.keyboardShortcut(.defaultAction)
        }
    }
}

/// Vorschaubild mit Häkchen. Nimmt nur Werte, damit bei vielen Fotos nur geänderte Zellen neu gezeichnet werden.
private struct SessionCopyCell: View {
    let set: PhotoSet
    let status: SessionCopyPlan.Status
    let caption: String
    let on: Bool
    /// Das zugehörige Foto ist abgewählt
    let blocked: Bool
    let toggle: () -> Void

    private var note: (text: String, tint: Color)? {
        switch status {
        case .new: nil
        case .incomplete: (String(localized: "wird ergänzt"), Theme.original)
        case .present: (String(localized: "schon kopiert"), .gray)
        case .changed: (String(localized: "dort geändert"), .orange)
        }
    }

    private var help: String {
        var lines = [set.displayName]
        if let c = set.color.conflict { lines.append(c) }
        if case .changed(let files) = status { lines.append(String(localized: "Anders als hier: \(files.joined(separator: ", "))")) }
        if blocked { lines.append(String(localized: "Das Foto dazu ist abgewählt.")) }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous)
        Button(action: toggle) {
            VStack(alignment: .leading, spacing: 2) {
                ThumbnailView(url: set.primary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 88)
                    .background(Color.primary.opacity(0.04))
                    .clipShape(shape)
                    .opacity(on ? 1 : 0.4)
                    .overlay(shape.strokeBorder(on ? Theme.green : Color.primary.opacity(0.12), lineWidth: on ? 2 : 1))
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: on ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 17))
                            .foregroundStyle(.white, on ? Color.accentColor : .black.opacity(0.45))
                            .background(Circle().fill(on ? Color.white : .black.opacity(0.35)).padding(2))
                            .padding(5)
                    }
                    .overlay(alignment: .bottomLeading) {
                        if let note { TagCapsule(text: note.text, tint: note.tint, filled: true).padding(5) }
                    }
                Text(set.displayName).font(.caption2).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 3) {
                    if set.color.conflict != nil { Image(systemName: "flag.2.crossed").foregroundStyle(.orange) }
                    Text(caption).foregroundStyle(.secondary)
                }
                .font(.caption2)
                .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(blocked)
        .help(help)
        .accessibilityLabel("\(set.displayName), \(caption)" + (note.map { ", \($0.text)" } ?? "") + (set.color.conflict.map { ", \($0)" } ?? ""))
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

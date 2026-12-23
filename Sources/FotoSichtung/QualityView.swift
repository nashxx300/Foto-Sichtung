import AppKit
import FotoSichtungCore
import Observation
import SwiftUI

/// Zustand von „Gleiches Foto, andere Qualität“. Die Regeln, was aussortiert werden darf, stehen in `QualityGroups`.
@MainActor @Observable
final class QualityModel {
    private(set) var result: QualityGroups? { didSet { updateTotals(); updateMarks() } }
    private(set) var progress: QualityGroups.Progress?
    private(set) var problem: String?
    /// Läuft gerade ein Schreibvorgang? Text für die Fußzeile
    private(set) var working: String?
    var notice: String?
    /// Vorgeschlagene, noch nicht aussortierte Fassungen (Zahl auf der Kachel)
    private(set) var open = StorageTotal()
    private(set) var rejected = StorageTotal()
    /// Angehakte Gruppen mit dem Stand beim Anhaken. Nur einzeln anzuhaken, bewusst ohne „Alle markieren“.
    private(set) var marks: [String: QualityGroups.Choice] = [:]
    private(set) var marked = StorageTotal()
    /// Zwei Fassungen groß nebeneinander: die bleibende und diese
    var closeUp: CloseUp?

    struct CloseUp: Equatable { let group: String, id: String }

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    private func updateTotals() {
        open = StorageTotal()
        rejected = StorageTotal()
        guard let result else { return }
        for id in result.groups.flatMap(result.suggested) { if let s = result.sets[id] { open.add(s) } }
        for s in result.rejected() { rejected.add(s) }
    }

    // MARK: Anhaken

    func setMark(_ on: Bool, _ group: QualityGroups.Group) {
        guard working == nil else { return }
        marks[group.id] = on ? result?.choice(group) : nil
        updateMarks()
    }

    func clearMarks() {
        marks = [:]
        marked = StorageTotal()
    }

    private func updateMarks() {
        marks = result?.stillValid(marks) ?? [:]
        marked = StorageTotal()
        for id in marks.values.flatMap(\.reject) { if let s = result?.sets[id] { marked.add(s) } }
    }

    /// In allen angehakten Gruppen nur das beste behalten - ein Schritt für ⌘Z
    func rejectMarked(lib: Library) async {
        guard let result, !marks.isEmpty else { return }
        let chosen = result.groups.compactMap { marks[$0.id] }
        var best: [String: String] = [:]
        for c in chosen { for id in c.reject { best[id] = c.best } }
        await reject(chosen.flatMap(\.reject), best: best, lib: lib)
    }

    // MARK: Suchen

    func start(lib: Library, skip: Set<String>) {
        cancel()
        problem = nil
        notice = nil
        closeUp = nil
        clearMarks()
        let mine = generation
        let sets = lib.sets
        progress = .init(done: 0, total: sets.count)
        // Auf dem Mac rechnen die Kerne, auf dem Netzlaufwerk wartet man nur auf das Lesen
        let parallel = lib.rootIsLocal ? max(ProcessInfo.processInfo.activeProcessorCount - 2, 2) : 4
        task = Task {
            do {
                let r = try await QualityGroups.find(in: sets, skip: skip, parallel: parallel) { p in
                    // Nicht bei jedem Foto neu zeichnen
                    guard p.done % 10 == 0 || p.done == p.total else { return }
                    Task { @MainActor in
                        if self.generation == mine, self.progress != nil { self.progress = p }
                    }
                }
                guard generation == mine else { return }
                progress = nil
                result = r
                // Inzwischen bewertet oder gelöscht
                sync(with: lib.sets)
            } catch {
                guard generation == mine else { return }
                progress = nil
                if !(error is CancellationError) { problem = error.localizedDescription }
            }
        }
    }

    func cancel() {
        generation += 1
        task?.cancel()
        task = nil
        progress = nil
    }

    func sync(with sets: [PhotoSet]) {
        guard var r = result else { return }
        r.sync(with: sets)
        result = r
        if let c = closeUp, r.group(of: c.id) == nil { closeUp = nil }
    }

    // MARK: Aussortieren

    /// Sortiert schlechtere Fassungen aus, jede direkt davor noch einmal auf der Platte geprüft. `best`: welche Fassung
    /// der Nutzer beim Anhaken als bleibend gesehen hat.
    func reject(_ ids: [String], best: [String: String] = [:], lib: Library) async {
        guard working == nil, result != nil, !ids.isEmpty else { return }
        working = String(localized: "Prüfe noch einmal …")
        defer { working = nil }
        var problems: [String: String] = [:]
        var changed: [PhotoSet] = []
        await lib.groupedAsync(String(localized: "Aussortiert")) {
            for (n, id) in ids.enumerated() {
                if ids.count > 1 { working = String(localized: "Sortiere aus … \(n + 1) von \(ids.count)") }
                guard let snapshot = result else { break }
                if let why = await Task.detached(operation: { snapshot.blocker(id, onDisk: true) }).value {
                    problems[id] = why
                    continue
                }
                // Inzwischen geschlossen, oder das bessere Foto wurde gerade selbst aussortiert
                sync(with: lib.sets)
                guard lib.quality === self, lib.qualityOpen, let r = result, r.blocker(id) == nil, let s = r.sets[id],
                      best[id] == nil || r.group(of: id).flatMap(r.keeper)?.id == best[id] else {
                    problems[id] = String(localized: "seit der Suche geändert")
                    continue
                }
                if let updated = await lib.setRating(1, for: s) { changed.append(updated) }
            }
        }
        sync(with: lib.sets)
        let skipped = ids.count - changed.count
        notice = (changed.isEmpty ? String(localized: "Nichts aussortiert.") : String(localized: "\(MediaCount.text(changed)) aussortiert, noch nicht gelöscht."))
            + (skipped > 0 ? " " + String(localized: "\(skipped) übersprungen: \(Set(problems.values).sorted().joined(separator: ", ")).") : "")
    }

    func keep(_ id: String, lib: Library) async {
        guard working == nil, let s = result?.sets[id] else { return }
        working = String(localized: "Speichere …")
        defer { working = nil }
        if await lib.setRating(0, for: s) != nil {
            sync(with: lib.sets)
            notice = String(localized: "\(s.displayName) bleibt.")
        }
    }

    /// Löschdialog für die hier aussortierten Fotos, deren bessere Fassung nachweislich noch da ist
    func prepareDelete(lib: Library) async {
        guard working == nil else { return }
        working = String(localized: "Prüfe noch einmal …")
        defer { working = nil }
        sync(with: lib.sets)
        guard let snapshot = result else { return }
        let sets = await Task.detached { snapshot.rejected().filter { snapshot.blocker($0.id, onDisk: true) == nil } }.value
        guard !sets.isEmpty else {
            notice = String(localized: "Nichts zu löschen: Seit der Suche hat sich etwas geändert. Bitte neu suchen.")
            return
        }
        await lib.prepareDelete(sets: sets)
    }
}

// MARK: - Ansicht

struct QualityView: View {
    @Environment(Library.self) private var lib
    @Bindable var model: QualityModel

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            VStack(spacing: Theme.s3) {
                header
                if let summary = lib.deleteSummary { DeleteSummaryBanner(summary: summary) }
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                footer
            }
            .padding(Theme.s3)
            if let r = model.result, let c = model.closeUp, let g = r.group(of: c.id), let best = r.keeper(g), best.id != c.id {
                QualityCloseUp(model: model, result: r, best: best.id, id: c.id).id(c.id + best.id)
            }
        }
        // Wie im Hauptfenster: umbrechender Text darf die Ansicht nicht höher machen als das Fenster
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .onChange(of: lib.undoCounter) { model.sync(with: lib.sets) }
        // „Noch nicht gelöscht“ stimmt dann nicht mehr, das Banner sagt, was passiert ist
        .onChange(of: lib.deleteCounter) { model.notice = nil }
        .onChange(of: lib.notice) { _, n in if let n { model.notice = n } }
    }

    private var header: some View {
        HStack(spacing: Theme.s3) {
            Image(systemName: "photo.on.rectangle").font(.title2).foregroundStyle(Theme.original)
            VStack(alignment: .leading, spacing: 1) {
                Text("Gleiches Foto, andere Qualität").font(.headline)
                Text("Die App vergleicht das Bild, nicht den Namen. Schau selbst kurz hin, bevor du etwas aussortierst.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button { lib.searchQuality() } label: { Label("Neu suchen", systemImage: "arrow.clockwise") }
                .disabled(model.progress != nil || model.working != nil || lib.isScanning || lib.isBusy)
            Button("Schließen") { if model.closeUp != nil { model.closeUp = nil } else { lib.qualityOpen = false } }
                .keyboardShortcut(.cancelAction)
                .disabled(model.working != nil)
        }
        .padding(.horizontal, Theme.s3)
        .padding(.vertical, Theme.s2)
        .hudStyle()
    }

    @ViewBuilder private var content: some View {
        if let p = model.progress {
            VStack(spacing: Theme.s3) {
                ProgressView(value: Double(p.done), total: Double(max(p.total, 1))).frame(width: 320)
                Text("Vergleiche … \(p.done) von \(p.total) Fotos").monospacedDigit()
                Button("Abbrechen") { model.cancel() }
            }
        } else if let problem = model.problem {
            ContentUnavailableView("Das hat nicht geklappt", systemImage: "exclamationmark.triangle", description: Text(problem))
        } else if let r = model.result, !r.groups.isEmpty {
            ScrollView {
                LazyVStack(spacing: Theme.s3) {
                    hints(r)
                    ForEach(r.groups) { GroupCard(model: model, result: r, group: $0) }
                }
                .padding(.vertical, 2)
            }
        } else {
            ContentUnavailableView("Alles erledigt", systemImage: "checkmark.circle",
                                   description: Text("Hier gibt es kein Foto mehr in verschiedener Qualität."))
        }
    }

    @ViewBuilder private func hints(_ r: QualityGroups) -> some View {
        if r.cloudOnly > 0 {
            HintRow(systemImage: "icloud", tint: .orange,
                    text: String(localized: "\(MediaCount.text(photos: r.cloudOnly, videos: 0)) liegen nur in der Cloud und wurden nicht verglichen."))
        }
        if r.sameName > 0 {
            HintRow(systemImage: "info.circle", tint: Theme.original,
                    text: (r.sameName == 1 ? String(localized: "1 Foto liegt mehrfach mit gleichem Namen im selben Ordner, zum Beispiel als HEIC und JPG.")
                               : String(localized: "\(r.sameName) Fotos liegen mehrfach mit gleichem Namen im selben Ordner, zum Beispiel als HEIC und JPG."))
                            + " " + String(localized: "Die App behandelt diese Dateien als ein Foto: Sie werden nur gemeinsam behalten oder aussortiert."))
        }
    }

    private var footer: some View {
        HStack(spacing: Theme.s3) {
            if let working = model.working {
                ProgressView().controlSize(.small)
                Text(working)
            } else if let notice = model.notice {
                Text(notice).lineLimit(2)
            } else {
                Text("Hier wird nichts sofort gelöscht, nur aussortiert.").foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: Theme.s3)
            if model.marks.isEmpty {
                KeyCap(key: "⌘Z", label: "rückgängig")
                KeyCap(key: "Esc", label: "schließen")
            } else {
                Button("Häkchen entfernen") { model.clearMarks() }
                    .disabled(model.working != nil)
                    .fixedSize()
                Button { Task { await model.rejectMarked(lib: lib) } } label: {
                    Label(model.marks.count == 1 ? String(localized: "Bei 1 angehakten Foto nur das beste behalten (\(formatBytes(model.marked.bytes)))")
                          : String(localized: "Bei \(model.marks.count) angehakten Fotos nur das beste behalten (\(formatBytes(model.marked.bytes)))"),
                          systemImage: "checkmark.square").monospacedDigit()
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.working != nil || lib.isBusy)
                .fixedSize()
                .help("Sortiert die schlechteren Fassungen der angehakten Fotos aus, noch nicht gelöscht. Rückgängig mit ⌘Z.")
            }
            // Zu dritt passen die Knöpfe nicht in schmale Fenster: erst die Angehakten, dann löschen
            if model.rejected.count > 0, model.marks.isEmpty {
                Button { Task { await model.prepareDelete(lib: lib) } } label: {
                    Label("\(model.rejected.count) Aussortierte löschen … (\(formatBytes(model.rejected.bytes)))", systemImage: "trash").monospacedDigit()
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.reject)
                .disabled(model.working != nil || lib.isBusy)
                .fixedSize()
                .help("Zeigt zuerst, was gelöscht wird. Nur Fotos, deren bessere Fassung noch da ist.")
            }
        }
        .font(.callout)
        .padding(.horizontal, Theme.s3)
        .padding(.vertical, Theme.s2)
        .hudStyle()
    }
}

/// Alle Fassungen eines Fotos, die beste links
private struct GroupCard: View {
    @Environment(Library.self) private var lib
    let model: QualityModel
    let result: QualityGroups
    let group: QualityGroups.Group

    var body: some View {
        let best = result.keeper(group)
        let todo = result.suggested(group)
        let isMarked = model.marks[group.id] != nil
        VStack(alignment: .leading, spacing: Theme.s3) {
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: Theme.s3) {
                    ForEach(group.members, id: \.self) { id in
                        VersionCell(model: model, result: result, group: group, id: id, best: best?.id)
                    }
                }
                .padding(2)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            if !todo.isEmpty {
                let bytes = todo.reduce(Int64(0)) { $0 + (result.sets[$1]?.totalSize ?? 0) }
                HStack(spacing: Theme.s4) {
                    Button { Task { await model.reject(todo, lib: lib) } } label: {
                        Label("Nur das beste behalten, \(todo.count) aussortieren (\(formatBytes(bytes)))", systemImage: "trash")
                    }
                    .disabled(model.working != nil || lib.isBusy)
                    .help("Das beste Foto bleibt. Rückgängig mit ⌘Z.")
                    Toggle("Anhaken", isOn: Binding { isMarked } set: { model.setMark($0, group) })
                        .toggleStyle(.checkbox)
                        .disabled(model.working != nil || lib.isBusy)
                        .help("Mehrere Fotos anhaken und dann unten auf einmal nur das beste behalten")
                }
            }
        }
        .padding(Theme.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle(radius: Theme.radiusL, tint: isMarked ? Theme.original : nil)
    }
}

/// „4032 × 3024 · 3,1 MB · HEIC“
private func qualityText(_ r: QualityGroups, _ id: String) -> String {
    guard let i = r.info[id], let s = r.sets[id] else { return "" }
    return "\(i.width) × \(i.height) · \(formatBytes(i.bytes)) · \(QualityGroups.format(s))"
}

private struct VersionCell: View {
    @Environment(Library.self) private var lib
    let model: QualityModel
    let result: QualityGroups
    let group: QualityGroups.Group
    let id: String
    let best: String?

    var body: some View {
        if let s = result.sets[id] {
            let isBest = id == best
            let isRejected = s.rating == 1 || s.rating == -1
            VStack(alignment: .leading, spacing: 4) {
                ThumbnailView(url: s.primary)
                    .frame(width: 230, height: 165)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous))
                    .opacity(isRejected ? 0.5 : 1)
                    .contentShape(Rectangle())
                    .onTapGesture { openCloseUp() }
                    .help("Klicken: groß nebeneinander vergleichen")
                HStack(spacing: 4) {
                    if isBest {
                        TagCapsule(text: id == group.members.first ? String(localized: "Beste Qualität, bleibt") : String(localized: "Bleibt"), systemImage: "checkmark.seal", tint: Theme.original, filled: true)
                    } else if isRejected {
                        TagCapsule(text: String(localized: "Aussortiert"), systemImage: "trash", tint: Theme.reject, filled: true)
                    }
                    if !isBest, let best { TagCapsule(text: result.difference(id, to: best)) }
                    if let r = s.rating, r >= 2 { Text(String(repeating: "★", count: r)).font(.caption).foregroundStyle(Color.yellow) }
                }
                .frame(height: 18)
                Text(qualityText(result, id)).font(.callout.weight(.medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                Text(s.displayName).font(.caption).lineLimit(1).truncationMode(.middle)
                Text(folder(s)).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if let files = result.fileList(id) { Text(files).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                if !isBest {
                    let blocker = result.blocker(id)
                    if let note = isRejected ? nil : (blocker ?? result.extra[id]) {
                        Label(note, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        if isRejected {
                            Button("Behalten") { Task { await model.keep(id, lib: lib) } }.disabled(model.working != nil)
                        } else {
                            Button("Aussortieren") { Task { await model.reject([id], lib: lib) } }
                                .disabled(blocker != nil || model.working != nil || lib.isBusy)
                                .help(blocker.map { "Gesperrt: \($0)" } ?? "Diese Fassung aussortieren, die beste bleibt")
                        }
                        Button("Groß ansehen") { openCloseUp() }
                    }
                    .controlSize(.small)
                }
            }
            .frame(width: 230, alignment: .leading)
            .padding(Theme.s2)
            .cardStyle(tint: isBest ? Theme.original : isRejected ? Theme.reject : nil)
            .help(s.primary.path)
            .contextMenu {
                Button("Informationen") { lib.inspect(s) }
                Button("Im Finder zeigen") { NSWorkspace.shared.activateFileViewerSelecting([s.primary]) }
            }
        }
    }

    private func openCloseUp() {
        guard let best else { return }
        // Auf der besten geklickt: mit der nächsten Fassung vergleichen
        guard let other = id == best ? group.members.first(where: { $0 != best }) : id else { return }
        model.closeUp = .init(group: group.id, id: other)
    }

    private func folder(_ s: PhotoSet) -> String {
        guard let root = lib.root else { return s.dir.lastPathComponent }
        let rest = s.dir.plainComponents.dropFirst(root.plainComponents.count)
        return rest.isEmpty ? String(localized: "direkt im Ordner") : rest.joined(separator: "/")
    }
}

/// Zwei Fassungen groß nebeneinander, mit gemeinsamem Zoom wie in der Vergleichsansicht
private struct QualityCloseUp: View {
    @Environment(Library.self) private var lib
    let model: QualityModel
    let result: QualityGroups
    let best: String
    let id: String
    @State private var zoom: ImageZoom

    init(model: QualityModel, result: QualityGroups, best: String, id: String) {
        self.model = model
        self.result = result
        self.best = best
        self.id = id
        let info = result.info[best]
        _zoom = State(initialValue: ImageZoom(pixelSize: info.map { CGSize(width: $0.width, height: $0.height) }))
    }

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            VStack(spacing: Theme.s3) {
                HStack(spacing: Theme.s3) {
                    Text("Mit dem Mausrad in beide Bilder zugleich hineinzoomen. In der besseren Fassung bleiben Einzelheiten scharf.")
                        .font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    Spacer()
                    Button("Einpassen") { zoom.fit() }.disabled(zoom.scale <= 1)
                    Button("100 %") { zoom.setScale(zoom.scaleFor100Percent) }
                    Button("Zurück zur Liste") { model.closeUp = nil }
                }
                HStack(spacing: Theme.s3) {
                    side(best, isBest: true)
                    side(id, isBest: false)
                }
            }
            .padding(Theme.s3)
        }
        .scrollZoom(zoom)
    }

    @ViewBuilder private func side(_ x: String, isBest: Bool) -> some View {
        if let s = result.sets[x] {
            let isRejected = s.rating == 1
            let blocker = isBest ? nil : result.blocker(x)
            VStack(spacing: Theme.s2) {
                ZoomableImage(url: s.primary, zoom: zoom, reportsArea: isBest)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous))
                HStack(spacing: Theme.s2) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            if isBest {
                                TagCapsule(text: String(localized: "Bleibt"), systemImage: "checkmark.seal", tint: Theme.original, filled: true)
                            } else if isRejected {
                                TagCapsule(text: String(localized: "Aussortiert"), systemImage: "trash", tint: Theme.reject, filled: true)
                            }
                            if !isBest { TagCapsule(text: result.difference(x, to: best)) }
                        }
                        Text(qualityText(result, x)).font(.callout.weight(.medium)).monospacedDigit().lineLimit(1)
                        Text(s.displayName).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                    if !isBest {
                        if isRejected {
                            Button("Behalten") { Task { await model.keep(x, lib: lib) } }.disabled(model.working != nil)
                        } else {
                            Button("Aussortieren") { Task { await model.reject([x], lib: lib); model.closeUp = nil } }
                                .disabled(blocker != nil || model.working != nil || lib.isBusy)
                                .help(blocker.map { "Gesperrt: \($0)" } ?? "Diese Fassung aussortieren, die beste bleibt")
                        }
                    }
                }
            }
            .padding(Theme.s2)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .cardStyle(tint: isBest ? Theme.original : isRejected ? Theme.reject : nil)
        }
    }
}

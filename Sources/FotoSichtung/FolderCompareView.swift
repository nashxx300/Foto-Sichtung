import AppKit
import FotoSichtungCore
import Observation
import SwiftUI

/// Zustand von „Zwei Ordner vergleichen“. Die Regeln, was aussortiert werden darf, stehen in `FolderComparison`.
@MainActor @Observable
final class FolderCompareModel {
    typealias Side = FolderComparison.Side

    enum Tab: Hashable { case both, left, right }

    private(set) var left: URL?
    private(set) var right: URL?
    private(set) var result: FolderComparison? { didSet { updateBulk() } }
    private(set) var progress: FolderComparison.Progress?
    /// Geschätzte Restzeit des laufenden Schritts in Sekunden, nil = noch unklar
    private(set) var remaining: TimeInterval?
    @ObservationIgnored private var pace = Pace()
    private(set) var problem: String?
    /// Läuft gerade ein Schreibvorgang? Text für die Fußzeile
    private(set) var working: String?
    var notice: String?
    var tab = Tab.both

    /// Was „alle auf einmal“ je Seite aussortieren würde und was dabei übersprungen wird (Grund -> Anzahl)
    struct Bulk {
        var ids: [String] = []
        var skipped: [String: Int] = [:]
        var bytes: Int64 = 0
        /// Fotos, bei denen nur eigene Bearbeitungen im Weg stehen - dafür gibt es einen eigenen Knopf
        var edited: [String] = []
        var editedBytes: Int64 = 0
        /// Was mit ihnen verloren ginge (Dateiendung -> Anzahl)
        var lost: [String: Int] = [:]
        /// Was auch dieser Knopf überspringt
        var stillSkipped: [String: Int] = [:]
    }
    /// Was darf mit aussortiert werden: ein einzeln angeklicktes Foto, alle ohne eigene Arbeit oder nur die mit Bearbeitungen
    enum Scope { case single, all, despiteEdits }
    private(set) var bulk: [Side: Bulk] = [:]
    /// Fotos, die hier aussortiert sind und deren Gegenstück bleibt
    private(set) var rejected: (ids: [(Side, String)], bytes: Int64) = ([], 0)

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    /// Original-RAWs von Versionsgruppen: nie in einer Massenaktion (Regel 1b)
    @ObservationIgnored private var versionOriginals = Set<String>()

    /// Aus der Seitenleiste mit „Ganzen Ordner löschen …“ geöffnet: nach dem ersten Vergleich gleich der Löschdialog
    @ObservationIgnored private var removeLeft: Bool

    /// Kann der ganze Ordner einer Seite weg? nil = nicht alles darin liegt auch drüben
    struct Removal {
        /// Warum nicht (als Satz), nil = geht
        var blocked: String?
        var bytes: Int64 = 0
    }
    private(set) var removal: [Side: Removal] = [:]

    init(left: URL? = nil, right: URL? = nil, removeLeft: Bool = false) {
        self.left = left
        self.right = right
        self.removeLeft = removeLeft
    }

    func url(_ side: Side) -> URL? { side == .left ? left : right }

    // MARK: Vergleichen

    func choose(_ side: Side, _ url: URL, lib: Library) {
        removeLeft = false
        if side == .left { left = url } else { right = url }
        start(lib: lib)
    }

    func swap(lib: Library) {
        removeLeft = false
        (left, right) = (right, left)
        start(lib: lib)
    }

    func start(lib: Library) {
        cancel()
        result = nil
        problem = nil
        notice = nil
        guard let left, let right else { return }
        if let p = FolderComparison.problem(left: left, right: right) { problem = p; return }
        versionOriginals = lib.versionOriginals
        let mirrors = Library.mirrors()
        let mine = generation
        progress = .init(text: String(localized: "Lese Ordner …"))
        task = Task {
            do {
                let r = try await FolderComparison.run(left: left, right: right, mirrors: mirrors) { p in
                    Task { @MainActor [weak self] in
                        if let self, self.generation == mine, self.progress != nil { self.show(p) }
                    }
                }
                guard generation == mine else { return }
                progress = nil
                result = r
                tab = r.rows.isEmpty ? (r.alone(.left).isEmpty ? .right : .left) : .both
                if removeLeft {
                    removeLeft = false
                    if let left = removal[.left], left.blocked == nil {
                        await prepareRemoval(.left, lib: lib)
                    } else if removal[.left] == nil {
                        if !r.alone(.left).isEmpty { tab = .left }
                        notice = String(localized: "Der Ordner bleibt: Nicht alles darin liegt auch in \(name(.right)).")
                    }
                }
            } catch {
                guard generation == mine else { return }
                progress = nil
                if !(error is CancellationError) { problem = error.localizedDescription }
            }
        }
    }

    private func show(_ p: FolderComparison.Progress) {
        if progress?.step?.number != p.step?.number {
            pace = Pace()
            remaining = nil
        }
        progress = p
        if let s = p.step { remaining = pace.remaining(done: s.done, total: s.total) }
    }

    func cancel() {
        generation += 1
        remaining = nil
        task?.cancel()
        task = nil
        progress = nil
    }

    // MARK: Aussortieren

    private func updateBulk() {
        bulk = [:]
        rejected = ([], 0)
        removal = [:]
        guard let result else { return }
        for side in Side.allCases {
            if result.isContained(side), !result.isBackupPair {
                removal[side] = Removal(blocked: removalProblem(result, side), bytes: result.all(side).reduce(0) { $0 + $1.totalSize })
            }
            var b = Bulk()
            for s in result.inBoth(side) {
                if s.rating == 1 {
                    if result.blocker(s.id, side) == nil {
                        rejected.ids.append((side, s.id))
                        rejected.bytes += s.totalSize
                    }
                } else if let why = bulkBlocker(result, s, side) {
                    b.skipped[why, default: 0] += 1
                    if let still = bulkBlocker(result, s, side, despiteEdits: true) {
                        b.stillSkipped[still, default: 0] += 1
                    } else {
                        b.edited.append(s.id)
                        b.editedBytes += s.totalSize
                        for f in result.lostEdits[s.id] ?? [] { b.lost[f.pathExtension.isEmpty ? f.lastPathComponent : "." + f.pathExtension.lowercased(), default: 0] += 1 }
                    }
                } else {
                    b.ids.append(s.id)
                    b.bytes += s.totalSize
                }
            }
            bulk[side] = b
        }
    }

    private func bulkBlocker(_ r: FolderComparison, _ s: PhotoSet, _ side: Side, despiteEdits: Bool = false) -> String? {
        versionOriginals.contains(s.primary.path) ? String(localized: "Original-RAW einer Versionsgruppe") : r.bulkBlocker(s.id, side, despiteEdits: despiteEdits)
    }

    private func removalProblem(_ r: FolderComparison, _ side: Side) -> String? {
        if let p = FolderRemoval.problem(r.root(side), protected: Library.protectedFolders()) { return p }
        var why = r.removalBlockers(side)
        let raws = r.all(side).filter { versionOriginals.contains($0.primary.path) }.count
        if raws > 0 { why[String(localized: "Original-RAW einer Versionsgruppe")] = raws }
        guard !why.isEmpty else { return nil }
        return String(localized: "Einzeln prüfen: \(why.sorted { $0.key < $1.key }.map { "\($0.value)× \($0.key)" }.joined(separator: ", ")).")
    }

    /// Löschdialog für den ganzen Ordner einer Seite - direkt davor noch einmal von der Platte geprüft
    func prepareRemoval(_ side: Side, lib: Library) async {
        guard working == nil, let snapshot = result, snapshot.isContained(side), !snapshot.isBackupPair else { return }
        working = String(localized: "Prüfe noch einmal …")
        defer { working = nil }
        await lib.ratingsWritten()
        let (fresh, safe) = await Task.detached { () -> (FolderComparison, Bool) in
            var r = snapshot
            r.reloadRatings()
            return (r, r.removalBlockers(side, onDisk: true).isEmpty)
        }.value
        guard lib.folderCompare === self else { return }
        result = fresh
        guard safe, removal[side]?.blocked == nil else {
            notice = String(localized: "Der Ordner bleibt: Seit dem Vergleich hat sich etwas geändert. Bitte neu vergleichen.")
            return
        }
        await lib.prepareDelete(folder: fresh.root(side), sets: fresh.all(side))
    }

    func rejectAll(_ side: Side, lib: Library) async {
        await reject(bulk[side]?.ids ?? [], side, .all, lib: lib)
    }

    /// Erst nach der Rückfrage, die zeigt, was verloren geht
    func rejectEdited(_ side: Side, lib: Library) async {
        await reject(bulk[side]?.edited ?? [], side, .despiteEdits, lib: lib)
    }

    func reject(_ ids: [String], _ side: Side, _ scope: Scope = .single, lib: Library) async {
        guard working == nil, let snapshot = result, !ids.isEmpty else { return }
        working = String(localized: "Prüfe noch einmal …")
        defer { working = nil }
        // Direkt vor dem Aussortieren: liegen beide Dateien noch unverändert da, und ist das Gegenstück nicht
        // inzwischen (z.B. in einem anderen Fotoprogramm) selbst aussortiert worden?
        let checked = await Task.detached { () -> FolderComparison in
            var r = snapshot
            r.reloadRatings()
            if scope == .despiteEdits { r.reloadWork(Set(ids), side) }
            return r
        }.value
        let ok = await Task.detached {
            ids.filter { id in
                switch scope {
                case .single: return checked.blocker(id, side, onDisk: true) == nil
                case .all: return checked.bulkBlocker(id, side, onDisk: true) == nil
                case .despiteEdits:
                    // Nur, was die Rückfrage genannt hat: Inzwischen neu Bearbeitetes bleibt
                    return checked.bulkBlocker(id, side, onDisk: true, despiteEdits: true) == nil
                        && Set(checked.lostEdits[id] ?? []).isSubset(of: snapshot.lostEdits[id] ?? [])
                }
            }
        }.value
        var changed: [PhotoSet] = []
        await lib.groupedAsync(String(localized: "Aussortiert")) {
            changed = await lib.setRatings(1, for: ok.compactMap { checked.sets[$0] }, chosenRoots: [snapshot.leftRoot, snapshot.rightRoot]) { done in
                // Inzwischen einen anderen Ordner geöffnet: nicht im Verborgenen weiterschreiben
                guard lib.folderCompare === self else { return false }
                working = String(localized: "Sortiere aus … \(done + 1) von \(ok.count)")
                return true
            }
        }
        var r = checked
        for s in changed { r.update(s) }
        result = r
        notice = (side == .left ? String(localized: "\(MediaCount.text(changed)) links aussortiert, noch nicht gelöscht.")
                  : String(localized: "\(MediaCount.text(changed)) rechts aussortiert, noch nicht gelöscht."))
            + (changed.count < ids.count ? " " + String(localized: "\(ids.count - changed.count) übersprungen, weil sich seit dem Vergleich etwas geändert hat.") : "")
    }

    func keep(_ id: String, lib: Library) async {
        guard working == nil, let r = result, let s = r.sets[id] else { return }
        working = String(localized: "Speichere …")
        defer { working = nil }
        if let updated = await lib.setRating(0, for: s, chosenRoots: [r.leftRoot, r.rightRoot]) {
            result?.update(updated)
            notice = String(localized: "\(s.displayName) bleibt.")
        }
    }

    /// Löschdialog für die hier aussortierten Fotos, deren Gegenstück nachweislich noch da ist
    func prepareDelete(lib: Library) async {
        guard working == nil, let snapshot = result else { return }
        working = String(localized: "Prüfe noch einmal …")
        defer { working = nil }
        let wanted = rejected.ids
        let (fresh, sets) = await Task.detached { () -> (FolderComparison, [PhotoSet]) in
            var r = snapshot
            r.reloadRatings()
            return (r, wanted.filter { r.sets[$0.1]?.rating == 1 && r.blocker($0.1, $0.0, onDisk: true) == nil }.compactMap { r.sets[$0.1] })
        }.value
        result = fresh
        guard !sets.isEmpty else {
            notice = String(localized: "Nichts zu löschen: Seit dem Vergleich hat sich etwas geändert. Bitte neu vergleichen.")
            return
        }
        await lib.prepareDelete(sets: sets)
    }

    // MARK: Nachführen

    func removeDeleted(_ ids: Set<String>) { result?.remove(ids) }

    func reloadRatings() async {
        guard let snapshot = result, working == nil else { return }
        let mine = generation
        let fresh = await Task.detached { () -> FolderComparison in
            var r = snapshot
            r.reloadRatings()
            return r
        }.value
        if generation == mine, working == nil { result = fresh }
    }

    // MARK: Ergebnis in Worten

    func name(_ side: Side) -> String {
        guard let left, let right, left.lastPathComponent != right.lastPathComponent else {
            return side == .left ? String(localized: "dem linken Ordner") : String(localized: "dem rechten Ordner")
        }
        return String(localized: "„\((side == .left ? left : right).lastPathComponent)“")
    }

    var headline: (title: String, detail: String, good: Bool) {
        guard let r = result else { return ("", "", false) }
        let l = r.all(.left), rr = r.all(.right)
        let open = r.unchecked(.left).count + r.unchecked(.right).count
        if l.isEmpty && rr.isEmpty { return (String(localized: "In beiden Ordnern sind keine Fotos oder Videos."), "", false) }
        for side in Side.allCases where r.all(side).isEmpty {
            return (String(localized: "In \(name(side)) sind keine Fotos oder Videos."), String(localized: "Auf der anderen Seite: \(MediaCount.text(r.all(side.other)))."), false)
        }
        if r.isContained(.left) && r.isContained(.right) {
            return (String(localized: "Beide Ordner enthalten dieselben Fotos und Videos."), String(localized: "Es fehlt auf keiner Seite etwas. Eine Seite genügt."), true)
        }
        for side in Side.allCases where r.isContained(side) {
            if r.alone(side.other).isEmpty, r.unchecked(side.other).isEmpty {
                return (String(localized: "Alles aus \(name(side)) ist auch in \(name(side.other)) vorhanden."),
                        String(localized: "\(MediaCount.text(r.all(side))) geprüft, der Inhalt ist genau gleich. In \(name(side.other)) gibt es dazu noch mehr Dateien, zum Beispiel RAWs."), true)
            }
            return (String(localized: "Alles aus \(name(side)) ist auch in \(name(side.other)) vorhanden."),
                    String(localized: "\(MediaCount.text(r.all(side))) geprüft, der Inhalt ist genau gleich. In \(name(side.other)) gibt es noch weitere."), true)
        }
        var parts = [String(localized: "Nur links: \(r.alone(.left).count) · Nur rechts: \(r.alone(.right).count)")]
        let more = (left: r.more(.left).count, right: r.more(.right).count)
        if more.left > 0 { parts.append(String(localized: "Links mehr vorhanden: \(more.left)")) }
        if more.right > 0 { parts.append(String(localized: "Rechts mehr vorhanden: \(more.right)")) }
        if open > 0 { parts.append(String(localized: "Nicht prüfbar: \(open)")) }
        let detail = parts.joined(separator: " · ")
        if r.rows.isEmpty {
            return (open > 0 ? String(localized: "Bisher kein gemeinsames Foto gefunden.") : String(localized: "Die beiden Ordner haben kein Foto gemeinsam."), detail, false)
        }
        let shared = MediaCount.text(r.rows.compactMap { r.sets[$0.left] })
        return (r.rows.count == 1 ? String(localized: "\(shared) ist in beiden Ordnern.") : String(localized: "\(shared) sind in beiden Ordnern."), detail, false)
    }
}

// MARK: - Ansicht

struct FolderCompareView: View {
    @Environment(Library.self) private var lib
    @Bindable var model: FolderCompareModel
    @State private var confirm: FolderComparison.Side?
    @State private var confirmEdited: FolderComparison.Side?

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            VStack(spacing: Theme.s3) {
                header
                HStack(spacing: Theme.s3) {
                    FolderCard(model: model, side: .left)
                    Button { model.swap(lib: lib) } label: { Image(systemName: "arrow.left.arrow.right") }
                        .help("Links und rechts tauschen")
                        .accessibilityLabel("Links und rechts tauschen")
                        .disabled(model.left == nil && model.right == nil || model.working != nil)
                    FolderCard(model: model, side: .right)
                }
                .fixedSize(horizontal: false, vertical: true)
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                footer
            }
            .padding(Theme.s3)
        }
        .onChange(of: lib.undoCounter) { Task { await model.reloadRatings() } }
        .onChange(of: lib.deleteCounter) { model.removeDeleted(lib.lastDeleted) }
        .onChange(of: lib.notice) { _, n in if let n { model.notice = n } }
        .onAppear { if model.result == nil, model.progress == nil { model.start(lib: lib) } }
        .onDisappear { model.cancel() }
        .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                            titleVisibility: .visible, presenting: confirm) { side in
            Button(side == .left ? "Links aussortieren" : "Rechts aussortieren", role: .destructive) {
                Task { await model.rejectAll(side, lib: lib) }
            }
            Button("Abbrechen", role: .cancel) {}
        } message: { side in
            Text((side == .left ? String(localized: "Die gleichen Fotos rechts bleiben. Gelöscht wird noch nichts, rückgängig geht mit ⌘Z.")
                  : String(localized: "Die gleichen Fotos links bleiben. Gelöscht wird noch nichts, rückgängig geht mit ⌘Z.")) + "\n\n"
                 + String(localized: "Ist einer der beiden Ordner deine Sicherung? Dann lass besser beide, wie sie sind.") + skippedText(model.bulk[side]?.skipped))
        }
        .confirmationDialog(confirmEditedTitle, isPresented: Binding(get: { confirmEdited != nil }, set: { if !$0 { confirmEdited = nil } }),
                            titleVisibility: .visible, presenting: confirmEdited) { side in
            Button(side == .left ? "Links aussortieren" : "Rechts aussortieren", role: .destructive) {
                Task { await model.rejectEdited(side, lib: lib) }
            }
            Button("Abbrechen", role: .cancel) {}
        } message: { side in Text(lossText(side)) }
    }

    private var confirmEditedTitle: String {
        guard let side = confirmEdited, let r = model.result else { return "" }
        let sets = (model.bulk[side]?.edited ?? []).compactMap { r.sets[$0] }
        return side == .left ? String(localized: "\(MediaCount.text(sets)) links trotz Bearbeitungen aussortieren?")
            : String(localized: "\(MediaCount.text(sets)) rechts trotz Bearbeitungen aussortieren?")
    }

    /// Was beim späteren Löschen verloren geht
    func lossText(_ side: FolderComparison.Side) -> String {
        let b = model.bulk[side] ?? .init()
        let files = b.lost.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { "\($0.value)× \($0.key)" }.joined(separator: ", ")
        return (side == .left ? String(localized: "Die Fotos selbst liegen rechts genau gleich und bleiben dort. Diese Dateien mit Bearbeitungen fehlen rechts aber oder sind dort älter: \(files).")
                : String(localized: "Die Fotos selbst liegen links genau gleich und bleiben dort. Diese Dateien mit Bearbeitungen fehlen links aber oder sind dort älter: \(files)."))
            + "\n\n" + String(localized: "Darin stehen zum Beispiel Entwicklung, Stichwörter, Orte oder Farbmarkierungen. Das ist weg, wenn du die Fotos danach löschst. Noch wird nichts gelöscht, rückgängig geht mit ⌘Z.")
            + skippedText(b.stillSkipped)
    }

    private var confirmTitle: String {
        guard let side = confirm, let r = model.result else { return "" }
        let sets = (model.bulk[side]?.ids ?? []).compactMap { r.sets[$0] }
        return side == .left ? String(localized: "\(MediaCount.text(sets)) links aussortieren?") : String(localized: "\(MediaCount.text(sets)) rechts aussortieren?")
    }

    private func skippedText(_ skipped: [String: Int]?) -> String {
        guard let skipped, !skipped.isEmpty else { return "" }
        return "\n\n" + String(localized: "Übersprungen werden: \(skipped.sorted { $0.key < $1.key }.map { "\($0.value)× \($0.key)" }.joined(separator: ", ")).")
    }

    private var header: some View {
        HStack(spacing: Theme.s3) {
            Image(systemName: "folder.badge.questionmark").font(.title2).foregroundStyle(Theme.original)
            VStack(alignment: .leading, spacing: 1) {
                Text("Zwei Ordner vergleichen").font(.headline)
                Text("Verglichen wird der Inhalt der Dateien, nicht der Name. Unterordner sind dabei.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button { model.start(lib: lib) } label: { Label("Neu vergleichen", systemImage: "arrow.clockwise") }
                .disabled(model.left == nil || model.right == nil || model.progress != nil || model.working != nil)
            Button("Schließen") { lib.folderCompare = nil }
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
                if let f = p.fraction { ProgressView(value: min(max(f, 0), 1)).frame(width: 320) } else { ProgressView() }
                Text(p.text).monospacedDigit()
                if let step = p.step {
                    Group {
                        if let seconds = model.remaining { Text(step.isLast ? OfflineProgress.time(seconds) : Self.stepTime(seconds)) } else { Text("Restzeit wird berechnet …") }
                    }
                    .foregroundStyle(.secondary).monospacedDigit()
                }
                Text("Große Dateien und Netzlaufwerke brauchen etwas länger.").font(.caption).foregroundStyle(.secondary)
                Button("Abbrechen") { model.cancel() }
            }
        } else if let problem = model.problem {
            ContentUnavailableView("Das geht so nicht", systemImage: "exclamationmark.triangle", description: Text(problem))
        } else if let r = model.result {
            results(r)
        } else {
            ContentUnavailableView("Wähle links und rechts einen Ordner", systemImage: "arrow.left.arrow.right.square",
                                   description: Text("Du kannst Ordner auch aus dem Finder auf die beiden Felder ziehen. Danach siehst du, welche Fotos in beiden sind und welche nur in einem."))
        }
    }

    /// Wie `OfflineProgress.time`, aber danach kommt noch ein Schritt
    static func stepTime(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded(.up)), hours = Int((seconds / 3600).rounded())
        return minutes <= 1 ? String(localized: "Noch etwa 1 Minute für diesen Schritt")
            : minutes < 90 ? String(localized: "Noch etwa \(minutes) Minuten für diesen Schritt")
            : String(localized: "Noch etwa \(hours) Stunden für diesen Schritt")
    }

    private func results(_ r: FolderComparison) -> some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            if let summary = lib.deleteSummary { DeleteSummaryBanner(summary: summary) }
            let h = model.headline
            HStack(spacing: Theme.s3) {
                Image(systemName: h.good ? "checkmark.seal.fill" : "info.circle.fill")
                    .font(.title).foregroundStyle(h.good ? Color.green : Theme.original)
                VStack(alignment: .leading, spacing: 2) {
                    Text(h.title).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    if !h.detail.isEmpty { Text(h.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: 0)
            }
            .padding(Theme.s3)
            .cardStyle(tint: h.good ? .green : Theme.original)

            ForEach(FolderComparison.Side.allCases, id: \.self) { side in
                if let removal = model.removal[side] { removalRow(side, removal) }
            }

            if r.isBackupPair {
                HintRow(systemImage: "externaldrive.badge.checkmark", tint: .orange,
                        text: String(localized: "Ein Ordner ist die Sicherung des anderen. Gleiche Fotos sind hier gewollt, deshalb ist Aussortieren dafür gesperrt."))
            }
            let open = r.unchecked(.left) + r.unchecked(.right)
            if !open.isEmpty {
                HintRow(systemImage: "questionmark.circle", tint: .orange,
                        text: String(localized: "\(MediaCount.text(open)) nicht prüfbar (nicht lesbar oder nur in der Cloud):") + " "
                            + open.prefix(4).map(\.displayName).joined(separator: ", ") + (open.count > 4 ? " …" : ""))
            }
            if r.ignoredInTrash > 0 {
                HintRow(systemImage: "trash", tint: .gray,
                        text: String(localized: "\(r.ignoredInTrash) in Trash-Ordnern nicht mitverglichen. Sie zählen nicht als vorhanden."))
            }

            Picker("Gruppe", selection: $model.tab) {
                Text("In beiden (\(r.rows.count))").tag(FolderCompareModel.Tab.both)
                Text("Nur links (\(r.alone(.left).count))").tag(FolderCompareModel.Tab.left)
                Text("Nur rechts (\(r.alone(.right).count))").tag(FolderCompareModel.Tab.right)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch model.tab {
            case .both: bothList(r)
            case .left: onlyGrid(r, .left)
            case .right: onlyGrid(r, .right)
            }
        }
    }

    /// Alles aus diesem Ordner liegt auch drüben: im Ganzen löschen, oder warum das hier nicht geht
    private func removalRow(_ side: FolderComparison.Side, _ removal: FolderCompareModel.Removal) -> some View {
        HStack(spacing: Theme.s3) {
            Image(systemName: "folder.badge.minus").foregroundStyle(removal.blocked == nil ? Theme.reject : .secondary)
            Text(removal.blocked.map { "Ganzen Ordner löschen geht hier nicht. \($0)" }
                 ?? "Du brauchst \(model.name(side)) nicht mehr? Alles darin bleibt in \(model.name(side.other)) erhalten.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if removal.blocked == nil {
                Button { Task { await model.prepareRemoval(side, lib: lib) } } label: {
                    Label(side == .left ? "Linken Ordner löschen … (\(formatBytes(removal.bytes)))" : "Rechten Ordner löschen … (\(formatBytes(removal.bytes)))", systemImage: "trash")
                }
                .fixedSize()
                .disabled(model.working != nil || lib.isBusy)
                .help("Zeigt zuerst, was gelöscht wird. Der Ordner kommt in den Papierkorb.")
            }
        }
        .padding(.horizontal, Theme.s3)
    }

    @ViewBuilder private func bothList(_ r: FolderComparison) -> some View {
        if r.rows.isEmpty {
            ContentUnavailableView("Kein Foto ist in beiden Ordnern", systemImage: "rectangle.on.rectangle.slash")
        } else {
            HStack(alignment: .top, spacing: Theme.s3) {
                bulkButtons(.left)
                bulkButtons(.right)
            }
            ScrollView {
                LazyVStack(spacing: Theme.s2) {
                    ForEach(r.rows) { row in
                        HStack(spacing: Theme.s3) {
                            SideCell(model: model, result: r, id: row.left, side: .left)
                            Image(systemName: "equal").foregroundStyle(.green).help("Der Inhalt ist genau gleich")
                            SideCell(model: model, result: r, id: row.right, side: .right)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func bulkTitle(_ side: FolderComparison.Side, count n: Int, size: String) -> LocalizedStringKey {
        switch (side, n) {
        case (.left, 0): "Links nichts auszusortieren"
        case (.right, 0): "Rechts nichts auszusortieren"
        case (.left, 1): "1 links aussortieren … (\(size))"
        case (.right, 1): "1 rechts aussortieren … (\(size))"
        case (.left, _): "Alle \(n) links aussortieren … (\(size))"
        case (.right, _): "Alle \(n) rechts aussortieren … (\(size))"
        }
    }

    private func bulkButtons(_ side: FolderComparison.Side) -> some View {
        let b = model.bulk[side] ?? .init()
        return VStack(spacing: Theme.s1) {
            // „Links nichts auszusortieren“ wäre falsch, solange es der Knopf darunter kann
            if !b.ids.isEmpty || b.edited.isEmpty { bulkButton(side, b) }
            if !b.edited.isEmpty {
                let size = formatBytes(b.editedBytes)
                Button { confirmEdited = side } label: {
                    Label(side == .left ? "\(b.edited.count) links trotz Bearbeitungen aussortieren … (\(size))"
                          : "\(b.edited.count) rechts trotz Bearbeitungen aussortieren … (\(size))", systemImage: "exclamationmark.triangle")
                        .frame(maxWidth: .infinity)
                }
                .disabled(model.working != nil || lib.isBusy)
                .help("Die Fotos sind auf der anderen Seite genau gleich vorhanden, die Bearbeitungen aber nicht. Zeigt zuerst, was verloren geht.")
            }
        }
    }

    private func bulkButton(_ side: FolderComparison.Side, _ b: FolderCompareModel.Bulk) -> some View {
        Button { confirm = side } label: {
            Label(bulkTitle(side, count: b.ids.count, size: formatBytes(b.bytes)), systemImage: "trash")
                .frame(maxWidth: .infinity)
        }
        .disabled(b.ids.isEmpty || model.working != nil || lib.isBusy)
        .help(String(localized: "Sortiert nur Fotos aus, die auf der anderen Seite genau gleich vorhanden sind und dort bleiben.") + skippedText(b.skipped))
    }

    @ViewBuilder private func onlyGrid(_ r: FolderComparison, _ side: FolderComparison.Side) -> some View {
        let sets = r.alone(side)
        if sets.isEmpty {
            ContentUnavailableView(r.all(side).isEmpty ? "Hier sind keine Fotos" : side == .left ? "Nichts gibt es nur links" : "Nichts gibt es nur rechts",
                                   systemImage: "checkmark.circle")
        } else {
            Text("Diese Fotos fehlen auf der anderen Seite. Deshalb lassen sie sich hier nicht aussortieren.")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: Theme.s3)], spacing: Theme.s3) {
                    ForEach(sets) { s in
                        let missing = r.partlyMissing(s, side)
                        VStack(alignment: .leading, spacing: 2) {
                            ThumbnailView(url: s.primary).frame(maxWidth: .infinity).frame(height: 120)
                                .clipShape(RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous))
                            Text(compareName(s)).font(.caption).lineLimit(1).truncationMode(.middle)
                            Text("\(formatBytes(s.totalSize)) · \(relativeFolder(s, r.root(side)))")
                                .font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            if !missing.isEmpty {
                                TagCapsule(text: String(localized: "drüben fehlt nur \(FolderComparison.kinds(missing).joined(separator: ", "))"), tint: .orange)
                            }
                        }
                        .help(s.primary.path)
                        .contextMenu { fileMenu(s, lib: lib) }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: Theme.s3) {
            if let working = model.working {
                ProgressView().controlSize(.small)
                Text(working).monospacedDigit()
            } else if let notice = model.notice {
                Text(notice).lineLimit(2)
            } else {
                Text("Gelöscht wird hier nichts ohne Rückfrage.").foregroundStyle(.secondary)
            }
            Spacer(minLength: Theme.s3)
            KeyCap(key: "⌘Z", label: "rückgängig")
            KeyCap(key: "Esc", label: "schließen")
            if !model.rejected.ids.isEmpty {
                Button { Task { await model.prepareDelete(lib: lib) } } label: {
                    Label("\(model.rejected.ids.count) Aussortierte löschen … (\(formatBytes(model.rejected.bytes)))", systemImage: "trash").monospacedDigit()
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.reject)
                .disabled(model.working != nil || lib.isBusy)
                .fixedSize()
                .help("Zeigt zuerst, was gelöscht wird. Nur Fotos, die auf der anderen Seite noch da sind.")
            }
        }
        .font(.callout)
        .padding(.horizontal, Theme.s3)
        .padding(.vertical, Theme.s2)
        .hudStyle()
    }
}

/// Mit allen Dateien, sonst sähe es aus, als wäre ein JPG drüben gleich einem RAW
private func compareName(_ s: PhotoSet) -> String {
    s.images.count > 1 ? "\(s.stem) · \(FolderComparison.kinds(s.images).joined(separator: " + "))" : s.displayName
}

/// Was der anderen Seite fehlt, sonst nil
private func missingText(_ missing: [URL], _ side: FolderComparison.Side) -> String? {
    guard !missing.isEmpty else { return nil }
    let kinds = FolderComparison.kinds(missing)
    if kinds == ["RAW"] { return side == .left ? String(localized: "rechts fehlt das RAW") : String(localized: "links fehlt das RAW") }
    let list = kinds.joined(separator: ", ")
    return side == .left ? String(localized: "rechts fehlt: \(list)") : String(localized: "links fehlt: \(list)")
}

private func relativeFolder(_ s: PhotoSet, _ root: URL) -> String {
    let rest = s.dir.plainComponents.dropFirst(root.plainComponents.count)
    return rest.isEmpty ? String(localized: "direkt im Ordner") : rest.joined(separator: "/")
}

@MainActor @ViewBuilder
private func fileMenu(_ s: PhotoSet, lib: Library) -> some View {
    Button("Informationen") { lib.inspect(s) }
    Button("Im Finder zeigen") { NSWorkspace.shared.activateFileViewerSelecting([s.primary]) }
}

/// Gewählter Ordner einer Seite: wählen, hineinziehen, Umfang
private struct FolderCard: View {
    @Environment(Library.self) private var lib
    let model: FolderCompareModel
    let side: FolderComparison.Side
    @State private var targeted = false

    var body: some View {
        let url = model.url(side)
        HStack(spacing: Theme.s3) {
            Image(systemName: url == nil ? "folder.badge.plus" : "folder.fill")
                .font(.system(size: 26)).foregroundStyle(Color.accentColor).frame(width: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(side == .left ? "Links" : "Rechts").font(.caption).foregroundStyle(.secondary)
                Text(url?.lastPathComponent ?? String(localized: "Noch kein Ordner")).font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Text(url?.path ?? String(localized: "Wählen oder aus dem Finder hierher ziehen"))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                if let r = model.result {
                    let sets = r.all(side)
                    Text("\(MediaCount.text(sets)) · \(formatBytes(sets.reduce(0) { $0 + $1.totalSize }))").font(.caption).monospacedDigit()
                }
            }
            Spacer(minLength: 0)
            Button("Wählen …") { choose() }.fixedSize().disabled(model.working != nil)
        }
        .padding(Theme.s3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .cardStyle(tint: targeted ? .accentColor : nil)
        .dropDestination(for: URL.self) { urls, _ in
            guard model.working == nil, let u = urls.first, u.hasDirectoryPath || isDirectory(u) else { return false }
            model.choose(side, u, lib: lib)
            return true
        } isTargeted: { targeted = $0 }
    }

    private func isDirectory(_ u: URL) -> Bool {
        (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = String(localized: "Vergleichen")
        panel.message = side == .left ? String(localized: "Ordner für die linke Seite") : String(localized: "Ordner für die rechte Seite")
        panel.directoryURL = model.url(side) ?? model.url(side.other)?.deletingLastPathComponent() ?? Library.pictures
        if panel.runModal() == .OK, let u = panel.url { model.choose(side, u, lib: lib) }
    }
}

/// Ein Exemplar in der Liste „In beiden“
private struct SideCell: View {
    @Environment(Library.self) private var lib
    let model: FolderCompareModel
    let result: FolderComparison
    let id: String
    let side: FolderComparison.Side

    var body: some View {
        if let s = result.sets[id] {
            let isRejected = s.rating == 1
            let missing = missingText(result.partlyMissing(s, side), side)
            let blocker = result.blocker(id, side)
            HStack(spacing: Theme.s3) {
                ThumbnailView(url: s.primary)
                    .frame(width: 110, height: 76)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous))
                    .opacity(isRejected ? 0.5 : 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(compareName(s)).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    Text("\(formatBytes(s.totalSize)) · \(relativeFolder(s, result.root(side)))")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 4) {
                        if isRejected {
                            TagCapsule(text: String(localized: "Aussortiert"), systemImage: "trash", tint: Theme.reject, filled: true)
                        } else if let r = s.rating, r >= 2 {
                            Text(String(repeating: "★", count: r)).font(.caption).foregroundStyle(Color.yellow)
                        }
                        if let missing { TagCapsule(text: missing, systemImage: "plus.circle", tint: .blue) }
                        if let extra = result.extraWork[id] {
                            TagCapsule(text: extra, systemImage: "exclamationmark.circle", tint: .orange)
                                .help((result.lostEdits[id] ?? []).map(\.lastPathComponent).joined(separator: "\n"))
                        }
                    }
                }
                Spacer(minLength: 0)
                if isRejected {
                    Button("Behalten") { Task { await model.keep(id, lib: lib) } }
                        .disabled(model.working != nil)
                } else {
                    Button("Aussortieren") { Task { await model.reject([id], side, lib: lib) } }
                        .disabled(blocker != nil || model.working != nil)
                        .help(blocker.map { "Gesperrt: \(missing ?? $0)" } ?? "Dieses Exemplar aussortieren, das andere bleibt")
                }
            }
            .controlSize(.small)
            .padding(Theme.s2)
            .frame(maxWidth: .infinity)
            .cardStyle(tint: isRejected ? Theme.reject : nil)
            .help(s.images.map(\.path).joined(separator: "\n"))
            .contextMenu { fileMenu(s, lib: lib) }
        }
    }
}

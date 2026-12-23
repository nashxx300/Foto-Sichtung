import AppKit
import FotoSichtungCore
import SwiftUI

/// Zustand einer geöffneten Vergleichsgruppe: Spalten (Original + Vorschläge), gemeinsamer Zoom,
/// Byte-Vergleich. Die Sets werden aus den Pfaden selbst gelesen - Original und Kopien dürfen
/// außerhalb des geöffneten Ordners liegen (anderes Laufwerk, NAS).
@MainActor @Observable
final class ComparisonModel {
    enum Identity: Equatable {
        /// Noch nicht geprüft oder nicht vergleichbar (andere Größe, Datei fehlt)
        case none
        case checking(Double)
        case identical
        case different
    }

    struct Column: Identifiable {
        let path: String
        let isOriginal: Bool
        /// Vorschlag, wie er beim Öffnen in vorschlaege.json stand
        let proposal: Proposal?
        /// Vorschlag noch offen (nicht übernommen/verworfen)
        var proposalOpen: Bool
        var loaded = false
        /// nil = Datei/Set nicht gefunden
        var set: PhotoSet?
        var info = ImageInfo()
        var identity = Identity.none
        var id: String { path }
    }

    let group: ComparisonGroup
    var columns: [Column]
    /// Erster sichtbarer Vorschlag (das Original steht immer links)
    var page = 0
    static let perPage = 3
    var busy = false
    var notice: String?

    /// Alle Spalten zoomen gemeinsam
    let zoom = ImageZoom()

    init(group: ComparisonGroup) {
        self.group = group
        columns = [Column(path: group.original, isOriginal: true, proposal: nil, proposalOpen: false)]
            + group.proposals.map { Column(path: $0.path, isOriginal: false, proposal: $0, proposalOpen: true) }
    }

    var original: Column { columns[0] }
    var proposalColumns: ArraySlice<Column> { columns.dropFirst() }

    var visibleColumns: [Column] {
        let rest = Array(proposalColumns)
        let start = min(page, max(rest.count - 1, 0))
        return [original] + rest[start..<min(start + Self.perPage, rest.count)]
    }

    /// "1–4 von 9", auf späteren Seiten "1, 5–7 von 9" (Spalte 1 = Original)
    var pageLabel: String {
        let first = page + 2, last = min(page + 1 + Self.perPage, columns.count)
        return page == 0 ? String(localized: "1–\(last) von \(columns.count)") : String(localized: "1, \(first)–\(last) von \(columns.count)")
    }

    func turnPage(_ delta: Int) {
        page = min(max(page + delta * Self.perPage, 0), max(proposalColumns.count - 1, 0) / Self.perPage * Self.perPage)
    }

    // MARK: Laden

    /// Liest Sets und Aufnahmedaten im Hintergrund, danach den Byte-Vergleich gleich großer Dateien.
    /// Läuft in der `.task` der Ansicht - Schließen/Gruppenwechsel bricht ab.
    func load(using lib: Library) async {
        for i in columns.indices {
            let path = columns[i].path
            let (set, info) = await Self.read(path)
            guard !Task.isCancelled else { return }
            // Liegt das Set im geöffneten Ordner, gilt dessen Stand (offene Bewertungen)
            columns[i].set = set.map { s in lib.librarySet(for: s.primary.path).map { l in var s = s; s.rating = l.rating; return s } ?? s }
            columns[i].info = info
            // Maßgeblich ist das Original (wird zuerst gelesen), fehlt es, die erste Kopie
            if zoom.pixelSize == nil, let w = info.width, let h = info.height { zoom.pixelSize = CGSize(width: w, height: h) }
            columns[i].loaded = true
        }
        await checkIdentity()
    }

    nonisolated private static func read(_ path: String) async -> (PhotoSet?, ImageInfo) {
        guard let set = Scanner.set(containing: URL(fileURLWithPath: path)) else { return (nil, ImageInfo()) }
        return (set, ImageInfo.read(set.primary))
    }

    private func checkIdentity() async {
        guard let orig = original.set else { return }
        for i in columns.indices.dropFirst() {
            guard let s = columns[i].set, s.primarySize == orig.primarySize else { continue }
            columns[i].identity = .checking(0)
            let id = columns[i].id
            let same = try? await Self.identical(orig.primary, s.primary) { [weak self] p in
                Task { @MainActor in
                    guard let self, let j = self.columns.firstIndex(where: { $0.id == id }),
                          case .checking = self.columns[j].identity else { return }
                    self.columns[j].identity = .checking(p)
                }
            }
            guard !Task.isCancelled else { return }
            columns[i].identity = same == true ? .identical : (same == false ? .different : .none)
        }
    }

    /// Läuft außerhalb des Main Actors, Abbruch der Task wird durchgereicht
    nonisolated private static func identical(_ a: URL, _ b: URL,
                                              progress: @escaping @Sendable (Double) -> Void) async throws -> Bool {
        var last = -1.0
        return try FileIdentity.identical(a, b) { p in
            if p - last >= 0.02 || p >= 1 { last = p; progress(p) }
        }
    }

    // MARK: Bewerten

    /// 1★ für ein Foto (Vorschlag übernehmen bzw. Löschkandidat)
    func rateOneStar(_ id: String, lib: Library) async {
        if id != original.id, original.set?.rating == 1, let s = columns.first(where: { $0.id == id })?.set {
            // Das Original ist schon aussortiert: nachfragen statt ablehnen
            lib.lastCopyQuestion = LastCopyQuestion(name: s.displayName) { [weak self, weak lib] in
                guard let self, let lib, !busy else { return }
                Task { await self.rate([id], lib: lib, allCopiesGone: true) }
            }
            return
        }
        await rate([id], lib: lib)
    }

    /// Fehlt ein Exemplar (Laufwerk nicht verbunden), hieße „alle“ etwas anderes, als man sieht
    var canRejectAll: Bool { !busy && columns.allSatisfy { $0.set != nil } && columns.contains { $0.set?.rating != 1 || $0.proposalOpen } }

    /// Ausdrücklich gewollt: Original und alle Kopien. true = alle sind jetzt aussortiert
    func rejectAll(lib: Library) async -> Bool {
        guard canRejectAll else { return false }
        await rate(columns.map(\.id), lib: lib, allCopiesGone: true)
        return columns.allSatisfy { $0.set?.rating == 1 }
    }

    /// Original fehlt (gelöscht oder Laufwerk nicht verbunden) - dann keine Kopie als überflüssig behandeln
    var originalMissing: Bool { original.loaded && original.set == nil }

    /// Regel 1b: alle Kopien 1★, nur das Original bleibt
    func rateAllButOriginal(lib: Library) async {
        guard original.set != nil else {
            notice = String(localized: "Das Original ist nicht zu finden.")
            return
        }
        await rate(proposalColumns.filter { $0.set != nil && ($0.set?.rating != 1 || $0.proposalOpen) }.map(\.id), lib: lib)
    }

    /// Alle Kopien der Gruppe behalten (wie V im Raster)
    func keepAll(lib: Library) async {
        await keep(proposalColumns.filter { $0.proposalOpen || $0.set?.rating == 1 }.map(\.id), lib: lib)
    }

    /// Infos zum Foto unter dem Mauszeiger, sonst zum Original
    func inspect(lib: Library) {
        let hovered = zoom.hoveredImage.flatMap { url in columns.first { $0.set?.primary == url } }
        if let s = (hovered ?? original).set { lib.inspect(s) }
    }

    // MARK: Rollen / Original ändern (Excire-Prinzip)

    /// Rollen umkehren (Taste T): Wenn 1 Duplikat vorhanden, swap mit diesem.
    /// Bei mehreren: das erste Duplikat wird zum neuen Original.
    func swapRoles(lib: Library) async {
        guard let candidate = proposalColumns.first else { return }
        await setAsOriginal(candidate.path, lib: lib)
    }

    /// Legt einen Pfad als neues Original fest (bisheriges Original wird zur 1★-Kopie)
    func setAsOriginal(_ path: String, lib: Library) async {
        guard path != original.path else { return }
        busy = true
        defer { busy = false }
        await lib.changeOriginal(in: group.id, to: path)
    }

    /// `allCopiesGone`: Der Nutzer will ausdrücklich kein Exemplar behalten, das Original wird nicht geprüft
    private func rate(_ ids: [String], lib: Library, allCopiesGone: Bool = false) async {
        busy = true
        defer { busy = false }
        var done: [String] = []
        var blocked: [String: Int] = [:]
        // Das Original frisch von der Platte: fehlt es, ist es aussortiert oder liegt es im Trash, bleibt die Kopie
        let fresh = !allCopiesGone && ids.contains(where: { $0 != original.id }) ? await lib.freshOriginal(path: original.path) : nil
        var relied = Set<String>()
        await lib.groupedAsync(allCopiesGone ? String(localized: "Alle Exemplare aussortiert") : String(localized: "Aussortiert")) {
            if allCopiesGone { lib.openStep?.allCopiesGone = true }
            for id in ids {
                guard let i = columns.firstIndex(where: { $0.id == id }),
                      let s = columns[i].set else { continue }
                if !allCopiesGone, id != original.id, s.rating != 1 {
                    if let why = RejectGuard.blocker(copy: s, original: fresh, rejectedNow: Set(done), reliedOn: relied) {
                        blocked[why, default: 0] += 1
                        continue
                    }
                    if let fresh { relied.insert(fresh.id) }
                }
                if s.rating != 1 {
                    guard let updated = await lib.setRating(1, for: s) else { continue }
                    if let j = columns.firstIndex(where: { $0.id == id }) { columns[j].set = updated }
                }
                done.append(id)
            }
            closeProposals(done, lib: lib)
        }
        var text = String(localized: "\(MediaCount.text(columns.filter { done.contains($0.id) }.compactMap(\.set))) aussortiert.")
        if !blocked.isEmpty {
            text += " " + String(localized: "Nicht aussortiert: \(blocked.sorted { $0.key < $1.key }.map { "\($0.value)× \($0.key)" }.joined(separator: ", ")).")
        }
        notice = text
    }

    /// Behalten: eine 1★ wird entfernt (Bewertung 0), der Vorschlag verworfen
    func keep(_ ids: [String], lib: Library) async {
        busy = true
        defer { busy = false }
        await lib.groupedAsync(String(localized: "Behalten")) {
            var done: [String] = []
            for id in ids {
                guard let i = columns.firstIndex(where: { $0.id == id }) else { continue }
                if let s = columns[i].set, s.rating == 1 {
                    guard let updated = await lib.setRating(0, for: s) else { continue }
                    if let j = columns.firstIndex(where: { $0.id == id }) { columns[j].set = updated }
                }
                done.append(id)
            }
            closeProposals(done, lib: lib)
            notice = done.count == 1 ? String(localized: "\(URL(filePlain: done[0]).lastPathComponent) bleibt.") : String(localized: "\(done.count) Kopien bleiben.")
        }
    }

    private func closeProposals(_ ids: [String], lib: Library) {
        let paths = Set(columns.filter { ids.contains($0.id) && $0.proposalOpen }.compactMap { $0.proposal?.path })
        guard !paths.isEmpty else { return }
        lib.removeProposals(paths: paths)
        for i in columns.indices where ids.contains(columns[i].id) { columns[i].proposalOpen = false }
    }
}

// MARK: - Ansicht

struct ComparisonView: View {
    @Environment(Library.self) private var lib
    @State private var model: ComparisonModel?
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor).opacity(0.98)
            if let model {
                VStack(spacing: Theme.s2) {
                    header(model)
                    explanation(model)
                    HStack(alignment: .top, spacing: Theme.s3) {
                        ForEach(model.visibleColumns) { col in
                            ComparisonColumn(model: model, column: col)
                                .frame(maxWidth: .infinity)
                        }
                        // Leere Plätze, damit die Spalten auf jeder Seite gleich breit bleiben
                        ForEach(0..<max(0, min(ComparisonModel.perPage + 1, model.columns.count) - model.visibleColumns.count), id: \.self) { _ in
                            Color.clear.frame(maxWidth: .infinity)
                        }
                    }
                    footer(model)
                }
                .padding(Theme.s3)
            } else {
                ProgressView()
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(phases: [.down, .repeat]) { handleKey($0) }
        .task(id: "\(lib.comparisonID ?? "")#\(lib.undoCounter)") {
            guard let id = lib.comparisonID else { return }
            // Gruppe beim Öffnen festhalten - übernommene Vorschläge verschwinden aus lib.comparisonGroups
            guard let g = lib.comparisonGroups.first(where: { $0.id == id }) else {
                lib.comparisonID = nil
                return
            }
            let m = ComparisonModel(group: g)
            model = m
            focused = true
            await m.load(using: lib)
        }
        .onAppear { focused = true }
        .scrollZoom(model?.zoom)
    }

    /// „2 von 5“ in der Ansicht, aus der der Vergleich geöffnet wurde
    private var position: String {
        let i = lib.comparisonQueue.firstIndex { $0 == lib.comparisonID } ?? 0
        return String(localized: "\(i + 1) von \(max(lib.comparisonQueue.count, 1))")
    }

    private func neighbour(_ delta: Int) -> ComparisonGroup? { lib.comparisonNeighbour(delta) }

    private func go(_ delta: Int) {
        if let g = neighbour(delta) { lib.comparisonID = g.id }
    }

    private func close() { lib.comparisonID = nil }

    /// A: alle Kopien 1★, dann weiter
    private func acceptGroup(_ m: ComparisonModel) {
        guard !m.busy, m.original.set != nil else { return }
        Task {
            await m.rateAllButOriginal(lib: lib)
            goOrClose()
        }
    }

    /// ⇧X: Original und Kopien 1★, dann weiter
    private func rejectAll(_ m: ComparisonModel) {
        guard m.canRejectAll else { return }
        Task { if await m.rejectAll(lib: lib) { goOrClose() } }
    }

    /// V: alle Kopien der Gruppe behalten, dann weiter
    private func discardGroup(_ m: ComparisonModel) {
        guard !m.busy else { return }
        Task {
            await m.keepAll(lib: lib)
            goOrClose()
        }
    }

    private func goOrClose() {
        if neighbour(1) != nil { go(1); return }
        close()
        lib.notice = String(localized: "Fertig: Alle doppelten Fotos dieser Ansicht sind durchgesehen.")
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        let action = Shortcuts.action(press)
        // Mit ⌘/⌃/⌥ gilt nur die Info (und ⌘+/−) - ⌘V oder ⌘A dürfen hier nichts verwerfen oder bewerten
        if !press.modifiers.isDisjoint(with: [.command, .control, .option]),
           action != .infoMenu, !["+", "=", "-"].contains(press.characters) {
            return .ignored
        }
        // Gedrückt gehaltene Tasten entscheiden nicht über mehrere Gruppen hintereinander
        if press.phase == .repeat, let action, [.acceptProposal, .keep, .makeOriginal, .info, .infoMenu].contains(action) { return .handled }
        switch press.key {
        case .escape: close()
        case .leftArrow: go(-1)
        case .rightArrow: go(1)
        default:
            switch press.characters {
            case "+", "=": model?.zoom.zoom(by: 1.25); return .handled
            case "-": model?.zoom.zoom(by: 1 / 1.25); return .handled
            case "1": rejectFirst(); return .handled
            default: break
            }
            switch action {
            case .compare: close()
            case .acceptProposal: if let model { acceptGroup(model) }
            case .keep: if let model { discardGroup(model) }
            case .makeOriginal: if let model, !model.busy { Task { await model.swapRoles(lib: lib) } }
            case .info, .infoMenu: model?.inspect(lib: lib)
            case .rejectGroup: if press.phase == .down, let model { rejectAll(model) }
            case .reject: rejectFirst()
            default: return .ignored
            }
        }
        return .handled
    }

    private func rejectFirst() {
        guard let model, model.original.set != nil, let col = model.proposalColumns.first else { return }
        Task { await model.rateOneStar(col.id, lib: lib) }
    }

    private func header(_ m: ComparisonModel) -> some View {
        HStack(spacing: 10) {
            ControlGroup {
                Button { go(-1) } label: { Image(systemName: "chevron.left") }
                    .disabled(neighbour(-1) == nil).help("Voriges doppeltes Foto (←)")
                Button { go(1) } label: { Image(systemName: "chevron.right") }
                    .disabled(neighbour(1) == nil).help("Nächstes doppeltes Foto (→)")
            }
            .fixedSize()
            Image(systemName: "rectangle.split.3x1")
                .font(.title3)
                .foregroundStyle(Theme.original)
            VStack(alignment: .leading, spacing: 1) {
                Text("Doppeltes Foto \(position)")
                    .font(.headline).lineLimit(1).monospacedDigit()
                Text(URL(filePlain: m.group.original).lastPathComponent)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }

            if m.columns.count > ComparisonModel.perPage + 1 {
                Divider().frame(height: 20)
                Button { m.turnPage(-1) } label: { Image(systemName: "arrow.left.square") }.disabled(m.page == 0)
                Text(m.pageLabel).monospacedDigit().font(.callout)
                Button { m.turnPage(1) } label: { Image(systemName: "arrow.right.square") }
                    .disabled(m.page + ComparisonModel.perPage >= m.proposalColumns.count)
            }

            Spacer()

            HStack(spacing: 4) {
                Button { m.zoom.zoom(by: 1 / 1.25) } label: { Image(systemName: "minus.magnifyingglass") }.help("Verkleinern (−)")
                // Wie der Knopf "100 %": bezogen auf die Bildpixel des Originals, nicht auf die eingepasste Größe
                Text(m.zoom.label)
                    .monospacedDigit().frame(minWidth: 80)
                    .font(.callout.weight(.medium))
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                    .help("Zoomstufe bezogen auf die Bildpixel des Originals (100 % = 1:1)")
                Button { m.zoom.zoom(by: 1.25) } label: { Image(systemName: "plus.magnifyingglass") }.help("Vergrößern (+)")
                Button("Einpassen") { m.zoom.fit() }
                Button("100 %") { m.zoom.setScale(m.zoom.scaleFor100Percent) }
                    .help("Ein Bildpixel des Originals = ein Bildschirmpixel")
            }
            .fixedSize()

            Divider().frame(height: 20)
            Button {
                Task { await m.swapRoles(lib: lib) }
            } label: {
                Label("Tauschen (\(Shortcuts.label(.makeOriginal)))", systemImage: "arrow.triangle.swap")
            }
            .keyboardShortcut(Shortcuts.key(.makeOriginal))
            .disabled(m.busy || m.proposalColumns.isEmpty)
            .help("Rollen tauschen / Auswahl umkehren: Tauscht Original und Duplikat(e) um, sodass das andere Foto behalten wird.")

            Button { discardGroup(m) } label: {
                Label("Alle behalten (\(Shortcuts.label(.keep)))", systemImage: "checkmark.circle")
            }
            .keyboardShortcut(Shortcuts.key(.keep))
            .disabled(m.busy || !m.proposalColumns.contains { $0.proposalOpen || $0.set?.rating == 1 })
            .help("Alle Kopien dieser Gruppe behalten und weiter. Nur weiterblättern: →")

            Button { acceptGroup(m) } label: {
                Label("Kopien aussortieren (\(Shortcuts.label(.acceptProposal)))", systemImage: "trash")
            }
            .keyboardShortcut(Shortcuts.key(.acceptProposal))
            .tint(Theme.reject)
            .disabled(m.busy || m.original.set == nil || !m.proposalColumns.contains { $0.set != nil && ($0.set?.rating != 1 || $0.proposalOpen) })
            .help("Alle Kopien dieser Gruppe aussortieren (1★), das Original bleibt. Gelöscht wird erst später mit Rückfrage.")
            Button { rejectAll(m) } label: {
                Label(m.columns.count == 2 ? "Beide (\(Shortcuts.label(.rejectGroup)))" : "Alle \(m.columns.count) (\(Shortcuts.label(.rejectGroup)))", systemImage: "trash.fill")
            }
            .disabled(!m.canRejectAll)
            .help("Original und Kopien aussortieren, es bleibt kein Exemplar (\(Shortcuts.label(.rejectGroup))). Gelöscht wird erst später und nur mit Rückfrage.")
            Button("Schließen (\(Shortcuts.label(.compare)))") { close() }
                .keyboardShortcut(Shortcuts.key(.compare))
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, Theme.s3)
        .padding(.vertical, Theme.s2)
        .hudStyle()
    }

    /// Was hier verglichen wird, warum, woher es kommt und was als Nächstes folgt
    private func explanation(_ m: ComparisonModel) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.s2) {
            Image(systemName: m.originalMissing ? "exclamationmark.triangle.fill" : "questionmark.circle")
                .foregroundStyle(m.originalMissing ? Color.orange : Color.secondary)
            if m.originalMissing {
                Text("Das Original ist nicht zu finden (gelöscht oder Laufwerk nicht verbunden). Die Kopie könnte das letzte Exemplar sein, deshalb ist Aussortieren gesperrt.")
                    .fixedSize(horizontal: false, vertical: true)
            } else if let p = m.group.proposals.first {
                Text(m.group.proposals.count == 1 ? "**Links das Original, rechts die Kopie.** \(p.why), \(p.foundBy)."
                     : "**Links das Original, rechts \(m.group.proposals.count) Kopien.** \(p.why), \(p.foundBy).")
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Theme.s3)
            Text(neighbour(1).map { "Danach kommt: \(URL(filePlain: $0.original).lastPathComponent)" } ?? "Das ist das letzte.")
                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
        .font(.callout)
        .padding(.horizontal, Theme.s3)
    }

    private func footer(_ m: ComparisonModel) -> some View {
        HStack(spacing: Theme.s3) {
            Image(systemName: "info.circle").foregroundStyle(.secondary)
            Text("Hier wird nichts gelöscht, nur aussortiert. Löschen geht später unten rechts mit „Aussortierte löschen …“.")
                .foregroundStyle(.secondary)
            if let notice = m.notice {
                TagCapsule(text: notice, systemImage: "checkmark", tint: .green)
                    .transition(.opacity)
            }
            Spacer(minLength: Theme.s3)
            HStack(spacing: Theme.s3) {
                Text("Zoom: Mausrad, Pinch, ⌘+Wischen · Ziehen verschiebt").foregroundStyle(.secondary)
                KeyCap(key: "⌘Z", label: "zurück")
                KeyCap(.infoMenu, label: "Info")
                KeyCap(key: "← →", label: "blättern")
                KeyCap(key: "Esc", label: "schließen")
            }
        }
        .font(.caption)
        .lineLimit(1)
        .padding(.horizontal, Theme.s3)
        .padding(.vertical, 6)
        .hudStyle(radius: Theme.radiusM)
        .animation(Theme.snappy, value: m.notice)
    }
}

/// Eine Spalte: Kopf, Bild (gemeinsamer Zoom), Metadaten mit Unterschieden, Bewertungsknöpfe
private struct ComparisonColumn: View {
    @Environment(Library.self) private var lib
    let model: ComparisonModel
    let column: ComparisonModel.Column

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            titleBar
            Group {
                if let s = column.set {
                    ZoomableImage(url: s.primary, zoom: model.zoom, reportsArea: column.isOriginal)
                } else {
                    VStack(spacing: 6) {
                        Spacer()
                        Image(systemName: column.loaded ? "questionmark.folder" : "hourglass")
                            .font(.largeTitle).foregroundStyle(.secondary)
                        Text(column.loaded ? "nicht gefunden" : "lese …").font(.headline)
                        if column.loaded {
                            Text(column.path).font(.caption).foregroundStyle(.secondary)
                                .multilineTextAlignment(.center).lineLimit(3).truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(8)
                    .background(Color.black.opacity(0.2))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous))
            metadata
            buttons
        }
        .padding(Theme.s3)
        .cardStyle(radius: Theme.radiusL, tint: column.isOriginal ? Theme.original : nil)
    }

    private var titleBar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if column.isOriginal {
                    TagCapsule(text: String(localized: "Original"), systemImage: "checkmark.shield.fill",
                               tint: Theme.original, filled: true)
                        .help("Bleibt, wenn du die Kopien aussortierst")
                } else {
                    if let role = column.proposal?.versionRole {
                        Text(role).font(.subheadline.weight(.semibold))
                    } else if !column.proposalOpen {
                        Text("Kopie").font(.subheadline.weight(.semibold))
                    }
                    if column.proposalOpen, let p = column.proposal { ProposalBadge(proposal: p) }
                }
                Spacer(minLength: 0)
                identityBadge
            }
            HStack(spacing: 6) {
                Text(URL(filePlain: column.path).lastPathComponent)
                    .font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                let parentDir = URL(filePlain: column.path).deletingLastPathComponent()
                let grandParent = parentDir.deletingLastPathComponent().lastPathComponent
                let folderName = grandParent.isEmpty ? parentDir.lastPathComponent : "\(grandParent)/\(parentDir.lastPathComponent)"
                Text("📁 \(folderName)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .help(column.path)
        }
        .frame(height: 38, alignment: .top)
    }

    @ViewBuilder private var identityBadge: some View {
        switch column.identity {
        case .identical:
            TagCapsule(text: String(localized: "identisch mit Original"), systemImage: "checkmark.seal.fill", tint: .green, filled: true)
                .help("Bilddatei Byte für Byte gleich (SHA-256)")
        case .checking(let p):
            HStack(spacing: 4) {
                ProgressView(value: p).progressViewStyle(.linear).frame(width: 50)
                Text("prüfe …").font(.caption2).foregroundStyle(.secondary)
            }
            .help("Gleiche Dateigröße – vergleiche den Inhalt (SHA-256)")
        case .different:
            TagCapsule(text: String(localized: "gleich groß, Inhalt verschieden"), systemImage: "exclamationmark.triangle", tint: .orange)
        case .none:
            EmptyView()
        }
    }

    // MARK: Metadaten

    private struct Row: Identifiable {
        let label: String
        let value: String
        /// Zu lange Pfade in der Mitte kürzen
        var isPath = false
        var help: String?
        /// Mit dem Original vergleichen
        var compare = true
        var lines = 1
        var id: String { label }
    }

    private func rows(_ c: ComparisonModel.Column) -> [Row] {
        let s = c.set
        let dir = s?.dir.path ?? URL(filePlain: c.path).deletingLastPathComponent().path
        return [
            Row(label: String(localized: "Rolle"), value: c.isOriginal ? String(localized: "Original") : (c.proposal?.versionRole ?? String(localized: "Kopie")), compare: false),
            Row(label: String(localized: "Typ"), value: s.map { $0.typeLabel + ($0.images.count > 1 ? " +\($0.images.count - 1)" : "") } ?? "–",
                help: s.map { $0.images.map(\.lastPathComponent).joined(separator: ", ") }),
            Row(label: String(localized: "Speicher"), value: s.map { formatBytes($0.totalSize) } ?? "–",
                help: String(localized: "Belegter Speicher mit allen zugehörigen Dateien")),
            Row(label: String(localized: "Bilddatei"), value: s.map { formatBytes($0.primarySize) } ?? "–"),
            Row(label: String(localized: "Auflösung"), value: c.info.width.flatMap { w in c.info.height.map { "\(w) × \($0)" } } ?? "–"),
            Row(label: String(localized: "Aufnahme"), value: c.info.captureDate.map(Self.formatExifDate) ?? "–"),
            Row(label: String(localized: "Kamera"), value: c.info.camera ?? "–"),
            Row(label: String(localized: "Ordner"), value: dir, isPath: true, help: dir),
            Row(label: String(localized: "Bewertung"), value: ratingLabel(s?.rating, missing: s == nil)),
            Row(label: String(localized: "Grund"), value: c.proposal.map { "\($0.why), \($0.foundBy)" } ?? "–", help: c.proposal?.detail, compare: false, lines: 2),
        ]
    }

    private var metadata: some View {
        let mine = rows(column)
        let reference = column.isOriginal || model.original.set == nil || column.set == nil
            ? [:] : Dictionary(uniqueKeysWithValues: rows(model.original).map { ($0.label, $0.value) })
        return Grid(alignment: .leading, horizontalSpacing: Theme.s2, verticalSpacing: 3) {
            ForEach(mine) { r in
                let differs = r.compare && reference[r.label].map { $0 != r.value } == true
                GridRow {
                    Text(r.label).foregroundStyle(.secondary)
                        .gridColumnAlignment(.trailing)
                    Text(r.value)
                        .lineLimit(r.lines, reservesSpace: true)
                        .truncationMode(r.isPath ? .middle : .tail)
                        .padding(.leading, 6)
                        .padding(.trailing, 3)
                        .padding(.vertical, 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(alignment: .leading) {
                            if differs {
                                ZStack(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.orange.opacity(0.14))
                                    Capsule().fill(Color.orange.opacity(0.8)).frame(width: 2.5).padding(.vertical, 2)
                                }
                            }
                        }
                        .help(differs ? String(localized: "Anders als beim Original: \(reference[r.label] ?? "")") : (r.help ?? r.value))
                }
            }
        }
        .font(.caption)
        .monospacedDigit()
    }

    private func ratingLabel(_ r: Int?, missing: Bool) -> String {
        if missing { return "–" }
        guard let r else { return String(localized: "unbewertet") }
        return r < 0 ? String(localized: "abgelehnt") : String(repeating: "★", count: r)
    }

    /// "2024:05:01 10:11:12" -> "01.05.2024 10:11:12", in anderen Sprachen in deren Schreibweise
    static func formatExifDate(_ s: String) -> String {
        let parts = s.split(separator: " ", maxSplits: 1)
        let d = parts.first?.split(separator: ":") ?? []
        guard d.count == 3 else { return s }
        if AppLanguage.locale.language.languageCode != .german, let date = exifDate.date(from: String(s.prefix(19))) {
            return date.formatted(Date.FormatStyle(date: .abbreviated, time: .standard, locale: AppLanguage.locale))
        }
        return "\(d[2]).\(d[1]).\(d[0])" + (parts.count > 1 ? " \(parts[1])" : "")
    }

    private static let exifDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return f
    }()

    // MARK: Knöpfe

    private var buttons: some View {
        HStack(spacing: 6) {
            Button {
                Task { await model.rateOneStar(column.id, lib: lib) }
            } label: { Label("Aussortieren", systemImage: "trash") }
            .tint(Theme.reject)
            .disabled(column.set == nil || model.busy
                      || (column.set?.rating == 1 && !column.proposalOpen))
            .help(column.isOriginal ? "Auch das Original aussortieren (1★)"
                                    : "Diese Kopie aussortieren (1★) – gelöscht wird erst später mit Rückfrage")
            Button("Behalten") {
                Task { await model.keep([column.id], lib: lib) }
            }
            .disabled(model.busy || (column.set?.rating != 1 && !column.proposalOpen))
            .help("Dieses Foto behalten")

            if !column.isOriginal {
                Button {
                    Task { await model.setAsOriginal(column.path, lib: lib) }
                } label: {
                    Label("Als Original", systemImage: "star.circle")
                }
                .tint(Theme.original)
                .disabled(model.busy)
                .help("Macht dieses Foto zum behaltenen Original (das bisherige wird zur Kopie)")
            }

            Spacer(minLength: 0)
            if !column.isOriginal && !column.proposalOpen {
                TagCapsule(text: String(localized: "erledigt"), systemImage: "checkmark", tint: .secondary)
            }
        }
        .controlSize(.small)
    }
}

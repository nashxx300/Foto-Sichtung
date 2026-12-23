import FotoSichtungCore
import SwiftUI

/// Viele Kopien auf einmal aussortieren: „Alle Kopien aussortieren …“ und mehrere markierte Karten in „Nebeneinander“
extension Library {
    /// Gruppen gleicher Fotos der Ansicht, das Original zuerst. Andere Fassungen (RAW und Export) gehören nicht dazu.
    /// `selected`: für von Hand Gewähltes - dann zählen auch die Karten aus anderen Ordnern
    func copyGroupsInView(selected: Bool = false) -> [[CopyCleanup.Member]] {
        visibleComparisonGroups.compactMap { g in
            let copies = g.proposals.filter { !$0.isVersion && $0.stars == 1 }
            guard !copies.isEmpty else { return nil }
            return ([g.original] + copies.map(\.path)).map { path in
                let s = librarySet(for: path)
                return .init(path: s?.primary.path ?? path, set: s.flatMap { selected ? selectable($0.id) : shown($0.id) })
            }
        }
    }

    /// Mehrere Karten in „Nebeneinander“ gewählt: X, 1, A, ⌫ und „Aussortieren“ laufen dann über die volle Prüfung, damit
    /// von jedem Foto ein nicht gewähltes Exemplar bleibt. false = nicht dieser Fall
    func rejectPairSelection() -> Bool {
        guard viewMode == .pairs, !loupeOpen else { return false }
        let ids = targetIDs
        guard ids.count > 1 else { return false }
        Task { await rejectCopies(.selected(Set(ids))) }
        return true
    }

    /// Sortiert Exemplare aus, von denen ein genau gleiches bleibt: Das bleibende wird frisch von der Platte gelesen und Byte
    /// für Byte verglichen. Für Ordner und „alle Kopien“ gelten dazu die Regeln für Massenaktionen (Regel 1b).
    func rejectCopies(_ choice: CopyCleanup.Choice) async {
        guard !isBusy, !acceptingProposals, sessionCopy == nil, deletePlan == nil, !refusesOffline(), !refusesUnread() else { return }
        var bulk = true
        if case .selected = choice { bulk = false }
        let steps = CopyCleanup.steps(copyGroupsInView(selected: !bulk), choice)
        guard !steps.isEmpty else {
            notice = String(localized: "Nichts aussortiert: Hier gibt es kein Foto, von dem ein genau gleiches bleibt.")
            return
        }
        showOverview = false
        isBusy = true
        let startRoot = root
        var verified: [(copy: PhotoSet, keeper: PhotoSet)] = []
        var skipped: [String: Int] = [:]
        if case .selected(let ids) = choice {
            let other = ids.subtracting(steps.map(\.reject.id)).count { loaded($0).map { $0.rating != 1 } ?? false }
            if other > 0 { skipped[String(localized: "keine genau gleiche Kopie")] = other }
        }
        let fresh = await freshOriginals(Set(steps.flatMap(\.keepers)))
        for (n, step) in steps.enumerated() {
            guard root == startRoot else { break }
            if n % 10 == 0 { notice = String(localized: "Vergleiche den Inhalt … \(n + 1) von \(steps.count)") }
            var why = step.keepers.isEmpty ? String(localized: "es bliebe kein Exemplar") : nil
            if why == nil, bulk { why = bulkProblem(step.reject) }
            if why == nil {
                why = String(localized: "Original nicht gefunden")
                for path in step.keepers {
                    let keeper = fresh[path].flatMap { $0 }.map(withCurrentRating)
                    if let problem = RejectGuard.blocker(copy: step.reject, original: keeper, bulk: bulk) { why = problem; continue }
                    guard let keeper else { continue }
                    let copy = step.reject
                    if await Task.detached(priority: .userInitiated, operation: { DuplicateDetector.isExactCopy(copy, of: keeper) }).value {
                        verified.append((copy, keeper))
                        why = nil
                        break
                    }
                    why = String(localized: "Inhalt nicht genau gleich")
                }
            }
            if let why { skipped[why, default: 0] += 1 }
        }
        isBusy = false
        defer { catchUpRescan() }
        // Inzwischen einen anderen Ordner geöffnet
        guard root == startRoot, sessionCopy == nil else { return }

        var accepted: [String] = []
        var rejectedNow = Set<String>()
        var reliedOn = Set<String>()
        grouped(String(localized: "Kopien aussortiert")) {
            for (copy, keeper) in verified {
                guard let s = loaded(copy.id) else { continue }
                if let why = RejectGuard.blocker(copy: s, original: withCurrentRating(keeper), rejectedNow: rejectedNow, reliedOn: reliedOn, bulk: bulk) {
                    skipped[why, default: 0] += 1
                    continue
                }
                accepted.append(s.id)
                rejectedNow.insert(s.id)
                reliedOn.insert(keeper.id)
            }
            // Ging das Original weg, verweisen die übrigen Exemplare ins Leere: Ihre Vorschläge sind mit erledigt
            let orphans = accepted.flatMap { id in
                (groupsByID[keyByID[id] ?? ""]?.proposals ?? []).filter { !$0.isVersion }.compactMap { librarySet(for: $0.path)?.id }
            }
            for id in accepted { write(1, to: id) }
            dropProposals(Set(accepted + orphans).filter { proposals[$0] != nil }.sorted())
        }
        var text = accepted.isEmpty ? String(localized: "Nichts aussortiert.") : String(localized: "\(label(accepted)) aussortiert. Rückgängig mit ⌘Z.")
        if !skipped.isEmpty {
            let parts = skipped.sorted { $0.key < $1.key }.map { "\($0.value)× \($0.key)" }
            text += " " + String(localized: "Zur Sicherheit übersprungen, bitte einzeln prüfen: \(parts.joined(separator: ", ")).")
        }
        notice = text
    }

    /// Regel 1b, wie bei „Alle übernehmen“
    private func bulkProblem(_ s: PhotoSet) -> String? {
        if isWantedCopy(s) { return String(localized: "gewollte Kopie (grüne Auswahl)") }
        let p = Proposal(path: s.primary.path, stars: 1, reason: "Duplikat", original: s.primary.path)
        return Proposals.rule1bViolation(p, set: s, isVersionOriginal: isVersionOriginal(s))
    }
}

/// „Alle Kopien aussortieren …“: überall die Kopien oder alles aus einem Ordner, das es woanders auch gibt
struct CopyCleanupSheet: View {
    @Environment(Library.self) private var lib
    @State private var options: [CopyCleanup.Option]?
    @State private var choice: CopyCleanup.Choice?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s4) {
            Label("Was soll aussortiert werden?", systemImage: "square.stack.3d.up").font(.title2.weight(.semibold))
            if let options {
                if options.isEmpty {
                    Text("In dieser Ansicht gibt es keine genau gleichen Fotos zum Aussortieren.").foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: Theme.s2) {
                            ForEach(options) { row($0) }
                        }
                        .padding(2)
                    }
                    // Viele Ordner: feste Höhe, sonst drückt das Fenster die Liste auf eine Zeile zusammen
                    .frame(height: options.count > 7 ? 360 : nil)
                    .fixedSize(horizontal: false, vertical: options.count <= 7)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
            Text("Von jedem Foto bleibt eines: Vor dem Aussortieren vergleicht die App den ganzen Inhalt. Gelöscht wird noch nichts, rückgängig geht mit ⌘Z.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Zwei Ordner vergleichen …") {
                    lib.copyCleanupOpen = false
                    lib.openFolderCompare()
                }
                .help("Zeigt auch, welche Fotos es nur in einem der beiden Ordner gibt")
                Spacer()
                Button("Abbrechen") { lib.copyCleanupOpen = false }.keyboardShortcut(.cancelAction)
                Button("Prüfen und aussortieren") {
                    guard let choice else { return }
                    lib.copyCleanupOpen = false
                    Task { await lib.rejectCopies(choice) }
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.reject)
                .disabled(choice == nil)
            }
        }
        .padding(Theme.s5)
        .frame(width: 700)
        .task {
            let groups = lib.copyGroupsInView()
            options = await Task.detached(priority: .userInitiated) { CopyCleanup.options(groups) }.value
        }
    }

    private func row(_ o: CopyCleanup.Option) -> some View {
        Button { choice = o.choice } label: {
            HStack(spacing: Theme.s3) {
                Image(systemName: choice == o.choice ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(choice == o.choice ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 1) {
                    switch o.choice {
                    case .folder(let path):
                        Text("Alles aus „\(relative(path))“").lineLimit(2).truncationMode(.middle).help(path)
                        Text("Nur, was es außerhalb dieses Ordners auch gibt").font(.subheadline).foregroundStyle(.secondary)
                    default:
                        Text("Überall die Kopien")
                        Text("Die Originale bleiben, egal in welchem Ordner").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: Theme.s2)
                Text(verbatim: "\(MediaCount.text(photos: o.photos, videos: o.videos)) · \(formatBytes(o.bytes))")
                    .foregroundStyle(.secondary).monospacedDigit().fixedSize()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(choice == o.choice ? .isSelected : [])
    }

    /// Pfad ab dem geöffneten Ordner
    private func relative(_ path: String) -> String {
        let path = URL(filePlain: path).plainPath
        guard let root = lib.root?.plainPath, path.hasPrefix(root + "/") else { return path }
        return String(path.dropFirst(root.count + 1))
    }
}

import FotoSichtungCore
import SwiftUI

/// Unterordner abwählen: Ihre Fotos stehen dann in `excludedSets` statt in `sets` - so fehlen sie überall (Zahlen, Kopien,
/// Serien, Aussortieren, Löschen), ohne dass jede Stelle daran denken muss.
extension Library {
    enum Share { case all, some, none }

    private static let choicesKey = "folderChoices"

    static func loadChoice(for root: URL) -> FolderChoice {
        let path = root.plainPath
        let stored = UserDefaults.standard.dictionary(forKey: choicesKey)?[path] as? [String: Bool]
        return FolderChoice(root: path, rules: stored ?? [:])
    }

    private func saveChoice() {
        var all = UserDefaults.standard.dictionary(forKey: Self.choicesKey) ?? [:]
        all[folderChoice.root] = folderChoice.isEverything ? nil : folderChoice.rules
        UserDefaults.standard.set(all, forKey: Self.choicesKey)
    }

    var canChooseFolders: Bool { !isScanning && !isBusy && sessionCopy == nil && deletePlan == nil && !asksBeforeBulk && !toolOpen }

    /// Ordner samt Unterordnern mitnehmen oder nicht; der Hauptordner meint nur die Fotos direkt darin
    func include(_ on: Bool, folder path: String) {
        var choice = folderChoice
        choice.set(path, on)
        choose(choice)
    }

    func includeAll(_ on: Bool) {
        var choice = FolderChoice(root: folderChoice.root)
        if !on {
            choice.set(choice.root, false)
            for n in folderList.tree.nodes { choice.set(n.top, false) }
        }
        choose(choice)
    }

    func includeOnly(folder path: String) {
        var choice = FolderChoice(root: folderChoice.root)
        choice.set(choice.root, false)
        for n in folderList.tree.nodes { choice.set(n.top, false) }
        choice.set(path, true)
        choose(choice)
    }

    private func choose(_ choice: FolderChoice) {
        guard canChooseFolders, choice != folderChoice else { return }
        folderChoice = choice
        saveChoice()
        let before = Set(sets.map(\.id))
        let order = scanOrder
        let split = choice.split((sets + excludedSets).sorted { order[$0.id] ?? 0 < order[$1.id] ?? 0 })
        loupeOpen = false
        comparisonID = nil
        replaceSets(split, grew: split.included.contains { !before.contains($0.id) })
    }

    /// Andere Fotos in `sets`, ohne den ganzen Ordner neu einzulesen (Häkchen, `refresh(folder:)`): alles anpassen, was daran
    /// hängt, und Kopien und Serien neu suchen. `grew`: Fotos sind dazugekommen oder haben sich geändert
    func replaceSets(_ split: (included: [PhotoSet], excluded: [PhotoSet]), grew: Bool) {
        // Laufende Suchen kennen noch die alte Liste
        scanGeneration += 1
        let generation = scanGeneration
        renamedTask?.cancel()
        cancelCopySearch()
        if case .running = renamedSearch { renamedSearch = .waiting }
        series.cancel()

        settingUp = true
        defer { settingUp = false }
        let previousTypes = Set(availableTypes.map(\.ext))
        sets = split.included
        excludedSets = split.excluded
        reindexSets()
        updateTypeCounts()
        let types = Set(availableTypes.map(\.ext))
        enabledTypes = enabledTypes.intersection(types).union(types.subtracting(previousTypes))
        if let path = selectedFolderURL?.plainPath, share(of: path) == .none { selectedFolderURL = nil }
        // Für dazugekommene Fotos wurde noch nicht nach anderer Qualität gesucht
        if grew, !qualityOpen {
            quality?.cancel()
            quality = nil
        } else {
            quality?.sync(with: sets)
        }
        series.sync(with: self)
        mapProposals()
        if proposals.isEmpty { onlyProposals = false }
        applyFilters()
        analyzeScreenshotsIfNeeded()
        completeColorsIfNeeded()

        if isOffline {
            useStoredCopies()
            series.showStored(series.entries, lib: self)
            return
        }
        expectCopies()
        // Oft werden mehrere Häkchen nacheinander gesetzt: erst danach neu suchen
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            guard generation == scanGeneration else { return }
            saveOfflineList()
            fillPreviews()
            if rootIsLocal || orphans.result != nil { searchOrphans() }
            // Werden die Sterne noch gelesen, laufen die Suchen danach
            guard !contentPending else { return }
            if rootIsLocal || series.requested { searchSeries() }
            if rootIsLocal || renamedRequested { searchRenamedCopies() } else {
                // Lag das Original in einem abgewählten Ordner, können die übrigen Exemplare untereinander Kopien sein
                searchCopies()
            }
        }
    }

    /// Wie viel von einem Ordner samt Unterordnern dabei ist
    func share(of path: String) -> Share {
        if path == folderChoice.root { return folderChoice.includes(path) ? .all : .none }
        let list = folderList
        let on = list.included[path] ?? 0
        return on == 0 ? .none : on == (list.total[path] ?? 0) ? .all : .some
    }

    /// „3 Ordner abgewählt · 120 Fotos und Videos nicht dabei“, nil = alles dabei
    var excludedText: String? {
        guard !excludedSets.isEmpty else { return nil }
        return cached("excluded", contentVersion) {
            @MainActor func count(_ nodes: [FolderTree.Node]) -> Int {
                var n = 0
                for node in nodes {
                    switch share(of: node.id) {
                    case .all: break
                    case .none: n += 1
                    case .some: n += count(node.children) + (node.own > 0 && !folderChoice.includes(node.id) ? 1 : 0)
                    }
                }
                return n
            }
            let root = folderChoice.root
            let n = count(folderList.tree.nodes) + (folderList.byPath[root] != nil && !folderChoice.includes(root) ? 1 : 0)
            return n == 1 ? String(localized: "1 Ordner abgewählt · \(MediaCount.text(excludedSets)) nicht dabei")
                : String(localized: "\(n) Ordner abgewählt · \(MediaCount.text(excludedSets)) nicht dabei")
        }
    }
}

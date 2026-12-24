import FotoSichtungCore
import SwiftUI

/// Filter, Dateitypen und Zähler der Ansicht
extension Library {
    func updateTypeCounts() {
        availableTypes = StorageStats.byType(sets)
    }

    func typeBinding(_ ext: String) -> Binding<Bool> {
        Binding(
            get: { self.enabledTypes.contains(ext) },
            set: { on in if on { self.enabledTypes.insert(ext) } else { self.enabledTypes.remove(ext) } })
    }

    func showOnlyRaw() {
        enabledTypes = Set(availableTypes.map(\.ext).filter { FileKinds.isRaw($0) })
    }

    // MARK: - Filter

    /// Alle Filter aufheben (der geöffnete Ordner bleibt, mit `keepFolder` auch der gewählte Unterordner)
    func resetFilters(keepFolder: Bool = false) { filterOnce { clearFilters(keepFolder: keepFolder) } }

    /// Setzt `body` mehrere Filter oder die Sortierung, wird danach nur einmal gefiltert statt nach jedem einzelnen Wert
    func filterOnce(_ body: () -> Void) {
        filterBatch.begin()
        body()
        if filterBatch.end() { applyFilters() }
    }

    private func clearFilters(keepFolder: Bool) {
        onlyProposals = false
        onlyDuplicates = false
        greenOnly = false
        trashOnly = false
        workFileFilter = nil
        if !keepFolder { selectedFolderURL = nil }
        nameFilter = ""
        ratingFilter = .all
        minMB = nil
        maxMB = nil
        mediaKindFilter = .all
        enabledTypes = Set(availableTypes.map(\.ext))
    }

    /// Der gewählte Filter hängt davon ab, was ein Screenshot ist
    var filterUsesScreenshots: Bool { [.photosOnly, .screenshotsOnly, .snoopyOnly].contains(mediaKindFilter) }

    var needsScreenshots: Bool {
        filterUsesScreenshots || (showOverview && (rootIsLocal || screenshotsRequested))
    }

    /// Erkennt Screenshots für alle noch ungeprüften Sets im Hintergrund, in Paketen (die Ansicht
    /// füllt sich nach und nach). RAW-Dateien und Videos sind nie Screenshots - ohne Dateizugriff.
    func analyzeScreenshotsIfNeeded() {
        guard !isOffline else { return }
        guard needsScreenshots, !isAnalyzingScreenshots else {
            if mediaKindFilter == .snoopyOnly && !isAnalyzingScreenshots { scanForSnoopyIfNeeded() }
            return
        }
        for s in sets where screenshotCache[s.id] == nil && (s.isVideo || FileKinds.isRaw(s.primary.pathExtension)) {
            screenshotCache[s.id] = false
        }
        let todo = sets.filter { screenshotCache[$0.id] == nil }.map { ($0.id, $0.primary) }
        guard !todo.isEmpty else {
            if mediaKindFilter == .snoopyOnly { scanForSnoopyIfNeeded() }
            return
        }
        isAnalyzingScreenshots = true
        screenshotProgress = (0, todo.count)
        let generation = scanGeneration
        Task {
            var lastShown = ContinuousClock.now
            for start in stride(from: 0, to: todo.count, by: 200) {
                let chunk = Array(todo[start..<min(start + 200, todo.count)])
                let found = await Task.detached(priority: .userInitiated) { () -> [String: Bool] in
                    var out: [String: Bool] = [:]
                    let lock = NSLock()
                    DispatchQueue.concurrentPerform(iterations: chunk.count) { i in
                        let hit = ScreenshotDetector.isScreenshot(chunk[i].1)
                        lock.lock(); out[chunk[i].0] = hit; lock.unlock()
                    }
                    return out
                }.value
                // Ergebnisse gelten pro Datei - auch nach einem Neu-Einlesen behalten
                screenshotCache.merge(found) { _, new in new }
                screenshotProgress.done = min(start + chunk.count, todo.count)
                // Nur neu filtern, wenn es die Ansicht ändert, und höchstens einmal je Sekunde - sonst ruckelt ein großer Ordner
                let isLast = start + chunk.count >= todo.count
                if generation == scanGeneration, filterUsesScreenshots, isLast || ContinuousClock.now - lastShown > .seconds(1) {
                    applyFilters()
                    lastShown = .now
                }
            }
            isAnalyzingScreenshots = false
            if generation != scanGeneration { analyzeScreenshotsIfNeeded() }
            if mediaKindFilter == .snoopyOnly { scanForSnoopyIfNeeded() }
        }
    }

    func scanForSnoopyIfNeeded() {
        let uncached = sets.filter { screenshotCache[$0.id] == true && snoopyCache[$0.id] == nil }
        guard !uncached.isEmpty, !isScanningSnoopy, !isOffline else { return }
        isScanningSnoopy = true
        let generation = scanGeneration
        Task {
            let results = await Task.detached(priority: .userInitiated) { () -> [String: Bool] in
                var batch: [String: Bool] = [:]
                for s in uncached {
                    batch[s.id] = ScreenshotDetector.isSnoopy(s.primary)
                }
                return batch
            }.value
            // Immer zurücksetzen - sonst bliebe die Erkennung nach einem Neu-Einlesen hängen
            self.isScanningSnoopy = false
            guard generation == self.scanGeneration else { self.scanForSnoopyIfNeeded(); return }
            for (id, val) in results {
                self.snoopyCache[id] = val
            }
            self.applyFilters()
        }
    }

    func applyFilters() {
        guard filterBatch.runsNow() else { return }
        let state = FilterState(flags: [onlyProposals, onlyDuplicates, greenOnly, trashOnly, workFileFilter == .all, workFileFilter == .single, workFileFilter == .composite], folder: selectedFolderURL, name: nameFilter, rating: ratingFilter,
                                sizes: [minMB, maxMB], kind: mediaKindFilter, types: enabledTypes)
        // In der Seitenleiste gefiltert: dann will man die Fotos sehen, nicht die Übersicht
        if let lastFilter, lastFilter != state, !settingUp { showOverview = false }
        lastFilter = state
        let snoopyIDs: Set<String>? = mediaKindFilter == .snoopyOnly
            ? Set(sets.compactMap { s in (snoopyCache[s.id] == true) ? s.id : nil })
            : nil

        var targetIDs: Set<String>? = nil
        if onlyDuplicates {
            var dupIDs = Set<String>()
            for g in comparisonGroups {
                if let origID = idByKey[g.id] { dupIDs.insert(origID) }
                for p in g.proposals {
                    if let pid = idByKey[resolvedKey(p.path)] { dupIDs.insert(pid) }
                }
            }
            targetIDs = dupIDs
        } else if onlyProposals && !proposals.isEmpty {
            var propIDs = Set(proposals.keys)
            // Auch zugehörige Originale aus dem Scan mit aufnehmen, damit man sie im Vergleich sieht
            for p in proposals.values {
                if let orig = p.original, let origID = idByKey[resolvedKey(orig)] {
                    propIDs.insert(origID)
                }
            }
            targetIDs = propIDs
        }

        let filter = SetFilter(
            types: enabledTypes,
            minBytes: minMB.map { $0 * 1_000_000 },
            maxBytes: maxMB.map { $0 * 1_000_000 },
            rating: ratingFilter,
            name: nameFilter,
            onlyIDs: targetIDs,
            mediaKind: mediaKindFilter,
            snoopyIDs: snoopyIDs,
            screenshotIDs: Set(screenshotCache.compactMap { $0.value ? $0.key : nil }),
            greenOnly: greenOnly)
        var base: Set<String> = []
        var v: [PhotoSet] = []
        let inFolder = folderCheck()
        var inTrash: [URL: Bool] = [:]

        let work = workFileFilter == nil ? [:] : workFiles

        for s in sortedSets() where filter.matches(s, ignoringType: true) {
            guard inFolder(s.dir) else { continue }
            if trashOnly {
                let hit = inTrash[s.dir] ?? (SessionTrash.folder(of: s.dir) != nil)
                inTrash[s.dir] = hit
                guard hit else { continue }
            }
            if let workFileFilter {
                guard let w = work[s.id], workFileFilter == .all || w.isComposite == (workFileFilter == .composite), workFileSource(s.id) != nil else { continue }
            }
            base.insert(s.id)
            if enabledTypes.contains(s.typeLabel) { v.append(s) }
        }
        baseIDs = base
        visible = v
        reindex()
        updateStats()
        // In „Nebeneinander“ gehören auch die Karten aus anderen Ordnern dazu
        let ids = Set(v.map(\.id)).union(pairGuests)
        selection.formIntersection(ids)
        if let c = cursor, !ids.contains(c) { cursor = nil }
        if cursor == nil { cursor = v.first?.id }
    }

    /// Speicheranzeige neu berechnen (nach Filtern, Neu-Einlesen, Löschen). Bewertungsänderungen
    /// filtern nicht neu – die Zahlen beziehen sich wie die Ansicht auf den Stand des letzten Filterns.
    func updateStats() {
        var byType: [String: TypeStat] = [:]
        for t in StorageStats.byType(sets.filter { baseIDs.contains($0.id) }) { byType[t.ext] = t }
        typeStats = byType
        viewTotal = StorageStats.total(visible)
        folderTotal = StorageStats.total(sets)
    }

    /// „120 Fotos und Videos“ im ganzen Ordner
    var folderCountText: String { cached("text", contentVersion) { MediaCount.text(sets) } }

    var oneStarInView: (count: Int, bytes: Int64) {
        // Beide Zähler steigen nur - ihre Summe ist nach jeder Änderung neu
        cached(viewMode == .pairs ? "rejectedPairs" : "rejected", contentVersion + ratingVersion) {
            rejectedInView.reduce((0, 0)) { acc, s in (acc.0 + 1, acc.1 + s.totalSize) }
        }
    }

    /// Was „Aussortierte löschen …“ erfasst: alles, was hier mit „Aussortiert“ zu sehen ist, auch Karten aus anderen Ordnern
    var rejectedInView: [PhotoSet] { visible.filter { $0.rating == 1 } + guestSets.filter { $0.rating == 1 } }

    var guestSets: [PhotoSet] {
        let guests = pairGuests
        return guests.isEmpty ? [] : pairNavigation.ids.filter(guests.contains).compactMap(loaded)
    }

    var cursorSet: PhotoSet? { cursor.flatMap(selectable) }
}

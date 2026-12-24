import FotoSichtungCore
import SwiftUI

/// Ordner öffnen, einlesen und erreichbar halten
extension Library {
    // MARK: - Ordner

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = String(localized: "Sichten")
        panel.directoryURL = root ?? (Self.hasArchive ? Self.archive : Self.pictures)
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    /// Unterordner in der Seitenleiste (nil = alle): zeigt seine Fotos, auch von der Startseite aus
    func showFolder(_ url: URL?) {
        selectedFolderURL = url
        if showOverview { page = .grid }
    }

    func open(_ url: URL) {
        guard !PhotosLibrary.contains(url) else {
            errorMessage = String(localized: "Das ist die Mediathek der Fotos-App. Ihre Dateien darf nur die Fotos-App selbst ändern – bitte dort aufräumen.")
            return
        }
        guard sessionCopy == nil else { return }
        undoStack.removeAll()
        redoStack.removeAll()
        deleteSummary = nil
        settingUp = true
        defer { settingUp = false }
        screenshotsRequested = false
        renamedRequested = false
        root = url
        selectedFolderURL = nil
        UserDefaults.standard.set(url.path, forKey: "root")
        loupeOpen = false
        comparisonID = nil
        folderCompare = nil
        qualityOpen = false
        quality?.cancel()
        quality = nil
        toggledFolders = []
        seriesOpen = false
        series.reset()
        orphanSheet = false
        orphans.reset()
        onlyProposals = false
        onlyDuplicates = false
        greenOnly = false
        trashOnly = false
        workFileFilter = nil
        nameFilter = ""
        ratingFilter = .all
        minMB = nil
        maxMB = nil
        mediaKindFilter = .all
        snoopyCache.removeAll()
        discardedProposalIDs.removeAll()
        deletedKeys.removeAll()
        // Nichts vom vorigen Ordner stehen lassen, während der neue eingelesen wird
        sets = []
        excludedSets = []
        partlyUnreadable = false
        rootIsExternal = false
        stashMarks()
        offlineSince = nil
        offlineEntry = nil
        offlineMarks = [:]
        offlineMarksDamaged = false
        Thumbnails.shared.useSaved(nil)
        folderChoice = Self.loadChoice(for: url)
        reindexSets()
        foundCopies = []
        copyMatches = []
        preferredOriginals = []
        copyLinks = [:]
        proposals = [:]
        comparisonGroups = []
        applyFilters()
        restoreSort()
        rescan(resetTypes: true)
        // Im Archiv wird gesichtet, nicht aufgeräumt - dort gleich die Fotos zeigen. Ebenso in einer grünen Auswahl:
        // Ihre Kopien sind gewollt.
        showOverview = !rootIsGreenSelection && !url.plainComponents.starts(with: Self.archive.pathComponents)
    }

    /// Ob der aktuell geöffnete Ordner existiert und erreichbar ist
    var isCurrentRootReachable: Bool {
        guard let root else { return false }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir) && isDir.boolValue
    }

    var unreachableDescription: String {
        guard let root else { return "" }
        if let n = connectableDrive {
            return String(localized: "Das Netzlaufwerk '\(n.name)' (\(n.pfad)) ist derzeit nicht verbunden.\n\nBitte im Finder über Menü 'Gehe zu' → 'Mit Server verbinden…' (⌘K) mit\n\(n.adresse)\nverbinden.")
        }
        if root.path.hasPrefix("/Volumes/") {
            let vol = root.pathComponents.count > 2 ? root.pathComponents[2] : String(localized: "Laufwerk")
            return String(localized: "Das Volume '\(vol)' unter /Volumes ist derzeit nicht angeschlossen oder nicht verbunden.")
        }
        return String(localized: "Der Ordner '\(root.path)' existiert nicht oder ist derzeit nicht zugreifbar.")
    }

    /// Eingerichtetes Netzlaufwerk, wenn der Ordner darauf liegt
    var connectableDrive: Einrichtung.Netzlaufwerk? {
        guard let n = Einrichtung.aktuell.netzlaufwerk, let root, root.path == n.pfad || root.path.hasPrefix(n.pfad + "/") else { return nil }
        return n
    }

    func connectCurrentRoot() {
        if let n = connectableDrive, let url = URL(string: n.adresse) {
            NSWorkspace.shared.open(url)
        }
    }

    /// Liste der Sessions / Foto-Unterordner in `~/Pictures`
    var pictureSessions: [URL] {
        let fm = FileManager.default
        let pictures = Self.pictures
        guard let items = try? fm.contentsOfDirectory(at: pictures, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return [] }
        return items.filter { u in
            guard (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return false }
            let name = u.lastPathComponent
            let ext = u.pathExtension.lowercased()
            guard !FileKinds.skippedDirNames.contains(name),
                  !FileKinds.skippedDirExts.contains(ext) else { return false }
            return true
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    var rootIsInArchive: Bool {
        guard let root else { return false }
        let base = Self.archive.plainPath
        let p = root.plainPath
        return p == base || p.hasPrefix(base + "/")
    }

    func rescan(resetTypes: Bool = false) {
        guard let root else { return }
        // Während des Löschens nicht einlesen - sonst tauchen verschobene Sets wieder auf
        if isBusy { rescanAfterDelete = true; return }
        cancelRefresh()
        redoStack.removeAll()
        scanGeneration += 1
        let generation = scanGeneration
        let recursive = recursive
        snoopyCache.removeAll()
        photosLibraries = PhotosLibrary.inFolder(root)
        rootCloud = CloudStorage.of(root)
        updateGreenSession()
        rootIsLocal = (try? root.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal ?? true
        isScanning = true
        isOpening = true
        detachOffline()
        renamedTask?.cancel()
        cancelCopySearch()
        cancelReading()
        series.cancel()
        renamedSearch = .waiting
        scannedDirs = 0
        foundDirs = 0
        notice = nil
        let choice = folderChoice
        let wanted = offlineWanted
        offlineWanted = nil
        Task {
            // Gleich werden sie von der Platte gelesen
            await marksSaved()
            guard generation == scanGeneration else { return }
            // Auf dem Netzlaufwerk zuerst nur auflisten, damit die Fotos gleich da sind. Die Sterne kommen danach, und überall
            // zuletzt die Kopien: Ihre Suche dauert auch auf einer Platte mit 30.000 Fotos über eine Minute.
            let isLocal = rootIsLocal
            let (report, split, offline, stored, external, keys) = await Task.detached(priority: .userInitiated) {
                // Laufwerk weg: den gespeicherten Stand nehmen. Verschwindet es erst beim Einlesen, ebenso.
                var stored = StoredFolder(root: root, wanted: wanted)
                var report = FotoSichtungCore.Scanner.Report()
                if stored == nil {
                    let progress: @Sendable (Int) -> Void = { n in
                        Task { @MainActor in if generation == self.scanGeneration { self.scannedDirs = n } }
                    }
                    let found: @Sendable (Int) -> Void = { n in
                        Task { @MainActor in if generation == self.scanGeneration { self.foundDirs = n } }
                    }
                    report = isLocal ? Scanner.report(root: root, recursive: recursive, found: found, progress: progress)
                        : Scanner.list(root: root, recursive: recursive, cache: Self.readCache, found: found, progress: progress)
                    if !report.unreadable.isEmpty { stored = StoredFolder(root: root, wanted: nil) }
                }
                if let stored {
                    report = .init()
                    report.sets = Self.withMarks(stored.content.sets, stored.marks ?? [:], root: root)
                }
                let split = choice.split(report.sets)
                return (report, split, stored == nil ? OfflineState(root: root, recursive: recursive, report: report) : nil, stored,
                        OfflineStore.isExternal(root), Proposals.keys(of: report.sets, scanned: recursive ? root : nil))
            }.value
            guard generation == scanGeneration else { return }
            let result = report.sets
            isScanning = false
            foundCopies = []
            copyMatches = []
            forgetChangedImages(result)
            settingUp = true
            defer { settingUp = false }
            let previousTypes = Set(availableTypes.map(\.ext))
            @MainActor func withPending(_ s: PhotoSet) -> PhotoSet {
                guard let pending = pendingRatings[s.id] else { return s }
                var s = s
                s.rating = pending == 0 ? nil : pending
                return s
            }
            sets = split.included.map(withPending)
            excludedSets = split.excluded.map(withPending)
            scanOrder = Dictionary(result.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            resolvedKeys = keys
            reindexSets()
            updateTypeCounts()
            // Vor `attachOffline`: Die gespeicherte Liste behält ihre Kopien, bis die neuen gefunden sind
            if stored == nil {
                expectCopies()
                let open = report.sets.reduce(0) { $0 + ($1.isRead ? 0 : 1) }
                if open > 0 { contentProgress = (0, open) }
            }
            if let stored { showStored(stored) } else { attachOffline(offline) }
            rootIsExternal = external
            refreshOfflineFolders()
            // Ist der Ordner selbst weg, sagt das schon die Ansicht
            partlyUnreadable = !report.unreadable.isEmpty && isCurrentRootReachable
            if partlyUnreadable {
                notice = String(localized: "Ein Teil des Ordners ließ sich nicht lesen, es fehlen vielleicht Fotos. Bitte mit \(Shortcuts.label(.rescan)) neu einlesen.")
            }
            quality?.sync(with: sets)
            if isOffline { useStoredCopies() }
            loadProposals(refilter: false)
            if proposals.isEmpty && onlyProposals {
                onlyProposals = false
            }
            let types = Set(availableTypes.map(\.ext))
            // Neue Typen standardmäßig einblenden, abgewählte bleiben abgewählt
            enabledTypes = resetTypes ? types : enabledTypes.intersection(types).union(types.subtracting(previousTypes))
            analyzeScreenshotsIfNeeded()
            completeColorsIfNeeded()
            guard !isOffline else { return }
            // Auf dem Netzlaufwerk nur auf Wunsch, ein altes Ergebnis gilt aber nicht weiter
            if isLocal { searchOrphans() } else { orphans.reset() }
            guard isLocal else { readContents(report); return }
            searchRenamedCopies()
            searchSeries()
            await reviewMarks(asked: false)
        }
    }

    /// Prüfwerte der letzten Suchen
    nonisolated static let hashCache = HashCache(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Foto-Sichtung/Vergleich.plist"))

    /// Alle Kopien suchen, auch mit ganz anderem Namen - die Fotos sind währenddessen schon zu sehen. Auf dem Mac die einzige
    /// Suche, auf dem Netzlaufwerk nur auf Wunsch.
    func searchRenamedCopies() {
        guard !isScanning, !sets.isEmpty, !refusesOffline(), !refusesUnread() else { return }
        if case .running = renamedSearch { return }
        renamedRequested = true
        // Diese Suche findet auch alle mit ähnlichem Namen
        cancelCopySearch()
        renamedSearch = .running(CopyProgress())
        let generation = scanGeneration
        let snapshot = sets
        let task = Task.detached(priority: .utility) {
            DuplicateDetector.findCopies(in: snapshot, anyName: true, cache: Self.hashCache) { progress in
                Task { @MainActor in
                    if generation == self.scanGeneration, case .running = self.renamedSearch {
                        self.renamedSearch = .running(progress)
                    }
                }
            }
        }
        renamedTask = task
        Task {
            let found = await task.value
            Task.detached(priority: .utility) { Self.hashCache.save() }
            guard generation == scanGeneration, !task.isCancelled else { return }
            let preferred = preferredOriginals
            let swapped = await Task.detached { DuplicateDetector.prefer(preferred, in: found) }.value
            guard generation == scanGeneration else { return }
            renamedSearch = .finished
            // Auch ohne neue Kopien: Während der Suche wurde nicht gespeichert
            saveOfflineList()
            guard found != foundCopies || swapped != copyMatches else { return }
            foundCopies = found
            copyMatches = swapped
            mapProposals()
            applyFilters()
        }
    }

    /// Die Suche nach Kopien läuft noch oder kommt gleich, `foundCopies` ist also vielleicht unvollständig
    var copiesPending: Bool {
        if copySearch != nil { return true }
        if case .running = renamedSearch { return true }
        return false
    }

    /// Stand der laufenden Suche nach Kopien; total 0 = noch unbekannt, nil = es läuft keine
    var copyProgress: CopyProgress? {
        if let copySearch { return copySearch }
        if case let .running(progress) = renamedSearch { return progress }
        return nil
    }

    /// Gleich wird nach Kopien gesucht: bis dahin nie „keine Kopien“ anzeigen
    func expectCopies() {
        // Ohne Fotos sucht auf dem Mac niemand, dann bliebe der Hinweis stehen
        copySearch = rootIsLocal && sets.isEmpty ? nil : CopyProgress(isComparing: !rootIsLocal)
    }

    /// Netzlaufwerk: nur Kopien mit ähnlichem Namen, die Fotos sind währenddessen schon zu sehen
    func searchCopies() {
        cancelCopySearch()
        copySearch = CopyProgress(isComparing: true)
        // Welches Exemplar das Original ist, hängt auch an den Sternen: `contentsRead` ruft wieder auf
        guard !contentPending else { return }
        let generation = scanGeneration, snapshot = sets
        let task = Task.detached(priority: .utility) {
            DuplicateDetector.findCopies(in: snapshot, cache: Self.hashCache) { progress in
                Task { @MainActor in if generation == self.scanGeneration, self.copySearch != nil { self.copySearch = progress } }
            }
        }
        copyTask = task
        Task {
            let found = await task.value
            Task.detached(priority: .utility) { Self.hashCache.save() }
            guard generation == scanGeneration, !task.isCancelled else { return }
            let preferred = preferredOriginals
            let swapped = await Task.detached { DuplicateDetector.prefer(preferred, in: found) }.value
            guard generation == scanGeneration, !task.isCancelled else { return }
            copySearch = nil
            foundCopies = found
            copyMatches = swapped
            saveOfflineList()
            mapProposals()
            applyFilters()
        }
    }

    func cancelCopySearch() {
        copyTask?.cancel()
        copyTask = nil
        copySearch = nil
    }

    func forgetChangedImages(_ found: [PhotoSet]) {
        for s in found {
            let stamp = ImageStamp(modified: s.modified, size: s.primarySize)
            if let old = imageStamps.updateValue(stamp, forKey: s.id), old != stamp {
                Thumbnails.shared.forget(s.primary)
                screenshotCache[s.id] = nil
            }
        }
    }
}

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
        onlyProposals = false
        onlyDuplicates = false
        greenOnly = false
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
        showOverview = !rootIsGreenSelection && !url.standardizedFileURL.pathComponents.starts(with: Self.archive.pathComponents)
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
        let base = Self.archive.standardizedFileURL.path
        let p = root.standardizedFileURL.path
        return p == base || p.hasPrefix(base + "/")
    }

    func rescan(resetTypes: Bool = false) {
        guard let root else { return }
        // Während des Löschens nicht einlesen - sonst tauchen verschobene Sets wieder auf
        if isBusy { rescanAfterDelete = true; return }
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
        renamedTask?.cancel()
        series.cancel()
        renamedSearch = .waiting
        scannedDirs = 0
        notice = nil
        let preferred = preferredOriginals
        let choice = folderChoice
        Task {
            let (result, split, copies, swapped) = await Task.detached(priority: .userInitiated) {
                let found = Scanner.scan(root: root, recursive: recursive) { n in
                    Task { @MainActor in if generation == self.scanGeneration { self.scannedDirs = n } }
                }
                let split = choice.split(found)
                let copies = DuplicateDetector.findCopies(in: split.included)
                return (found, split, copies, DuplicateDetector.prefer(preferred, in: copies))
            }.value
            guard generation == scanGeneration else { return }
            isScanning = false
            foundCopies = copies
            copyMatches = swapped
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
            resolvedKeys = [:]
            reindexSets()
            updateTypeCounts()
            quality?.sync(with: sets)
            loadProposals(refilter: false)
            if proposals.isEmpty && onlyProposals {
                onlyProposals = false
            }
            let types = Set(availableTypes.map(\.ext))
            // Neue Typen standardmäßig einblenden, abgewählte bleiben abgewählt
            enabledTypes = resetTypes ? types : enabledTypes.intersection(types).union(types.subtracting(previousTypes))
            analyzeScreenshotsIfNeeded()
            completeColorsIfNeeded()
            if rootIsLocal || renamedRequested { searchRenamedCopies() }
            if rootIsLocal || series.requested { searchSeries() }
        }
    }

    /// Kopien mit ganz anderem Namen dazusuchen - die Fotos sind währenddessen schon zu sehen
    func searchRenamedCopies() {
        guard !isScanning, !sets.isEmpty else { return }
        if case .running = renamedSearch { return }
        renamedRequested = true
        renamedSearch = .running(done: 0, total: 0)
        let generation = scanGeneration
        let snapshot = sets
        let task = Task.detached(priority: .utility) {
            DuplicateDetector.findCopies(in: snapshot, anyName: true) { done, total in
                Task { @MainActor in
                    if generation == self.scanGeneration, case .running = self.renamedSearch {
                        self.renamedSearch = .running(done: done, total: total)
                    }
                }
            }
        }
        renamedTask = task
        Task {
            let found = await task.value
            guard generation == scanGeneration, !task.isCancelled else { return }
            let preferred = preferredOriginals
            let swapped = await Task.detached { DuplicateDetector.prefer(preferred, in: found) }.value
            guard generation == scanGeneration else { return }
            renamedSearch = .finished
            guard found != foundCopies || swapped != copyMatches else { return }
            foundCopies = found
            copyMatches = swapped
            mapProposals()
            applyFilters()
        }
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

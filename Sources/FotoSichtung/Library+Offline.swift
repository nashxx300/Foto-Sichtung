import FotoSichtungCore
import SwiftUI

/// Ordner, die auf diesem Mac gespeichert sind (Liste, Vorschaubilder, Aufnahmedaten): speichern, aktuell halten und ohne
/// Laufwerk ansehen. Ohne Laufwerk ist alles gesperrt, was Dateien braucht oder ändert (`refusesOffline`).
extension Library {
    nonisolated static let standardOfflineStore = OfflineStore(
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Foto-Sichtung/Offline"))
    nonisolated private static let offlinePlaceKey = "offlineOrt"

    /// Auf diesem Mac, oder dort, wo der Nutzer es gewählt hat
    nonisolated static var offlineStore: OfflineStore {
        UserDefaults.standard.string(forKey: offlinePlaceKey).map { OfflineStore(URL(fileURLWithPath: $0, isDirectory: true)) } ?? standardOfflineStore
    }
    nonisolated static var usesStandardOfflinePlace: Bool { UserDefaults.standard.string(forKey: offlinePlaceKey) == nil }

    /// Zeile unter „Offline verfügbar“
    struct OfflineFolder: Identifiable, Equatable {
        let entry: OfflineStore.Entry
        let connection: OfflineStore.Connection
        /// Noch nicht übertragene Markierungen
        var marks = 0
        var id: String { entry.id }
        var url: URL { URL(fileURLWithPath: entry.head.path, isDirectory: true) }
    }

    // MARK: - Nur ansehen

    /// Gerade ist der gespeicherte Stand zu sehen, nicht die echten Dateien. Endet nur durch neues Einlesen, nicht schon,
    /// wenn das Laufwerk wieder auftaucht - sonst träfe eine alte Liste auf echte Dateien.
    var isOffline: Bool { offlineSince != nil }

    var offlineDrive: String { offlineEntry?.head.volume.name ?? "" }

    var offlineSymbol: String { offlineConnection == .connected ? "externaldrive.badge.checkmark" : "externaldrive.badge.xmark" }

    var offlineHint: String {
        switch offlineConnection {
        case .connected: String(localized: "Das Laufwerk „\(offlineDrive)“ ist wieder da. Lies den Ordner neu ein, dann geht wieder alles.")
        case .driveMissing: String(localized: "Das Laufwerk „\(offlineDrive)“ ist nicht verbunden. Ansehen und markieren geht, alles andere erst wieder mit Laufwerk.")
        case .folderMissing: String(localized: "Diesen Ordner gibt es auf „\(offlineDrive)“ nicht mehr. Du siehst den zuletzt gespeicherten Stand.")
        }
    }

    /// Zentrale Sperre: true (mit Hinweis) heißt, die Aktion darf nicht stattfinden
    func refusesOffline() -> Bool {
        guard isOffline else { return false }
        remind(offlineHint)
        return true
    }

    func remind(_ hint: String) {
        if notice == hint {
            // Derselbe Hinweis noch einmal: sonst bliebe er nach dem Ausblenden weg
            notice = nil
            Task { if notice == nil { notice = hint } }
        } else {
            notice = hint
        }
    }

    /// Für alles, was die Dateien selbst braucht (Finder, Öffnen, Teilen)
    func withFiles(_ action: () -> Void) {
        if !refusesOffline() { action() }
    }

    func showInFinder(_ path: String) {
        withFiles { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
    }

    // MARK: - Beim Einlesen

    /// Gespeicherter Stand, der statt der fehlenden Dateien gezeigt wird
    struct StoredFolder: Sendable {
        let entry: OfflineStore.Entry
        let connection: OfflineStore.Connection
        let content: OfflineIndex.Content
        /// nil = beschädigt
        let marks: OfflineMarks?

        /// nil = der Ordner ist da oder nicht gespeichert. `wanted`: in der Seitenleiste angeklickt - dann auch, wenn unter
        /// demselben Pfad gerade ein anderes Laufwerk steckt
        init?(root: URL, wanted: OfflineStore.Entry?) {
            guard let entry = wanted ?? (VolumeID(of: root) == nil ? offlineStore.entry(for: root) : nil) else { return nil }
            let connection = OfflineStore.connection(entry.head)
            guard connection != .connected, let index = offlineStore.load(entry.id) else { return nil }
            self.entry = entry
            self.connection = connection
            content = index.content()
            marks = offlineStore.marks(entry.id)
        }
    }

    /// Verbindung zwischen dem frisch eingelesenen und dem gespeicherten Ordner
    struct OfflineState: Sendable {
        let entry: OfflineStore.Entry
        let volume: VolumeID
        /// Schlüssel der Vorschaubilder je Datei
        let keys: [String: PreviewStore.Key]
        /// Vollständig eingelesen: Die Liste darf ersetzt, alte Vorschaubilder dürfen entfernt werden
        let canReplace: Bool
        /// Alle Fotos aufgelistet: Vorschaubilder dürfen angelegt werden, auch wenn Sterne noch fehlen
        let isListed: Bool
        let scanned: Date
        let marks: OfflineMarks?

        init(entry: OfflineStore.Entry, volume: VolumeID, root: URL, sets: [PhotoSet], canReplace: Bool, isListed: Bool, scanned: Date) {
            self.entry = entry
            self.volume = volume
            self.canReplace = canReplace
            self.isListed = isListed
            self.scanned = scanned
            marks = offlineStore.marks(entry.id)
            keys = Self.keys(sets, root: root)
        }

        /// nil = dieser Ordner ist nicht gespeichert
        init?(root: URL, recursive: Bool, report: FotoSichtungCore.Scanner.Report, isRead: Bool? = nil) {
            guard let volume = VolumeID(of: root), let entry = offlineStore.entry(for: root) else { return nil }
            // Eine beschädigte Liste darf jedes vollständige Einlesen ersetzen
            let canReplace = offlineStore.load(entry.id)?.canBeReplaced(by: report, recursive: recursive)
                ?? (report.unreadable.isEmpty && recursive == entry.head.recursive)
            self.init(entry: entry, volume: volume, root: root, sets: report.sets, canReplace: canReplace && (isRead ?? report.sets.allSatisfy(\.isRead)),
                      isListed: canReplace, scanned: Date())
        }

        static func keys(_ sets: [PhotoSet], root: URL) -> [String: PreviewStore.Key] {
            Dictionary(sets.compactMap { s in PreviewStore.Key(s, root: root).map { (s.primary.path, $0) } }, uniquingKeysWith: { a, _ in a })
        }
    }

    /// Ordnerwechsel oder neues Einlesen: nichts mehr aus dem alten Stand
    func detachOffline() {
        stashMarks()
        marksReview = nil
        offlineTask?.cancel()
        offlineSave?.cancel()
        offlineSave = nil
        offline = nil
        offlineProgress = nil
        offlineResult = nil
    }

    /// Nach dem Einlesen: Liste ersetzen, fehlende Vorschaubilder im Hintergrund ergänzen, überholte entfernen
    func attachOffline(_ state: OfflineState?) {
        offline = state
        if isOffline { undoStack.removeAll() }
        offlineSince = nil
        takeMarks(state?.marks ?? (state == nil ? [:] : nil))
        // Vor dem Übertragen zählt, was wirklich auf dem Laufwerk steht
        for id in settledIDs(offlineMarks) { discardedProposalIDs.remove(id) }
        offlineEntry = state?.entry
        storedCopies = []
        Thumbnails.shared.useSaved(state.flatMap { s in Self.offlineStore.previews(s.entry.id).map { ($0, s.keys) } })
        guard state?.isListed == true else { return }
        saveOfflineList(after: .zero)
        // Vom Nutzer angehalten: nicht von selbst weitermachen
        if offlineEntry?.options.paused == true { offlineResult = .init(stop: .cancelled) } else { fillPreviews(prune: true) }
    }

    /// Gespeicherten Stand zeigen. Kopien, Serien und Bildschirmfotos kommen aus der Liste, gesucht wird nichts.
    func showStored(_ stored: StoredFolder) {
        guard let root else { return }
        offline = nil
        // Schritte aus der Zeit mit Laufwerk (oder vor dem neuen Lesen) passen nicht mehr
        undoStack.removeAll()
        offlineEntry = stored.entry
        takeMarks(stored.marks)
        discardedProposalIDs.formUnion(settledIDs(offlineMarks))
        offlineConnection = stored.connection
        offlineSince = stored.entry.head.scanned
        storedCopies = stored.content.copies
        let keys = OfflineState.keys(stored.content.sets, root: root)
        Thumbnails.shared.useSaved(Self.offlineStore.previews(stored.entry.id).map { ($0, keys) })
        screenshotCache.merge(stored.content.screenshots) { _, saved in saved }
        comparisonID = nil
        folderCompare = nil
        qualityOpen = false
        quality?.cancel()
        quality = nil
        renamedSearch = .finished
        series.showStored(stored.content.shots, lib: self)
    }

    private func takeMarks(_ marks: OfflineMarks?) {
        offlineMarks = marks ?? [:]
        offlineMarksDamaged = marks == nil
        if marks == nil { errorMessage = Self.damagedMarks }
    }

    /// Kopien aus der gespeicherten Liste, soweit beide Fotos gerade dabei sind (abgewählte Unterordner)
    func useStoredCopies() {
        foundCopies = storedCopies.filter { loaded($0.original.id) != nil && loaded($0.duplicate.id) != nil }
        copyMatches = foundCopies
        mapProposals()
        applyFilters()
    }

    // MARK: - Speichern

    /// Warum dieser Ordner gerade nicht gespeichert werden kann, nil = geht
    var offlineProblem: String? {
        if isScanning || contentPending { return String(localized: "Der Ordner wird noch eingelesen.") }
        guard root != nil, !sets.isEmpty || !excludedSets.isEmpty else { return String(localized: "Öffne zuerst einen Ordner mit Fotos.") }
        if isOffline { return offlineHint }
        if partlyUnreadable { return String(localized: "Ein Teil des Ordners ließ sich nicht lesen. Bitte zuerst mit \(Shortcuts.label(.rescan)) neu einlesen.") }
        if !rootIsExternal {
            return String(localized: "Dieser Ordner liegt schon auf deinem Mac. Speichern lohnt sich nur für externe Platten und Netzlaufwerke.")
        }
        return nil
    }

    /// Knopf „Offline verfügbar machen …“ zeigen: externes Laufwerk, noch nicht gespeichert
    var offersOffline: Bool { rootIsExternal && offlineEntry == nil && offlineProblem == nil && sessionCopy == nil }

    /// Fenster für einen Unterordner: Gespeichert wird immer der geöffnete Ordner, also erst öffnen
    func offerOffline(_ folder: URL) {
        guard sessionCopy == nil, !isBusy, !refusesOffline() else { return }
        if folder.plainPath != root?.plainPath { open(folder) }
        offlineSheet = true
    }

    /// Ordner auf diesem Mac speichern: zuerst die Liste, dann im Hintergrund die Vorschaubilder
    func makeAvailableOffline(edge: Int = PreviewStore.large) async {
        guard offlineProblem == nil, sessionCopy == nil, !isBusy, let root else { return }
        let generation = scanGeneration, recursive = recursive, sets = sets + excludedSets, copies = foundCopies
        let shots = series.entries, screens = screenshotCache
        let state = await Task.detached(priority: .userInitiated) { () -> OfflineState? in
            let now = Date()
            guard let volume = VolumeID(of: root),
                  let index = OfflineIndex(root: root, volume: volume, recursive: recursive, scanned: now, sets: sets, copies: copies,
                                           shots: shots, screenshots: screens),
                  (try? Self.offlineStore.setOptions(.init(edge: edge), for: OfflineStore.id(for: index))) != nil,
                  let entry = try? Self.offlineStore.save(index) else { return nil }
            return OfflineState(entry: entry, volume: volume, root: root, sets: sets, canReplace: true, isListed: true, scanned: now)
        }.value
        guard generation == scanGeneration else { refreshOfflineFolders(); return }
        guard let state else {
            errorMessage = String(localized: "Der Ordner konnte nicht auf diesem Mac gespeichert werden.")
            return
        }
        attachOffline(state)
        refreshOfflineFolders()
    }

    /// Fehlende Vorschaubilder anlegen. `prune`: vorher die von geänderten und gelöschten Fotos entfernen.
    func fillPreviews(prune: Bool = false) {
        guard offlineMoving == nil, offlineEntry?.options.paused != true,
              let state = offline, state.isListed, let root, let previews = Self.offlineStore.previews(state.entry.id) else { return }
        let before = offlineTask
        before?.cancel()
        offlineResult = nil
        offlineProgress = nil
        let sets = sets, generation = scanGeneration
        // NAS: gemessen, mehr als 8 zugleich bringt nichts
        let parallel = rootIsLocal ? min(max(ProcessInfo.processInfo.activeProcessorCount / 2, 2), 6) : 8
        offlineTask = Task {
            // Der abgebrochene Lauf schreibt vielleicht noch sein letztes Bild
            await before?.value
            let work = Task.detached(priority: .utility) {
                if prune { previews.prune(keeping: Set(state.keys.values)) }
                let place = Self.offlineStore.base
                return await previews.fill(sets, root: root, parallel: parallel, free: { DiskSpace(of: place)?.free }) { p in
                    guard p.done % 10 == 0 || p.done == p.total else { return }
                    Task { @MainActor in
                        if generation == self.scanGeneration, self.offlineTask?.isCancelled == false, self.offlineResult == nil { self.show(p) }
                    }
                }
            }
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard generation == scanGeneration, offline?.entry.id == state.entry.id else { return }
            offlineProgress = nil
            offlineResult = result
            // Genau am Ende angehalten: Es fehlt nichts mehr
            if result.stop == nil, offlineEntry?.options.paused == true { setOfflineOptions { $0.paused = false } }
        }
    }

    private func show(_ p: PreviewStore.Progress) {
        if offlineProgress?.step != p.step { offlinePace = Pace() }
        offlineProgress = p
        offlineRemaining = offlinePace.remaining(done: p.done, total: p.total)
    }

    /// `remember`: vom Nutzer angehalten, gilt auch beim nächsten Öffnen. Nicht beim Auswerfen des Laufwerks.
    func pausePreviews(remember: Bool = true) {
        if remember { setOfflineOptions { $0.paused = true } }
        offlineTask?.cancel()
    }

    func resumePreviews() {
        setOfflineOptions { $0.paused = false }
        fillPreviews(prune: true)
    }

    /// Andere Größe der Vorschaubilder: kleinere rechnet die App aus den vorhandenen, größere aus den Fotos
    func setOfflineEdge(_ edge: Int) {
        guard let entry = offlineEntry, let state = offline, entry.options.edge != edge else { return }
        setOfflineOptions { $0.edge = edge; $0.paused = false }
        Thumbnails.shared.useSaved(Self.offlineStore.previews(entry.id).map { ($0, state.keys) })
        fillPreviews()
    }

    private func setOfflineOptions(_ change: (inout OfflineStore.Options) -> Void) {
        guard var entry = offlineEntry else { return }
        change(&entry.options)
        do { try Self.offlineStore.setOptions(entry.options, for: entry.id) } catch {
            errorMessage = String(localized: "Die Einstellung konnte nicht gespeichert werden: \(error.localizedDescription)")
            return
        }
        offlineEntry = entry
        refreshOfflineFolders()
    }

    /// Sterne, Kopien oder Serien haben sich geändert. Wartet kurz, damit viele Änderungen nacheinander nur einmal schreiben.
    func saveOfflineList(after delay: Duration = .seconds(3)) {
        guard offline?.canReplace == true, offlineMoving == nil else { return }
        offlineSave?.cancel()
        offlineSave = Task {
            try? await Task.sleep(for: delay)
            // Während eines Einlesens oder Löschens ist die Liste im Umbruch; danach wird ohnehin neu gespeichert
            // Läuft die Suche nach Kopien noch, speichert sie am Ende - sonst fehlten sie in der Liste
            guard !Task.isCancelled, !isScanning, !isBusy, !contentPending, !copiesPending, let state = offline, let root else { return }
            let sets = sets + excludedSets, copies = foundCopies, shots = series.entries, screens = screenshotCache
            let writer = Task.detached(priority: .utility) {
                let index = OfflineIndex(root: root, volume: state.volume, recursive: state.entry.head.recursive, scanned: state.scanned,
                                         sets: sets, copies: copies, shots: shots, screenshots: screens)
                if let index { _ = try? Library.offlineStore.save(index) }
            }
            await writer.value
        }
    }

    // MARK: - Verwalten

    /// Liste „Offline verfügbar“ und ob die Laufwerke da sind - im Hintergrund, ein hängendes Netzlaufwerk hielte sonst die App an
    func refreshOfflineFolders() {
        Task {
            let found = await Task.detached(priority: .userInitiated) {
                Self.offlineStore.entries().map { OfflineFolder(entry: $0, connection: OfflineStore.connection($0.head), marks: Self.offlineStore.marks($0.id)?.count ?? 0) }
            }.value
            if found != offlineFolders { offlineFolders = found }
            if isOffline, let mine = found.first(where: { $0.id == offlineEntry?.id }) { offlineConnection = mine.connection }
        }
    }

    func openOffline(_ folder: OfflineFolder) {
        guard sessionCopy == nil else { return }
        offlineWanted = folder.entry
        open(folder.url)
    }

    /// Löscht nur, was die App auf diesem Mac gespeichert hat. Die Fotos auf dem Laufwerk bleiben unberührt.
    func removeOffline(_ entry: OfflineStore.Entry) async {
        let isOpen = offlineEntry?.id == entry.id
        await marksSaved()
        if isOpen {
            offlineSave?.cancel()
            let saving = offlineSave, filling = offlineTask
            offline = nil
            offlineTask?.cancel()
            await saving?.value
            await filling?.value
        }
        do {
            try await Task.detached { try Self.offlineStore.remove(entry.id) }.value
        } catch {
            errorMessage = String(localized: "Die Offline-Daten konnten nicht entfernt werden: \(error.localizedDescription)")
        }
        if isOpen, offlineEntry?.id == entry.id {
            let wasOffline = isOffline
            detachOffline()
            offlineEntry = nil
            takeMarks([:])
            Thumbnails.shared.useSaved(nil)
            if wasOffline { rescan() }
        }
        refreshOfflineFolders()
    }

    /// Alle gespeicherten Daten an einen anderen Ort bringen; nil = zurück auf diesen Mac. Erst kopieren, dann umstellen, dann
    /// am alten Ort entfernen - bricht etwas ab, gilt weiter der alte.
    func moveOffline(to place: URL?) async {
        guard offlineMoving == nil, !isScanning, !contentPending, !isBusy, sessionCopy == nil else { return }
        let old = Self.offlineStore, new = place.map(OfflineStore.at) ?? Self.standardOfflineStore
        guard new.base.plainPath != old.base.plainPath else { return }
        offlineMoving = 0
        var done: String?
        let target = place ?? FileManager.default.homeDirectoryForCurrentUser
        if let problem = await Task.detached(operation: { old.problem(movingTo: target) }).value {
            offlineMoving = nil
            errorMessage = Self.text(problem)
            return
        }
        // Nichts mehr am alten Ort schreiben
        offlineSave?.cancel()
        offlineTask?.cancel()
        await offlineSave?.value
        await offlineTask?.value
        await marksSaved()
        do {
            try await Task.detached(priority: .userInitiated) {
                try old.copy(to: new) { done, total in
                    Task { @MainActor in if self.offlineMoving != nil { self.offlineMoving = done * 100 / max(total, 1) } }
                }
            }.value
            UserDefaults.standard.set(place == nil ? nil : new.base.path, forKey: Self.offlinePlaceKey)
            let left = await Task.detached { () -> Bool in
                for e in old.entries() where new.entries().contains(where: { $0.id == e.id }) { try? old.remove(e.id) }
                return !old.entries().isEmpty
            }.value
            done = left ? String(localized: "Neuer Speicherort eingestellt. Am alten Ort ließ sich nicht alles entfernen.")
                : String(localized: "Neuer Speicherort eingestellt.")
        } catch {
            errorMessage = String(localized: "Die Offline-Daten konnten nicht umziehen, sie bleiben am bisherigen Ort: \(error.localizedDescription)")
        }
        offlineMoving = nil
        if offlineEntry != nil { rescan() }
        if let done { notice = done }
        refreshOfflineFolders()
    }

    private static func text(_ p: OfflineStore.PlaceProblem) -> String {
        switch p {
        case .cloud: String(localized: "Dieser Ordner wird mit einer Cloud abgeglichen. Bitte einen anderen wählen, sonst werden alle Vorschaubilder hochgeladen.")
        case .network: String(localized: "Netzlaufwerke eignen sich nicht: Unterwegs wären auch die Offline-Daten nicht da.")
        case .notWritable: String(localized: "In diesen Ordner darf die App nicht schreiben.")
        case .photosLibrary: String(localized: "In die Mediathek der Fotos-App schreibt die App nichts. Bitte einen anderen Ordner wählen.")
        case .tooSmall(let needed): String(localized: "Dort ist zu wenig Platz frei. Gebraucht werden mindestens \(formatBytes(needed)).")
        }
    }

    /// Laufwerke, die kommen und gehen
    func startWatchingDrives() {
        let center = NSWorkspace.shared.notificationCenter
        func watch(_ name: Notification.Name, _ action: @escaping @MainActor (Library, String) -> Void) {
            driveObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let path = (note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.path ?? ""
                Task { @MainActor in if let self { action(self, path) } }
            })
        }
        // Lesen hielte das Laufwerk fest, macOS würde das Auswerfen dann ablehnen
        watch(NSWorkspace.willUnmountNotification) { lib, volume in if lib.rootLies(on: volume) || Self.offlineStore.base.path.hasPrefix(volume + "/") { lib.pausePreviews(remember: false) } }
        watch(NSWorkspace.didUnmountNotification) { lib, volume in
            if lib.rootLies(on: volume), lib.offlineEntry != nil, !lib.isOffline, lib.sessionCopy == nil { lib.rescan() }
            lib.refreshOfflineFolders()
        }
        watch(NSWorkspace.didMountNotification) { lib, _ in lib.refreshOfflineFolders() }
        refreshOfflineFolders()
    }

    private func rootLies(on volume: String) -> Bool {
        guard let root, volume != "/", !volume.isEmpty else { return false }
        return root.path == volume || root.path.hasPrefix(volume + "/")
    }
}

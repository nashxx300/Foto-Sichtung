import FotoSichtungCore
import SwiftUI

/// Einen Unterordner nach Änderungen im Finder neu einlesen. Danach werden Kopien und Serien im ganzen geöffneten Ordner neu
/// gesucht, denn auch die Gegenstücke in anderen Ordnern haben sich damit geändert.
extension Library {
    var canRefresh: Bool { canChooseFolders && !isOffline && refreshing == nil }

    /// `path`: `plainPath` des Ordners; er kommt samt Unterordnern dran
    func refresh(folder path: String) {
        guard canRefresh, let root, !refusesUnread() else { return }
        // Nur mit Unterordnern stimmt ein einzelner Ordner mit dem ganzen Einlesen überein
        guard recursive, path != root.plainPath else { rescan(); return }
        refreshing = path
        refreshCount += 1
        let run = refreshCount
        let isLocal = rootIsLocal, volume = offline?.volume
        Task {
            defer { if run == refreshCount { refreshing = nil } }
            while true {
                // Gleich werden sie von der Platte gelesen
                await ratingsWritten()
                guard run == refreshCount else { return }
                let deletions = deleteCounter
                let ratings = Dictionary((sets + excludedSets).map { ($0.id, $0.rating) }, uniquingKeysWith: { a, _ in a })
                let (fresh, keys) = await Task.detached(priority: .userInitiated) { () -> ([PhotoSet]?, [String: String]) in
                    // Unter demselben Pfad steckt vielleicht ein anderes Laufwerk
                    if let volume, VolumeID(of: root) != volume { return (nil, [:]) }
                    let fresh = FolderRefresh.read(path, in: root, isLocal: isLocal, cache: Self.readCache)
                    return (fresh, Proposals.keys(of: fresh ?? [], scanned: root))
                }.value
                // Inzwischen gelöscht: Das eben Gelesene ist überholt
                while isBusy, run == refreshCount { try? await Task.sleep(for: .milliseconds(200)) }
                guard run == refreshCount else { return }
                if deletions != deleteCounter { continue }
                guard let fresh else {
                    remind(String(localized: "„\(Self.folderName(URL(fileURLWithPath: path)))“ ließ sich nicht ganz lesen. Die Liste bleibt, wie sie war."))
                    return
                }
                await take(fresh, keys: keys, folder: path, ratings: ratings)
                return
            }
        }
    }

    /// Neues Einlesen des ganzen Ordners macht dieses überflüssig
    func cancelRefresh() {
        refreshCount += 1
        refreshing = nil
    }

    private func take(_ fresh: [PhotoSet], keys: [String: String], folder path: String, ratings: [String: Int?]) async {
        guard let root else { return }
        redoStack.removeAll()
        // Während des Lesens bewertet: Das zählt, nicht der gelesene Stand
        let old = sets + excludedSets
        let rated = Set(old.filter { s in pendingRatings[s.id] != nil || ratings[s.id].map { $0 != s.rating } == true }.map(\.id))
        let (all, changes) = FolderRefresh.merge(old, with: fresh, in: path, keep: rated)
        // Verschwundene taugen nicht mehr als Original eines Vorschlags
        deletedKeys.formUnion(changes.gone.map { keyByID[$0] ?? resolvedKey($0) })
        resolvedKeys.merge(keys) { _, new in new }
        forgetChangedImages(fresh)
        for id in changes.changed { snoopyCache[id] = nil }
        // Paare mit verschwundenen oder veränderten Fotos gelten nicht mehr; was sonst dazugehört, findet die Suche danach
        let stale = changes.gone.union(changes.changed)
        foundCopies.removeAll { stale.contains($0.original.id) || stale.contains($0.duplicate.id) }
        copyMatches.removeAll { stale.contains($0.original.id) || stale.contains($0.duplicate.id) }
        scanOrder = Dictionary(all.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        replaceSets(folderChoice.split(all), grew: !changes.added.isEmpty || !changes.changed.isEmpty)
        let name = Self.folderName(URL(fileURLWithPath: path))
        if changes.isEmpty {
            remind(String(localized: "„\(name)“ ist auf dem neuesten Stand, es hat sich nichts geändert."))
        } else {
            remind(String(localized: "„\(name)“ ist aktualisiert. Nicht mehr da: \(changes.gone.count.formatted()) · Neu: \(changes.added.count.formatted()) · Geändert: \(changes.changed.count.formatted())"))
        }

        // Gespeicherter Ordner: Vorschaubilder der verschwundenen Fotos entfernen, für neue anlegen
        guard let state = offline else { return }
        let generation = scanGeneration, entry = offlineEntry ?? state.entry
        let new = await Task.detached(priority: .utility) {
            OfflineState(entry: entry, volume: state.volume, root: root, sets: all, canReplace: state.canReplace, isListed: state.isListed, scanned: state.scanned)
        }.value
        guard generation == scanGeneration, offline?.entry.id == new.entry.id else { return }
        offline = new
        Thumbnails.shared.useSaved(Self.offlineStore.previews(new.entry.id).map { ($0, new.keys) })
        if new.isListed { fillPreviews(prune: true) }
    }
}

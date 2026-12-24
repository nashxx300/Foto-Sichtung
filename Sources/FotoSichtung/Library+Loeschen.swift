import FotoSichtungCore
import SwiftUI

/// Löschpläne vorbereiten und ausführen
extension Library {
    // MARK: - Löschen

    /// Was nach dem Löschen zu tun ist: Platz wird erst frei, wenn der Papierkorb geleert ist
    static func summary(_ plan: DeletePlan, done: [PhotoSet]) -> DeleteSummary {
        let bytes = formatBytes(done.reduce(0) { $0 + $1.totalSize })
        let what = (plan.removesFolder ? String(localized: "Ordner „\(plan.folder?.lastPathComponent ?? "")“") + " · " : "") + "\(MediaCount.text(done)) · \(bytes)"
        if plan.target == .sessionTrash {
            return DeleteSummary(title: String(localized: "\(what) in den Session-Trash verschoben"),
                                 detail: String(localized: "Die Dateien liegen weiter auf demselben Laufwerk und belegen dort Platz."),
                                 folder: nil, button: "")
        }
        let onNetwork = done.filter { plan.networkTrash[$0.id] != nil }
        if let first = onNetwork.first, let folder = plan.networkTrash[first.id] {
            let mixed = onNetwork.count < done.count ? " " + String(localized: "Der Rest liegt im Papierkorb des Mac.") : ""
            return DeleteSummary(title: String(localized: "\(what) aussortiert"),
                                 detail: String(localized: "Auf dem Netzlaufwerk wird erst Platz frei, wenn du dort den Ordner „\(Deleter.networkTrashName)“ löschst.") + mixed,
                                 folder: folder, button: String(localized: "Ordner zeigen"))
        }
        return DeleteSummary(title: String(localized: "\(what) im Papierkorb"),
                             detail: String(localized: "Platz wird erst frei, wenn du den Papierkorb leerst. Bis dahin kannst du alles zurücklegen."),
                             folder: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash"),
                             button: String(localized: "Papierkorb öffnen"))
    }

    /// Löschdialog für aussortierte Fotos eines Werkzeugs (Ordnervergleich, andere Qualität)
    func prepareDelete(sets: [PhotoSet]) async {
        await prepareDelete(sets, target: .systemTrash, onlyRejected: true)
    }

    /// Löschdialog für einen ganzen Ordner; `sets` = alle Fotos darin, vom Ordnervergleich geprüft
    func prepareDelete(folder: URL, sets: [PhotoSet]) async {
        await prepareDelete(sets, target: .systemTrash, onlyRejected: false, folder: folder)
    }

    /// Löschen für genau diese Sets vorbereiten (Kontextmenü)
    func prepareDelete(ids: [String]) {
        let wanted = Set(ids)
        let candidates = visible.filter { wanted.contains($0.id) }
        Task { await prepareDelete(candidates, target: .systemTrash, onlyRejected: false) }
    }

    func prepareDelete(_ target: DeleteTarget, selectionOnly: Bool) {
        let candidates = selectionOnly
            ? (visible + guestSets).filter { selection.contains($0.id) }
            : rejectedInView
        Task { await prepareDelete(candidates, target: target, onlyRejected: !selectionOnly) }
    }

    /// Was „Alle löschen“ in den Papierkörben der Sessions erfasst: alles in der Ansicht, außer was man wohl behalten will
    var trashToDelete: [PhotoSet] {
        guard trashOnly else { return [] }
        return cached("trashToDelete", contentVersion + ratingVersion) { visible.filter { !SessionTrash.keeps($0) } }
    }

    func prepareDeleteSessionTrash() {
        let candidates = trashToDelete
        Task { await prepareDelete(candidates, target: .systemTrash, onlyRejected: false, sparesKept: true) }
    }

    /// Was „Alle löschen“ bei den Arbeitsdateien erfasst: einzelne Fotos, deren RAW bleibt, außer was man wohl behalten will
    var workFilesToDelete: [PhotoSet] {
        guard workFileFilter != nil else { return [] }
        return cached("workFilesToDelete", contentVersion + ratingVersion) {
            visible.filter { s in workFileSource(s.id).map { workFiles[s.id]?.keeps(s, source: $0) == false } ?? false }
        }
    }

    /// Direkt vor dem Dialog wird jedes RAW von der Platte geprüft; was dabei durchfällt, bleibt liegen
    func prepareDeleteWorkFiles() {
        let pairs = workFilesToDelete.compactMap { s in workFileSource(s.id).map { (file: s, raw: $0) } }
        guard sessionCopy == nil, !isBusy, deletePlan == nil, !pairs.isEmpty, !refusesOffline(), !refusesUnread() else { return }
        let startRoot = root
        isBusy = true
        notice = String(localized: "Prüfe, ob alle RAWs noch da sind …")
        Task {
            await ratingsWritten()
            let sources = await Task.detached(priority: .userInitiated) { WorkFile.verify(pairs) }.value
            isBusy = false
            notice = nil
            catchUpRescan()
            guard root == startRoot, workFileFilter != nil else { return }
            let safe = pairs.map(\.file).filter { sources[$0.id] != nil }
            if !safe.isEmpty { await prepareDelete(safe, target: .systemTrash, onlyRejected: false, sources: sources) }
            let left = pairs.count - safe.count
            if left == 1 { notice = String(localized: "1 Datei bleibt: Ihr RAW passt nicht sicher dazu, oder sie wird noch verwendet.") }
            if left > 1 { notice = String(localized: "\(left) Dateien bleiben: Ihr RAW passt nicht sicher dazu, oder sie werden noch verwendet.") }
        }
    }

    /// Vor dem Löschdialog: offene Bewertungen fertig schreiben und die Sterne frisch von der Platte lesen - andere
    /// Fotoprogramme oder ein anderer Mac können sie seit dem Einlesen geändert haben.
    /// `onlyRejected`: gelöscht wird nur, was dann noch 1★ hat; sonst hat der Nutzer die Fotos selbst ausgewählt.
    /// `sparesKept`: Was inzwischen Sterne bekommen hat, bleibt liegen (`SessionTrash.keeps`).
    func prepareDelete(_ candidates: [PhotoSet], target: DeleteTarget, onlyRejected: Bool, folder: URL? = nil, sparesKept: Bool = false,
                       sources: [String: URL] = [:]) async {
        guard sessionCopy == nil, !isBusy, deletePlan == nil, !candidates.isEmpty, !refusesOffline(), !refusesUnread(candidates.map(\.id)) else { return }
        isBusy = true
        defer {
            isBusy = false
            catchUpRescan()
        }
        let startRoot = root
        await ratingsWritten()
        let onDisk = await Task.detached(priority: .userInitiated) { Metadata.currentRatings(of: candidates) }.value
        guard root == startRoot, sessionCopy == nil, !isOffline else { return }
        var wanted: [PhotoSet] = []
        var spared: [PhotoSet] = []
        for c in candidates {
            // Stand der Mediathek: kennt auch Sidecars, die erst beim Bewerten entstanden sind
            var s = loaded(c.id) ?? c
            let now = pendingRatings[c.id].map { $0 == 0 ? nil : $0 } ?? onDisk[c.id] ?? c.rating
            if s.rating != now {
                s.rating = now
                update(s.id) { $0.rating = now }
            }
            // Bei Arbeitsdateien zählt der frische Stand auch für „mehr Sterne als das RAW“
            let kept = sources[c.id] != nil && workFileSource(c.id).map { workFiles[c.id]?.keeps(s, source: $0) == false } != true
            if (onlyRejected && now != 1) || (sparesKept && SessionTrash.keeps(s)) || kept { spared.append(s) } else { wanted.append(s) }
        }
        if !spared.isEmpty {
            notice = String(localized: "\(MediaCount.text(spared)) nicht mehr aussortiert: Die Bewertung wurde in einem anderen Programm geändert.")
        }
        guard !wanted.isEmpty else { return }
        let sets = wanted
        let links = knownLinks()
        // Suche nach Kopien noch nicht fertig: für diese Fotos jetzt nachholen, sonst fehlte die Warnung vor dem letzten Exemplar
        let all = copiesPending ? self.sets + excludedSets : []
        var plan = await Task.detached(priority: .userInitiated) { () -> DeletePlan in
            // Ganzer Ordner: Die Gegenstücke sind gerade nachgewiesen, `LastCopy` kennt sie aber nicht alle
            if let folder { return Deleter.plan(folder: folder, sets: sets) }
            var plan = Deleter.plan(sets, target: target)
            let names = Dictionary(plan.sets.map { (Proposals.key($0.primary.path), $0.displayName) }, uniquingKeysWith: { first, _ in first })
            let more = all.isEmpty ? [] : DuplicateDetector.findCopies(in: DuplicateDetector.relatives(of: sets, in: all))
                .map { (Proposals.key($0.original.primary.path), Proposals.key($0.duplicate.primary.path)) }
            plan.lastCopies = LastCopy.lost(deleting: Set(names.keys), links: links + more) { FileManager.default.fileExists(atPath: $0) }
                .map { $0.compactMap { names[$0] } }
            return plan
        }.value
        guard root == startRoot, sessionCopy == nil, !isOffline else { return }
        // Im Session-Trash bleibt alles auf der Platte
        if target == .sessionTrash { plan.lastCopies = [] }
        if !sources.isEmpty {
            plan.sources = sources
            // Ganz weg ist damit nichts: Das RAW bleibt
            plan.lastCopies = []
        }
        deletePlan = plan
    }

    /// Paare „gleiches Foto“ aus Kopien, KI-Vorschlägen und der Suche nach anderer Qualität
    func knownLinks() -> [(String, String)] {
        func key(_ id: String) -> String { keyByID[id] ?? Proposals.key(id) }
        let quality = (quality?.result?.groups ?? []).flatMap { g in g.members.dropFirst().map { (key(g.members[0]), key($0)) } }
        return copyLinks.flatMap { original, copies in copies.map { (original, $0) } } + quality
    }

    /// Während `isBusy` gewünschtes Neu-Einlesen nachholen
    func catchUpRescan() {
        guard rescanAfterDelete else { return }
        rescanAfterDelete = false
        rescan()
    }

    func execute(_ plan: DeletePlan) {
        // Nach dem Löschen nichts mehr wiederholen, was sich auf die alten Dateien bezog
        redoStack.removeAll()
        isBusy = true
        isDeleting = true
        // Laufenden Scan verwerfen (er könnte die gleich verschobenen Sets wieder einlesen)
        if isScanning {
            scanGeneration += 1
            isScanning = false
            rescanAfterDelete = true
        }
        Task {
            let result = await Task.detached { Deleter.execute(plan) }.value
            isBusy = false
            isDeleting = false
            let removed = Set(result.done.map(\.id))
            // Der gewählte Unterordner ist weg: wieder alle zeigen
            if let gone = result.removedFolder?.plainComponents,
               selectedFolderURL?.plainComponents.starts(with: gone) == true { selectedFolderURL = nil }
            // Der geöffnete Ordner selbst ist weg: zurück zum Startbildschirm
            if let gone = result.removedFolder?.plainComponents,
               root?.plainComponents.starts(with: gone) == true {
                root = nil
                UserDefaults.standard.removeObject(forKey: "root")
            }
            if let c = cursor, removed.contains(c), let i = visibleIndex.position(of: c, in: visible) {
                // Nächstes verbleibendes Set nach dem Cursor, sonst das letzte davor
                cursor = visible[i...].first { !removed.contains($0.id) }?.id
                    ?? visible[..<i].last { !removed.contains($0.id) }?.id
            }
            sets.removeAll { removed.contains($0.id) }
            excludedSets.removeAll { removed.contains($0.id) }
            visible.removeAll { removed.contains($0.id) }
            reindexSets()
            selection.subtract(removed)
            baseIDs.subtract(removed)
            updateTypeCounts()
            // Paare und Vorschläge der gelöschten Dateien entfernen, sonst stehen sie weiter in „Nebeneinander“
            deletedKeys.formUnion(result.done.map { resolvedKey($0.primary.path) })
            mapProposals()
            applyFilters()
            if (onlyDuplicates || onlyProposals) && (visible.isEmpty || proposals.isEmpty) {
                // Alles erledigt: zurück zur Startseite statt einer leeren Ansicht
                resetFilters()
                page = .overview
            }
            if trashOnly, visible.isEmpty {
                // Dieser Papierkorb ist leer: die übrigen zeigen, sonst zurück zur Startseite
                if sessionTrashes.isEmpty { page = .overview } else { showSessionTrash(nil) }
            }
            if workFileFilter != nil, visible.isEmpty { page = .overview }
            catchUpRescan()
            saveOfflineList()
            if orphans.result != nil { searchOrphans() }
            quality?.sync(with: sets)
            series.sync(with: self)
            lastDeleted = removed
            deleteCounter += 1
            if !result.done.isEmpty { deleteSummary = Self.summary(plan, done: result.done) }
            if !result.errors.isEmpty {
                errorMessage = String(localized: "Nicht alles konnte verschoben werden:") + "\n" + result.errors.prefix(10).joined(separator: "\n")
            }
        }
    }
}

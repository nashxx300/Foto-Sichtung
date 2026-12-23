import FotoSichtungCore
import SwiftUI

/// Vorschläge (Kopien und KI): laden, zuordnen, übernehmen, behalten
extension Library {
    // MARK: - Qwen-Vorschläge

    func loadProposals(refilter: Bool = true) {
        do {
            let checked = try Proposals.loadChecked(from: Self.proposalsFile, roots: Self.proposalRoots())
            proposalsByPath = checked.proposals
            noteRejected(checked.rejected)
        } catch {
            proposalsByPath = [:]
            errorMessage = String(localized: "KI-Vorschläge konnten nicht gelesen werden: \(error.localizedDescription)")
        }
        mapProposals()
        if refilter { applyFilters() }
    }

    /// Lädt vorschlaege.json nur dann neu, wenn sich der Inhalt gegenüber dem Speicherstand geändert hat
    func reloadProposalsIfChanged() {
        guard let checked = try? Proposals.loadChecked(from: Self.proposalsFile, roots: Self.proposalRoots()),
              checked.proposals != proposalsByPath else { return }
        proposalsByPath = checked.proposals
        noteRejected(checked.rejected)
        mapProposals()
        applyFilters()
    }

    /// Überwacht den Ordner qwen-harness/ (atomares Ersetzen von vorschlaege.json) und App-Aktivierung
    func startWatchingProposals() {
        let dir = Self.proposalsFile.deletingLastPathComponent()
        let fd = Darwin.open(dir.path, O_EVTONLY)
        if fd >= 0 {
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
            source.setEventHandler { [weak self] in self?.reloadProposalsIfChanged() }
            source.setCancelHandler { Darwin.close(fd) }
            source.resume()
            proposalsWatcher = source
        }
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.reloadProposalsIfChanged() }
        }
    }

    /// Hinweis, wenn Vorschläge außerhalb der erlaubten Ordner ignoriert wurden (nur bei Änderung)
    func noteRejected(_ count: Int) {
        if count > 0 && count != rejectedProposalsCount {
            notice = String(localized: "\(count) KI-Vorschläge ignoriert: Pfad außerhalb der Ordner aus foto_roots.json bzw. des Archivs oder ungültig.")
        }
        rejectedProposalsCount = count
    }

    /// „Kopie von …“, bei dem eine der beiden Dateien in einer grünen Auswahl liegt: Die Kopie dort ist gewollt, und
    /// auf sie darf sich kein Original verlassen. Auch alte oder einzeln gespeicherte KI-Vorschläge zählen dann nicht.
    static func concernsGreenSelection(_ p: Proposal, key: String) -> Bool {
        guard p.stars == 1, let original = p.original else { return false }
        return [key, original, Proposals.key(original)].contains { FileKinds.isInGreenSelection(URL(fileURLWithPath: $0)) }
    }

    func mapProposals() {
        var mapped: [String: Proposal] = [:]
        var ids: [String: String] = [:]
        var keys: [String: String] = [:]
        for s in sets {
            let k = resolvedKey(s.primary.path)
            ids[k] = s.id
            keys[s.id] = k
            if let p = proposalsByPath[k], !Self.concernsGreenSelection(p, key: k), !(isOffline && discardedProposalIDs.contains(s.id)) { mapped[s.id] = p }
        }

        // Wurde das Original eben gelöscht, ist die Kopie das letzte Exemplar und kein Vorschlag mehr. Zurückgelegte
        // Dateien (wieder in `ids`) zählen wieder.
        mapped = mapped.filter { _, p in
            guard let key = p.original.map(resolvedKey) else { return true }
            return !deletedKeys.contains(key) || ids[key] != nil
        }

        // Beim Einlesen gefundene Kopien, soweit Kopie und Original noch im Ordner liegen
        let timestampMatches = copyMatches.filter { keys[$0.original.id] != nil && keys[$0.duplicate.id] != nil }
        timestampDuplicatesCount = timestampMatches.count

        var newGroupsByOriginal: [String: [Proposal]] = [:]
        for match in timestampMatches {
            guard !discardedProposalIDs.contains(match.duplicate.id) else { continue }
            // Wurde das Original getauscht, ist das erkannte „Original“ selbst schon ein Vorschlag: dann gilt
            // das gewählte Original - sonst verwiesen beide aufeinander und beide bekämen 1★
            let origProposal = mapped[match.original.id]
            if let o = origProposal?.original,
               resolvedKey(o) == resolvedKey(match.duplicate.primary.path) { continue }
            // Nur bei Duplikaten übernehmen, nicht bei „Version von …“ (RAW ≠ Kopie des Exports)
            let swapped = origProposal?.reason.hasPrefix("Duplikat") == true ? origProposal?.original : nil
            let original = swapped ?? match.original.primary.path
            let origKey = resolvedKey(original)
            if mapped[match.duplicate.id] == nil {
                let p = Proposal(
                    path: match.duplicate.primary.path,
                    stars: 1,
                    reason: swapped == nil ? match.reason : "Duplikat von \(original)",
                    original: original
                )
                mapped[match.duplicate.id] = p
                newGroupsByOriginal[origKey, default: []].append(p)
            }
        }

        // Gruppen NUR aus Vorschlägen bilden, die zu Sets im aktuell geöffneten Ordner gehören!
        // Fremde Vorschläge außerhalb des geöffneten Ordners (z.B. aus Downloads) werden nicht geladen.
        var groups = Proposals.groups(mapped.values)

        let position = Dictionary(groups.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        for (origKey, newProposals) in newGroupsByOriginal {
            if let idx = position[origKey] {
                var g = groups[idx]
                for p in newProposals {
                    if !g.proposals.contains(where: { resolvedKey($0.path) == resolvedKey(p.path) }) {
                        g.proposals.append(p)
                    }
                }
                groups[idx] = g
            } else {
                let origPath = newProposals.first?.original ?? origKey
                groups.append(ComparisonGroup(original: origPath, id: origKey, proposals: newProposals))
            }
        }

        // Nur Gruppen behalten, bei denen das Original oder mindestens ein Duplikat im aktuellen Scan liegt
        comparisonGroups = groups.filter { g in
            ids[g.id] != nil || g.proposals.contains { ids[resolvedKey($0.path)] != nil }
        }
        for g in comparisonGroups { for p in g.proposals { copyLinks[g.id, default: []].insert(resolvedKey(p.path)) } }
        proposals = mapped
        idByKey = ids
        keyByID = keys
    }

    func librarySet(for path: String) -> PhotoSet? {
        idByKey[resolvedKey(path)].flatMap(loaded)
    }

    /// Entfernt Vorschläge (Pfade wie in vorschlaege.json) aus der Datei und aus der Ansicht
    func removeProposals(paths: Set<String>) {
        let keys = Set(paths.map(Proposals.key))
        dropProposals(proposals.filter { keys.contains(Proposals.key($0.value.path)) }.map(\.key), extraPaths: paths)
    }

    /// Tauscht das Original einer Vergleichsgruppe (z.B. Session-Bild soll bleiben, Dump soll Kopie sein).
    /// Der Tausch steht in vorschlaege.json, wenn das möglich ist. Ohne diese Datei (Macs ohne KI-Suche) oder außerhalb der
    /// freigegebenen Ordner merkt ihn sich nur die App, bis ein anderer Ordner geöffnet wird.
    func changeOriginal(in groupID: String, to newOriginalPath: String) async {
        guard let group = groupsByID[groupID], !isBusy, sessionCopy == nil, !refusesOffline(), !refusesUnread() else { return }
        let startRoot = root
        let newName = URL(filePlain: newOriginalPath).lastPathComponent
        // Bei genauen Kopien darf das bisherige Original nur weichen, wenn die Kopie alles enthält (RAW, Live-Video)
        if !group.proposals.contains(where: \.isVersion) {
            let old = group.original
            let complete = await Task.detached(priority: .userInitiated) { () -> Bool in
                guard let new = Scanner.set(containing: URL(fileURLWithPath: newOriginalPath)) else { return false }
                // Ist das bisherige Original verschwunden, gibt es nichts zu verlieren
                guard let old = Scanner.set(containing: URL(fileURLWithPath: old)) else { return true }
                return DuplicateDetector.isContained(old, in: new)
            }.value
            guard root == startRoot, sessionCopy == nil else { return }
            guard complete else {
                notice = String(localized: "Nicht geändert: „\(newName)“ fehlt oder enthält nicht alles, was das bisherige Original hat (zum Beispiel das RAW).")
                return
            }
        }
        let newID = Proposals.key(newOriginalPath)
        let roots = Self.proposalRoots()
        if FileManager.default.fileExists(atPath: Self.proposalsFile.path),
           Proposals.isAllowed(group.original, roots: roots), Proposals.isAllowed(newOriginalPath, roots: roots) {
            do {
                try Proposals.changeOriginal(to: newOriginalPath, in: group.original, file: Self.proposalsFile)
                reloadProposalsIfChanged()
            } catch {
                errorMessage = String(localized: "Original konnte nicht geändert werden: \(error.localizedDescription)")
                return
            }
        } else {
            let before = preferredOriginals
            if let id = idByKey[group.id] { preferredOriginals.remove(id) }
            if let id = idByKey[newID] { preferredOriginals.insert(id) }
            let (preferred, found) = (preferredOriginals, foundCopies)
            let swapped = await Task.detached(priority: .userInitiated) { DuplicateDetector.prefer(preferred, in: found) }.value
            guard root == startRoot else { return }
            copyMatches = swapped
            mapProposals()
            applyFilters()
            guard groupsByID[newID] != nil else {
                preferredOriginals = before
                notice = String(localized: "„\(newName)“ konnte nicht zum Original gemacht werden.")
                return
            }
        }
        if let i = comparisonQueue.firstIndex(of: groupID), !comparisonQueue.contains(newID) { comparisonQueue[i] = newID }
        notice = String(localized: "Original geändert: \(newName) bleibt.")
        if comparisonID != nil {
            comparisonID = newID
        } else if viewMode == .pairs, let old = idByKey[group.id], selectable(old) != nil {
            // Das bisherige Original ist jetzt die Kopie: gleich darauf wirkt „Aussortieren“
            activate(old)
        }
    }

    /// Taste T in „Nebeneinander“: Das gewählte Foto wird zum Original. Ist es das schon, tauscht es mit seiner einzigen Kopie.
    func makeSelectedOriginal() async {
        guard viewMode == .pairs, let s = cursorSet, let g = comparisonGroup(for: s) else { return }
        if resolvedKey(s.primary.path) != g.id {
            await changeOriginal(in: g.id, to: s.primary.path)
        } else if g.proposals.count == 1 {
            await changeOriginal(in: g.id, to: g.proposals[0].path)
        } else {
            notice = String(localized: "Das ist schon das Original. Wähle die Kopie, die es werden soll.")
        }
    }

    /// Alle Exemplare einer Gruppe, wenn sie im geöffneten Ordner liegen; nil = eines liegt anderswo
    func members(of group: ComparisonGroup) -> [PhotoSet]? {
        let paths = [group.original] + group.proposals.map(\.path)
        let found = paths.compactMap { librarySet(for: $0) }
        return found.count == paths.count ? found : nil
    }

    /// „Beide aussortieren“: Original und Kopien einer Gruppe, ausdrücklich gewollt - deshalb ohne Prüfung, ob ein Exemplar
    /// bleibt. Immer nur für eine Gruppe; vor dem Löschen warnt der Dialog noch einmal (`LastCopy`).
    func rejectGroup(_ id: String) {
        guard let g = groupsByID[id], sessionCopy == nil, !isBusy, !acceptingProposals, !refusesOffline() else { return }
        guard let all = members(of: g) else {
            notice = String(localized: "Ein Exemplar liegt außerhalb des geöffneten Ordners. Im großen Vergleich (\(Shortcuts.label(.compare))) kannst du trotzdem alle aussortieren.")
            return
        }
        let ids = all.map(\.id)
        guard !refusesUnread(ids) else { return }
        // Vor dem Entfernen bestimmen - die erledigte Gruppe verschwindet aus der Ansicht
        let next = pairNavigation.nextCopy(outside: Set(ids), after: cursor)
        grouped(String(localized: "Alle Exemplare aussortiert")) {
            openStep?.allCopiesGone = true
            for id in ids { write(1, to: id) }
            dropProposals(ids.filter { proposals[$0] != nil })
        }
        notice = String(localized: "\(label(ids)) aussortiert, davon bleibt kein Exemplar. Rückgängig mit ⌘Z.")
        if viewMode == .pairs, let next { activate(next) }
    }

    /// Taste ⇧X in „Nebeneinander“
    func rejectSelectedGroup() {
        guard viewMode == .pairs, let g = comparisonGroup(for: cursorSet) else { return }
        rejectGroup(g.id)
    }

    /// Kopie, deren Original im geöffneten Ordner schon aussortiert ist: nachfragen statt ablehnen. false = nicht dieser Fall
    private func asksForLastCopy(_ id: String) -> Bool {
        guard !isOffline, let s = loaded(id), let p = proposals[id], p.stars == 1,
              let original = p.original.flatMap({ librarySet(for: $0) }), original.id != id, original.rating == 1 else { return false }
        let startRoot = root
        lastCopyQuestion = LastCopyQuestion(name: s.displayName) { [weak self] in
            guard let self, root == startRoot, sessionCopy == nil, !isBusy, proposals[id] != nil,
                  !refusesOffline(), !refusesUnread([id]) else { return }
            finishAccept(wanted: [id], ids: [id], allCopiesGone: true)
        }
        return true
    }

    /// Ids, auf die Bewerten/Übernehmen wirkt: in der Großansicht der Cursor, sonst die Auswahl
    var targetIDs: [String] {
        if loupeOpen || selection.isEmpty { return cursor.map { [$0] } ?? [] }
        return (visible + guestSets).map(\.id).filter { selection.contains($0) }
    }

    /// Anzahl Vorschläge in der aktuellen Auswahl
    var selectedProposalsCount: Int {
        if loupeOpen || selection.isEmpty { return cursor.map { proposals[$0] != nil } ?? false ? 1 : 0 }
        return selection.reduce(0) { $0 + (proposals[$1] != nil && selectable($1) != nil ? 1 : 0) }
    }

    /// Vorschläge in der Ansicht, über die noch nicht entschieden ist (z.B. schon per X aussortiert zählt nicht)
    var openProposalsCount: Int {
        cached("open", contentVersion + ratingVersion) {
            visible.reduce(0) { n, s in n + (proposals[s.id].map { $0.stars != (s.rating ?? 0) } ?? false ? 1 : 0) }
        }
    }

    /// Anzahl Vorschläge in allen aktuell sichtbaren Sets
    var proposalsInViewCount: Int {
        cached("inView", contentVersion) { visible.reduce(0) { $0 + (proposals[$1.id] != nil ? 1 : 0) } }
    }

    /// Übernimmt alle Vorschläge für die aktuell in der Ansicht sichtbaren Sets auf einmal (nach
    /// Rückfrage in der Oberfläche). Regel 1b wird hier noch einmal geprüft: kein 1★ für ein
    /// Original-RAW einer Versionsgruppe und für Live-Photos (Foto + Video) - solche Vorschläge
    /// bleiben stehen und werden gemeldet.
    /// Kopien werden vorher Byte für Byte mit ihrem Original verglichen (Regel 1b) - der Schnell-Hash beim Einlesen
    /// und eine Wochen alte KI-Suche reichen für eine Massenaktion nicht.
    func acceptAllProposalsInView() async {
        guard !isBusy, !refusesOffline(), !refusesUnread() else { return }
        let ids = visible.map(\.id).filter { proposals[$0] != nil }
        guard !ids.isEmpty else { return }
        // Fortschritt und Ergebnis stehen in der Fotoansicht
        showOverview = false
        isBusy = true
        let startRoot = root
        // Positivliste: nur was hier nach der Prüfung steht (Vorschlags-Id -> geprüftes Original), wird aussortiert
        var verified: [String: Verified] = [:]
        var failed: [String: String] = [:]
        let toCheck = ids.filter { id in proposals[id].map { $0.stars == 1 && $0.original != nil } ?? false }
        let fresh = await freshOriginals(Set(toCheck.compactMap { proposals[$0]?.original }))
        for (n, id) in toCheck.enumerated() {
            guard let copy = loaded(id), let p = proposals[id], let path = p.original else { continue }
            notice = String(localized: "Vergleiche den Inhalt … \(n + 1) von \(toCheck.count)")
            let original = fresh[path].flatMap { $0 }.map(withCurrentRating)
            if let why = RejectGuard.blocker(copy: copy, original: original, bulk: true) { failed[id] = why; continue }
            guard let original else { continue }
            if !p.reason.hasPrefix("Version") {
                let exact = await Task.detached(priority: .userInitiated) {
                    DuplicateDetector.isExactCopy(copy, of: original)
                }.value
                if !exact { failed[id] = String(localized: "Inhalt nicht genau gleich"); continue }
            }
            verified[id] = Verified(path: path, original: original)
        }
        isBusy = false
        defer { catchUpRescan() }
        // Inzwischen einen anderen Ordner geöffnet
        guard root == startRoot else { return }

        var accepted: [String] = []
        var skipped: [String: Int] = [:]
        var rejectedNow = Set<String>()
        var reliedOn = Set<String>()
        grouped(String(localized: "Alle Vorschläge übernommen")) {
            for id in ids {
                guard let p = proposals[id], let s = loaded(id) else { continue }
                var why: String? = isWantedCopy(s) ? String(localized: "gewollte Kopie (grüne Auswahl)") : nil
                var original: PhotoSet?
                if why == nil, p.stars == 1, let path = p.original {
                    // Nur Geprüftes, und nur wenn das Original noch dasselbe ist
                    if let v = verified[id], v.path == path {
                        original = withCurrentRating(v.original)
                        why = RejectGuard.blocker(copy: s, original: original, rejectedNow: rejectedNow, reliedOn: reliedOn, bulk: true)
                    } else {
                        why = failed[id] ?? String(localized: "nicht geprüft")
                    }
                }
                if why == nil { why = Proposals.rule1bViolation(p, set: s, isVersionOriginal: isVersionOriginal(s)) }
                if let why {
                    skipped[why, default: 0] += 1
                    continue
                }
                write(p.stars, to: id)
                accepted.append(id)
                if p.stars == 1 {
                    rejectedNow.insert(id)
                    if let original { reliedOn.insert(original.id) }
                }
            }
            dropProposals(accepted)
        }
        var text = accepted.count == 1 ? String(localized: "1 Vorschlag übernommen.") : String(localized: "\(accepted.count) Vorschläge übernommen.")
        if !skipped.isEmpty {
            let parts = skipped.sorted { $0.key < $1.key }.map { "\($0.value)× \($0.key)" }
            text += " " + String(localized: "Zur Sicherheit übersprungen, bitte einzeln prüfen: \(parts.joined(separator: ", ")).")
        }
        notice = text
    }

    func isWantedCopy(_ s: PhotoSet) -> Bool { rootIsGreenSelection || FileKinds.isInGreenSelection(s.dir) }

    /// Original samt geprüftem Pfad (Positivliste in „Alle übernehmen“)
    struct Verified { let path: String; let original: PhotoSet }

    /// Originale frisch von der Platte lesen (nicht auf dem Hauptthread); nil = nicht auffindbar
    func freshOriginals(_ paths: Set<String>) async -> [String: PhotoSet?] {
        await Task.detached(priority: .userInitiated) {
            var result: [String: PhotoSet?] = [:]
            for path in paths { result[path] = Scanner.set(containing: URL(fileURLWithPath: path)) }
            return result
        }.value
    }

    /// Frisch gelesenes Original, darüber noch nicht geschriebene Bewertungen und die Bewertung im geöffneten Ordner
    /// (falls dort schon 1★/abgelehnt, auch wenn die Platte noch den alten Stand hat)
    func withCurrentRating(_ o: PhotoSet) -> PhotoSet {
        var o = o
        if let pending = pendingRatings[o.id] {
            o.rating = pending == 0 ? nil : pending
        } else if let r = librarySet(for: o.primary.path)?.rating, r == 1 || r == -1 {
            o.rating = r
        }
        return o
    }

    /// Warum Vorschläge nicht aussortiert werden dürfen: `copies` mit 1★ und Original werden gegen das frisch gelesene
    /// Original geprüft; bei mehreren gleichzeitig zählen schon gesetzte 1★ der Reihe nach (gegenseitige Vorschläge
    /// und Ketten: nur der erste kommt durch). Ergebnis: Id -> Grund, nur für abgelehnte.
    func rejectProblems(for ids: [String], bulk: Bool = false) async -> [String: String] {
        let paths = Set(ids.compactMap { proposals[$0] }.filter { $0.stars == 1 }.compactMap(\.original))
        // Ohne Laufwerk zählt die gespeicherte Liste; vor dem Übertragen wird das Original noch einmal geprüft
        let fresh = isOffline ? Dictionary(uniqueKeysWithValues: paths.map { ($0, librarySet(for: $0)) }) : await freshOriginals(paths)
        var problems: [String: String] = [:]
        var rejectedNow = Set<String>()
        var reliedOn = Set<String>()
        for id in ids {
            guard let p = proposals[id], p.stars == 1, let path = p.original else { continue }
            guard let s = loaded(id) else { problems[id] = String(localized: "nicht mehr vorhanden"); continue }
            let original = fresh[path].flatMap { $0 }.map(withCurrentRating)
            if let why = RejectGuard.blocker(copy: s, original: original, rejectedNow: rejectedNow, reliedOn: reliedOn, bulk: bulk) {
                problems[id] = why
            } else if let original {
                rejectedNow.insert(id)
                reliedOn.insert(original.id)
            }
        }
        return problems
    }

    /// Für die Vergleichsansicht: Original frisch gelesen (inkl. offener Bewertungen); nil = nicht auffindbar
    func freshOriginal(path: String) async -> PhotoSet? {
        await freshOriginals([path])[path].flatMap { $0 }.map(withCurrentRating)
    }

    /// Set ist selbst Original einer Vergleichsgruppe, die Versionen (nicht nur Duplikate) enthält
    func isVersionOriginal(_ s: PhotoSet) -> Bool {
        let k = keyByID[s.id] ?? Proposals.key(s.primary.path)
        return groupsByID[k]?.proposals.contains(where: \.isVersion) ?? false
    }

    /// Verwirft alle Vorschläge für die aktuell in der Ansicht sichtbaren Sets auf einmal
    func discardAllProposalsInView() {
        let ids = visible.map(\.id).filter { proposals[$0] != nil }
        guard !ids.isEmpty, !refusesOffline(), !refusesUnread() else { return }
        keep(ids)
        notice = String(localized: "\(label(ids)) behalten.")
    }

    /// „Behalten“: Vorschlag verwerfen und eine schon gesetzte 1★ entfernen - sonst würde ein Foto, das man
    /// ausdrücklich behalten will, beim nächsten Löschen doch mitgehen
    func keep(_ ids: [String]) {
        guard sessionCopy == nil, !refusesMarking(), !refusesUnread(ids) else { return }
        grouped(String(localized: "Behalten")) {
            for id in ids where loaded(id)?.rating == 1 { write(0, to: id) }
            dropProposals(ids.filter { proposals[$0] != nil })
        }
    }

    static let missingOriginalHint = String(localized: "Nicht aussortiert: Das Original ist nicht zu finden oder selbst schon aussortiert. Das hier könnte das letzte Exemplar sein.")

    /// Stand der Vorschläge im geöffneten Ordner, z.B. „3× KI-Suche, 3. November 2026“
    var proposalOrigins: [String] { cached("origins", contentVersion) { describeOrigins() } }

    func describeOrigins() -> [String] {
        Dictionary(grouping: proposals.values, by: \.foundByShort)
            .sorted { $0.value.count > $1.value.count || ($0.value.count == $1.value.count && $0.key < $1.key) }
            .map { "\($0.value.count)× \($0.key)" }
    }

    func label(_ ids: [String]) -> String {
        let wanted = Set(ids)
        return MediaCount.text(sets.lazy.filter { wanted.contains($0.id) })
    }

    /// Übernimmt die vorgeschlagenen Sterne in die XMP-Sidecar und entfernt die Vorschläge aus der Datei.
    /// Das Original wird dafür frisch von der Platte gelesen; Rückgabe: laufende Aufgabe (für Tests)
    @discardableResult
    func acceptProposals() -> Task<Void, Never>? {
        if rejectPairSelection() { return nil }
        guard sessionCopy == nil, !acceptingProposals, !refusesMarking() else { return nil }
        let wanted = targetIDs.filter { proposals[$0] != nil }
        guard !wanted.isEmpty, !refusesUnread(wanted) else { return nil }
        acceptingProposals = true
        let startRoot = root
        return Task {
            defer { acceptingProposals = false }
            // Ohne erreichbares, bleibendes Original wäre die „Kopie“ vielleicht das letzte Exemplar
            let problems = await rejectProblems(for: wanted)
            guard root == startRoot, sessionCopy == nil else { return }
            if wanted.count == 1, problems[wanted[0]] != nil, asksForLastCopy(wanted[0]) { return }
            finishAccept(wanted: wanted, ids: wanted.filter { proposals[$0] != nil && problems[$0] == nil })
        }
    }

    func finishAccept(wanted: [String], ids: [String], allCopiesGone: Bool = false) {
        guard !ids.isEmpty else {
            if !wanted.isEmpty { notice = Self.missingOriginalHint }
            return
        }
        let wasSingle = (ids.count == 1)
        let advanceFrom = cursor ?? ids.first
        // Vor dem Entfernen bestimmen - erledigte Gruppen verschwinden aus der Ansicht
        let nextPair = viewMode == .pairs ? advanceFrom.flatMap { pairNavigation.nextCopy(after: $0) } : nil
        let onlyRejects = ids.allSatisfy { proposals[$0]?.stars == 1 }
        grouped(onlyRejects ? String(localized: "Aussortiert") : String(localized: "Vorschlag übernommen")) {
            if allCopiesGone { openStep?.allCopiesGone = true }
            for id in ids {
                if let p = proposals[id] { write(p.stars, to: id) }
            }
            dropProposals(ids)
        }
        notice = (onlyRejects ? String(localized: "\(label(ids)) aussortiert. Rückgängig mit ⌘Z.") : String(localized: "\(label(ids)) bewertet. Rückgängig mit ⌘Z."))
            + (ids.count < wanted.count ? " " + String(localized: "\(wanted.count - ids.count) übersprungen: Original fehlt, ist selbst aussortiert oder liegt nur im Trash.") : "")
        if viewMode == .pairs {
            if wasSingle, let nextPair { activate(nextPair) }
        } else if wasSingle {
            if let currentID = advanceFrom,
               let currentIdx = visibleIndex.position(of: currentID, in: visible),
               currentIdx + 1 < visible.count {
                let next = visible[currentIdx + 1]
                cursor = next.id
                selection = [next.id]
            } else {
                move(1)
            }
        }
    }

    /// „Behalten“ (Knopf und Taste V): verwirft Vorschläge und hebt „aussortiert“ auf. Ein Foto, bei dem nichts zu
    /// ändern ist, bleibt wie es ist - dann geht es nur weiter zum nächsten.
    func keepSelected() {
        guard sessionCopy == nil, !refusesMarking() else { return }
        let targets = targetIDs
        guard !refusesUnread(targets) else { return }
        let ids = targets.filter { proposals[$0] != nil || loaded($0)?.rating == 1 }
        guard !ids.isEmpty else {
            if targets.count > 1 { notice = String(localized: "Davon ist nichts aussortiert, alles bleibt.") }
            else if let id = targets.first {
                if viewMode == .grid { move(1) } else if let next = pairNavigation.nextCopy(after: id) { activate(next) }
            }
            return
        }
        let wasSingle = (ids.count == 1)
        let advanceFrom = cursor ?? ids.first
        // Vor dem Entfernen bestimmen - erledigte Gruppen verschwinden aus der Ansicht
        let nextPair = viewMode == .pairs ? advanceFrom.flatMap { pairNavigation.nextCopy(after: $0) } : nil
        keep(ids)
        notice = String(localized: "\(label(ids)) behalten. Rückgängig mit ⌘Z.")
        if viewMode == .pairs {
            if wasSingle, let nextPair { activate(nextPair) }
        } else if wasSingle {
            if let currentID = advanceFrom,
               let currentIdx = visibleIndex.position(of: currentID, in: visible),
               currentIdx + 1 < visible.count {
                let next = visible[currentIdx + 1]
                cursor = next.id
                selection = [next.id]
            } else {
                move(1)
            }
        }
    }

    func dropProposals(_ ids: [String], extraPaths: Set<String> = []) {
        if isOffline {
            guard canMark else { return }
            var step = UndoStep(label: String(localized: "Vorschlag erledigt"))
            for id in ids { step.proposals[id] = proposals[id] }
            record(step)
            settleMarks(ids)
            discardedProposalIDs.formUnion(ids)
            for id in ids { proposals[id] = nil }
            comparisonGroups = Proposals.groups(proposals.values)
            return
        }
        for id in ids { discardedProposalIDs.insert(id) }
        let paths = Set(ids.compactMap { proposals[$0]?.path }).union(extraPaths)
        guard !paths.isEmpty else { return }
        var step = UndoStep(label: String(localized: "Vorschlag erledigt"))
        for id in ids { step.proposals[id] = proposals[id] }
        for k in paths.map(Proposals.key) { step.stored[k] = proposalsByPath[k] }
        step.entries = Proposals.entries(paths: paths, in: Self.proposalsFile)
        record(step)
        do {
            try Proposals.remove(paths: paths, from: Self.proposalsFile)
        } catch {
            errorMessage = String(localized: "vorschlaege.json konnte nicht aktualisiert werden: \(error.localizedDescription)")
        }
        for id in ids { proposals[id] = nil }
        for p in paths { proposalsByPath[Proposals.key(p)] = nil }
        // Wie in mapProposals: nur Gruppen des geöffneten Ordners, inklusive automatisch erkannter Duplikate
        comparisonGroups = Proposals.groups(proposals.values)
    }
}

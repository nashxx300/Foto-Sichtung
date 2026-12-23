import FotoSichtungCore
import SwiftUI

/// Bewerten, Rückgängig und Schreiben der Bewertungen in die Dateien
extension Library {
    // MARK: - Bewerten

    func rate(_ rating: Int) {
        if rating == 1, rejectPairSelection() { return }
        let ids = targetIDs
        // Hinweis gibt `rate(_:ids:)`; dann auch nicht weiterspringen
        let isRefused = ids.contains { loaded($0)?.isRead == false }
        rate(rating, ids: ids)
        if isRefused { return }
        guard autoAdvance, ids.count == 1 else { return }
        if viewMode == .pairs {
            if let next = pairNavigation.nextCopy(after: ids[0]) { activate(next) }
        } else {
            move(1)
        }
    }

    /// Knopf „Aussortieren“ und ⌫. Geht es nur um vorgeschlagene Kopien o.ä., wie „Vorschlag übernehmen“: prüft das
    /// Original und erledigt den Vorschlag. Sonst wie Taste X.
    func reject() {
        if rejectPairSelection() { return }
        guard sessionCopy == nil, !refusesMarking() else { return }
        let ids = targetIDs
        guard !ids.isEmpty, !refusesUnread(ids) else { return }
        if ids.allSatisfy({ proposals[$0]?.stars == 1 }) {
            acceptProposals()
        } else {
            rate(1)
            if ids.count > 1 { notice = String(localized: "\(label(ids)) aussortiert. Rückgängig mit ⌘Z.") }
        }
    }

    /// Gibt es in dieser Richtung noch ein Foto (Pfeile in der Großansicht)?
    func canMove(_ delta: Int) -> Bool {
        if viewMode == .pairs { return pairNavigation.step(from: cursor, by: delta).map { $0 != cursor } ?? false }
        guard let c = cursor, let i = visibleIndex.position(of: c, in: visible) else { return false }
        return visible.indices.contains(i + delta)
    }

    /// „9 von 43“ in der Großansicht
    var cursorPosition: String? {
        guard viewMode == .grid, let c = cursor, let i = visibleIndex.position(of: c, in: visible) else { return nil }
        return String(localized: "\(i + 1) von \(visible.count)")
    }

    var actionTargets: ActionTargets {
        // „Nebeneinander“ ohne Kopien zeigt kein Foto, also auch keine Knöpfe dafür
        let nothingShown = viewMode == .pairs && !loupeOpen && visibleComparisonGroups.isEmpty
        let ids = nothingShown ? [] : loupeOpen || selection.isEmpty ? (cursor.map { [$0] } ?? []) : Array(selection)
        var result = ActionTargets()
        for id in ids {
            guard let s = selectable(id) else { continue }
            result.count += 1
            result.bytes += s.totalSize
            if s.rating != 1 { result.allRejected = false }
            if proposals[id]?.stars != 1 { result.rejectProposals = false }
        }
        return result
    }

    /// Ids, auf die das Kontextmenü eines Fotos wirkt: die Auswahl, wenn es dazugehört, sonst nur dieses
    func menuTargets(for id: String) -> [String] {
        selection.count > 1 && selection.contains(id) ? visible.map(\.id).filter { selection.contains($0) } : [id]
    }

    /// Bewertet genau diese Sets (Kontextmenü, Klick auf Sterne) - ohne Weiterspringen
    func rate(_ rating: Int, ids: [String]) {
        guard sessionCopy == nil, !refusesMarking(), !refusesUnread(ids) else { return }
        grouped(Self.ratingLabel(rating)) {
            for id in ids { write(rating, to: id) }
        }
    }

    static func ratingLabel(_ rating: Int) -> String {
        switch rating {
        case 0: String(localized: "Bewertung entfernt")
        case 1: String(localized: "Aussortiert")
        default: String(localized: "\(rating) Sterne")
        }
    }

    // MARK: - Rückgängig

    /// Alles in `body` ist ein gemeinsamer Schritt für ⌘Z (verschachtelt zählt der äußere)
    func grouped(_ label: String, _ body: () -> Void) {
        let outer = beginStep(label)
        body()
        if outer { endStep() }
    }

    func groupedAsync(_ label: String, _ body: () async -> Void) async {
        let outer = beginStep(label)
        await body()
        if outer { endStep() }
    }

    func beginStep(_ label: String) -> Bool {
        guard openStep == nil else { return false }
        openStep = UndoStep(label: label)
        return true
    }

    func endStep() {
        guard let step = openStep else { return }
        openStep = nil
        push(step)
    }

    func push(_ step: UndoStep) {
        guard !step.isEmpty else { return }
        // Eine neue Aktion: was rückgängig gemacht war, lässt sich nicht mehr wiederholen
        if !isRedoing { redoStack.removeAll() }
        undoStack.append(step)
        if undoStack.count > 200 { undoStack.removeFirst() }
    }

    func record(_ part: UndoStep) {
        guard var step = openStep else { push(part); return }
        step.ratings += part.ratings
        step.proposals.merge(part.proposals) { old, _ in old }
        step.stored.merge(part.stored) { old, _ in old }
        step.entries += part.entries
        step.news.merge(part.news) { _, newer in newer }
        openStep = step
    }

    var undoLabel: String? { undoStack.last?.label }
    var redoLabel: String? { redoStack.last?.label }

    /// Wiederholt den zuletzt rückgängig gemachten Schritt (⇧⌘Z): dieselben Bewertungen, dieselben Vorschläge erledigt.
    /// Läuft über `write`/`setRating`/`dropProposals`, ist also selbst wieder rückgängig zu machen.
    func redo() async {
        guard openStep == nil, !isUndoing, !isRedoing, !isBusy, sessionCopy == nil, deletePlan == nil, !asksBeforeBulk, !refusesMarking(), !refusesUnread() else { return }
        guard let step = redoStack.popLast() else {
            notice = String(localized: "Nichts zum Wiederholen.")
            return
        }
        isRedoing = true
        defer { isRedoing = false }
        // Kopien wieder aussortieren nur, wenn ihr Original weiter sicher da ist (wie beim ersten Mal)
        let copies = step.allCopiesGone ? [] : step.news.filter { $0.value == 1 && proposals[$0.key]?.stars == 1 }.keys.sorted()
        if !copies.isEmpty, !(await rejectProblems(for: copies, bulk: copies.count > 1)).isEmpty {
            redoStack.removeAll()
            notice = String(localized: "Nicht wiederholt: Das Original ist nicht mehr sicher vorhanden.")
            return
        }
        await groupedAsync(step.label) {
            openStep?.allCopiesGone = step.allCopiesGone
            let open = step.proposals.keys.filter { proposals[$0] != nil }
            let paths = Set(step.entries.compactMap { $0["path"] as? String })
            if !open.isEmpty || !paths.isEmpty { dropProposals(open.sorted(), extraPaths: paths) }
            for (id, rating) in step.news.sorted(by: { $0.key < $1.key }) {
                if loaded(id) != nil {
                    write(rating, to: id)
                } else if let s = step.ratings.first(where: { $0.set.id == id })?.set {
                    _ = await setRating(rating, for: s)
                }
            }
        }
        await ratingsWritten()
        if let first = (step.news.keys.sorted() + step.proposals.keys.sorted()).first(where: { selectable($0) != nil }) { activate(first) }
        undoCounter += 1
        notice = String(localized: "Wiederholt: \(step.label).")
    }

    /// Nimmt den letzten Schritt zurück: alte Sterne und erledigte Vorschläge. Gelöschte Fotos holt man aus
    /// dem Papierkorb zurück.
    func undo() async {
        guard openStep == nil, !isUndoing, !isBusy, sessionCopy == nil, deletePlan == nil, !asksBeforeBulk, !refusesMarking(), !refusesUnread() else { return }
        guard let step = undoStack.popLast() else {
            notice = String(localized: "Nichts zum Rückgängigmachen.")
            return
        }
        redoStack.append(step)
        isUndoing = true
        defer { isUndoing = false }

        if !step.entries.isEmpty {
            do {
                try Proposals.restore(step.entries, to: Self.proposalsFile)
                proposalsByPath.merge(step.stored) { current, _ in current }
            } catch {
                errorMessage = String(localized: "Vorschläge konnten nicht wiederhergestellt werden: \(error.localizedDescription)")
            }
        }
        if isOffline { unsettleMarks(Array(step.proposals.keys)) }
        let present = Set(sets.map(\.id))
        for (id, p) in step.proposals {
            discardedProposalIDs.remove(id)
            if present.contains(id) { proposals[id] = p }
        }
        if !step.proposals.isEmpty {
            comparisonGroups = Proposals.groups(proposals.values)
        }

        // Zuerst alles sofort anzeigen, dann schreiben
        var gone = 0
        var todo: [(set: PhotoSet, id: String?, new: Int, old: Int?)] = []
        for r in step.ratings.reversed() {
            let live = loaded(r.set.id)
            guard live != nil || FileManager.default.fileExists(atPath: r.set.primary.path) else { gone += 1; continue }
            let new = r.old ?? 0
            if isOffline { mark(new, id: r.set.id); continue }
            let before = live.map { markPending(new, id: $0.id) } ?? 1
            todo.append((live ?? r.set, live?.id, new, before))
        }
        let affected = step.ratings.map(\.set.id) + step.proposals.keys.sorted()
        let shown = Set(visible.map(\.id))
        if affected.contains(where: { present.contains($0) && !shown.contains($0) }) { applyFilters() }
        if let first = affected.first(where: { selectable($0) != nil }) { activate(first) }

        for t in todo {
            if let id = t.id { enqueue(RatingJob(rating: t.new, set: t.set, id: id, old: t.old)) }
            else { _ = await persist(t.new, for: t.set, id: nil, old: t.old) }
        }
        await ratingsWritten()
        if comparisonID != nil, let original = step.proposals.values.compactMap(\.originalPath).first {
            comparisonID = Proposals.key(original)
        }
        undoCounter += 1
        notice = String(localized: "Rückgängig gemacht: \(step.label).")
            + (gone > 0 ? " " + (gone == 1 ? String(localized: "1 schon gelöschte Datei liegt im Papierkorb.") : String(localized: "\(gone) schon gelöschte Dateien liegen im Papierkorb.")) : "")
    }

    func write(_ rating: Int, to id: String) {
        guard let s = loaded(id), s.isRead, s.rating != (rating == 0 ? nil : rating) else { return }
        if isOffline {
            guard canMark else { return }
            record(UndoStep(label: Self.ratingLabel(rating), ratings: [(s, s.rating)], news: [s.id: rating]))
            mark(rating, id: id)
            return
        }
        let old = markPending(rating, id: id)
        record(UndoStep(label: Self.ratingLabel(rating), ratings: [(s, old)], news: [s.id: rating]))
        enqueue(RatingJob(rating: rating, set: s, id: id, old: old))
    }

    func enqueue(_ job: RatingJob) {
        ratingJobs.append(job)
        guard !isWritingRatings else { return }
        isWritingRatings = true
        Task { await writeRatingsInOrder() }
    }

    /// Schreibt die Warteschlange der Reihe nach, gleiche Bewertungen gemeinsam: ein exiftool-Aufruf je Foto
    /// dauerte bei vielen Fotos Minuten.
    func writeRatingsInOrder() async {
        while let rating = ratingJobs.first?.rating {
            let batch = Array(ratingJobs.prefix(100).prefix { $0.rating == rating })
            ratingJobs.removeFirst(batch.count)
            // Inzwischen neu bewertet oder rückgängig gemacht: den überholten Wert nicht mehr schreiben
            let jobs = batch.filter { pendingRatings[$0.id] == rating }
            guard !jobs.isEmpty else { continue }
            let results = await RatingWriter.shared.write(rating, for: jobs.map(\.set))
            for j in jobs { finish(rating, for: j.set, id: j.id, old: j.old, results[j.set.id] ?? .success(nil)) }
        }
        isWritingRatings = false
    }

    /// Wird noch etwas geschrieben, das beim Beenden verloren ginge bzw. halb fertig bliebe?
    var hasUnfinishedWork: Bool { !pendingRatings.isEmpty || isDeleting || marksSaver != nil }

    /// Vor dem Beenden: Bewertungen fertig schreiben, laufendes Löschen abwarten
    func finishWork() async {
        notice = String(localized: "Wird noch gespeichert …")
        while hasUnfinishedWork { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// Schreibt die Bewertung für ein beliebiges Set - auch außerhalb des geöffneten Ordners
    /// (Vergleichsansicht). Liegt das Set im Ordner, wird es dort mit aktualisiert (inkl. offener
    /// Bewertung für ein gleichzeitiges Neu-Einlesen). Rückgabe: Set mit neuem Stand, nil bei Fehler.
    /// `chosenRoots`: Ordner, die der Nutzer gerade selbst im Ordnervergleich gewählt hat - nie Pfade aus einer Datei
    @discardableResult
    func setRating(_ rating: Int, for s: PhotoSet, chosenRoots: [URL] = []) async -> PhotoSet? {
        guard sessionCopy == nil, !refusesOffline() else { return nil }
        // Nur Sets im geöffneten Ordner oder in den erlaubten Vorschlagsordnern (Pfade kommen hier
        // aus vorschlaege.json)
        let inRoot = Proposals.isAllowed(s.primary.path, roots: chosenRoots + [root].compactMap { $0 })
        guard (0...5).contains(rating),
              inRoot || Proposals.isAllowed(s.primary.path, roots: Self.proposalRoots()) else {
            errorMessage = String(localized: "\(s.displayName): Bewertung abgelehnt - liegt außerhalb der erlaubten Ordner.")
            return nil
        }
        let id = loaded(s.id) != nil ? s.id : idByKey[Proposals.key(s.primary.path)]
        guard !refusesUnread([id ?? s.id]) else { return nil }
        let old = id.map { markPending(rating, id: $0) } ?? s.rating
        let result = await persist(rating, for: s, id: id, old: old)
        if result != nil, old != (rating == 0 ? nil : rating) {
            record(UndoStep(label: Self.ratingLabel(rating), ratings: [(s, old)], news: [s.id: rating]))
        }
        return result
    }

    /// `setRating` für viele Fotos, in Paketen statt mit einem exiftool-Aufruf je Foto. `next` bekommt vor jedem Paket, wie viele
    /// schon erledigt sind; bei false ist Schluss, der Rest bleibt unverändert. Rückgabe: geschriebene Sets mit neuem Stand
    func setRatings(_ rating: Int, for all: [PhotoSet], chosenRoots: [URL] = [], next: (Int) -> Bool) async -> [PhotoSet] {
        guard (0...5).contains(rating), sessionCopy == nil, !refusesOffline() else { return [] }
        let roots = chosenRoots + [root].compactMap { $0 } + Self.proposalRoots()
        // Fragt für jeden Pfad das Laufwerk
        let checked = await Task.detached(priority: .userInitiated) { () -> [(set: PhotoSet, key: String)] in
            all.filter { Proposals.isAllowed($0.primary.path, roots: roots) }.map { ($0, Proposals.key($0.primary.path)) }
        }.value
        if checked.count < all.count, let s = all.first(where: { s in !checked.contains { $0.set.id == s.id } }) {
            errorMessage = String(localized: "\(s.displayName): Bewertung abgelehnt - liegt außerhalb der erlaubten Ordner.")
        }
        var out: [PhotoSet] = []
        for start in stride(from: 0, to: checked.count, by: 50) {
            guard next(start), sessionCopy == nil, !isOffline else { break }
            let part = checked[start..<min(start + 50, checked.count)].map { c in (set: c.set, id: loaded(c.set.id) != nil ? c.set.id : idByKey[c.key]) }
            guard !refusesUnread(part.map { $0.id ?? $0.set.id }) else { break }
            let old = part.map { p in p.id.map { markPending(rating, id: $0) } ?? p.set.rating }
            let results = await RatingWriter.shared.write(rating, for: part.map(\.set))
            var step = UndoStep(label: Self.ratingLabel(rating))
            for (p, old) in zip(part, old) {
                guard let result = results[p.set.id], let updated = finish(rating, for: p.set, id: p.id, old: old, result) else { continue }
                out.append(updated)
                guard old != (rating == 0 ? nil : rating) else { continue }
                step.ratings.append((p.set, old))
                step.news[p.set.id] = rating
            }
            record(step)
        }
        return out
    }

    /// Bewertung sofort in der Ansicht zeigen und als offen merken; Rückgabe: alter Wert
    func markPending(_ rating: Int, id: String) -> Int? {
        let old = loaded(id)?.rating
        update(id) { $0.rating = rating == 0 ? nil : rating }
        pendingRatings[id] = rating
        return old
    }

    func persist(_ rating: Int, for s: PhotoSet, id: String?, old: Int?) async -> PhotoSet? {
        // Inzwischen neu bewertet oder rückgängig gemacht: den überholten Wert nicht mehr schreiben, sonst
        // stünde auf der Platte etwas anderes als in der Ansicht
        if let id, pendingRatings[id] != rating { return loaded(id) }
        do {
            return finish(rating, for: s, id: id, old: old, .success(try await RatingWriter.shared.write(rating, for: s)))
        } catch {
            return finish(rating, for: s, id: id, old: old, .failure(error))
        }
    }

    /// Nach dem Schreiben: neue Sidecar vermerken bzw. bei einem Fehler den alten Stand zeigen
    @discardableResult
    func finish(_ rating: Int, for s: PhotoSet, id: String?, old: Int?, _ outcome: Result<URL?, Error>) -> PhotoSet? {
        switch outcome {
        case .success(let created):
            var result = s
            result.rating = rating == 0 ? nil : rating
            if let created {
                if !result.sidecars.contains(created) { result.sidecars.append(created) }
                if let id { update(id) { if !$0.sidecars.contains(created) { $0.sidecars.append(created) } } }
            }
            // Liegt es in einem abgewählten Ordner, soll es beim Wiederaufnehmen den neuen Stand zeigen
            if id == nil { update(s.id) { $0.rating = result.rating; $0.sidecars = result.sidecars } }
            if let id, pendingRatings[id] == rating { pendingRatings[id] = nil }
            saveOfflineList()
            return result
        case .failure(let error):
            // Nur zurücksetzen, wenn nicht inzwischen neu bewertet wurde
            if let id, pendingRatings[id] == rating {
                pendingRatings[id] = nil
                update(id) { $0.rating = old }
            }
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func update(_ id: String, _ change: (inout PhotoSet) -> Void) {
        if let i = setIndex.position(of: id, in: sets) { change(&sets[i]) }
        else if let i = excludedSets.firstIndex(where: { $0.id == id }) { change(&excludedSets[i]) }
        if let i = visibleIndex.position(of: id, in: visible) { change(&visible[i]) }
        ratingVersion += 1
    }
}

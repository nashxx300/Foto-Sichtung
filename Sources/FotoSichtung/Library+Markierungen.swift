import FotoSichtungCore
import SwiftUI

/// Markieren ohne Laufwerk: Sterne, Behalten und Aussortieren merkt sich die App auf dem Mac (`OfflineStore.marks`).
/// Auf das Laufwerk kommen sie erst nach neuem Einlesen, geprüft und nur, wenn der Nutzer zustimmt.
extension Library {
    /// Ohne Laufwerk markieren geht, solange die Markierungen später noch irgendwohin gehören
    var canMark: Bool { isOffline && offlineConnection != .folderMissing && !offlineMarksDamaged }

    /// Sperre für alles, was sich ohne Laufwerk vormerken lässt; true (mit Hinweis) = geht nicht
    func refusesMarking() -> Bool {
        guard isOffline, !canMark else { return false }
        if offlineMarksDamaged { errorMessage = Self.damagedMarks; return true }
        return refusesOffline()
    }

    static var damagedMarks: String { String(localized: "Die Markierungen von unterwegs ließen sich nicht lesen. Ohne sie kann die App hier nichts Neues vormerken. Entfernst du die Offline-Daten dieses Ordners, beginnt sie neu.") }

    var marksText: String {
        offlineMarks.count == 1 ? String(localized: "1 Markierung noch nicht auf das Laufwerk übertragen")
            : String(localized: "\(offlineMarks.count) Markierungen noch nicht auf das Laufwerk übertragen")
    }

    // MARK: - Vormerken

    private func markKey(_ s: PhotoSet) -> String? { root.flatMap { OfflineIndex.relative(s.primary.path, to: $0.path) } }

    /// Sterne anzeigen und vormerken
    func mark(_ rating: Int, id: String) {
        guard canMark, let s = loaded(id), let key = markKey(s) else { return }
        update(id) { $0.rating = rating == 0 ? nil : rating }
        change(key, s) { $0.rate(rating) }
    }

    /// Vorschläge erledigt. Aus der `vorschlaege.json` kommen sie erst beim Übertragen heraus.
    func settleMarks(_ ids: [String]) {
        guard canMark, let root else { return }
        for id in ids {
            guard let s = loaded(id), let key = markKey(s) else { continue }
            let original = proposals[id]?.originalPath.flatMap { librarySet(for: $0) }
            change(key, s) { $0.settle(relyingOn: original, root: root) }
        }
    }

    func unsettleMarks(_ ids: [String]) {
        for id in ids {
            guard let s = loaded(id), let key = markKey(s), offlineMarks[key] != nil else { continue }
            change(key, s) { $0.unsettle() }
        }
    }

    private func change(_ key: String, _ s: PhotoSet, _ body: (inout OfflineMark) -> Void) {
        var m = offlineMarks[key] ?? OfflineMark(s)
        body(&m)
        offlineMarks[key] = m.isEmpty ? nil : m
        saveMarks()
    }

    /// Vorgemerkte Sterne in der gespeicherten Liste zeigen
    nonisolated static func withMarks(_ sets: [PhotoSet], _ marks: OfflineMarks, root: URL) -> [PhotoSet] {
        guard !marks.isEmpty else { return sets }
        return sets.map { s in
            guard let m = OfflineIndex.relative(s.primary.path, to: root.path).flatMap({ marks[$0] }) else { return s }
            var s = s
            s.rating = m.rating == 0 ? nil : m.rating
            return s
        }
    }

    /// Fotos, deren Vorschlag unterwegs erledigt wurde
    func settledIDs(_ marks: OfflineMarks) -> [String] {
        marks.values.contains(where: \.settled) ? (sets + excludedSets).filter { s in markKey(s).flatMap { marks[$0]?.settled } == true }.map(\.id) : []
    }

    // MARK: - Speichern

    /// Sofort, nicht erst beim Beenden. Viele Änderungen auf einmal schreiben nur einmal.
    func saveMarks() {
        guard let id = offlineEntry?.id else { return }
        unsavedMarks[id] = .some(nil)
        guard marksSaver == nil else { return }
        marksSaver = Task {
            while let (id, stashed) = unsavedMarks.first {
                unsavedMarks[id] = nil
                guard let marks = stashed ?? (offlineEntry?.id == id ? offlineMarks : nil) else { continue }
                let problem = await Task.detached(priority: .userInitiated) { () -> String? in
                    do { try Self.offlineStore.setMarks(marks, for: id); return nil } catch { return error.localizedDescription }
                }.value
                if let problem { errorMessage = String(localized: "Die Markierungen konnten nicht gespeichert werden: \(problem)") }
            }
            marksSaver = nil
            refreshOfflineFolders()
        }
    }

    /// Vor Ordnerwechsel und Einlesen: noch nicht gespeicherte Markierungen festhalten, bevor andere an ihre Stelle treten
    func stashMarks() {
        guard let id = offlineEntry?.id, unsavedMarks[id] != nil else { return }
        unsavedMarks[id] = .some(offlineMarks)
    }

    func marksSaved() async { while let saver = marksSaver { await saver.value } }

    // MARK: - Übertragen

    /// Nach dem Einlesen mit Laufwerk: prüfen und fragen. `asked`: der Nutzer hat selbst geklickt
    func reviewMarks(asked: Bool) async {
        guard !isOffline, !isScanning, !isBusy, sessionCopy == nil, let root, let entry = offlineEntry, !offlineMarks.isEmpty else { return }
        guard offline?.canReplace == true else {
            if asked { notice = String(localized: "Der Ordner ließ sich nicht ganz lesen. Bitte zuerst mit \(Shortcuts.label(.rescan)) neu einlesen.") }
            return
        }
        guard !contentPending else { if asked { _ = refusesUnread() }; return }
        guard asked || !postponedMarks.contains(entry.id) else { return }
        let generation = scanGeneration
        await ratingsWritten()
        let marks = offlineMarks, sets = sets + excludedSets
        let check = await Task.detached(priority: .userInitiated) { OfflineMarksCheck(marks, sets: sets, root: root) }.value
        guard generation == scanGeneration, !isBusy, sessionCopy == nil else { return }
        // Nicht über ein anderes Fenster legen; der Hinweis in der Seitenleiste bleibt
        guard asked || (!offlineSheet && !offlineManager && !toolOpen && comparisonID == nil && deletePlan == nil) else { return }
        marksReview = check
    }

    func postponeMarks() {
        if let id = offlineEntry?.id { postponedMarks.insert(id) }
        marksReview = nil
    }

    func discardMarks() {
        marksReview = nil
        offlineMarks = [:]
        saveMarks()
    }

    /// `mine`: Fotos aus `conflicts`, bei denen die Markierung von unterwegs gelten soll. Schreibt wie jede Bewertung über
    /// `write`/`setRating`, also mit ⌘Z zurückzunehmen.
    func applyMarks(_ seen: OfflineMarksCheck, mine: Set<String>) async {
        marksReview = nil
        guard !isOffline, !isScanning, !isBusy, sessionCopy == nil, let root, let entry = offlineEntry, !refusesUnread() else { return }
        let generation = scanGeneration, all = sets + excludedSets, marks = offlineMarks
        // Zwischen Fenster und Klick kann sich etwas geändert haben
        let now = await Task.detached(priority: .userInitiated) { OfflineMarksCheck(marks, sets: all, root: root) }.value
        guard generation == scanGeneration, !isOffline, !isBusy, sessionCopy == nil else { return }
        let shown = Dictionary(seen.conflicts.map { ($0.path, $0.set.rating) }, uniquingKeysWith: { a, _ in a })
        let unseen = now.conflicts.filter { shown[$0.path] != .some($0.set.rating) }
        let todo = now.ready + now.conflicts.filter { c in mine.contains(c.path) && !unseen.contains { $0.path == c.path } }
        var failed = Set<String>()
        await groupedAsync(String(localized: "Markierungen von unterwegs")) {
            for t in todo {
                // Die Ansicht auf den frisch gelesenen Stand bringen, sonst hielte `write` eine Änderung für erledigt
                update(t.set.id) { $0.rating = t.set.rating }
                if loaded(t.set.id) != nil { write(t.mark.rating, to: t.set.id) }
                else if (t.set.rating ?? 0) != t.mark.rating, await setRating(t.mark.rating, for: t.set) == nil { failed.insert(t.path) }
            }
            await ratingsWritten()
            // Fehlgeschlagene Bewertungen stehen wieder auf dem alten Wert
            for t in todo { if let s = loaded(t.set.id), (s.rating ?? 0) != t.mark.rating { failed.insert(t.path) } }
            dropProposals(todo.filter { $0.mark.settled && !failed.contains($0.path) }.map(\.set.id))
        }
        guard offlineEntry?.id == entry.id else { return }
        // Was nicht geklappt hat oder noch niemand gesehen hat, bleibt vorgemerkt
        let open = failed.union(unseen.map(\.path))
        offlineMarks = offlineMarks.filter { open.contains($0.key) }
        saveMarks()
        applyFilters()
        let done = todo.count - failed.count
        notice = (done == 1 ? String(localized: "1 Markierung übernommen. Rückgängig mit ⌘Z.") : String(localized: "\(done) Markierungen übernommen. Rückgängig mit ⌘Z."))
            + (open.isEmpty ? "" : " " + String(localized: "\(open.count) sind noch offen."))
    }
}

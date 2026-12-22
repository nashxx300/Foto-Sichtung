import FotoSichtungCore
import SwiftUI

/// Netzlaufwerk: Die Fotos sind gleich nach dem Auflisten zu sehen, Sterne, Farben und Videolängen kommen im Hintergrund nach.
/// Bis dahin gilt für ein Foto `isRead == false`: nicht bewerten und nicht löschen, weil es schon Sterne haben kann.
extension Library {
    nonisolated static let readCache = ReadCache(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Foto-Sichtung/Eingelesen", isDirectory: true))

    var contentPending: Bool { contentProgress != nil }

    /// „Sterne werden gelesen … 1200 von 5070“, nil = fertig
    var contentText: String? {
        contentProgress.map { String(localized: "Sterne werden gelesen … \($0.done) von \($0.total)") }
    }

    /// Sperre für alles, was die Sterne aller Fotos braucht; true (mit Hinweis) = geht noch nicht
    func refusesUnread() -> Bool {
        guard contentPending else { return false }
        remind(String(localized: "Die Sterne werden noch vom Netzlaufwerk gelesen. Das geht erst danach."))
        return true
    }

    /// Dasselbe für einzelne Fotos. Sie kommen gleich als Nächstes dran.
    func refusesUnread(_ ids: [String]) -> Bool {
        let open = ids.filter { id in (loaded(id) ?? excludedSets.first { $0.id == id })?.isRead == false }
        guard !open.isEmpty else { return false }
        contentReader?.prioritize(open)
        if !contentPending {
            remind(String(localized: "Die Sterne ließen sich hier nicht lesen. Bitte mit ⌘R neu einlesen."))
        } else if open.count == 1 {
            remind(String(localized: "Die Sterne dieses Fotos werden gerade gelesen. Bitte gleich noch einmal."))
        } else {
            remind(String(localized: "Bei \(open.count) Fotos werden die Sterne gerade gelesen. Bitte gleich noch einmal."))
        }
        return true
    }

    /// Was gerade angesehen wird, zuerst lesen
    func readAhead() {
        guard let contentReader, contentPending, let c = cursor, let i = visibleIndex.position(of: c, in: visible) else { return }
        contentReader.prioritize(visible[max(i - 5, 0)..<min(i + 60, visible.count)].filter { !$0.isRead }.map(\.id))
    }

    func cancelReading() {
        contentReader?.cancel()
        contentReader = nil
        contentProgress = nil
    }

    /// `list`: Ergebnis von `Scanner.list`. Danach laufen die Suchen, die Sterne brauchen.
    func readContents(_ list: FotoSichtungCore.Scanner.Report) {
        cancelReading()
        guard let root, list.sets.contains(where: { !$0.isRead }) else { contentsRead(); return }
        // In der Reihenfolge der Ansicht
        var ordered = list
        let position = Dictionary(visible.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        ordered.sets.sort { (position[$0.id] ?? .max) < (position[$1.id] ?? .max) }
        let reader = ContentReader(ordered, root: root, cache: Self.readCache)
        contentReader = reader
        contentProgress = (0, reader.total)
        let total = reader.total, recursive = recursive
        // Bei sehr vielen Fotos ist jedes Auffrischen der Ansicht spürbar
        let pause: Double = list.sets.count > 10_000 ? 3 : 1
        Task {
            let (result, state) = await Task.detached(priority: .userInitiated) {
                let result = reader.run(pause: pause) { news, done in
                    Task { @MainActor in self.take(news, done: done, total: total, from: reader) }
                }
                var report = list
                report.unreadable += result.unreadable
                return (result, result.isCancelled || result.isLost ? nil : OfflineState(root: root, recursive: recursive, report: report, isRead: true))
            }.value
            guard contentReader === reader else { return }
            contentReader = nil
            contentProgress = nil
            // Laufwerk weg: Beim neuen Einlesen kommt der gespeicherte Stand, wenn es einen gibt
            if result.isLost { rescan(); return }
            if !result.unreadable.isEmpty, !partlyUnreadable {
                partlyUnreadable = true
                notice = String(localized: "Ein Teil des Ordners ließ sich nicht lesen, es fehlen vielleicht Fotos. Bitte mit ⌘R neu einlesen.")
            }
            // Nur die Erlaubnis zum Speichern kommt dazu; das Anlegen der Vorschaubilder läuft einfach weiter
            if let state, offline?.entry.id == state.entry.id { offline = state }
            contentsRead()
        }
    }

    private func take(_ news: [String: Reading], done: Int, total: Int, from reader: ContentReader) {
        guard contentReader === reader else { return }
        contentProgress = (done, total)
        func fill(_ list: inout [PhotoSet]) {
            for i in list.indices {
                guard let r = news[list[i].id] else { continue }
                r.apply(to: &list[i])
                if let pending = pendingRatings[list[i].id] { list[i].rating = pending == 0 ? nil : pending }
            }
        }
        fill(&sets)
        fill(&excludedSets)
        // Änderte sich nur die Ansicht durch die neuen Angaben, bleibt die Startseite trotzdem offen
        let before = settingUp
        settingUp = true
        // Reihenfolge und Dateitypen hängen nicht an den neuen Angaben: `sets` nicht neu sortieren und zählen, das ruckelt
        applyFilters()
        settingUp = before
        ratingVersion += 1
    }

    private func contentsRead() {
        guard !isOffline else { return }
        quality?.sync(with: sets)
        completeColorsIfNeeded()
        if renamedRequested { searchRenamedCopies() } else { searchCopies() }
        if series.requested { searchSeries() }
        Task { await reviewMarks(asked: false) }
    }
}

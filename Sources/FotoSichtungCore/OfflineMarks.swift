import Foundation

/// Was der Nutzer ohne Laufwerk entschieden hat, bis es auf das Laufwerk übertragen ist
public struct OfflineMark: Codable, Equatable, Sendable {
    /// Foto, auf das sich eine aussortierte Kopie verlässt
    public struct Original: Codable, Equatable, Sendable {
        let path: String, size: Int64, modified: Date
    }

    /// Gewünschte Sterne, 0 = keine, 1 = aussortiert
    public private(set) var rating: Int
    /// Sterne in der gespeicherten Liste, bevor markiert wurde
    public let before: Int?
    let size: Int64, modified: Date
    public private(set) var original: Original?
    /// Der Vorschlag (Kopie o.ä.) zu diesem Foto ist erledigt
    public private(set) var settled = false
    public private(set) var at: Date

    /// `s` im Stand vor dem Markieren
    public init(_ s: PhotoSet) {
        rating = s.rating ?? 0
        before = s.rating
        size = s.primarySize
        modified = s.modified
        at = Date()
    }

    /// Weder andere Sterne noch ein erledigter Vorschlag: braucht nicht gemerkt zu werden
    public var isEmpty: Bool { rating == before ?? 0 && !settled }

    public mutating func rate(_ rating: Int) {
        self.rating = rating
        if rating != 1 { original = nil }
        at = Date()
    }

    public mutating func settle(relyingOn o: PhotoSet?, root: URL) {
        settled = true
        original = rating == 1 ? o.flatMap { o in
            OfflineIndex.relative(o.primary.path, to: root.path).map { Original(path: $0, size: o.primarySize, modified: o.modified) }
        } : nil
        at = Date()
    }

    public mutating func unsettle() {
        settled = false
        original = nil
    }

    fileprivate func fits(_ s: PhotoSet) -> Bool { Self.same(size, modified, s) }

    /// Dieselbe Datei wie beim Markieren? FAT-Karten speichern Ortszeit: Nach einer Reise ist das Datum um die Zeitzone verschoben.
    fileprivate static func same(_ size: Int64, _ modified: Date, _ s: PhotoSet) -> Bool {
        guard size == s.primarySize else { return false }
        let shift = abs(modified.timeIntervalSince(s.modified)), quarters = (shift / 900).rounded()
        return shift <= 26 * 3600 && abs(shift - quarters * 900) <= 2
    }
}

/// Markierungen je Foto; Schlüssel = Pfad relativ zum gespeicherten Ordner
public typealias OfflineMarks = [String: OfflineMark]

/// Ergebnis der Prüfung vor dem Übertragen
public struct OfflineMarksCheck: Sendable, Identifiable {
    public struct Item: Sendable, Identifiable {
        public let path: String
        /// Stand auf dem Laufwerk, Sterne frisch gelesen
        public let set: PhotoSet
        public let mark: OfflineMark
        public var id: String { path }
    }

    public let id = UUID()
    /// Unverändert seit dem Markieren
    public private(set) var ready: [Item] = []
    /// Auf dem Laufwerk inzwischen anders bewertet: entscheidet der Nutzer, sonst gilt das Laufwerk
    public private(set) var conflicts: [Item] = []
    /// Kopie, deren Original fehlt, geändert wurde oder selbst weg soll: bleibt
    public private(set) var blocked: [Item] = []
    /// Foto fehlt oder wurde geändert
    public private(set) var lost: [String] = []

    public var isEmpty: Bool { ready.isEmpty && conflicts.isEmpty && blocked.isEmpty && lost.isEmpty }

    /// `sets`: alle Fotos des vollständig eingelesenen Ordners. Liest nur.
    public init(_ marks: OfflineMarks, sets: [PhotoSet], root: URL) {
        let byPath = Dictionary(sets.compactMap { s in OfflineIndex.relative(s.primary.path, to: root.path).map { ($0, s) } }, uniquingKeysWith: { a, _ in a })
        let involved = Set(marks.keys).union(marks.values.compactMap(\.original?.path))
        let fresh = Metadata.currentRatings(of: involved.compactMap { byPath[$0] })
        func now(_ path: String) -> PhotoSet? {
            guard var s = byPath[path], FileManager.default.fileExists(atPath: s.primary.path) else { return nil }
            if let r = fresh[s.id] { s.rating = r }
            return s
        }
        for (path, mark) in marks.sorted(by: { $0.key.localizedStandardCompare($1.key) == .orderedAscending }) {
            guard let s = now(path), mark.fits(s) else { lost.append(path); continue }
            let item = Item(path: path, set: s, mark: mark)
            let disk = s.rating ?? 0
            if disk == mark.before ?? 0 || disk == mark.rating { ready.append(item) } else { conflicts.append(item) }
        }
        // Erst jetzt steht fest, was sonst noch aussortiert wird
        let leaving = Set((ready + conflicts).filter { $0.mark.rating == 1 }.map(\.set.id))
        func isUnsafe(_ item: Item) -> Bool {
            guard item.mark.rating == 1, let o = item.mark.original else { return false }
            guard let original = now(o.path), OfflineMark.same(o.size, o.modified, original) else { return true }
            return RejectGuard.blocker(copy: item.set, original: original, rejectedNow: leaving) != nil
        }
        blocked = (ready + conflicts).filter(isUnsafe)
        let ids = Set(blocked.map(\.path))
        ready.removeAll { ids.contains($0.path) }
        conflicts.removeAll { ids.contains($0.path) }
    }
}

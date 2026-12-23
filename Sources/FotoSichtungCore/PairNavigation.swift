import Foundation

/// Reihenfolge und Tastatur-Navigation der Ansicht „Nebeneinander“: je Gruppe eine Zeile mit
/// Original und Kopien. `guests` sind Karten, die nur wegen ihrer Gruppe zu sehen sind (links ist ein Unterordner gewählt, sie
/// liegen in einem anderen): Man kann sie anklicken und mit den Pfeilen erreichen, aber nichts nimmt sie ungefragt mit.
public struct PairNavigation: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        public let original: String?
        public let copies: [String]
        public var ids: [String] { (original.map { [$0] } ?? []) + copies }

        public init(original: String?, copies: [String]) {
            self.original = original
            self.copies = copies
        }
    }

    public let rows: [Row]
    public var ids: [String] { rows.flatMap(\.ids) }

    public let guests: Set<String>

    /// Alle Kopien der Ansicht (⌘A), ohne Gäste
    public var copies: [String] { rows.flatMap(\.copies).filter { !guests.contains($0) } }

    /// Worauf die App von selbst springt: Kopien der Ansicht, Gäste nur, wenn es sonst keine gibt - nie ein Original
    private var targets: Set<String> {
        let own = copies
        return Set(own.isEmpty ? rows.flatMap(\.copies) : own)
    }

    /// ⇧-Klick: alles von der einen bis zur anderen Karte, aber nur Karten derselben Art wie die erste. Sonst nähme man
    /// zwischen zwei Kopien ungefragt die Originale mit.
    public func range(from: String, to: String) -> [String] {
        let all = ids
        guard let a = all.firstIndex(of: from), let b = all.firstIndex(of: to) else { return [to] }
        let originals = Set(rows.compactMap(\.original))
        return all[min(a, b)...max(a, b)].filter { $0 == to || originals.contains($0) == originals.contains(from) }
    }

    public init(rows: [Row], guests: Set<String> = []) {
        self.rows = rows.filter { !$0.ids.isEmpty }
        self.guests = guests
    }

    /// Aktive Karte: die bisherige, falls sie hier vorkommt, sonst die erste Kopie (nie ungefragt
    /// ein Original, solange es eine Kopie gibt)
    public func entry(_ current: String?) -> String? {
        if let current, ids.contains(current) { return current }
        let targets = targets
        return rows.lazy.flatMap(\.copies).first { targets.contains($0) } ?? ids.first
    }

    /// ← / →: nächste Karte, über Gruppengrenzen hinweg
    public func step(from current: String?, by delta: Int) -> String? {
        let all = ids
        guard let current, let i = all.firstIndex(of: current) else { return entry(current) }
        return all[min(max(i + delta, 0), all.count - 1)]
    }

    /// ↑ / ↓: gleiche Spalte in der vorigen/nächsten Gruppe
    public func stepRow(from current: String?, by delta: Int) -> String? {
        guard let current, let r = rows.firstIndex(where: { $0.ids.contains(current) }) else { return entry(current) }
        let target = min(max(r + delta, 0), rows.count - 1)
        guard target != r else { return current }
        if rows[r].original == current { return rows[target].original ?? rows[target].ids.first }
        let col = rows[r].copies.firstIndex(of: current) ?? 0
        let copies = rows[target].copies
        return copies.isEmpty ? rows[target].ids.first : copies[min(col, copies.count - 1)]
    }

    /// Nach dem Aussortieren einer ganzen Gruppe: nächste Kopie einer anderen, sonst die letzte davor
    public func nextCopy(outside gone: Set<String>, after current: String?) -> String? {
        let here = rows.firstIndex { row in current.map(row.ids.contains) ?? false } ?? 0
        let order = rows.isEmpty ? [] : rows[here...] + rows[..<here].reversed()
        let targets = targets
        return order.lazy.flatMap(\.copies).first { !gone.contains($0) && targets.contains($0) }
    }

    /// Automatisches Weiterspringen nach einer Bewertung: nur auf Kopien, damit wiederholtes X nie
    /// auf einem Original landet. nil = keine weitere Kopie.
    public func nextCopy(after current: String) -> String? {
        let all = ids
        guard let i = all.firstIndex(of: current) else { return nil }
        let targets = targets
        return all[(i + 1)...].first { targets.contains($0) }
    }
}

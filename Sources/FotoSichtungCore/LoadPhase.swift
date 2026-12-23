import Foundation

/// Was beim Öffnen eines Ordners gerade läuft - für eine einzige Anzeige über alle Schritte hinweg
public struct LoadPhase: Equatable, Sendable {
    public enum Kind: Sendable { case search, read, stars, findCopies, compareCopies }
    public let kind: Kind
    public let done: Int
    /// 0 = noch unbekannt
    public let total: Int
    /// Der wievielte von immer vier Schritten: Auf dem Mac werden die Sterne gleich mitgelesen. Auf dem Netzlaufwerk
    /// entfällt dafür die Suche nach möglichen Kopien, dort zählt zuerst nur ein ähnlicher Name.
    public let number: Int
    public let steps = 4

    public var isLast: Bool { number == steps }
    /// nil = nur ein laufender Balken
    public var fraction: Double? { total > 0 ? min(max(Double(done) / Double(total), 0), 1) : nil }

    /// nil = es läuft nichts. `stars` und `copies` nil = dieser Schritt läuft nicht.
    public static func current(isScanning: Bool, found: Int, scanned: Int,
                               stars: (done: Int, total: Int)?, copies: CopyProgress?) -> LoadPhase? {
        func phase(_ k: Kind, _ done: Int, _ total: Int) -> LoadPhase {
            let number = switch k {
            case .search: 1
            case .read: 2
            case .stars, .findCopies: 3
            case .compareCopies: 4
            }
            return .init(kind: k, done: done, total: total, number: number)
        }
        if isScanning { return scanned > 0 ? phase(.read, scanned, max(found, scanned)) : phase(.search, found, 0) }
        // Die Kopien sind schon angekündigt, solange die Sterne noch kommen
        if let stars { return phase(.stars, stars.done, stars.total) }
        return copies.map { phase($0.isComparing ? .compareCopies : .findCopies, $0.done, $0.total) }
    }
}

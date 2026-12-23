import Foundation

/// Was beim Öffnen eines Ordners gerade läuft - für eine einzige Anzeige über alle Schritte hinweg
public struct LoadPhase: Equatable, Sendable {
    public enum Kind: Int, Sendable { case search, read, stars, copies }
    public let kind: Kind
    public let done: Int
    /// 0 = noch unbekannt
    public let total: Int
    /// Der wievielte Schritt von wie vielen. Auf dem Mac werden die Sterne gleich mitgelesen, der Schritt fehlt dort.
    public let number: Int
    public let steps: Int

    public var isLast: Bool { number == steps }
    /// nil = nur ein laufender Balken
    public var fraction: Double? { total > 0 ? min(max(Double(done) / Double(total), 0), 1) : nil }

    /// nil = es läuft nichts. `stars` und `copies` nil = dieser Schritt läuft nicht.
    public static func current(isLocal: Bool, isScanning: Bool, found: Int, scanned: Int,
                               stars: (done: Int, total: Int)?, copies: (done: Int, total: Int)?) -> LoadPhase? {
        func phase(_ k: Kind, _ done: Int, _ total: Int) -> LoadPhase {
            .init(kind: k, done: done, total: total, number: k == .copies && isLocal ? 3 : k.rawValue + 1, steps: isLocal ? 3 : 4)
        }
        if isScanning { return scanned > 0 ? phase(.read, scanned, max(found, scanned)) : phase(.search, found, 0) }
        // Die Kopien sind schon angekündigt, solange die Sterne noch kommen
        if let stars { return phase(.stars, stars.done, stars.total) }
        return copies.map { phase(.copies, $0.done, $0.total) }
    }
}

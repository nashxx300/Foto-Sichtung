/// Fasst mehrere Änderungen zusammen, damit die Arbeit danach nur einmal läuft (z.B. Filtern, wenn ein Thema viele Filter
/// auf einmal setzt). Verschachtelt zählt der äußerste Aufruf.
public struct Batch: Sendable {
    private var depth = 0
    private var isPending = false

    public init() {}

    public mutating func begin() { depth += 1 }

    /// Soll die Arbeit sofort laufen? Sonst ist sie für das Ende vorgemerkt.
    public mutating func runsNow() -> Bool {
        if depth > 0 { isPending = true }
        return depth == 0
    }

    /// true = jetzt die vorgemerkte Arbeit erledigen
    public mutating func end() -> Bool {
        depth -= 1
        guard depth == 0, isPending else { return false }
        isPending = false
        return true
    }
}

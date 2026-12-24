import Foundation

/// Zahlen aus fremden Dateien können beliebig groß oder unsinnig sein. `Int(…)` und `*` brächen die App dann ab.
public extension Int {
    /// Ganzer Anteil von `value`; nil bei NaN, unendlich oder unsinnig großen Werten
    init?(whole value: Double) {
        guard value.isFinite, abs(value) < 1e15 else { return nil }
        self = Int(value)
    }

    /// `a * b`, bei Überlauf der größte Wert
    static func product(_ a: Int, _ b: Int) -> Int {
        let (value, overflow) = a.multipliedReportingOverflow(by: b)
        return overflow ? .max : value
    }
}

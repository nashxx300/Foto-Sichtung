import Foundation

/// Restzeit aus dem Tempo der letzten Minute - am Anfang und nach Pausen schwankt es zu stark für den ganzen Durchschnitt
public struct Pace: Sendable {
    private var points: [(at: Date, done: Int)] = []
    public init() {}

    /// Sekunden bis zum Ende; nil = noch nicht abzuschätzen
    public mutating func remaining(done: Int, total: Int, now: Date = Date()) -> TimeInterval? {
        if let last = points.last, done < last.done { points = [] }
        points.append((now, done))
        // Ein Punkt vor dem Fenster bleibt stehen, sonst fehlt bei langsamen Laufwerken der Vergleich
        while points.count > 2, now.timeIntervalSince(points[1].at) >= 60 { points.removeFirst() }
        let time = now.timeIntervalSince(points[0].at), count = done - points[0].done
        guard time >= 10, count > 0 else { return nil }
        return time / Double(count) * Double(max(total - done, 0))
    }
}

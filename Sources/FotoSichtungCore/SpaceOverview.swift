import Foundation

/// Startseite „Platz schaffen“: was im Ordner wie viel Platz belegt. Die Zahlen passen immer genau zu der Ansicht,
/// die eine Kachel öffnet.
public struct SpaceOverview: Sendable, Equatable {
    /// Ab dieser Größe gilt ein Video als groß (MB, wie im Größenfilter der Seitenleiste)
    public static let largeVideoMB = 50.0

    public var total = StorageTotal()
    public var largeVideos = StorageTotal()
    /// Nur die Kopien, nicht ihre Originale - so viel würde frei
    public var copies = StorageTotal()
    public var screenshots = StorageTotal()
    /// Schon aussortiert (1★), aber noch nicht gelöscht
    public var rejected = StorageTotal()

    public init(sets: [PhotoSet], copyIDs: Set<String>, screenshotIDs: Set<String>) {
        let large = SetFilter(types: [], minBytes: Self.largeVideoMB * 1_000_000, mediaKind: .videosOnly, screenshotIDs: [])
        for s in sets {
            total.add(s)
            if large.matches(s, ignoringType: true) { largeVideos.add(s) }
            if copyIDs.contains(s.id) { copies.add(s) }
            if screenshotIDs.contains(s.id) { screenshots.add(s) }
            if s.rating == 1 { rejected.add(s) }
        }
    }
}

/// Freier Platz auf dem Laufwerk eines Ordners
public struct DiskSpace: Sendable, Equatable {
    public let name: String
    public let free: Int64
    public let total: Int64

    /// Unter 10 % und unter 50 GB frei - 170 GB auf einer 2-TB-Platte sind kein Grund zur Sorge
    public var isTight: Bool { free < min(total / 10, 50_000_000_000) }
    public var usedFraction: Double { total > 0 ? min(max(1 - Double(free) / Double(total), 0), 1) : 0 }

    public init(name: String, free: Int64, total: Int64) {
        self.name = name
        self.free = free
        self.total = total
    }

    public init?(of url: URL) {
        let keys: Set<URLResourceKey> = [.volumeLocalizedNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                         .volumeAvailableCapacityForImportantUsageKey]
        guard let v = try? url.resourceValues(forKeys: keys), let total = v.volumeTotalCapacity, total > 0 else { return nil }
        // Wie im Finder mit löschbarem Speicher; externe und Netzlaufwerke melden dort 0
        let important = v.volumeAvailableCapacityForImportantUsage ?? 0
        self.init(name: v.volumeLocalizedName ?? url.lastPathComponent,
                  free: important > 0 ? important : Int64(v.volumeAvailableCapacity ?? 0), total: Int64(total))
    }
}

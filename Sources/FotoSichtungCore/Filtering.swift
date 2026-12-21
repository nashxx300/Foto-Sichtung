import Foundation

/// Bewertungsfilter der Seitenleiste
public enum RatingFilter: Hashable, Sendable {
    case all, unrated, rejected, stars(Int)

    public static let options: [RatingFilter] = [.all, .unrated, .stars(1), .stars(2), .stars(3), .stars(4), .stars(5), .rejected]

    public var label: String {
        switch self {
        case .all: String(localized: "Alle")
        case .unrated: String(localized: "Unbewertet")
        case .rejected: String(localized: "Abgelehnt")
        case .stars(let n): String(repeating: "★", count: n)
        }
    }

    public func matches(_ rating: Int?) -> Bool {
        switch self {
        case .all: true
        case .unrated: rating == nil
        case .rejected: (rating ?? 0) < 0
        case .stars(let n): rating == n
        }
    }
}

/// Filter nach Art der Aufnahme (Fotos vs. Videos vs. Live-Fotos vs. Screenshots vs. Snoopy)
public enum MediaKindFilter: String, CaseIterable, Identifiable, Sendable {
    case all, photosOnly, videosOnly, livePhotosOnly, screenshotsOnly, snoopyOnly

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .all: String(localized: "Alle Medien")
        case .photosOnly: String(localized: "Nur Fotos")
        case .videosOnly: String(localized: "Videos")
        case .livePhotosOnly: String(localized: "Live-Fotos / Fotomodus 🎬")
        case .screenshotsOnly: String(localized: "Screenshots")
        case .snoopyOnly: String(localized: "Snoopy 🐶")
        }
    }
}

/// Alle Filter der Seitenleiste als reiner Wert. `matches(_:ignoringType:)` mit `ignoringType: true`
/// ergibt die Basis für die Speicheranzeige je Dateityp: alle anderen Filter greifen, der
/// Dateityp-Filter selbst nicht – sonst stünde ein abgewählter Typ immer auf 0.
public struct SetFilter: Sendable {
    public var types: Set<String>
    /// Grenzen für die Größe der primären Bilddatei (nicht des ganzen Sets)
    public var minBytes: Double?
    public var maxBytes: Double?
    public var rating: RatingFilter
    public var name: String
    /// nil = keine Einschränkung, sonst nur diese Set-ids (z.B. Sets mit Qwen-Vorschlag)
    public var onlyIDs: Set<String>?
    public var mediaKind: MediaKindFilter
    /// Vorab ermittelte IDs für Snoopy-Treffer (beschleunigt die Ansicht)
    public var snoopyIDs: Set<String>?
    /// Vorab (im Hintergrund) erkannte Screenshots; nil = hier per `ScreenshotDetector` prüfen
    /// (liest Metadaten jeder Datei - nur für kleine Mengen, z.B. in Tests)
    public var screenshotIDs: Set<String>?
    /// Nur grün markierte Sets (`PhotoSet.isGreen`)
    public var greenOnly: Bool

    public init(types: Set<String>, minBytes: Double? = nil, maxBytes: Double? = nil,
                rating: RatingFilter = .all, name: String = "", onlyIDs: Set<String>? = nil,
                mediaKind: MediaKindFilter = .all, snoopyIDs: Set<String>? = nil,
                screenshotIDs: Set<String>? = nil, greenOnly: Bool = false) {
        self.types = types
        self.minBytes = minBytes
        self.maxBytes = maxBytes
        self.rating = rating
        self.name = name
        self.onlyIDs = onlyIDs
        self.mediaKind = mediaKind
        self.snoopyIDs = snoopyIDs
        self.screenshotIDs = screenshotIDs
        self.greenOnly = greenOnly
    }

    private func isScreenshot(_ s: PhotoSet) -> Bool {
        screenshotIDs.map { $0.contains(s.id) } ?? ScreenshotDetector.isScreenshot(s.primary)
    }

    public func matchesMediaKind(_ s: PhotoSet) -> Bool {
        switch mediaKind {
        case .all:
            return true
        case .photosOnly:
            return !s.isVideo && !isScreenshot(s)
        case .videosOnly:
            return s.isVideo || s.hasCompanionVideo
        case .livePhotosOnly:
            return s.isLivePhoto
        case .screenshotsOnly:
            return isScreenshot(s)
        case .snoopyOnly:
            if let snoopyIDs {
                return snoopyIDs.contains(s.id)
            }
            return isScreenshot(s) && ScreenshotDetector.isSnoopy(s.primary)
        }
    }

    public func matches(_ s: PhotoSet, ignoringType: Bool = false) -> Bool {
        (onlyIDs.map { $0.contains(s.id) } ?? true)
            && matchesMediaKind(s)
            && (ignoringType || types.contains(s.typeLabel))
            && (minBytes.map { Double(s.primarySize) >= $0 } ?? true)
            && (maxBytes.map { Double(s.primarySize) <= $0 } ?? true)
            && rating.matches(s.rating)
            && (!greenOnly || s.isGreen)
            && (name.isEmpty || s.displayName.localizedCaseInsensitiveContains(name))
    }
}

/// Sortierkriterium der Ansicht
public enum SortField: String, CaseIterable, Identifiable, Sendable {
    /// Natürliche Sortierung des vollen Pfads (Ordner, dann Dateiname)
    case name
    /// Belegter Speicher des ganzen Sets (`totalSize`)
    case size
    /// Änderungsdatum der primären Bilddatei
    case date

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .name: String(localized: "Name")
        case .size: String(localized: "Größe")
        case .date: String(localized: "Datum (geändert)")
        }
    }

    /// Kurzform für die Werkzeugleiste
    public var shortLabel: String {
        switch self {
        case .name: String(localized: "Name")
        case .size: String(localized: "Größe")
        case .date: String(localized: "Datum")
        }
    }
}

public struct SetSort: Hashable, Sendable {
    public var field: SortField
    public var ascending: Bool

    public init(field: SortField, ascending: Bool) {
        self.field = field
        self.ascending = ascending
    }

    /// Sortiert nach `field` in der gewählten Richtung; Gleichstand immer nach Pfad aufsteigend,
    /// damit die Reihenfolge stabil bleibt.
    public func sorted(_ sets: [PhotoSet]) -> [PhotoSet] {
        sets.sorted { a, b in
            let order: ComparisonResult = switch field {
            case .name: a.id.localizedStandardCompare(b.id)
            case .size: a.totalSize == b.totalSize ? .orderedSame : (a.totalSize < b.totalSize ? .orderedAscending : .orderedDescending)
            case .date: a.modified == b.modified ? .orderedSame : (a.modified < b.modified ? .orderedAscending : .orderedDescending)
            }
            if order != .orderedSame { return ascending ? order == .orderedAscending : order == .orderedDescending }
            return a.id.localizedStandardCompare(b.id) == .orderedAscending
        }
    }
}

/// Anzahl und belegter Speicher (`totalSize`: Bild + Begleitdateien) einer Menge Sets
public struct StorageTotal: Hashable, Sendable {
    public var count: Int
    public var bytes: Int64

    public init(count: Int = 0, bytes: Int64 = 0) {
        self.count = count
        self.bytes = bytes
    }

    public mutating func add(_ s: PhotoSet) {
        count += 1
        bytes += s.totalSize
    }
}

public struct TypeStat: Identifiable, Hashable, Sendable {
    public let ext: String
    public var count: Int
    public var bytes: Int64
    public var id: String { ext }

    public init(ext: String, count: Int, bytes: Int64) {
        self.ext = ext
        self.count = count
        self.bytes = bytes
    }
}

public enum StorageStats {
    /// Je Dateityp (`typeLabel` der primären Datei), sortiert nach Anzahl absteigend, dann Typ
    public static func byType(_ sets: [PhotoSet]) -> [TypeStat] {
        var totals: [String: StorageTotal] = [:]
        for s in sets { totals[s.typeLabel, default: StorageTotal()].add(s) }
        return totals.map { TypeStat(ext: $0.key, count: $0.value.count, bytes: $0.value.bytes) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.ext < $1.ext }
    }

    public static func total(_ sets: [PhotoSet]) -> StorageTotal {
        var t = StorageTotal()
        for s in sets { t.add(s) }
        return t
    }
}

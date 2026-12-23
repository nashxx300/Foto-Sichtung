import Foundation

public enum FileKinds {
    public static let raw: Set<String> = [
        "nef", "nrw", "orf", "dng", "cr2", "cr3", "crw", "arw", "srf", "sr2", "raf",
        "rw2", "rwl", "pef", "srw", "3fr", "iiq", "erf", "mos", "x3f",
    ]
    public static let other: Set<String> = [
        "jpg", "jpeg", "png", "tif", "tiff", "heic", "heif", "psd", "webp", "gif", "bmp", "jxl", "avif",
    ]
    public static let video: Set<String> = [
        "mov", "mp4", "m4v", "avi", "mkv", "mpg", "mpeg", "webm",
    ]

    public static func isImage(_ ext: String) -> Bool {
        let e = ext.lowercased()
        return raw.contains(e) || other.contains(e)
    }

    public static func isVideo(_ ext: String) -> Bool {
        video.contains(ext.lowercased())
    }

    public static func isMedia(_ ext: String) -> Bool {
        isImage(ext) || isVideo(ext)
    }

    public static func isRaw(_ ext: String) -> Bool { raw.contains(ext.lowercased()) }
    public static func isXMP(_ ext: String) -> Bool { ext.lowercased() == "xmp" }

    /// Ordner, die beim rekursiven Scannen übersprungen werden: Landscape-Post-Varianten, die
    /// Papierkorb-/Vorschau-Ordner mancher NAS (sonst Schein-Duplikate)
    /// und der Ersatz-Papierkorb der App auf Netzlaufwerken (`Deleter.networkTrashName`).
    public static let skippedDirNames: Set<String> = ["Variants", "#recycle", "#snapshot", "@eaDir", "@tmp",
                                                      "_Papierkorb_Foto-Sichtung", OfflineStore.folderName]

    /// Bewusste Kopien der grün markierten Fotos (`SessionCopy`) - wie `_Trash_Sichtung` nur lesen, wenn der Ordner
    /// selbst gewählt ist, sonst schlüge die App genau diese Kopien zum Aussortieren vor
    public static let greenSelectionName = "_Gruen_Auswahl"
    public static func isInGreenSelection(_ url: URL) -> Bool { url.pathComponents.contains(greenSelectionName) }

    /// Pakete (Bibliotheken, Projekte, Programme), deren Inhalt nur das zugehörige Programm anfassen darf
    public static let skippedDirExts: Set<String> = ["landscape", "photoslibrary", "lrlibrary", "onbackup", "app", "exfoto"]

    /// Datenbank eines Foto-Katalogs; ihr Vorschauordner `proxies` daneben enthält keine Fotos, nur Vorschaubilder
    public static let catalogDatabaseExts: Set<String> = ["pmdb"]

    /// Vorschauordner eines Foto-Katalogs: heißt `proxies` und liegt neben der Katalogdatenbank oder ist selbst am Aufbau
    /// zu erkennen (die Datenbank liegt manchmal woanders). Nur dieser Ordner wird übersprungen - echte Fotos neben der
    /// Datenbank bleiben sichtbar.
    public static func isCatalogPreviews(_ dir: URL) -> Bool {
        guard dir.lastPathComponent.lowercased() == "proxies" else { return false }
        let items = (try? FileManager.default.contentsOfDirectory(atPath: dir.deletingLastPathComponent().path)) ?? []
        if items.contains(where: { catalogDatabaseExts.contains(($0 as NSString).pathExtension.lowercased()) }) { return true }
        return isPreviewStore((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
    }

    /// Bis zu 4096 Unterordner `000` bis `fff` und sonst nichts. Einzelne solche Namen reichen nicht: `100`, `101` …
    /// legt auch eine Kamera an.
    static func isPreviewStore(_ names: [String]) -> Bool {
        let visible = names.filter { !$0.hasPrefix(".") && !skippedDirNames.contains($0) && $0 != "Thumbs.db" }
        let hex = Set("0123456789abcdef")
        return visible.count >= 64 && visible.allSatisfy { $0.count == 3 && $0.lowercased().allSatisfy(hex.contains) }
            && visible.contains { $0.contains(where: \.isLetter) }
    }
}

/// Ein "Set" = alle Bilddateien mit demselben Stem im selben Ordner (z.B. foo.NEF + foo.JPG)
/// plus alle Begleitdateien daneben (foo.XMP, foo.NEF.xyz, ...) und die Dateien in Begleitordnern
/// (`Erweiterungen.begleitordner`, z.B. `<Ordner>/<Begleitordner>/…/foo.NEF.xyz`).
/// Entspricht dem Set-Begriff der Skripte in trash-review-tool/.
public struct PhotoSet: Identifiable, Hashable, Sendable {
    public let id: String
    public let dir: URL
    public let stem: String
    /// Erste Datei ist die primäre (RAW vor JPG/TIF)
    public var images: [URL]
    public var sidecars: [URL]
    /// Dateien in Begleitordnern (`Erweiterungen.begleitordner`), mit Unterordner
    public var subfolderFiles: [URL]
    /// xmp:Rating (-1 = abgelehnt, nil = unbewertet)
    public var rating: Int?
    /// Grüne Markierung aus XMP und `Erweiterungen.farbquellen`, beim Einlesen gesetzt
    public var color = ColorMarks()
    public var isGreen: Bool { color.isGreen }
    public let primarySize: Int64
    public let totalSize: Int64
    public let modified: Date

    public init(dir: URL, stem: String, images: [URL], sidecars: [URL], subfolderFiles: [URL] = [],
                rating: Int?, primarySize: Int64, totalSize: Int64, modified: Date) {
        self.id = images[0].path
        self.dir = dir
        self.stem = stem
        self.images = images
        self.sidecars = sidecars
        self.subfolderFiles = subfolderFiles
        self.rating = rating
        self.primarySize = primarySize
        self.totalSize = totalSize
        self.modified = modified
    }

    public var primary: URL { images[0] }
    public var typeLabel: String { primary.pathExtension.uppercased() }
    public var displayName: String { primary.lastPathComponent }
    public var isVideo: Bool { FileKinds.isVideo(primary.pathExtension) }
    public var hasCompanionVideo: Bool { images.contains { FileKinds.isVideo($0.pathExtension) } }
    /// Fassung zum Teilen: JPG oder HEIC neben dem RAW, wenn vorhanden - ein RAW können die meisten Empfänger nicht öffnen
    public var shareFile: URL {
        guard !isVideo else { return primary }
        for exts in [["jpg", "jpeg"], ["heic", "heif"], ["png"]] {
            if let u = images.first(where: { exts.contains($0.pathExtension.lowercased()) }) { return u }
        }
        return primary
    }
    public var companionVideo: URL? { images.first { FileKinds.isVideo($0.pathExtension) } }
    /// Foto mit Begleitvideo oder Fotomodus-Clip - wie `videoDuration` einmal beim Einlesen ermittelt
    /// (`loadVideoTraits`), damit Filter und Kacheln keine Dateien lesen. Screenshots erkennt erst
    /// `ScreenshotDetector` bei Bedarf (liest Metadaten jeder Bilddatei, auf dem NAS teuer).
    public var isLivePhoto = false
    public var videoDuration: Double?
    /// false = nur aufgelistet (`Scanner.list`): Bewertung, Farbe und Videomerkmale fehlen noch. Dann nie bewerten oder
    /// löschen - „keine Sterne“ hieße hier nur „noch nicht nachgesehen“.
    public var isRead = true

    /// Liest Dauer und Live-Photo-Merkmale - nur, wenn das Set ein Video enthält.
    public mutating func loadVideoTraits() {
        guard let video = isVideo ? primary : companionVideo else { return }
        let traits = VideoDetector.traits(video)
        videoDuration = traits.duration
        isLivePhoto = !isVideo || traits.livePhotoClip
    }
    /// Bevorzugt `<stem>.xmp`/`.XMP` - die Datei, die die meisten Fotoprogramme lesen
    public var xmpSidecar: URL? {
        let own = (stem + ".xmp").lowercased()
        return sidecars.first { $0.lastPathComponent.lowercased() == own }
            ?? sidecars.first { $0.pathExtension.lowercased() == "xmp" }
    }
    public var allFiles: [URL] { images + sidecars + subfolderFiles }
}

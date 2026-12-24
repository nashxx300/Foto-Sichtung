import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Einzelne Datei innerhalb eines PhotoSets zur detaillierten Anzeige
public struct SetFileItem: Identifiable, Sendable, Equatable, Codable {
    public var id: String { path }
    public let name: String
    public let path: String
    public let size: Int64
    public let kindDescription: String
    public let isPrimary: Bool
    public let isVideo: Bool

    public init(name: String, path: String, size: Int64, kindDescription: String, isPrimary: Bool, isVideo: Bool) {
        self.name = name
        self.path = path
        self.size = size
        self.kindDescription = kindDescription
        self.isPrimary = isPrimary
        self.isVideo = isVideo
    }
}

/// Detaillierte Metadaten (Dateisystem, EXIF, TIFF, GPS, Video, KI) für ein PhotoSet
public struct MediaMetadata: Sendable, Equatable, Codable {
    // 1. Datei & Pfad
    public let primaryURL: URL
    public let fileName: String
    public let fullPath: String
    public let directoryPath: String
    public let fileSize: Int64
    public let totalSetSize: Int64
    public let typeLabel: String
    public let creationDate: Date?
    public let modificationDate: Date?

    // 2. Set-Bestandteile
    public let filesInSet: [SetFileItem]
    public let rating: Int?

    // 3. Bildabmessungen & Farbe
    public let pixelWidth: Int?
    public let pixelHeight: Int?
    public let megapixels: Double?
    public let dpi: Double?
    public let colorProfile: String?
    public let colorModel: String?

    // 4. Kamera & Objektiv (EXIF/TIFF)
    public let cameraMake: String?
    public let cameraModel: String?
    public let lensModel: String?
    public let lensMake: String?
    public let software: String?
    public let dateTimeOriginal: Date?
    public let dateTimeOriginalString: String?

    // 5. Belichtungsdaten
    public let exposureTime: Double?
    public let exposureTimeString: String?
    public let fNumber: Double?
    public let fNumberString: String?
    public let iso: Int?
    public let isoString: String?
    public let focalLength: Double?
    public let focalLength35mm: Int?
    public let focalLengthString: String?
    public let exposureBias: Double?
    public let exposureBiasString: String?
    public let exposureProgram: String?
    public let meteringMode: String?
    public let flash: String?
    public let whiteBalance: String?

    // 6. GPS & Standort
    public let latitude: Double?
    public let longitude: Double?
    public let altitude: Double?
    public let gpsString: String?

    // 7. Video (falls Video oder Live-Photo-Begleitclip)
    public let isVideo: Bool
    public let isLivePhoto: Bool
    public let hasCompanionVideo: Bool
    public internal(set) var videoDuration: Double?
    public internal(set) var videoDurationString: String?
    public internal(set) var videoDimensions: String?
    public internal(set) var videoFrameRate: Float?
    public internal(set) var videoFrameRateString: String?
    public internal(set) var videoCodec: String?
    public internal(set) var audioChannels: Int?

    // 8. Klassifizierung
    public let isScreenshot: Bool
    public let isSnoopyDetected: Bool?

    public var hasExif: Bool {
        cameraModel != nil || lensModel != nil || exposureTime != nil || fNumber != nil || iso != nil || dateTimeOriginal != nil
    }

    public var hasGPS: Bool {
        latitude != nil && longitude != nil
    }

    public var appleMapsURL: URL? {
        guard let lat = latitude, let lon = longitude else { return nil }
        return URL(string: "https://maps.apple.com/?ll=\(lat),\(lon)&q=\(lat),\(lon)")
    }
}

public enum MediaMetadataReader {

    private static let exifDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return df
    }()

    private static let displayDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = AppLanguage.locale
        df.dateStyle = .medium
        df.timeStyle = .medium
        return df
    }()

    /// Liest alle verfügbaren Metadaten für das gegebene PhotoSet aus
    /// `source`: schon geöffnetes Hauptbild. `withVideo: false` lässt die Videodatei zu, `addVideo` trägt sie nach.
    public static func read(for set: PhotoSet, snoopyDetected: Bool? = nil, source: CGImageSource? = nil, withVideo: Bool = true) -> MediaMetadata {
        let primaryURL = set.primary
        // Nicht `attributesOfItem`: das liest auch alle erweiterten Attribute, auf dem NAS je Datei mehrere Anfragen
        func values(_ url: URL) -> URLResourceValues? {
            var fresh = URL(fileURLWithPath: url.path)
            fresh.removeAllCachedResourceValues()
            return try? fresh.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .fileSizeKey])
        }
        let attrs = values(primaryURL)
        let creationDate = attrs?.creationDate
        let modDate = attrs?.contentModificationDate

        // 1. Dateien im Set ermitteln
        var items: [SetFileItem] = []
        for file in set.allFiles {
            let ext = file.pathExtension.lowercased()
            let isPrim = (file == primaryURL)
            let size = Int64((isPrim ? attrs : values(file))?.fileSize ?? 0)
            let isVid = FileKinds.isVideo(ext)

            let kindDesc: String
            if isPrim {
                kindDesc = isVid ? String(localized: "Primäres Video") : (FileKinds.isRaw(ext) ? String(localized: "RAW-Original") : String(localized: "Primäres Foto"))
            } else if FileKinds.isXMP(ext) {
                kindDesc = String(localized: "XMP-Metadaten / Bewertung")
            } else if let folder = Erweiterungen.begleitordner.first(where: { $0.endungen.contains(ext.lowercased()) }) {
                kindDesc = folder.beschreibung
            } else if isVid {
                kindDesc = String(localized: "Live-Photo Begleitvideo")
            } else if FileKinds.isRaw(ext) {
                kindDesc = String(localized: "RAW-Originaldatei")
            } else if FileKinds.isImage(ext) {
                kindDesc = String(localized: "JPEG / Bild-Begleitdatei")
            } else {
                kindDesc = String(localized: "Begleitdatei (.\(ext))")
            }

            items.append(SetFileItem(
                name: file.lastPathComponent,
                path: file.path,
                size: size,
                kindDescription: kindDesc,
                isPrimary: isPrim,
                isVideo: isVid
            ))
        }

        // 2. Bildmetadaten auslesen
        var width: Int?
        var height: Int?
        var dpi: Double?
        var colorProfile: String?
        var colorModel: String?

        var cameraMake: String?
        var cameraModel: String?
        var lensModel: String?
        var lensMake: String?
        var software: String?
        var dateTimeOriginal: Date?
        var dateTimeOriginalStr: String?

        var exposureTime: Double?
        var fNumber: Double?
        var iso: Int?
        var focalLength: Double?
        var focalLength35mm: Int?
        var exposureBias: Double?
        var exposureProgramStr: String?
        var meteringModeStr: String?
        var flashStr: String?
        var whiteBalanceStr: String?

        var latitude: Double?
        var longitude: Double?
        var altitude: Double?
        var gpsString: String?

        // ImageIO-Eigenschaften laden (falls Bild)
        if !set.isVideo, let src = source ?? CGImageSourceCreateWithURL(primaryURL as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) {
            if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
                width = props[kCGImagePropertyPixelWidth] as? Int
                height = props[kCGImagePropertyPixelHeight] as? Int
                if let dpiW = props[kCGImagePropertyDPIWidth] as? Double {
                    dpi = dpiW
                }
                colorModel = props[kCGImagePropertyColorModel] as? String
                colorProfile = props[kCGImagePropertyProfileName] as? String

                // TIFF Dictionary
                if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                    cameraMake = (tiff[kCGImagePropertyTIFFMake] as? String)?.trimmingCharacters(in: .whitespaces)
                    cameraModel = (tiff[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespaces)
                    software = (tiff[kCGImagePropertyTIFFSoftware] as? String)?.trimmingCharacters(in: .whitespaces)
                    if let dt = tiff[kCGImagePropertyTIFFDateTime] as? String {
                        dateTimeOriginalStr = dt
                        dateTimeOriginal = exifDateFormatter.date(from: dt)
                    }
                }

                // EXIF Dictionary
                if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                    if let origStr = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
                        dateTimeOriginalStr = origStr
                        dateTimeOriginal = exifDateFormatter.date(from: origStr) ?? dateTimeOriginal
                    }
                    if let exp = exif[kCGImagePropertyExifExposureTime] as? Double {
                        exposureTime = exp
                    }
                    if let fn = exif[kCGImagePropertyExifFNumber] as? Double {
                        fNumber = fn
                    }
                    if let isoArr = exif[kCGImagePropertyExifISOSpeedRatings] as? [Int], let first = isoArr.first {
                        iso = first
                    } else if let isoVal = exif[kCGImagePropertyExifISOSpeedRatings] as? Int {
                        iso = isoVal
                    } else if let photoSens = exif["PhotographicSensitivity" as CFString] as? Int {
                        iso = photoSens
                    }
                    if let fl = exif[kCGImagePropertyExifFocalLength] as? Double {
                        focalLength = fl
                    }
                    if let fl35 = exif[kCGImagePropertyExifFocalLenIn35mmFilm] as? Int {
                        focalLength35mm = fl35
                    }
                    if let lm = exif[kCGImagePropertyExifLensModel] as? String {
                        lensModel = lm.trimmingCharacters(in: .whitespaces)
                    }
                    if let lMake = exif[kCGImagePropertyExifLensMake] as? String {
                        lensMake = lMake.trimmingCharacters(in: .whitespaces)
                    }
                    if let bias = exif[kCGImagePropertyExifExposureBiasValue] as? Double {
                        exposureBias = bias
                    }
                    if let prog = exif[kCGImagePropertyExifExposureProgram] as? Int {
                        exposureProgramStr = formatExposureProgram(prog)
                    }
                    if let meter = exif[kCGImagePropertyExifMeteringMode] as? Int {
                        meteringModeStr = formatMeteringMode(meter)
                    }
                    if let flsh = exif[kCGImagePropertyExifFlash] as? Int {
                        flashStr = formatFlash(flsh)
                    }
                    if let wb = exif[kCGImagePropertyExifWhiteBalance] as? Int {
                        whiteBalanceStr = formatWhiteBalance(wb)
                    }
                }

                // GPS Dictionary
                if let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any] {
                    if let lat = gps[kCGImagePropertyGPSLatitude] as? Double,
                       let lon = gps[kCGImagePropertyGPSLongitude] as? Double, abs(lat) <= 90, abs(lon) <= 180 {
                        let latRef = gps[kCGImagePropertyGPSLatitudeRef] as? String
                        let lonRef = gps[kCGImagePropertyGPSLongitudeRef] as? String
                        let signedLat = (latRef?.uppercased() == "S") ? -lat : lat
                        let signedLon = (lonRef?.uppercased() == "W") ? -lon : lon
                        latitude = signedLat
                        longitude = signedLon
                        gpsString = formatGPS(lat: lat, latRef: latRef, lon: lon, lonRef: lonRef)
                    }
                    if let alt = gps[kCGImagePropertyGPSAltitude] as? Double {
                        altitude = alt
                    }
                }
            }
        }

        // 3. Video-Eigenschaften ermitteln
        var vidDuration: Double? = set.videoDuration
        var vidDimStr: String?
        var vidFps: Float?
        var vidCodec: String?
        var vidAudioChannels: Int?

        let videoTargetURL = !withVideo ? nil : set.isVideo ? primaryURL : set.companionVideo
        if let videoTargetURL {
            let vData = readVideoDetails(url: videoTargetURL)
            if vidDuration == nil { vidDuration = vData.duration }
            vidDimStr = vData.dimensions
            vidFps = vData.frameRate
            vidCodec = vData.codec
            vidAudioChannels = vData.audioChannels

            // Falls es sich um ein reines Video handelt und Bildbreite/Höhe noch nicht gesetzt sind:
            if set.isVideo && (width == nil || height == nil), let dim = vData.dimensions {
                let parts = dim.components(separatedBy: " × ")
                if parts.count == 2 {
                    width = Int(parts[0])
                    height = Int(parts[1])
                }
            }
        }

        // Berechnete Formatierungen
        let mp: Double? = (width != nil && height != nil) ? Double(width!) * Double(height!) / 1_000_000.0 : nil
        let expTimeStr = exposureTime.map { formatExposureTime($0) }
        let fnStr = fNumber.map { formatFNumber($0) }
        let isoStr = iso.map { "ISO \($0)" }
        let flStr = (focalLength != nil || focalLength35mm != nil) ? formatFocalLength(actual: focalLength, kb: focalLength35mm) : nil
        let biasStr = exposureBias.map { formatExposureBias($0) }
        let durStr = vidDuration.map { VideoDetector.formatDuration($0) }
        let fpsStr = vidFps.map { String(format: "%.1f fps", $0) }

        let formattedDateOriginal: String?
        if let dateTimeOriginal {
            formattedDateOriginal = displayDateFormatter.string(from: dateTimeOriginal)
        } else {
            formattedDateOriginal = dateTimeOriginalStr
        }

        return MediaMetadata(
            primaryURL: primaryURL,
            fileName: primaryURL.lastPathComponent,
            fullPath: primaryURL.path,
            directoryPath: set.dir.path,
            fileSize: set.primarySize,
            totalSetSize: set.totalSize,
            typeLabel: set.typeLabel,
            creationDate: creationDate,
            modificationDate: modDate,
            filesInSet: items,
            rating: set.rating,
            pixelWidth: width,
            pixelHeight: height,
            megapixels: mp,
            dpi: dpi,
            colorProfile: colorProfile,
            colorModel: colorModel,
            cameraMake: cameraMake,
            cameraModel: cameraModel,
            lensModel: lensModel,
            lensMake: lensMake,
            software: software,
            dateTimeOriginal: dateTimeOriginal,
            dateTimeOriginalString: formattedDateOriginal,
            exposureTime: exposureTime,
            exposureTimeString: expTimeStr,
            fNumber: fNumber,
            fNumberString: fnStr,
            iso: iso,
            isoString: isoStr,
            focalLength: focalLength,
            focalLength35mm: focalLength35mm,
            focalLengthString: flStr,
            exposureBias: exposureBias,
            exposureBiasString: biasStr,
            exposureProgram: exposureProgramStr,
            meteringMode: meteringModeStr,
            flash: flashStr,
            whiteBalance: whiteBalanceStr,
            latitude: latitude,
            longitude: longitude,
            altitude: altitude,
            gpsString: gpsString,
            isVideo: set.isVideo,
            isLivePhoto: set.isLivePhoto,
            hasCompanionVideo: set.hasCompanionVideo,
            videoDuration: vidDuration,
            videoDurationString: durStr,
            videoDimensions: vidDimStr,
            videoFrameRate: vidFps,
            videoFrameRateString: fpsStr,
            videoCodec: vidCodec,
            audioChannels: vidAudioChannels,
            isScreenshot: ScreenshotDetector.isScreenshot(primaryURL, source: source),
            isSnoopyDetected: snoopyDetected
        )
    }

    /// Angaben zum Begleitvideo nachtragen
    static func addVideo(_ url: URL, to m: inout MediaMetadata) {
        let v = readVideoDetails(url: url)
        if m.videoDuration == nil { m.videoDuration = v.duration }
        m.videoDurationString = m.videoDuration.map { VideoDetector.formatDuration($0) }
        m.videoDimensions = v.dimensions
        m.videoFrameRate = v.frameRate
        m.videoFrameRateString = v.frameRate.map { String(format: "%.1f fps", $0) }
        m.videoCodec = v.codec
        m.audioChannels = v.audioChannels
    }

    static func readVideoDetails(url: URL) -> (duration: Double?, dimensions: String?, frameRate: Float?, codec: String?, audioChannels: Int?) {
        // AVFoundation liest prozessweit nacheinander und auf dem NAS sehr langsam - nur, wenn es nicht anders geht
        if let d = VideoDetector.details(url) {
            return (d.duration, "\(d.width) × \(d.height)", d.frameRate, fourCCToCodecName(d.codec), d.audioTracks == 0 ? nil : d.audioTracks)
        }
        return readWithAVFoundation(url: url)
    }

    static func readWithAVFoundation(url: URL) -> (duration: Double?, dimensions: String?, frameRate: Float?, codec: String?, audioChannels: Int?) {
        let asset: SynchronousAsset = AVURLAsset(url: url)
        let dur = CMTimeGetSeconds(asset.duration)
        var dimStr: String?
        var fps: Float?
        var codecStr: String?

        if let vTrack: SynchronousTrack = asset.tracks(withMediaType: .video).first {
            let size = vTrack.naturalSize.applying(vTrack.preferredTransform)
            if let w = Int(whole: abs(size.width).rounded()), let h = Int(whole: abs(size.height).rounded()), w > 0, h > 0 {
                dimStr = "\(w) × \(h)"
            }
            if vTrack.nominalFrameRate > 0 {
                fps = vTrack.nominalFrameRate
            }

            let descs = vTrack.formatDescriptions as? [CMFormatDescription]
            if let first = descs?.first {
                let subType = CMFormatDescriptionGetMediaSubType(first)
                codecStr = fourCCToCodecName(subType)
            }
        }

        let aTracks = asset.tracks(withMediaType: .audio)
        let audioCh = aTracks.isEmpty ? nil : aTracks.count

        return (dur.isFinite ? dur : nil, dimStr, fps, codecStr, audioCh)
    }

    private static func fourCCToCodecName(_ code: FourCharCode) -> String {
        // In einer fremden Datei kann hier alles stehen: nur druckbare Zeichen übernehmen
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> UInt32($0)) }.filter { (0x20..<0x7F).contains($0) }
        let s = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        switch s.lowercased() {
        case "hvc1", "hev1": return "HEVC (H.265)"
        case "avc1": return "H.264 (AVC)"
        case "apcn": return "Apple ProRes 422 Standard"
        case "apch": return "Apple ProRes 422 HQ"
        case "apcs": return "Apple ProRes 422 LT"
        case "apco": return "Apple ProRes 422 Proxy"
        case "ap4h": return "Apple ProRes 4444"
        case "ap4x": return "Apple ProRes 4444 XQ"
        default: return s.isEmpty ? "Video" : s.uppercased()
        }
    }

    public static func formatExposureTime(_ seconds: Double) -> String {
        guard seconds > 0 else { return "-" }
        if seconds >= 1.0 {
            if seconds.truncatingRemainder(dividingBy: 1.0) == 0, let whole = Int(whole: seconds) {
                return "\(whole) s"
            } else {
                return String(format: "%.1f s", seconds)
            }
        } else {
            if let denominator = Int(whole: round(1.0 / seconds)), denominator > 1 {
                return "1/\(denominator) s"
            } else {
                return String(format: "%.2f s", seconds)
            }
        }
    }

    public static func formatFNumber(_ f: Double) -> String {
        guard f > 0 else { return "-" }
        if f.truncatingRemainder(dividingBy: 1.0) == 0, let whole = Int(whole: f) {
            return "f/\(whole)"
        } else {
            return String(format: "f/%.1f", f)
        }
    }

    public static func formatExposureBias(_ bias: Double) -> String {
        if abs(bias) < 0.05 {
            return "0.0 EV"
        } else if bias > 0 {
            return String(format: "+%.1f EV", bias)
        } else {
            return String(format: "%.1f EV", bias)
        }
    }

    public static func formatFocalLength(actual: Double?, kb: Int?) -> String {
        var parts: [String] = []
        if let actual, actual > 0 {
            if actual.truncatingRemainder(dividingBy: 1.0) == 0, let whole = Int(whole: actual) {
                parts.append("\(whole) mm")
            } else {
                parts.append(String(format: "%.1f mm", actual))
            }
        }
        if let kb, kb > 0 {
            if parts.isEmpty {
                parts.append(String(localized: "\(kb) mm (KB)"))
            } else if Double(kb) != actual {
                parts.append(String(localized: "(KB: \(kb) mm)"))
            }
        }
        return parts.joined(separator: " ")
    }

    public static func formatExposureProgram(_ code: Int) -> String {
        switch code {
        case 1: return String(localized: "Manuell (M)")
        case 2: return String(localized: "Programmautomatik (P)")
        case 3: return String(localized: "Zeitautomatik (A/Av)")
        case 4: return String(localized: "Blendenautomatik (S/Tv)")
        case 5: return String(localized: "Kreativprogramm (Tiefenschärfe)")
        case 6: return String(localized: "Aktion (schnelle Verschlusszeit)")
        case 7: return String(localized: "Porträt-Modus")
        case 8: return String(localized: "Landschafts-Modus")
        default: return String(localized: "Standard (\(code))")
        }
    }

    public static func formatMeteringMode(_ code: Int) -> String {
        switch code {
        case 1: return String(localized: "Durchschnitt")
        case 2: return String(localized: "Mittenbetont")
        case 3: return String(localized: "Spot")
        case 4: return String(localized: "Mehrfach-Spot")
        case 5: return String(localized: "Mehrfeld / Matrix")
        case 6: return String(localized: "Teilintegral")
        default: return String(localized: "Standard (\(code))")
        }
    }

    public static func formatFlash(_ code: Int) -> String {
        (code & 1) != 0 ? String(localized: "Ausgelöst") : String(localized: "Nicht ausgelöst")
    }

    public static func formatWhiteBalance(_ code: Int) -> String {
        switch code {
        case 0: return String(localized: "Automatisch")
        case 1: return String(localized: "Manuell")
        default: return String(localized: "Standard (\(code))")
        }
    }

    public static func formatGPS(lat: Double, latRef: String?, lon: Double, lonRef: String?) -> String {
        func degMinSec(_ val: Double) -> (deg: Int, min: Int, sec: Double) {
            let absVal = abs(val)
            let deg = Int(whole: absVal) ?? 0
            let minPart = (absVal - Double(deg)) * 60.0
            let min = Int(whole: minPart) ?? 0
            let sec = (minPart - Double(min)) * 60.0
            return (deg, min, sec)
        }
        let (dLat, mLat, sLat) = degMinSec(lat)
        let (dLon, mLon, sLon) = degMinSec(lon)
        let refLat = latRef ?? (lat >= 0 ? "N" : "S")
        let refLon = lonRef ?? (lon >= 0 ? "E" : "W")
        return String(format: "%d° %02d' %04.1f\" %@, %d° %02d' %04.1f\" %@", dLat, mLat, sLat, refLat, dLon, mLon, sLon, refLon)
    }
}

import CryptoKit
import Foundation
import ImageIO

/// Byte-Vergleich zweier Dateien: erst Größe, dann Schnell-Hash (Größe + erstes und letztes MiB),
/// erst wenn der passt, SHA-256 über die ganze Datei (gestreamt, abbrechbar).
public enum FileIdentity {
    static let chunk = 1 << 20

    public static func size(_ url: URL) -> Int64? {
        // Nicht `attributesOfItem`: das liest auch alle erweiterten Attribute, auf dem NAS weitere Anfragen je Datei
        var st = stat()
        return lstat(url.path, &st) == 0 ? Int64(st.st_size) : nil
    }

    /// SHA-256 über Größe, erstes und letztes MiB - gleich heißt nur "vermutlich identisch"
    public static func quickHash(_ url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        let size = try h.seekToEnd()
        try h.seek(toOffset: 0)
        var hasher = SHA256()
        withUnsafeBytes(of: size.littleEndian) { hasher.update(bufferPointer: $0) }
        hasher.update(data: try h.read(upToCount: chunk) ?? Data())
        if size > UInt64(chunk) {
            try h.seek(toOffset: size - UInt64(min(UInt64(chunk), size)))
            hasher.update(data: try h.read(upToCount: chunk) ?? Data())
        }
        return hex(hasher.finalize())
    }

    /// SHA-256 der ersten 64 KB (Kamera, Aufnahmezeit, Bildanfang): billige Vorprüfung unter gleich großen Dateien
    static func headHash(_ url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        return hex(SHA256.hash(data: try h.read(upToCount: 64 << 10) ?? Data()))
    }

    /// Stichproben aus der Mitte (je 1 MiB bei ¼, ½ und ¾), die der Schnell-Hash nicht liest; "" bei kleinen Dateien,
    /// die er schon ganz kennt
    static func middleHash(_ url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        let size = try h.seekToEnd()
        guard size > 2 * UInt64(chunk) else { return "" }
        var hasher = SHA256()
        for part in 1...3 {
            try h.seek(toOffset: size / 4 * UInt64(part))
            hasher.update(data: try h.read(upToCount: chunk) ?? Data())
        }
        return hex(hasher.finalize())
    }

    /// SHA-256 der ganzen Datei; `progress` bekommt die bisher gelesenen Bytes.
    /// Wirft `CancellationError`, wenn die umgebende Task abgebrochen wurde.
    public static func fullHash(_ url: URL, progress: ((Int64) -> Void)? = nil) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SHA256()
        var done: Int64 = 0
        while true {
            try Task.checkCancellation()
            let data = try autoreleasepool { try h.read(upToCount: 4 * chunk) } ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
            done += Int64(data.count)
            progress?(done)
        }
        return hex(hasher.finalize())
    }

    /// true = Byte für Byte gleich. `progress` 0…1 nur für den vollständigen Vergleich.
    public static func identical(_ a: URL, _ b: URL, progress: ((Double) -> Void)? = nil) throws -> Bool {
        guard let sa = size(a), let sb = size(b), sa == sb else { return false }
        guard try quickHash(a) == quickHash(b) else { return false }
        let total = Double(max(sa, 1)) * 2
        let ha = try fullHash(a) { progress?(Double($0) / total) }
        let hb = try fullHash(b) { progress?((Double(sa) + Double($0)) / total) }
        return ha == hb
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// Aufnahmedaten einer Bilddatei (ImageIO, ohne das Bild zu dekodieren)
public struct ImageInfo: Hashable, Sendable {
    public var width: Int?
    public var height: Int?
    /// EXIF DateTimeOriginal ("2024:05:01 10:11:12"), sonst TIFF DateTime
    public var captureDate: String?
    public var camera: String?

    public init(width: Int? = nil, height: Int? = nil, captureDate: String? = nil, camera: String? = nil) {
        self.width = width
        self.height = height
        self.captureDate = captureDate
        self.camera = camera
    }

    /// Breite × Höhe in Pixeln, bei hochkant gespeicherter Ausrichtung (EXIF 5–8) getauscht
    public static func read(_ url: URL) -> ImageInfo {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return ImageInfo() }
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        var w = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue
        var h = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        if let o = (p[kCGImagePropertyOrientation] as? NSNumber)?.intValue, o >= 5 { swap(&w, &h) }
        let date = exif?[kCGImagePropertyExifDateTimeOriginal] as? String ?? tiff?[kCGImagePropertyTIFFDateTime] as? String
        let model = (tiff?[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespaces)
        return ImageInfo(width: w, height: h, captureDate: date, camera: model)
    }
}

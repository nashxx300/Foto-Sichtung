import CoreGraphics
import Foundation
import ImageIO

/// Verkleinertes Abbild eines Fotos, mit dem sich „dasselbe Foto in anderer Qualität“ erkennen lässt: unabhängig von
/// Auflösung, Komprimierung, Format und Dateiname. Bewusst streng - lieber ein Paar übersehen als zwei verschiedene
/// Fotos (Serienbilder!) für dasselbe halten.
public struct ImagePrint: Sendable {
    /// Kantenlänge des Graubilds und des Farbbilds
    static let side = 128
    static let colorSide = 16
    private static let canvas = 256
    /// Kleinere Bilder (Symbole, Vorschauen) zeigen zu wenig, um sicher zu sein
    static let minEdge = 200

    public let width: Int
    public let height: Int
    public let captureDate: String?
    public let camera: String?
    let subsec: String?
    let stamp: FolderComparison.Stamp
    let luma: [UInt8]
    let color: [UInt8]
    /// Helligkeit in 8×8 Feldern für die schnelle Vorauswahl
    let coarse: [Double]
    let mean: Double
    /// Streuung der Helligkeit: fast einfarbige Bilder sehen alle gleich aus
    let contrast: Double

    public var pixels: Int { Int.product(width, height) }

    /// Liest das Bild (verkleinert, mit angewandter Ausrichtung, Farben nach sRGB). nil = nicht lesbar, zu klein,
    /// fast einfarbig oder nur in der Cloud (Lesen würde es herunterladen).
    public init?(_ url: URL) {
        guard !CloudStorage.isPlaceholder(url), let stamp = FolderComparison.Stamp(url.path),
              let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              // Animationen und mehrseitige Dateien: das erste Bild sagt nichts über den Rest. HEIC darf mehrere haben.
              CGImageSourceGetCount(src) == 1 || ["heic", "heif", "avif"].contains(url.pathExtension.lowercased()),
              let p = CGImageSourceCopyPropertiesAtIndex(src, CGImageSourceGetPrimaryImageIndex(src), nil) as? [CFString: Any],
              var w = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              var h = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, min(w, h) >= Self.minEdge else { return nil }
        // Nie die eingebettete Vorschau: Sie kann von vor einer Bearbeitung stammen
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: Self.canvas * 2]
        let n = Self.canvas
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, CGImageSourceGetPrimaryImageIndex(src), opts as CFDictionary),
              let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: n, height: n))
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        guard let data = ctx.data else { return nil }
        let px = data.bindMemory(to: UInt8.self, capacity: n * n * 4)

        func average(_ side: Int, _ value: (Int) -> Double) -> [Double] {
            let f = n / side
            var out = [Double](repeating: 0, count: side * side)
            for y in 0..<n { for x in 0..<n { out[(y / f) * side + x / f] += value((y * n + x) * 4) } }
            return out.map { $0 / Double(f * f) }
        }
        let gray = average(Self.side) { 0.299 * Double(px[$0]) + 0.587 * Double(px[$0 + 1]) + 0.114 * Double(px[$0 + 2]) }
        luma = gray.map { UInt8($0.rounded()) }
        color = (0..<3).flatMap { c in average(Self.colorSide) { Double(px[$0 + c]) }.map { UInt8($0.rounded()) } }
        coarse = average(8) { 0.299 * Double(px[$0]) + 0.587 * Double(px[$0 + 1]) + 0.114 * Double(px[$0 + 2]) }
        let m = gray.reduce(0, +) / Double(gray.count)
        mean = m
        contrast = (gray.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(gray.count)).squareRoot()

        if let o = (p[kCGImagePropertyOrientation] as? NSNumber)?.intValue, o >= 5 { swap(&w, &h) }
        width = w
        height = h
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        captureDate = exif?[kCGImagePropertyExifDateTimeOriginal] as? String
        subsec = (exif?[kCGImagePropertyExifSubsecTimeOriginal] as? String)?.trimmingCharacters(in: .whitespaces)
        camera = (tiff?[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespaces)
        self.stamp = stamp
    }

    /// Wie stark zwei Bilder voneinander abweichen
    struct Difference {
        /// Mittlere Abweichung der Helligkeit (0…255)
        var mean = 0.0
        /// Größte mittlere Abweichung in einem 8×8-Feld: findet, was sich nur an einer Stelle bewegt hat
        var block = 0.0
        /// Schwächste Übereinstimmung der Struktur in einem Feld mit Zeichnung (1 = gleich)
        var structure = 1.0
        /// Größte Abweichung einer Farbe (Schwarzweiß-Fassung, Filter)
        var color = 0.0

        /// Grenzen an Systemfotos und Videobildern gemessen: Verkleinern und Komprimieren bleibt darunter (Struktur meist
        /// ab 0,9), Serienbilder im Abstand von 0,3 s, Zuschnitte ab 1 %, Filter und Schwarzweiß liegen fast immer darüber.
        var isSamePhoto: Bool { mean <= 4 && block <= 13 && structure >= 0.87 && color <= 14 }
    }

    /// Fast einfarbige Bilder (Deckel auf dem Objektiv, leere Seite) lassen sich nicht unterscheiden
    var isDistinctive: Bool { contrast >= 6 }

    /// Aufnahmedaten sagen: zwei verschiedene Auslösungen. Fehlen sie auf einer Seite (WhatsApp entfernt sie), ist das offen.
    func isOtherShot(than o: ImagePrint) -> Bool {
        func differ(_ a: String?, _ b: String?) -> Bool {
            guard let a, let b, !a.isEmpty, !b.isEmpty else { return false }
            return a != b
        }
        return differ(captureDate, o.captureDate) || differ(camera, o.camera)
            // „05“ und „050“ sind dieselben Sekundenbruchteile
            || differ(subsec.map(Self.trimZeros), o.subsec.map(Self.trimZeros))
    }

    private static func trimZeros(_ s: String) -> String {
        var s = s
        while s.count > 1, s.hasSuffix("0") { s.removeLast() }
        return s
    }

    /// Billige Vorauswahl vor `difference`
    func couldMatch(_ o: ImagePrint) -> Bool {
        let ratio = Double(width * o.height) / Double(max(o.width * height, 1))
        guard ratio > 0.985, ratio < 1.015, abs(mean - o.mean) <= 4 else { return false }
        for i in coarse.indices where abs(coarse[i] - o.coarse[i]) > 10 { return false }
        return true
    }

    func difference(to o: ImagePrint) -> Difference {
        var d = Difference()
        let n = Self.side, b = 8
        var total = 0.0
        for by in 0..<(n / b) {
            for bx in 0..<(n / b) {
                var abs = 0.0, sa = 0.0, sb = 0.0, saa = 0.0, sbb = 0.0, sab = 0.0
                for y in by * b..<(by + 1) * b {
                    for x in bx * b..<(bx + 1) * b {
                        let p = Double(luma[y * n + x]), q = Double(o.luma[y * n + x])
                        abs += Swift.abs(p - q)
                        sa += p; sb += q; saa += p * p; sbb += q * q; sab += p * q
                    }
                }
                total += abs
                let c = Double(b * b)
                d.block = max(d.block, abs / c)
                let va = saa / c - sa * sa / c / c, vb = sbb / c - sb * sb / c / c
                // Glatte Flächen haben keine Struktur, dort zählt nur die Helligkeit
                if max(va, vb) > 36 {
                    let cov = sab / c - sa * sb / c / c
                    d.structure = min(d.structure, cov / max((va * vb).squareRoot(), 1))
                }
            }
        }
        d.mean = total / Double(n * n)
        for i in color.indices { d.color = max(d.color, Swift.abs(Double(color[i]) - Double(o.color[i]))) }
        return d
    }
}

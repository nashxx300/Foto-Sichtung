import CoreGraphics
import Foundation

/// Einzelbilder für ein Panorama: Die Kamera schwenkt zwischen den Fotos gleichmäßig in eine Richtung, benachbarte Fotos
/// zeigen am Rand dasselbe. Grenzwerte gemessen an 50 Serien, aus denen ein Panorama entstanden ist, und 340 anderen.
public enum PanShots {
    /// So viele Fotos vom Anfang der Serie reichen
    public static let sample = 6
    /// Schnellere Serien schwenkt niemand von Hand für ein Panorama
    public static let minStep = 0.4
    private static let edge = 96

    /// Verschiebung von einem Foto zum nächsten, als Anteil von Breite und Höhe. `match`: wie gut das Gemeinsame dann übereinstimmt
    struct Shift { var x: Double, y: Double, match: Float, unmoved: Float }

    public static func isPanorama(_ images: [CGImage]) -> Bool {
        let g = images.prefix(sample).compactMap(Gray.init)
        guard g.count >= BurstSeries.minShots else { return false }
        return isPanorama(zip(g, g.dropFirst()).map(shift))
    }

    /// Schon die ersten drei Fotos schließen ein Panorama aus: Mit zwei Fehlschritten reicht es bei höchstens `sample` Fotos nie
    static func isRuledOut(_ images: [CGImage]) -> Bool {
        let g = images.prefix(3).compactMap(Gray.init)
        return g.count == 3 && zip(g, g.dropFirst()).allSatisfy { direction(shift($0, $1)) == nil }
    }

    static func isPanorama(_ shifts: [Shift]) -> Bool {
        let steps = shifts.map(direction)
        guard let main = Dictionary(grouping: steps.compactMap { $0 }, by: { $0 }).max(by: { $0.value.count < $1.value.count }) else { return false }
        let hits = main.value.count
        // Zwei Schritte in Folge und die deutliche Mehrheit
        return zip(steps, steps.dropFirst()).contains { $0 == main.key && $1 == main.key } && hits * 3 >= steps.count * 2
    }

    private enum Direction { case left, right, up, down }

    private static func direction(_ s: Shift) -> Direction? {
        let across = abs(s.x) >= abs(s.y), far = max(abs(s.x), abs(s.y)), off = min(abs(s.x), abs(s.y))
        guard far >= 0.13, far <= 0.84, off <= max(0.06, far * 0.28), s.match >= 0.65, s.match > s.unmoved + 0.005 else { return nil }
        return across ? (s.x > 0 ? .right : .left) : (s.y > 0 ? .down : .up)
    }

    struct Gray {
        let w: Int, h: Int
        let p: [Float]

        init?(_ image: CGImage) {
            let f = Double(PanShots.edge) / Double(max(image.width, image.height))
            let w = max(Int(Double(image.width) * f), 8), h = max(Int(Double(image.height) * f), 8)
            var b = [UInt8](repeating: 0, count: w * h)
            let ok = b.withUnsafeMutableBytes { buf -> Bool in
                guard let c = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                c.interpolationQuality = .high
                c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            guard ok else { return nil }
            (self.w, self.h, p) = (w, h, b.map(Float.init))
        }
    }

    static func shift(_ a: Gray, _ b: Gray) -> Shift {
        // Hoch und quer gemischt: kein Panorama
        guard a.w == b.w, a.h == b.h else { return Shift(x: 0, y: 0, match: -1, unmoved: 0) }
        var best = (x: 0, y: 0, match: Float(-1))
        func check(_ x: Int, _ y: Int) {
            let m = match(a, b, x, y)
            if m > best.match { best = (x, y, m) }
        }
        let mx = a.w * 85 / 100, my = a.h * 85 / 100
        for y in stride(from: -my, through: my, by: 2) {
            // Weit nur in eine Richtung zugleich, sonst bleibt zu wenig Gemeinsames
            for x in stride(from: -mx, through: mx, by: 2) where abs(y) <= a.h / 5 || abs(x) <= a.w / 5 { check(x, y) }
        }
        let rough = best
        for y in rough.y - 1...rough.y + 1 { for x in rough.x - 1...rough.x + 1 { check(x, y) } }
        return Shift(x: Double(best.x) / Double(a.w), y: Double(best.y) / Double(a.h), match: best.match, unmoved: match(a, b, 0, 0))
    }

    /// Korrelation des gemeinsamen Teils, wenn `b` um (dx, dy) verschoben auf `a` liegt
    private static func match(_ a: Gray, _ b: Gray, _ dx: Int, _ dy: Int) -> Float {
        let x0 = max(0, dx), x1 = min(a.w, b.w + dx), y0 = max(0, dy), y1 = min(a.h, b.h + dy)
        guard x1 - x0 >= 8, y1 - y0 >= 8 else { return -1 }
        let n = Float((x1 - x0) * (y1 - y0))
        var sa: Float = 0, sb: Float = 0, saa: Float = 0, sbb: Float = 0, sab: Float = 0
        a.p.withUnsafeBufferPointer { pa in
            b.p.withUnsafeBufferPointer { pb in
                for y in y0..<y1 {
                    let ra = y * a.w, rb = (y - dy) * b.w - dx
                    for x in x0..<x1 {
                        let u = pa[ra + x], v = pb[rb + x]
                        sa += u; sb += v; saa += u * u; sbb += v * v; sab += u * v
                    }
                }
            }
        }
        let va = saa - sa * sa / n, vb = sbb - sb * sb / n
        // Fast einfarbig (Himmel): sagt nichts
        return va < n * 4 || vb < n * 4 ? 0 : (sab - sa * sb / n) / (va * vb).squareRoot()
    }
}

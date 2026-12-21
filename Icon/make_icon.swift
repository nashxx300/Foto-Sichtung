// Zeichnet das App-Icon (1024×1024 PNG) mit CoreGraphics – reproduzierbar, ohne Grafikprogramm.
// Aufruf über make_icon.sh, das daraus AppIcon.icns erzeugt.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func linear(_ colors: [CGColor], from: CGPoint, to: CGPoint, in path: CGPath) {
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colors as CFArray, locations: nil)!
    ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

// Grundfläche im macOS-Raster: 824 pt Kachel mit 100 pt Rand
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: rgb(0x000000, 0.35))
ctx.addPath(tilePath)
ctx.setFillColor(rgb(0x2B2370))
ctx.fillPath()
ctx.restoreGState()
linear([rgb(0x5546E0), rgb(0x332C9A), rgb(0x0F7288)], from: CGPoint(x: 100, y: 924), to: CGPoint(x: 924, y: 100), in: tilePath)

/// Fünfzackiger Stern mit leicht runden Spitzen
func star(center: CGPoint, outer: CGFloat, color: CGColor) {
    let p = CGMutablePath()
    for i in 0..<10 {
        let r = i % 2 == 0 ? outer : outer * 0.46
        let a = CGFloat(i) * .pi / 5
        let pt = CGPoint(x: center.x + r * sin(a), y: center.y - r * cos(a))
        i == 0 ? p.move(to: pt) : p.addLine(to: pt)
    }
    p.closeSubpath()
    ctx.addPath(p)
    ctx.setFillColor(color)
    ctx.setStrokeColor(color)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(outer * 0.2)
    ctx.drawPath(using: .fillStroke)
}

func polygon(_ points: [(CGFloat, CGFloat)], _ color: CGColor) {
    ctx.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
    ctx.closePath()
    ctx.setFillColor(color)
    ctx.fillPath()
}

// Motiv: Fotostapel, der Stern (Bewertung) ist die Sonne. Ab hier Ursprung in der Kartenmitte, y nach unten.
ctx.translateBy(x: 512, y: 493)
ctx.scaleBy(x: 1.93, y: -1.93)

// Zwei Karten dahinter, nur oben zu sehen
for (dy, scale, alpha) in [(-44, 0.84, 0.28), (-24, 0.92, 0.5)] as [(CGFloat, CGFloat, CGFloat)] {
    let r = CGRect(x: -160 * scale, y: dy - 128 * scale, width: 320 * scale, height: 256 * scale)
    ctx.addPath(CGPath(roundedRect: r, cornerWidth: 30 * scale, cornerHeight: 30 * scale, transform: nil))
    ctx.setFillColor(rgb(0xFFFFFF, alpha))
    ctx.fillPath()
}

// Vorderes Foto mit weißem Rand
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 26, color: rgb(0x000000, 0.3))
ctx.addPath(CGPath(roundedRect: CGRect(x: -160, y: -118, width: 320, height: 256), cornerWidth: 30, cornerHeight: 30, transform: nil))
ctx.setFillColor(rgb(0xFFFFFF))
ctx.fillPath()
ctx.restoreGState()

let photo = CGPath(roundedRect: CGRect(x: -140, y: -98, width: 280, height: 216), cornerWidth: 16, cornerHeight: 16, transform: nil)
linear([rgb(0x9A55E0), rgb(0xFF6F7D), rgb(0xFFB65E)], from: CGPoint(x: 0, y: -98), to: CGPoint(x: 0, y: 118), in: photo)
ctx.saveGState()
ctx.addPath(photo)
ctx.clip()
polygon([(-140, 60), (-62, -22), (10, 56), (70, 22), (140, 74), (140, 120), (-140, 120)], rgb(0x7C3C92))
polygon([(-140, 96), (-88, 48), (-36, 92), (34, 30), (140, 112), (140, 120), (-140, 120)], rgb(0x35205E))
star(center: CGPoint(x: 56, y: -34), outer: 50, color: rgb(0xFFF0B8))
ctx.restoreGState()

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
CGImageDestinationFinalize(dest)

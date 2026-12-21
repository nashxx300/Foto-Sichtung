// Logo mit Schriftzug für die Anleitung: App-Symbol und Name, durchsichtiger Hintergrund.
// Aufruf über make_icon.sh: make_logo.swift AppIcon.png ZIEL.png hell|dunkel
import AppKit

let args = CommandLine.arguments
let icon = NSImage(contentsOfFile: args[1])!
let ink = args[3] == "dunkel" ? NSColor.white : NSColor(srgbRed: 0.17, green: 0.14, blue: 0.44, alpha: 1)
let accent = NSColor(srgbRed: 1, green: 0.44, blue: 0.49, alpha: 1)

let font = NSFont(name: "HelveticaNeue-Bold", size: 132)!
let text = NSMutableAttributedString(string: "Foto-Sichtung", attributes: [.font: font, .foregroundColor: ink, .kern: -3])
text.addAttribute(.foregroundColor, value: accent, range: NSRange(location: 4, length: 1))

let h = 260, gap = 36
let w = h + gap + Int(text.size().width.rounded(.up)) + 12
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSGraphicsContext.current!.imageInterpolation = .high
// Rand des macOS-Rasters (100 von 1024) abschneiden, etwas Platz für den Schatten lassen
icon.draw(in: NSRect(x: 0, y: 0, width: h, height: h),
          from: NSRect(x: icon.size.width * 0.07, y: icon.size.height * 0.07, width: icon.size.width * 0.86, height: icon.size.height * 0.86),
          operation: .sourceOver, fraction: 1)
// Großbuchstaben senkrecht mittig zum Symbol
text.draw(at: NSPoint(x: CGFloat(h + gap), y: (CGFloat(h) - font.capHeight) / 2 + font.descender))
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))

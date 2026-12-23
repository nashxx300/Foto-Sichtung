import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import FotoSichtungCore

/// Gezeichnete „Fotos“ in einem Temp-Ordner, gleicher Startwert = gleiches Motiv
private final class Shots {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FotoSichtungTests-\(UUID().uuidString)").resolvingSymlinksInPath()
    deinit { try? FileManager.default.removeItem(at: dir) }

    static func canvas(_ w: Int, _ h: Int, _ body: (CGContext) -> Void) -> CGImage {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.interpolationQuality = .high
        body(c)
        return c.makeImage()!
    }

    /// `moved`: ein Teil des Motivs ist weitergewandert (Serienbild)
    static func scene(_ seed: UInt64, w: Int = 1600, h: Int = 1200, moved: Double = 0) -> CGImage {
        canvas(w, h) { c in
            var r = seed &* 0x9E37_79B9_7F4A_7C15 | 1
            func next() -> Double { r ^= r << 13; r ^= r >> 7; r ^= r << 17; return Double(r % 10_000) / 10_000 }
            c.setFillColor(CGColor(srgbRed: 0.5, green: 0.6, blue: 0.7, alpha: 1))
            c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            for i in 0..<120 {
                c.setFillColor(CGColor(srgbRed: next(), green: next(), blue: next(), alpha: 1))
                let s = (0.03 + next() * 0.12) * Double(w)
                let x = next() * Double(w) - s / 2 + (i % 10 == 0 ? moved * Double(w) : 0)
                c.fillEllipse(in: CGRect(x: x, y: next() * Double(h) - s / 2, width: s, height: s * 0.8))
            }
        }
    }

    static func scaled(_ cg: CGImage, _ w: Int) -> CGImage {
        let h = cg.height * w / cg.width
        return canvas(w, h) { $0.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h)) }
    }

    @discardableResult
    func save(_ cg: CGImage, _ rel: String, q: Double = 0.9, date: String? = nil, subsec: String? = nil) throws -> URL {
        let u = dir.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        let type: UTType = ["heic": .heic, "png": .png][u.pathExtension.lowercased()] ?? .jpeg
        let d = try #require(CGImageDestinationCreateWithURL(u as CFURL, type.identifier as CFString, 1, nil))
        var p: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: q]
        if let date {
            var exif: [CFString: Any] = [kCGImagePropertyExifDateTimeOriginal: date]
            exif[kCGImagePropertyExifSubsecTimeOriginal] = subsec
            p[kCGImagePropertyExifDictionary] = exif
            p[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFModel: "iPhone 15"]
        }
        CGImageDestinationAddImage(d, cg, p as CFDictionary)
        #expect(CGImageDestinationFinalize(d))
        return u
    }

    func find(skip: Set<String> = []) async throws -> QualityGroups {
        try await QualityGroups.find(in: Scanner.scan(root: dir, recursive: true), skip: skip) { _ in }
    }
}

private func names(_ g: QualityGroups) -> [[String]] {
    g.groups.map { $0.members.map { ($0 as NSString).lastPathComponent } }.sorted { $0[0] < $1[0] }
}
private func id(_ g: QualityGroups, _ name: String) -> String { g.sets.keys.first { $0.hasSuffix("/" + name) } ?? "-" }

@Test func qualityFindsSmallerCompressedAndOtherFormat() async throws {
    let s = Shots()
    let a = Shots.scene(1)
    try s.save(a, "IMG_1.heic", date: "2025:05:01 10:00:00")
    try s.save(a, "Export/urlaub.jpg", q: 0.9, date: "2025:05:01 10:00:00")
    try s.save(Shots.scaled(a, 800), "WhatsApp/IMG-WA0001.jpg", q: 0.4)
    try s.save(a, "Mail/klein.jpg", q: 0.3)
    try s.save(Shots.scene(2), "IMG_2.heic", date: "2025:05:01 10:05:00")
    let g = try await s.find()
    #expect(names(g).count == 1)
    let members = try #require(names(g).first)
    // Gleich viele Bildpunkte: das HEIC mit Aufnahmedaten ist das Original, obwohl das JPG größer ist
    #expect(members.first == "IMG_1.heic")
    #expect(members.last == "IMG-WA0001.jpg")
    #expect(Set(members) == ["IMG_1.heic", "urlaub.jpg", "klein.jpg", "IMG-WA0001.jpg"])
    let group = try #require(g.groups.first)
    #expect(g.keeper(group)?.displayName == "IMG_1.heic")
    #expect(g.suggested(group).count == 3)
    #expect(g.difference(id(g, "IMG-WA0001.jpg"), to: id(g, "IMG_1.heic")) == "nur 25 % der Bildpunkte")
    #expect(g.difference(id(g, "urlaub.jpg"), to: id(g, "IMG_1.heic")) == "anderes Format (JPG)")
    #expect(g.blocker(id(g, "IMG_1.heic")) == "bleibt als beste Fassung")
}

@Test func qualityKeepsBurstsEditsAndCropsApart() async throws {
    let s = Shots()
    let a = Shots.scene(3)
    let full = CGRect(x: 0, y: 0, width: a.width, height: a.height)
    try s.save(a, "a.jpg")
    try s.save(Shots.scene(3, moved: 0.02), "serie.jpg")
    try s.save(Shots.canvas(a.width, a.height) { $0.draw(a, in: full.insetBy(dx: -40, dy: -30)) }, "zuschnitt.jpg")
    try s.save(Shots.canvas(a.width, a.height) { c in
        c.draw(a, in: full); c.setBlendMode(.saturation); c.setFillColor(CGColor(gray: 0.5, alpha: 1)); c.fill(full)
    }, "schwarzweiss.jpg")
    try s.save(Shots.canvas(a.width, a.height) { c in
        c.draw(a, in: full); c.setFillColor(CGColor(gray: 1, alpha: 0.15)); c.fill(full)
    }, "heller.jpg")
    try s.save(Shots.canvas(1600, 1200) { c in c.setFillColor(CGColor(gray: 0.02, alpha: 1)); c.fill(full) }, "schwarz1.jpg")
    try s.save(Shots.canvas(1600, 1200) { c in c.setFillColor(CGColor(gray: 0.03, alpha: 1)); c.fill(full) }, "schwarz2.jpg")
    #expect(names(try await s.find()).isEmpty)
}

/// Gleiches Aussehen, aber die Aufnahmedaten belegen zwei Auslösungen - auch nicht über eine Fassung ohne Daten verbunden
@Test func qualityRespectsCaptureData() async throws {
    let s = Shots()
    let a = Shots.scene(4)
    try s.save(a, "S1.jpg", q: 0.9, date: "2025:05:01 10:00:00", subsec: "10")
    try s.save(a, "S2.jpg", q: 0.8, date: "2025:05:01 10:00:00", subsec: "45")
    #expect(try await s.find().groups.isEmpty)
    try s.save(Shots.scaled(a, 1000), "wa.jpg", q: 0.5)
    let g = try await s.find()
    #expect(g.groups.count == 1 && g.groups[0].members.count == 2)
    // Beste Fassung ohne Aufnahmedaten: zwei Auslösungen dürfen nicht beide an ihr hängen
    let t = Shots()
    try t.save(Shots.scene(4, w: 2400, h: 1800), "gross.jpg")
    try t.save(a, "S1.jpg", date: "2025:05:01 10:00:00", subsec: "10")
    try t.save(a, "S2.jpg", date: "2025:05:01 10:00:00", subsec: "45")
    let h = try await t.find()
    #expect(h.groups.count == 1 && h.groups[0].members.count == 2)
    #expect(h.extra.values.contains("nur hier steht das Aufnahmedatum"))
    #expect(h.suggested(h.groups[0]).isEmpty)
}

@Test func qualityBlocksLiveStarsTrashGreenAndRaw() async throws {
    let s = Shots()
    let a = Shots.scene(5)
    let small = Shots.scaled(a, 800)
    try s.save(a, "gross.jpg")
    try s.save(small, "live.jpg")
    try Data("kein echtes Video".utf8).write(to: s.dir.appendingPathComponent("live.mov"))
    try s.save(small, "sterne.jpg")
    try Data("<x:xmpmeta xmp:Rating=\"4\"/>".utf8).write(to: s.dir.appendingPathComponent("sterne.xmp"))
    try s.save(small, "weiter.jpg")
    try s.save(small, "Trash/weg.jpg")
    try s.save(small, "S/_Gruen_Auswahl/S_Gruen/Capture/gewollt.jpg")
    try s.save(small, "roh.jpg")
    try Data("raw".utf8).write(to: s.dir.appendingPathComponent("roh.NEF"))
    try s.save(small, "Screenshot 1.jpg")
    let g = try await s.find()
    let group = try #require(g.groups.first)
    #expect(g.groups.count == 1)
    #expect(Set(names(g)[0]) == ["gross.jpg", "live.jpg", "sterne.jpg", "weiter.jpg"])
    #expect(g.blocker(id(g, "live.jpg"))?.hasPrefix("Live-Foto") == true)
    #expect(g.extra[id(g, "sterne.jpg")] == "hat mehr Sterne als das andere")
    #expect(g.suggested(group).map { ($0 as NSString).lastPathComponent } == ["weiter.jpg"])
    // Einzeln darf man ein Foto mit Sternen trotzdem aussortieren
    #expect(g.blocker(id(g, "sterne.jpg"), onDisk: true) == nil)
}

@Test func qualityNeverRejectsLastOneAndChecksDisk() async throws {
    let s = Shots()
    let a = Shots.scene(6)
    let big = try s.save(a, "gross.jpg"), small = try s.save(Shots.scaled(a, 800), "klein.jpg")
    var g = try await s.find()
    var group = try #require(g.groups.first)
    #expect(g.blocker(id(g, "klein.jpg"), onDisk: true) == nil)

    // Ein anderes Programm hat das beste Foto inzwischen aussortiert
    let xmp = s.dir.appendingPathComponent("gross.xmp")
    try Data("<x:xmpmeta xmp:Rating=\"1\"/>".utf8).write(to: xmp)
    #expect(g.blocker(id(g, "klein.jpg"), onDisk: true) == "Original ist selbst aussortiert")
    g.sync(with: Scanner.scan(root: s.dir, recursive: true))
    // Jetzt bleibt das kleine und lässt sich nicht mehr aussortieren
    #expect(g.keeper(group)?.displayName == "klein.jpg")
    #expect(g.blocker(id(g, "klein.jpg")) == "bleibt als beste Fassung")
    #expect(g.rejected().map(\.displayName) == ["gross.jpg"])
    try FileManager.default.removeItem(at: xmp)
    g.sync(with: Scanner.scan(root: s.dir, recursive: true))

    // Datei seit der Suche ersetzt
    try s.save(Shots.scene(7), "gross.jpg")
    #expect(g.blocker(id(g, "klein.jpg"), onDisk: true) == "seit der Suche geändert")

    // Bestes Foto weg: keine Gruppe mehr, nichts auszusortieren
    try FileManager.default.removeItem(at: big)
    #expect(g.blocker(id(g, "klein.jpg"), onDisk: true) != nil)
    g.sync(with: Scanner.scan(root: s.dir, recursive: true))
    #expect(g.groups.isEmpty)
    #expect(g.blocker(small.path) != nil)
    group = QualityGroups.Group(members: ["x"])
    #expect(g.keeper(group) == nil)
}

@Test func qualitySkipsKnownCopiesAndCountsSameName() async throws {
    let s = Shots()
    let a = Shots.scene(8)
    let one = try s.save(a, "IMG_8.jpg")
    let copy = s.dir.appendingPathComponent("IMG_8 2.jpg")
    try FileManager.default.copyItem(at: one, to: copy)
    let all = try await s.find()
    #expect(all.groups.count == 1)
    #expect(all.difference(all.groups[0].members[1], to: all.groups[0].members[0]) == "gleiche Qualität")
    // Pfad wie beim Einlesen (/var und /private/var sind derselbe Ordner)
    let known: Set<String> = [id(all, "IMG_8 2.jpg")]
    #expect(try await s.find(skip: known).groups.isEmpty)
    try s.save(a, "IMG_8.heic")
    #expect(try await s.find(skip: known).sameName == 1)
}

/// `.jpeg` und `.jpg` mit gleichem Namen sind ein Set: nur aussortierbar, wenn beide dasselbe Foto zeigen
@Test func qualityChecksEveryFileOfTheSameName() async throws {
    let s = Shots()
    let a = Shots.scene(9), b = Shots.scene(10), c = Shots.scene(11), d = Shots.scene(12)
    try s.save(a, "gut/IMG_9.heic", date: "2025:05:01 10:00:00")
    try s.save(a, "IMG_9.jpeg", date: "2025:05:01 10:00:00")
    try s.save(a, "IMG_9.jpg", date: "2025:05:01 10:00:00")
    try s.save(b, "gut/IMG_10.heic")
    try s.save(b, "IMG_10.jpeg")
    try s.save(Shots.scene(99), "IMG_10.jpg")
    try s.save(c, "gut/IMG_11.heic")
    try s.save(Shots.scaled(c, 800), "IMG_11.jpeg")
    try s.save(Shots.scene(11, w: 2400, h: 1800), "IMG_11.jpg")
    try s.save(d, "gut/IMG_12.heic")
    try s.save(d, "IMG_12.jpeg")
    try Data("kaputt".utf8).write(to: s.dir.appendingPathComponent("IMG_12.tif"))
    var g = try await s.find()
    #expect(g.groups.count == 4)
    let ok = id(g, "IMG_9.jpeg")
    #expect(g.blocker(ok, onDisk: true) == nil)
    #expect(g.fileList(ok) == "2 Dateien: .jpeg und .jpg")
    #expect(g.fileList(id(g, "IMG_9.heic")) == nil)
    #expect(g.suggested(try #require(g.group(of: ok))) == [ok])
    #expect(g.blocker(id(g, "IMG_10.jpeg"))?.contains("zeigt etwas anderes") == true)
    #expect(g.blocker(id(g, "IMG_11.jpeg"))?.contains("hat mehr Bildpunkte") == true)
    #expect(g.blocker(id(g, "IMG_12.jpeg"))?.contains("ließ sich nicht prüfen") == true)

    // Zweite Datei seit der Suche ersetzt
    try s.save(Shots.scene(98), "IMG_9.jpg")
    #expect(g.blocker(ok, onDisk: true) == "seit der Suche geändert")
    // Eine dritte kommt dazu
    try s.save(Shots.scene(97), "IMG_9.png")
    g.sync(with: Scanner.scan(root: s.dir, recursive: true))
    #expect(g.blocker(ok)?.contains("ist neu und nicht geprüft") == true)
}

/// Ein Häkchen gilt nur für das, was beim Anhaken zu sehen war
@Test func qualityMarksExpireWhenTheGroupChanges() async throws {
    let s = Shots()
    for (i, seed) in [UInt64(11), 12].enumerated() {
        let a = Shots.scene(seed)
        try s.save(a, "g\(i).jpg", date: "2025:05:0\(i + 1) 10:00:00")
        try s.save(Shots.scaled(a, 1000), "m\(i).jpg", q: 0.6)
        try s.save(Shots.scaled(a, 700), "k\(i).jpg", q: 0.5)
    }
    var g = try await s.find()
    #expect(g.groups.count == 2)
    let marks = Dictionary(uniqueKeysWithValues: g.groups.compactMap { x in g.choice(x).map { (x.id, $0) } })
    #expect(marks.count == 2 && marks.values.allSatisfy { $0.reject.count == 2 && !$0.reject.contains($0.best) })
    #expect(g.stillValid(marks) == marks && g.stillValid([:]).isEmpty)
    // In einer Gruppe wird die beste Fassung aussortiert: dieses Häkchen verfällt, das andere bleibt
    let best = id(g, "g0.jpg")
    try Data("<x:xmpmeta xmlns:x='adobe:ns:meta/'><rdf:RDF xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#'><rdf:Description xmlns:xmp='http://ns.adobe.com/xap/1.0/' xmp:Rating='1'/></rdf:RDF></x:xmpmeta>".utf8)
        .write(to: s.dir.appendingPathComponent("g0.xmp"))
    g.sync(with: Scanner.scan(root: s.dir, recursive: true))
    #expect(g.sets[best]?.rating == 1)
    #expect(Set(g.stillValid(marks).keys) == [id(g, "g1.jpg")])
    // Datei weg: auch das andere verfällt
    try FileManager.default.removeItem(at: s.dir.appendingPathComponent("k1.jpg"))
    g.sync(with: Scanner.scan(root: s.dir, recursive: true))
    #expect(g.stillValid(marks).isEmpty)
}

import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import FotoSichtungCore

private func photo(_ path: String, more: [String] = [], rating: Int? = nil, green: Bool = false, size: Int64 = 1) -> PhotoSet {
    let u = URL(fileURLWithPath: path)
    var s = PhotoSet(dir: u.deletingLastPathComponent(), stem: u.deletingPathExtension().lastPathComponent,
                     images: [u] + more.map { u.deletingPathExtension().appendingPathExtension($0) }, sidecars: [],
                     rating: rating, primarySize: size, totalSize: size, modified: .distantPast)
    s.color = ColorMarks(xmp: green ? true : nil)
    return s
}

private func work(_ paths: [String]) -> [String: WorkFile] { WorkFile.all(in: paths.map { photo($0) }) }

@Test func workFilesNeedTheirRawInTheSameSession() {
    let raw = "/A/S1/Capture/Mond_0007.NEF"
    let yes = ["/A/S1/Output/TIFF/Mond_0007.tif", "/A/S1/Capture/Mond_0007-Entrauscht.dng", "/A/S1/Selects/mond_0007 1.TIF", "/A/S1/Capture/Mond_0007 (2).tif",
               "/A/S1/Capture/Mond_0007 1-Hell.tif", "/A/S1/Capture/Mond_0007_Hell 12.tiff"]
    let no = ["/A/S2/Output/Mond_0007.tif", "/A/S1/Capture/Mond_0008.tif", "/A/S1/Capture/Mond_00071.tif", "/A/S1/Capture/Mond_0007_8.tif", "/A/S1/Capture/Mond_0007-2.dng",
              "/A/S1/Capture/Mond_0007 2024.tif", "/A/S1/Trash/Mond_0007.tif", "/A/_Trash_Sichtung/S1/Mond_0007.tif", "/A/S1/_Gruen_Auswahl/S1/Capture/Mond_0007.tif",
              "/A/S1/Output/Mond_0007.jpg", "/A/S1/Capture/Mond.dng"]
    let found = work([raw] + yes + no)
    #expect(Set(found.keys) == Set(yes) && found.values.allSatisfy { $0.raws == [raw] })
    // Ohne RAW gar nichts, ein RAW im Papierkorb oder in einer anderen Session zählt nicht, ein DNG ist kein RAW dafür
    #expect(work(yes).isEmpty && work(["/A/S1/Trash/Mond_0007.NEF", "/A/S2/Capture/Mond_0007.NEF", "/A/S1/Capture/Mond_0007.dng"] + yes.prefix(1)).isEmpty)
    // Kurzer Name eines anderen Fotos ist kein Anfang
    #expect(work(["/A/S1/Capture/Mond.NEF", "/A/S1/Capture/Mond_0007.tif"]).isEmpty)
    // Ein Ordner „Output“ weiter oben macht nicht alles darunter zu einer Session
    #expect(work(["/Output/S1/Capture/a.NEF", "/Output/S2/Output/a.tif"]).isEmpty)
    // Der längste Name gewinnt; ohne Session-Ordner gilt derselbe Ordner
    #expect(work(["/B/a.ORF", "/B/a-Hell.ORF", "/B/a-Hell-Topas.tif", "/C/a.tif"]) == ["/B/a-Hell-Topas.tif": WorkFile(raws: ["/B/a-Hell.ORF"], isComposite: false, isFinished: false)])
}

@Test func tiffInTheSameSetAsItsRawIsNeverAWorkFile() {
    // Gelöscht wird immer das ganze Set - das RAW ginge mit
    #expect(WorkFile.all(in: [photo("/A/S/Capture/a.NEF", more: ["tif"])]).isEmpty)
    #expect(WorkFile.all(in: [photo("/A/S/Capture/a.dng", more: ["NEF"]), photo("/A/S/Output/a.tif")]).isEmpty)
    #expect(WorkFile.all(in: [photo("/A/S/Capture/a.NEF"), photo("/A/S/Output/a.tif", more: ["jpg"])]).isEmpty)
}

@Test func compositesFinishedAndStarredStay() {
    let raw = photo("/A/S/Capture/a.NEF", rating: 3)
    func kept(_ name: String, _ rating: Int? = nil, green: Bool = false) -> Bool? {
        let s = photo("/A/S/Capture/" + name, rating: rating, green: green)
        return WorkFile.all(in: [raw, s])[s.id]?.keeps(s, source: raw)
    }
    for n in ["a_Panorama.dng", "a-Pano.dng", "a_HDR.dng", "a-Min Horizon Noise.tif", "a_stack.tiff", "a-Dark Truncated Mean 1.tif", "a_final.tif"] { #expect(kept(n) == true, "\(n)") }
    // Gleich viele Sterne wie das RAW (Import-Vorgabe) heben nichts hervor
    #expect(kept("a-Hell.tif") == false && kept("a-Hell.tif", 3) == false && kept("a-Hell.tif", 4) == true && kept("a-Hell.tif", green: true) == true)
}

@Test func rejectedRawIsNoSource() {
    let raws = [photo("/A/S/Capture/a.NEF", rating: 1), photo("/A/S/Selects/a.NEF", rating: -1)], tif = photo("/A/S/Output/a.tif")
    let w = WorkFile.all(in: raws + [tif])[tif.id]
    #expect(w?.raws.count == 2)
    func source(_ sets: [PhotoSet]) -> String? { w?.source { id in sets.first { $0.id == id } }?.id }
    #expect(source(raws) == nil && source([]) == nil)
    var good = raws; good[1].rating = 2
    #expect(source(good) == raws[1].id)
    good[1].isRead = false
    #expect(source(good) == nil)
}

@Test func verifyChecksTheRawOnDisk() throws {
    let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("WorkFiles-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: base) }
    for d in ["Capture", "Output"] { try FileManager.default.createDirectory(at: base.appendingPathComponent(d), withIntermediateDirectories: true) }
    let c = CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    func write(_ path: String, _ time: String?) throws -> URL {
        let u = base.appendingPathComponent(path)
        let d = try #require(CGImageDestinationCreateWithURL(u as CFURL, "public.tiff" as CFString, 1, nil))
        CGImageDestinationAddImage(d, c.makeImage()!, time.map { [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: $0],
                                                                  kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Test"]] as CFDictionary })
        #expect(CGImageDestinationFinalize(d))
        return u
    }
    let t = "2024:05:01 10:00:00"
    for n in ["gut", "zeit", "ohne", "sterne", "weg", "anders"] {
        _ = try write("Capture/\(n).NEF", t)
        _ = try write("Output/\(n).tif", n == "zeit" ? "2024:05:01 10:00:09" : n == "ohne" ? nil : t)
    }
    try Data("kein Foto".utf8).write(to: base.appendingPathComponent("Capture/kaputt.NEF"))
    _ = try write("Output/kaputt.tif", t)
    let sets = Scanner.scan(root: base, recursive: true)
    let found = WorkFile.all(in: sets), byID = Dictionary(uniqueKeysWithValues: sets.map { ($0.id, $0) })
    #expect(found.count == 7)
    let pairs = found.compactMap { id, w in w.source { byID[$0] }.map { (file: byID[id]!, raw: $0) } }
    // Nach dem Einlesen: ein RAW anderswo aussortiert, eines weg, eines geändert
    try Data(Metadata.minimalXMP(rating: 1).utf8).write(to: base.appendingPathComponent("Capture/sterne.xmp"))
    try FileManager.default.removeItem(at: base.appendingPathComponent("Capture/weg.NEF"))
    try Data("x".utf8).write(to: base.appendingPathComponent("Capture/anders.NEF"))
    let ok = WorkFile.verify(pairs)
    #expect(Set(ok.values.map { $0.deletingPathExtension().lastPathComponent }) == ["gut", "ohne"])
}

@Test func workFileStaysWhenItsRawIsGone() throws {
    let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("WorkFiles-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: base) }
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    let tif = base.appendingPathComponent("a.tif")
    try Data("x".utf8).write(to: tif)
    let s = photo(tif.path)
    var plan = DeletePlan(target: .systemTrash)
    plan.sets = [s]
    plan.sources = [s.id: base.appendingPathComponent("a.NEF")]
    let r = Deleter.execute(plan)
    #expect(r.done.isEmpty && r.errors.count == 1 && FileManager.default.fileExists(atPath: tif.path))
}

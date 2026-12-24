import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import FotoSichtungCore

/// Beschädigte oder präparierte Dateien dürfen die App nicht abbrechen, und ein Foto wird ganz oder gar nicht verschoben.

private func folder() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("Beschaedigt-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func bytes(_ value: UInt64, _ count: Int) -> [UInt8] { (0..<count).reversed().map { UInt8(truncatingIfNeeded: value >> UInt64(8 * $0)) } }
private func atom(_ type: String, _ body: [UInt8]) -> [UInt8] { bytes(UInt64(body.count + 8), 4) + Array(type.utf8) + body }

/// Kleinster Film, den `VideoDetector.details` liest: 640 × 480, ohne Bilddaten
private func movie(seconds: UInt64, codec: [UInt8]) -> Data {
    var matrix = [UInt8](repeating: 0, count: 36)
    matrix.replaceSubrange(0..<4, with: bytes(65536, 4))
    matrix.replaceSubrange(16..<20, with: bytes(65536, 4))
    let mvhd = atom("mvhd", [1, 0, 0, 0] + bytes(0, 8) + bytes(0, 8) + bytes(1, 4) + bytes(seconds, 8) + [UInt8](repeating: 0, count: 80))
    let tkhd = atom("tkhd", [UInt8](repeating: 0, count: 40) + matrix + bytes(640 << 16, 4) + bytes(480 << 16, 4))
    let mdhd = atom("mdhd", bytes(0, 8) + bytes(0, 4) + bytes(30, 4) + bytes(30, 4) + bytes(0, 4))
    let hdlr = atom("hdlr", bytes(0, 8) + Array("vide".utf8) + bytes(0, 8))
    let stsd = atom("stsd", bytes(1, 8) + bytes(16, 4) + codec)
    let stts = atom("stts", bytes(0, 4) + bytes(1, 4) + bytes(30, 4) + bytes(1, 4))
    let trak = atom("trak", tkhd + atom("mdia", mdhd + hdlr + atom("minf", atom("stbl", stsd + stts))))
    return Data(atom("ftyp", Array("qt  ".utf8) + bytes(0, 4)) + atom("moov", mvhd + trak))
}

@Test func damagedVideoLength() throws {
    let dir = try folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let good = dir.appendingPathComponent("gut.mov"), bad = dir.appendingPathComponent("kaputt.mov")
    try movie(seconds: 65, codec: Array("avc1".utf8)).write(to: good)
    try movie(seconds: .max, codec: Array("avc1".utf8)).write(to: bad)
    let sets = Dictionary(uniqueKeysWithValues: Scanner.scan(root: dir, recursive: true).map { ($0.stem, $0) })
    #expect(sets["gut"]?.videoDuration == 65 && sets["kaputt"] != nil && sets["kaputt"]?.videoDuration == nil)
    #expect(VideoDetector.formatDuration(65) == "1:05")
    for wrong in [Double.infinity, .nan, 1.8e19, -.infinity] { #expect(VideoDetector.formatDuration(wrong) == "-") }
}

@Test func damagedVideoCodec() throws {
    let dir = try folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("a.mov")
    for (codec, name) in [(Array("avc1".utf8), "H.264 (AVC)"), ([0xA9, 0x61, 0x62, 0x63], "ABC"), ([0xFF, 0, 0x80, 0x07], "Video")] {
        try movie(seconds: 5, codec: codec).write(to: file)
        let v = MediaMetadataReader.readVideoDetails(url: file)
        #expect(v.codec == name && v.dimensions == "640 × 480")
    }
}

@Test func damagedStars() throws {
    let wanted: [(String, Int?)] = [("3", 3), ("4.0", 4), ("-1", -1), ("0", 0), ("99", 5), ("1e30", 5), ("-1e30", -1), ("inf", 5), ("nan", nil), ("x", nil)]
    for (text, stars) in wanted { #expect(Metadata.stars(text) == stars, "\(text)") }

    let dir = try folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    // Einmal im Bild selbst, einmal in der XMP-Datei daneben
    let context = try #require(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let image = try #require(context.makeImage())
    for name in ["innen", "daneben"] {
        let info = CGImageMetadataCreateMutable()
        #expect(CGImageMetadataSetValueWithPath(info, nil, "xmp:Rating" as CFString, "1e30" as CFString))
        let file = dir.appendingPathComponent("\(name).jpg")
        let out = try #require(CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImageAndMetadata(out, image, info, nil)
        #expect(CGImageDestinationFinalize(out))
    }
    try Data("<x xmp:Rating=\"99999999999999999999999\"/>".utf8).write(to: dir.appendingPathComponent("daneben.xmp"))
    #expect(Scanner.scan(root: dir, recursive: true).map(\.rating) == [5, 5])
}

@Test func damagedShootingData() {
    let huge = 1e300
    _ = MediaMetadataReader.formatExposureTime(huge)
    _ = MediaMetadataReader.formatExposureTime(1 / huge)
    _ = MediaMetadataReader.formatFNumber(huge)
    _ = MediaMetadataReader.formatFocalLength(actual: huge, kb: nil)
    _ = MediaMetadataReader.formatGPS(lat: huge, latRef: nil, lon: .nan, lonRef: nil)
    #expect(MediaMetadataReader.formatExposureTime(1 / 250) == "1/250 s" && MediaMetadataReader.formatFNumber(8) == "f/8")
    #expect(Int(whole: 7.9) == 7 && Int(whole: huge) == nil && Int(whole: .nan) == nil)
    #expect(Int.product(6000, 4000) == 24_000_000 && Int.product(.max, 2) == .max)
}

/// Eine geschützte Datei in der Mitte: Die schon verschobenen kommen zurück
@Test func photoIsMovedCompletelyOrNotAtAll() throws {
    let fm = FileManager.default, dir = try folder()
    let from = dir.appendingPathComponent("Session"), trash = dir.appendingPathComponent("Papierkorb")
    try fm.createDirectory(at: from, withIntermediateDirectories: true)
    try fm.createDirectory(at: trash, withIntermediateDirectories: true)
    let files = ["a.NEF", "a.jpg", "a.xmp"].map { from.appendingPathComponent($0) }
    for f in files { try Data(f.lastPathComponent.utf8).write(to: f) }
    defer { chflags(files[1].path, 0); try? fm.removeItem(at: dir) }
    func names(_ d: URL) throws -> [String] { try fm.contentsOfDirectory(atPath: d.path).sorted() }
    func fakeTrash(_ f: URL) throws -> URL? { let to = trash.appendingPathComponent(f.lastPathComponent); try fm.moveItem(at: f, to: to); return to }

    #expect(chflags(files[1].path, UInt32(UF_IMMUTABLE)) == 0)
    for attempt in [{ try Deleter.moveSet(files.map { ($0, trash) }, base: trash) }, { try Deleter.trashSet(files, trash: fakeTrash) }] {
        let error = #expect(throws: CocoaError.self) { try attempt() }
        #expect(error?.localizedDescription.contains("a.jpg") == true)
        #expect(try names(from) == ["a.NEF", "a.jpg", "a.xmp"] && names(trash).isEmpty)
    }
    #expect(try Data(contentsOf: files[0]) == Data("a.NEF".utf8))

    // Liegt am alten Platz inzwischen etwas anderes, wird es nicht überschrieben, und die Meldung nennt den Ort
    let stuck = #expect(throws: CocoaError.self) {
        try Deleter.trashSet(files) { f in
            let to = try fakeTrash(f)
            try Data("neu".utf8).write(to: f)
            return to
        }
    }
    #expect(stuck?.localizedDescription.contains(trash.appendingPathComponent("a.NEF").path) == true)
    #expect(try Data(contentsOf: files[0]) == Data("neu".utf8) && Data(contentsOf: trash.appendingPathComponent("a.NEF")) == Data("a.NEF".utf8))

    chflags(files[1].path, 0)
    try fm.removeItem(at: trash.appendingPathComponent("a.NEF"))
    try Deleter.trashSet(files, trash: fakeTrash)
    #expect(try names(from).isEmpty && names(trash) == ["a.NEF", "a.jpg", "a.xmp"])
}

import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import FotoSichtungCore

/// Kleiner Fotoordner mit allem, was beim Einlesen zählt. Alles im Temp-Ordner.
private final class Folder {
    let base: URL, photos: URL, cache: ReadCache
    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("Nachlesen-\(UUID().uuidString)")
        photos = base.appendingPathComponent("Fotos")
        cache = ReadCache(base.appendingPathComponent("Gedaechtnis"))
        for i in 0..<30 {
            let dir = photos.appendingPathComponent(i < 15 ? "a" : "b")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let jpg = dir.appendingPathComponent("IMG_\(i).jpg")
            // Jedes dritte hat die Sterne im Bild, jedes dritte in der Sidecar
            try Self.jpeg(rating: i % 3 == 0 ? i % 5 + 1 : nil, label: i == 3 ? "Green" : nil).write(to: jpg)
            if i % 3 == 1 { try Metadata.minimalXMP(rating: i % 4).write(to: dir.appendingPathComponent("IMG_\(i).xmp"), atomically: true, encoding: .utf8) }
        }
    }
    deinit {
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: photos.appendingPathComponent("a/IMG_1.xmp").path)
        try? FileManager.default.removeItem(at: base)
    }

    static func jpeg(rating: Int?, label: String?) throws -> Data {
        let c = CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let md = CGImageMetadataCreateMutable()
        if let rating { CGImageMetadataSetValueWithPath(md, nil, "xmp:Rating" as CFString, "\(rating)" as CFString) }
        if let label { CGImageMetadataSetValueWithPath(md, nil, "xmp:Label" as CFString, label as CFString) }
        let data = NSMutableData()
        let dst = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImageAndMetadata(dst, c.makeImage()!, md, nil)
        #expect(CGImageDestinationFinalize(dst))
        return data as Data
    }

    func list() -> FotoSichtungCore.Scanner.Report { FotoSichtungCore.Scanner.list(root: photos, recursive: true, cache: cache) }

    /// Auflisten und nachlesen, wie die App es macht
    func read(_ list: FotoSichtungCore.Scanner.Report) -> (sets: [PhotoSet], result: ContentReader.Result, count: Int) {
        var found: [String: Reading] = [:]
        let reader = ContentReader(list, root: photos, cache: cache)
        let result = reader.run(parallel: 4, pause: 0.01) { news, _ in found.merge(news) { _, new in new } }
        return (list.sets.map { s in
            var s = s
            found[s.id]?.apply(to: &s)
            return s
        }, result, reader.total)
    }

    func sorted(_ sets: [PhotoSet]) -> [PhotoSet] { sets.sorted { $0.id < $1.id } }
    func open(_ r: FotoSichtungCore.Scanner.Report) -> [String] { r.sets.filter { !$0.isRead }.map(\.stem).sorted() }
}

@Test func listingAndReadingLaterGivesTheSameAsScanning() throws {
    let f = try Folder()
    let list = f.list()
    #expect(list.sets.count == 30 && list.sets.allSatisfy { !$0.isRead && $0.rating == nil })
    let read = f.read(list)
    #expect(read.count == 30 && read.result.unreadable.isEmpty && !read.result.isLost && !read.result.isCancelled)
    let scanned = f.sorted(FotoSichtungCore.Scanner.scan(root: f.photos, recursive: true))
    #expect(f.sorted(read.sets) == scanned)
    #expect(scanned.contains { $0.isGreen } && Set(scanned.compactMap(\.rating)).count > 3)
    // Beim zweiten Mal ist alles sofort da, ohne eine Datei zu öffnen
    let again = f.list()
    #expect(f.open(again).isEmpty && f.sorted(again.sets) == scanned)
}

@Test func rememberedStarsNeverSurviveAChange() throws {
    let f = try Folder()
    _ = f.read(f.list())
    let fm = FileManager.default
    // Andere Sterne, gleiche Größe, Datum zurückgestellt (exiftool -P macht das)
    let xmp = f.photos.appendingPathComponent("a/IMG_4.xmp")
    let date = try #require(fm.attributesOfItem(atPath: xmp.path)[.modificationDate] as? Date)
    let old = try String(contentsOf: xmp, encoding: .utf8)
    try old.replacingOccurrences(of: "<xmp:Rating>0", with: "<xmp:Rating>1").write(to: xmp, atomically: false, encoding: .utf8)
    try fm.setAttributes([.modificationDate: date], ofItemAtPath: xmp.path)
    // Neue Sidecar, entfernte Sidecar, neues Foto
    try Metadata.minimalXMP(rating: 1).write(to: f.photos.appendingPathComponent("a/IMG_0.xmp"), atomically: true, encoding: .utf8)
    try fm.removeItem(at: f.photos.appendingPathComponent("a/IMG_7.xmp"))
    try Folder.jpeg(rating: 2, label: nil).write(to: f.photos.appendingPathComponent("b/IMG_99.jpg"))
    let list = f.list()
    #expect(f.open(list) == ["IMG_0", "IMG_4", "IMG_7", "IMG_99"])
    let read = f.read(list)
    #expect(f.sorted(read.sets) == f.sorted(FotoSichtungCore.Scanner.scan(root: f.photos, recursive: true)))
    #expect(read.sets.first { $0.stem == "IMG_4" }?.rating == 1)
    #expect(f.open(f.list()).isEmpty)
}

@Test func unreadableStarsStayOpenAndAreNotRemembered() throws {
    let f = try Folder()
    let xmp = f.photos.appendingPathComponent("a/IMG_1.xmp")
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: xmp.path)
    let read = f.read(f.list())
    #expect(read.result.unreadable.map(\.lastPathComponent) == ["IMG_1.xmp"])
    #expect(read.sets.filter { !$0.isRead }.map(\.stem) == ["IMG_1"])
    #expect(f.open(f.list()) == ["IMG_1"])
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: xmp.path)
    #expect(f.read(f.list()).sets.first { $0.stem == "IMG_1" }?.rating == 1)
}

@Test func readingStartsWithWhatIsOnScreenAndCanStop() throws {
    let f = try Folder()
    let list = f.list()
    let last = try #require(list.sets.last)
    let reader = ContentReader(list, root: f.photos, cache: f.cache)
    reader.prioritize([last.id])
    var first: Set<String>?
    let result = reader.run(parallel: 1, pause: 0) { news, _ in
        if first == nil { first = Set(news.keys); reader.cancel() }
    }
    #expect(first?.contains(last.id) == true)
    #expect(result.isCancelled)
    // Was schon gelesen war, ist fürs nächste Mal gemerkt
    #expect(!f.open(f.list()).contains(last.stem))
}

@Test func missingDriveIsNotRememberedAsUnrated() throws {
    let f = try Folder()
    let list = f.list()
    try FileManager.default.moveItem(at: f.photos, to: f.base.appendingPathComponent("weg"))
    #expect(f.read(list).result.isLost)
    try FileManager.default.moveItem(at: f.base.appendingPathComponent("weg"), to: f.photos)
    #expect(f.open(f.list()).count == 30)
}

@Test func damagedMemoryIsIgnored() throws {
    let f = try Folder()
    _ = f.read(f.list())
    let dir = f.base.appendingPathComponent("Gedaechtnis")
    let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
    #expect(files.count == 2)
    for u in files { try Data("kaputt".utf8).write(to: u) }
    #expect(f.open(f.list()).count == 30)
}

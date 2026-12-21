import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import FotoSichtungCore

private func photo(_ name: String, dir: String = "/tmp/S/Capture", rating: Int? = nil) -> PhotoSet {
    let d = URL(fileURLWithPath: dir)
    return PhotoSet(dir: d, stem: (name as NSString).deletingPathExtension, images: [d.appendingPathComponent(name)], sidecars: [],
                    rating: rating, primarySize: 1, totalSize: 1, modified: .distantPast)
}

/// Serien aus (Name, Zeit); liefert je Serie die Namen je Auslösung
private func series(_ shots: [(String, Double)], gap: Double = 1, dir: String = "/tmp/S/Capture", stacks: [Set<String>] = [],
                    _ change: (Int, inout ShotInfo) -> Void = { _, _ in }) -> [BurstSeries] {
    let sets = shots.map { photo($0.0, dir: dir) }
    var info: [String: ShotInfo] = [:]
    for (i, s) in shots.enumerated() {
        var x = ShotInfo(time: s.1, hasFraction: true, camera: "Z8", exposure: 0.001, aperture: 4, bias: 0, exposureMode: 0)
        change(i, &x)
        info[sets[i].id] = x
    }
    return BurstSeries.find(in: sets, info: info, gap: gap, stacks: stacks)
}

private func names(_ s: [BurstSeries]) -> [[String]] {
    s.map { $0.shots.map { $0.ids.map { ($0 as NSString).lastPathComponent }.joined(separator: "+") } }
}

@Test func burstsSplitByGap() {
    let shots = [("a.NEF", 0.0), ("b.NEF", 0.5), ("c.NEF", 1.0), ("d.NEF", 3.0), ("e.NEF", 5.0), ("f.NEF", 60), ("g.NEF", 60.1)]
    #expect(names(series(shots)) == [["a.NEF", "b.NEF", "c.NEF"]])
    // Mit größerem Abstand kommen die einzeln ausgelösten dazu; zwei Fotos sind nie eine Serie
    #expect(names(series(shots, gap: 2)) == [["a.NEF", "b.NEF", "c.NEF", "d.NEF", "e.NEF"]])
}

@Test func burstsSeparateCamerasAndFolders() {
    let shots = [("a.NEF", 0.0), ("b.NEF", 0.2), ("c.NEF", 0.4), ("d.NEF", 0.6)]
    #expect(series(shots) { i, x in if i % 2 == 0 { x.camera = "iPhone" } }.isEmpty)
    for dir in ["/tmp/S/Output/Web", "/tmp/S/Trash", "/tmp/S/_Gruen_Auswahl/S_Gruen/Capture"] {
        #expect(series(shots, dir: dir).isEmpty)
    }
}

@Test func burstsKeepVersionsOfOneShotTogether() {
    // Entwickeltes DNG neben dem RAW ist dieselbe Auslösung ...
    #expect(names(series([("a.NEF", 0), ("a-bearbeitet.dng", 0), ("b.NEF", 0.2), ("c.NEF", 0.4)]))
        == [["a.NEF+a-bearbeitet.dng", "b.NEF", "c.NEF"]] || names(series([("a.NEF", 0), ("a-bearbeitet.dng", 0), ("b.NEF", 0.2), ("c.NEF", 0.4)]))
        == [["a-bearbeitet.dng+a.NEF", "b.NEF", "c.NEF"]])
    #expect(series([("a.NEF", 0), ("a-bearbeitet.dng", 0), ("b.NEF", 0.2)]).isEmpty)
    // ... zwei Fotos in derselben Hundertstelsekunde nicht, und ohne Bruchteile auch nicht
    #expect(series([("a1.JPG", 0), ("a2.JPG", 0), ("a3.JPG", 0.01)]).first?.shots.count == 3)
    #expect(series([("a.JPG", 0), ("b.HEIC", 0), ("c.JPG", 1)]) { _, x in x.hasFraction = false }.first?.shots.count == 3)
}

@Test func burstsRecognizeStacks() {
    let fast = (0..<10).map { ("f\($0).NEF", Double($0) * 0.1) }
    #expect(series(fast).first?.stack == nil)
    #expect(series(fast) { i, x in x.bias = Double(i % 3) - 1 }.first?.stack?.contains("belichtet") == true)
    #expect(series(fast) { i, x in x.exposureMode = 1; x.exposure = i % 2 == 0 ? 0.001 : 0.004 }.first?.stack?.contains("belichtet") == true)
    // Automatik, die dem Licht folgt, ist keine Belichtungsreihe
    #expect(series(fast) { i, x in x.exposure = i % 2 == 0 ? 0.001 : 0.004 }.first?.stack == nil)
    #expect(series((0..<5).map { ("l\($0).NEF", Double($0) * 5) }, gap: 5) { _, x in x.exposure = 4 }.first?.stack?.contains("lange") == true)
    #expect(series((0..<20).map { ("z\($0).NEF", Double($0) * 2.03) }, gap: 2).first?.stack?.contains("Zeitraffer") == true)
    let paths = (0..<10).map { "/tmp/S/Capture/f\($0).NEF" }
    #expect(series(fast, stacks: [Set(paths.prefix(5))]).first?.stack?.contains("Landscape") == true)
    // Nur wenige Fotos einer langen Serie im Stapel: die Serie bleibt aussortierbar
    #expect(series(fast, stacks: [Set(paths.prefix(3))]).first?.stack == nil)
}

@Test func starsStandOutOnlyWithinTheSeries() {
    #expect(!BurstSeries.standsOut(3, among: [3, 3, 3]))
    #expect(BurstSeries.standsOut(4, among: [3, 4, 3]) && !BurstSeries.standsOut(3, among: [3, 4, 3]))
    #expect(BurstSeries.standsOut(2, among: [nil, 2]) && !BurstSeries.standsOut(nil, among: [nil, 2]))
}

@Test func shotTimeParsing() {
    let a = ShotInfo.seconds("2026:10:18 14:19:12", subsec: "84")!, b = ShotInfo.seconds("2026:10:18 14:19:13", subsec: "5")!
    #expect(abs(b.time - a.time - 0.66) < 0.001 && a.exact)
    #expect(ShotInfo.seconds("2026:10:18 14:19:12", subsec: nil)?.exact == false)
    #expect(ShotInfo.seconds("0000:00:00 00:00:00", subsec: nil) == nil && ShotInfo.seconds("", subsec: "1") == nil)
}

private func jpeg(_ u: URL, date: String?, subsec: String = "10", model: String? = "Z8") {
    let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    var exif: [CFString: Any] = [kCGImagePropertyExifExposureTime: 0.01]
    if let date { exif[kCGImagePropertyExifDateTimeOriginal] = date; exif[kCGImagePropertyExifSubsecTimeOriginal] = subsec }
    let out = CGImageDestinationCreateWithURL(u as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(out, ctx.makeImage()!, [kCGImagePropertyExifDictionary: exif,
                                                       kCGImagePropertyTIFFDictionary: model.map { [kCGImagePropertyTIFFModel: $0] } ?? [:]] as CFDictionary)
    CGImageDestinationFinalize(out)
}

@Test func burstsReadFromFilesAndProtectWork() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("Serie-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: base) }
    let cap = base.appendingPathComponent("S/Capture"), v = base.appendingPathComponent("S/Variants/x.landscape")
    try FileManager.default.createDirectory(at: cap, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: v, withIntermediateDirectories: true)
    for i in 0..<6 { jpeg(cap.appendingPathComponent("p\(i).jpg"), date: "2026:10:18 14:19:12", subsec: "\(i + 1)0") }
    jpeg(cap.appendingPathComponent("ohne.jpg"), date: nil)
    jpeg(cap.appendingPathComponent("schirm.jpg"), date: "2026:10:18 14:19:12", model: nil)
    // p0 in Landscape Post, p1 mit Begleitdatei eines Fotoprogramms, p2 nur mit großen Import-Voreinstellungen, p3 mit echten Entwicklungswerten
    try Data(#"{"relativePaths":["../Capture/p0.jpg"]}"#.utf8).write(to: v.appendingPathComponent("project.json"))
    try Data("edit".utf8).write(to: cap.appendingPathComponent("p1.jpg.edit"))
    let filler = String(repeating: " ", count: 3000)
    try Data(("camera-raw-defaults" + filler).utf8).write(to: cap.appendingPathComponent("p2.xmp"))
    try Data(("http://ns.adobe.com/camera-raw-settings/1.0/" + filler).utf8).write(to: cap.appendingPathComponent("p3.xmp"))

    let sets = Scanner.scan(root: base, recursive: true)
    let read = try await BurstSeries.read(sets) { _, _ in }
    let found = BurstSeries.find(in: sets, info: read.entries.compactMapValues(\.info), gap: 1, stacks: Deleter.stacks(near: sets))
    #expect(names(found) == [(0..<6).map { "p\($0).jpg" }])
    let byID = Dictionary(uniqueKeysWithValues: sets.map { ($0.id, $0) })
    let work = BurstSeries.work(in: found, sets: byID)
    #expect(Set(work.keys.map { ($0 as NSString).lastPathComponent }) == ["p0.jpg", "p1.jpg", "p3.jpg"])

    // Beim zweiten Mal wird nichts mehr geöffnet
    let again = try await BurstSeries.read(sets, known: read.entries) { _, _ in Issue.record("unnötig gelesen") }
    #expect(again.entries.count == read.entries.count)
}

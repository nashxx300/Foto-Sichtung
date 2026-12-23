import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import FotoSichtungCore

/// Breite Landschaft mit unregelmäßigen Formen
private func landscape(_ w: Int = 1200, _ h: Int = 500, seed: UInt64 = 7) -> CGImage {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    var r = seed &* 0x9E37_79B9_7F4A_7C15 | 1
    func next() -> Double { r ^= r << 13; r ^= r >> 7; r ^= r << 17; return Double(r % 10_000) / 10_000 }
    c.setFillColor(CGColor(srgbRed: 0.6, green: 0.7, blue: 0.8, alpha: 1))
    c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    for _ in 0..<220 {
        c.setFillColor(CGColor(srgbRed: next(), green: next(), blue: next(), alpha: 1))
        let s = 15 + next() * 90
        c.fillEllipse(in: CGRect(x: next() * Double(w), y: next() * Double(h), width: s, height: s * 0.7))
    }
    return c.makeImage()!
}

private func frames(_ at: [(Int, Int)], _ w: Int = 200, _ h: Int = 300) -> [CGImage] {
    let wide = landscape()
    return at.map { wide.cropping(to: CGRect(x: $0.0, y: $0.1, width: w, height: h))! }
}

@Test func panoramaIsASteadyPan() {
    #expect(PanShots.isPanorama(frames([(0, 100), (70, 100), (140, 104), (215, 98)])))
    // Von rechts nach links und von unten nach oben ebenso
    #expect(PanShots.isPanorama(frames([(400, 100), (310, 100), (230, 100)])))
    #expect(PanShots.isPanorama(frames([(300, 200), (300, 130), (304, 60)], 300, 200)))
    // Am Ende noch ein anderes Foto
    #expect(PanShots.isPanorama(frames([(0, 100), (70, 100), (140, 100), (900, 20)])))
}

@Test func otherSeriesAreNoPanorama() {
    // Stillgehalten, leicht verwackelt, hin und her, dreimal etwas anderes, schräg
    #expect(!PanShots.isPanorama(frames([(300, 100), (300, 100), (300, 100), (300, 100)])))
    #expect(!PanShots.isPanorama(frames([(300, 100), (308, 95), (299, 104), (312, 100)])))
    #expect(!PanShots.isPanorama(frames([(300, 100), (380, 100), (300, 100), (380, 100)])))
    #expect(!PanShots.isPanorama(frames([(0, 100), (450, 40), (900, 190)])))
    #expect(!PanShots.isPanorama(frames([(300, 20), (360, 100), (420, 180)])))
    #expect(!PanShots.isPanorama(frames([(0, 100), (70, 100)])))
    // Nach drei Fotos ohne Schwenk steht es fest, mehr muss man nicht lesen
    #expect(PanShots.isRuledOut(frames([(300, 100), (300, 100), (300, 100)])) && !PanShots.isRuledOut(frames([(0, 100), (70, 100), (140, 100)])))
    #expect(!PanShots.isRuledOut(frames([(0, 100), (0, 100)])))
    // Einfarbig: sagt nichts
    let c = CGContext(data: nil, width: 200, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    #expect(!PanShots.isPanorama([c.makeImage()!, c.makeImage()!, c.makeImage()!]))
}

@Test func cameraNotesTellFocusFromExposure() {
    func n(_ tag: String, _ value: Any) -> SeriesLook { SeriesLook.notes([tag: value]) }
    #expect(n("DriveMode", "Focus Bracketing, Shot 12; Electronic shutter") == SeriesLook(focus: true))
    #expect(n("FocusShiftShooting", "On: Frame 46 of 90") == SeriesLook(focus: true) && n("FocusBracketing", "Enable") == SeriesLook(focus: true))
    #expect(n("DriveMode", "AE Auto Bracketing, Shot 2; Mechanical shutter") == SeriesLook(exposure: true))
    #expect(n("ShootingMode", "Continuous, Exposure Bracketing") == SeriesLook(exposure: true))
    for v in ["Single Shot", "Sequential, Shot 5", "Continuous, Auto ISO", "WB Bracketing, Shot 1"] { #expect(n("DriveMode", v) == SeriesLook()) }
    #expect(n("FocusShiftShooting", "Off") == SeriesLook() && n("FocusBracketing", "Disable") == SeriesLook() && n("DriveMode", 0) == SeriesLook())
}

@Test func kindTakesTheSurestHint() {
    let shots = (0..<3).map { BurstSeries.Shot(ids: ["\($0)"], time: Double($0)) }
    let plain = BurstSeries(shots: shots), bias = BurstSeries(shots: shots, kind: .exposure, stack: "verschieden")
    #expect(plain.kind(nil) == .burst && plain.why(nil) == nil && plain.why(SeriesLook()) == nil)
    #expect(plain.kind(SeriesLook(panorama: true)) == .panorama && plain.why(SeriesLook(panorama: true)) != nil)
    #expect(bias.kind(SeriesLook()) == .exposure && bias.kind(SeriesLook(focus: true)) == .focus)
    // Was gesperrt ist, hat immer einen Grund - und umgekehrt
    for look in [nil, SeriesLook(), SeriesLook(focus: true), SeriesLook(exposure: true), SeriesLook(panorama: true)] {
        for s in [plain, bias] { #expect((s.kind(look) == .burst) == (s.why(look) == nil)) }
    }
}

@Test func finishedPanoramaMarksItsSource() {
    #expect(BurstSeries.panoramaSource("Berg_0050_Panorama") == "Berg_0050" && BurstSeries.panoramaSource("Berg_0050-Pano") == "Berg_0050")
    #expect(BurstSeries.panoramaSource("Berg_0050_HDR_Panorama") == "Berg_0050" && BurstSeries.panoramaSource("Berg_0050_Panorama 1") == "Berg_0050")
    #expect(BurstSeries.panoramaSource("Panorama") == nil && BurstSeries.panoramaSource("Berg_0050") == nil && BurstSeries.panoramaSource("Panoramaweg_12") == nil)
    let d = URL(fileURLWithPath: "/tmp/S/Capture")
    func photo(_ n: String) -> PhotoSet { PhotoSet(dir: d, stem: (n as NSString).deletingPathExtension, images: [d.appendingPathComponent(n)], sidecars: [], rating: nil, primarySize: 1, totalSize: 1, modified: .distantPast) }
    let sets = ["a.ORF", "b.ORF", "c.ORF", "c_Panorama.dng", "x.ORF", "y.ORF", "z.ORF"].map(photo)
    let times = [0.0, 1, 2, 0, 60, 61, 62]
    let info = Dictionary(uniqueKeysWithValues: zip(sets, times).map { ($0.id, ShotInfo(time: $1, camera: "OM")) })
    let found = BurstSeries.find(in: sets, info: info, gap: 1)
    // Das fertige Panorama ist selbst kein Foto der Serie
    #expect(found.map(\.shots.count) == [3, 3] && found.map(\.kind) == [.panorama, .burst])
}

@Test func looksAreReadAndStored() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SeriesLook-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    func series(_ name: String, _ at: [(Int, Int)], step: Double) throws -> (BurstSeries, [PhotoSet]) {
        let sets = try frames(at).enumerated().map { i, image in
            let u = dir.appendingPathComponent("\(name)\(i).jpg")
            let dest = try #require(CGImageDestinationCreateWithURL(u as CFURL, "public.jpeg" as CFString, 1, nil))
            CGImageDestinationAddImage(dest, image, nil)
            #expect(CGImageDestinationFinalize(dest))
            return PhotoSet(dir: dir, stem: "\(name)\(i)", images: [u], sidecars: [], rating: nil, primarySize: 1, totalSize: 1, modified: .distantPast)
        }
        return (BurstSeries(shots: sets.enumerated().map { .init(ids: [$1.id], time: Double($0) * step) }), sets)
    }
    let pan = [(0, 100), (70, 100), (140, 100), (210, 100)]
    let all = try [series("pan", pan, step: 2), series("still", [(300, 100), (300, 100), (300, 100)], step: 2), series("schnell", pan, step: 0.1)]
    let sets = Dictionary(uniqueKeysWithValues: all.flatMap(\.1).map { ($0.id, $0) })
    let jobs = all.compactMap { SeriesLook.Job($0.0, sets: sets) }
    #expect(jobs.count == 3)
    actor Found { var looks: [String: SeriesLook] = [:]; func add(_ l: [String: SeriesLook]) { looks.merge(l) { a, _ in a } } }
    let found = Found()
    await SeriesLook.read(jobs, parallel: 2) { await found.add($0) }
    let looks = await found.looks
    #expect(jobs.map { looks[$0.key]?.panorama } == [true, false, false])
    let store = SeriesLook.Store(dir.appendingPathComponent("x/art.plist"))
    #expect(store.load().isEmpty)
    store.save(looks)
    #expect(store.load() == looks)
    // Foto weg: kein Ergebnis, statt „kein Panorama“ zu merken
    try FileManager.default.removeItem(at: dir.appendingPathComponent("pan2.jpg"))
    #expect(await SeriesLook.read(jobs[0]) == nil)
    #expect(SeriesLook.Job(all[0].0, sets: [:]) == nil)
}

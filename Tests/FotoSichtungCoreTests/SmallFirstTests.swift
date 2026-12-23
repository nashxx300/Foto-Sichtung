import Foundation
import ImageIO
import Testing
@testable import FotoSichtungCore

private actor Log {
    var names: [String] = [], running = 0, most = 0, heavy = 0, mostHeavy = 0
    func start(_ n: String, _ isHeavy: Bool) { names.append(n); running += 1; most = max(most, running); if isHeavy { heavy += 1; mostHeavy = max(mostHeavy, heavy) } }
    func stop(_ isHeavy: Bool) { running -= 1; if isHeavy { heavy -= 1 } }
}

private func wait(_ ok: () async -> Bool) async -> Bool {
    for _ in 0..<2000 { if await ok() { return true }; try? await Task.sleep(for: .milliseconds(2)) }
    return false
}

@Test func smallFilesGoFirst() async {
    let queue = SmallFirst(slots: 3, heavySlots: 1), log = Log(), mb: Int64 = 1_000_000
    // Alles belegt, bis die Schlange steht
    for _ in 0..<3 { #expect(await queue.enter(mb)) }
    let files: [(String, Int64)] = [("groß 400", 400), ("groß 120", 120), ("klein 1", 5), ("groß 300", 300), ("klein 2", 20), ("klein 3", 1)]
    await withTaskGroup(of: Void.self) { g in
        for (i, f) in files.enumerated() {
            g.addTask {
                guard await queue.enter(f.1 * mb) else { return }
                let isHeavy = f.1 >= 25
                await log.start(f.0, isHeavy)
                try? await Task.sleep(for: .milliseconds(5))
                await log.stop(isHeavy)
                await queue.leave(f.1 * mb)
            }
            #expect(await wait { await queue.waiting == i + 1 })
        }
        for _ in 0..<3 { await queue.leave(mb) }
    }
    let names = await log.names
    // Erst die kleinen, dann die großen, davon die kleinste zuerst und immer nur eine
    #expect(Set(names.prefix(3)) == ["klein 1", "klein 2", "klein 3"] && names.suffix(3) == ["groß 120", "groß 300", "groß 400"], "\(names)")
    #expect(await log.most <= 3)
    #expect(await log.mostHeavy == 1)
    #expect(await queue.waiting == 0)
}

@Test func scrolledAwayLeavesTheQueue() async {
    let queue = SmallFirst(slots: 1, heavySlots: 1)
    #expect(await queue.enter(1))
    let gone = Task { await queue.enter(2) }, stays = Task { await queue.enter(3) }
    #expect(await wait { await queue.waiting == 2 })
    gone.cancel()
    #expect(await gone.value == false)
    #expect(await queue.waiting == 1)
    await queue.leave(1)
    #expect(await stays.value)
    // Schon vor dem Einreihen abgebrochen: belegt keinen Platz
    let late = Task { () -> Bool in while !Task.isCancelled { await Task.yield() }; return await queue.enter(1) }
    late.cancel()
    #expect(await late.value == false)
    await queue.leave(3)
    #expect(await queue.enter(1))
}

@Test func costKnowsEmbeddedPreviews() {
    let big: Int64 = 60_000_000
    #expect(SmallFirst.cost(ext: "NEF", size: big, embedded: true) < SmallFirst.heavyBytes && SmallFirst.cost(ext: "mov", size: big) < SmallFirst.heavyBytes)
    #expect(SmallFirst.cost(ext: "tif", size: big) == big && SmallFirst.cost(ext: "DNG", size: big) == big && SmallFirst.cost(ext: "jpg", size: 8) == 8)
}

@Test func quickPreviewReadsPhotosItself() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("QuickPreview-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let ctx = try #require(CGContext(data: nil, width: 900, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let image = try #require(ctx.makeImage())
    let jpg = dir.appendingPathComponent("a.JPG")
    let dest = try #require(CGImageDestinationCreateWithURL(jpg as CFURL, "public.jpeg" as CFString, 1, nil))
    // Hochkant aufgenommen: muss gedreht ankommen
    CGImageDestinationAddImage(dest, image, [kCGImagePropertyOrientation: 6] as CFDictionary)
    #expect(CGImageDestinationFinalize(dest))
    let small = try #require(await QuickPreview.image(jpg, edge: 300))
    #expect(small.width == 200 && small.height == 300)
    // Kein RAW mit Vorschau, kaputt oder weg: nichts, dann übernimmt der Vorschaudienst
    let raw = dir.appendingPathComponent("b.nef")
    try Data("kein Foto".utf8).write(to: raw)
    #expect(await QuickPreview.image(raw, edge: 300) == nil)
    #expect(await QuickPreview.image(dir.appendingPathComponent("weg.jpg"), edge: 300) == nil)
    #expect(QuickPreview.isPossible("ORF") && QuickPreview.isPossible("HEIC") && !QuickPreview.isPossible("tif") && !QuickPreview.isPossible("mov"))
}

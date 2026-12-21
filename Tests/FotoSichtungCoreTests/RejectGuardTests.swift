import Testing
import Foundation
@testable import FotoSichtungCore

private func fake(_ path: String, rating: Int? = nil) -> PhotoSet {
    let u = URL(fileURLWithPath: path)
    return PhotoSet(dir: u.deletingLastPathComponent(), stem: u.deletingPathExtension().lastPathComponent, images: [u],
                    sidecars: [], rating: rating, primarySize: 10, totalSize: 10, modified: Date())
}

@Test func rejectGuardBlocksMissingOrRejectedOriginal() {
    let copy = fake("/t/a/IMG_1 2.JPG")
    #expect(RejectGuard.blocker(copy: copy, original: nil) == "Original nicht gefunden")
    #expect(RejectGuard.blocker(copy: copy, original: fake("/t/a/IMG_1.JPG", rating: 1)) == "Original ist selbst aussortiert")
    #expect(RejectGuard.blocker(copy: copy, original: fake("/t/a/IMG_1.JPG", rating: -1)) == "Original ist selbst aussortiert")
    #expect(RejectGuard.blocker(copy: copy, original: fake("/t/a/IMG_1.JPG", rating: 3)) == nil)
    #expect(RejectGuard.blocker(copy: copy, original: copy) != nil)
}

@Test func rejectGuardBlocksOriginalInTrashOrGreenSelection() {
    let copy = fake("/t/a/IMG_1 2.JPG")
    #expect(RejectGuard.blocker(copy: copy, original: fake("/t/S/Trash/IMG_1.JPG")) != nil)
    #expect(RejectGuard.blocker(copy: copy, original: fake("/t/_Trash_Sichtung/S/IMG_1.JPG")) != nil)
    #expect(RejectGuard.blocker(copy: copy, original: fake("/t/_Gruen_Auswahl/S/IMG_1.JPG")) != nil)
    // Liegt die Kopie selbst in der grünen Auswahl, ist das Original dort nicht schlechter
    #expect(RejectGuard.blocker(copy: fake("/t/_Gruen_Auswahl/S/IMG_1 2.JPG"), original: fake("/t/_Gruen_Auswahl/S/IMG_1.JPG")) == nil)
}

@Test func rejectGuardMutualAndChainProposalsOnlyFirstPasses() {
    let a = fake("/t/a/A.JPG"), b = fake("/t/a/B.JPG"), c = fake("/t/a/C.JPG")
    // A -> Original B, danach B -> Original A (gegenseitig)
    var rejected = Set<String>(), relied = Set<String>()
    #expect(RejectGuard.blocker(copy: a, original: b, rejectedNow: rejected, reliedOn: relied) == nil)
    rejected.insert(a.id); relied.insert(b.id)
    #expect(RejectGuard.blocker(copy: b, original: a, rejectedNow: rejected, reliedOn: relied) != nil)
    // Kette A -> B, B -> C: B ist Original der schon aussortierten A
    #expect(RejectGuard.blocker(copy: b, original: c, rejectedNow: rejected, reliedOn: relied) != nil)
    // Umgekehrte Reihenfolge der Kette: B -> C zuerst, dann A -> B (B ist schon aussortiert)
    #expect(RejectGuard.blocker(copy: a, original: b, rejectedNow: [b.id], reliedOn: [c.id]) != nil)
}

@Test func rejectGuardBulkSkipsExtraWorkAndSelects() {
    let orig = fake("/t/S/Capture/IMG_1.JPG")
    #expect(RejectGuard.blocker(copy: fake("/t/S/Capture/IMG_1 2.JPG"), original: orig, bulk: true) == nil)
    #expect(RejectGuard.blocker(copy: fake("/t/S/Capture/IMG_1 2.JPG", rating: 4), original: orig, bulk: true) != nil)
    #expect(RejectGuard.blocker(copy: fake("/t/S/Capture/IMG_1 2.JPG", rating: 4), original: orig) == nil)
    #expect(RejectGuard.blocker(copy: fake("/t/S/Selects/IMG_1 2.JPG"), original: orig, bulk: true) == "liegt in Selects/Output")
    #expect(RejectGuard.blocker(copy: fake("/t/S/Output/IMG_1 2.JPG"), original: orig, bulk: true) != nil)
}

@Test func findCopiesPrefersExemplarWithMoreWorkAndNeverTrashOrRejected() throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("FotoSichtungTests-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: dir) }
    let content = Data(repeating: 7, count: 4000)
    func make(_ rel: String) throws -> URL {
        let u = dir.appendingPathComponent(rel)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: u)
        return u
    }
    // Das Exemplar mit Zeitstempel hat 4 Sterne -> es ist das Original, die schlichte Datei die Kopie
    let plain = try make("a/IMG_1.JPG")
    let stamped = try make("a/20250503_232705_IMG_1.JPG")
    var sets = [plain, stamped].compactMap { Scanner.set(containing: $0) }
    sets[sets.firstIndex { $0.stem != "IMG_1" }!].rating = 4
    var m = DuplicateDetector.findCopies(in: sets)
    #expect(m.count == 1)
    #expect(m[0].original.stem == "20250503_232705_IMG_1")
    #expect(m[0].duplicate.stem == "IMG_1")

    // Ein Exemplar mit 1★ ist nie Original eines guten, auch mit kürzerem Pfad
    sets = [plain, stamped].compactMap { Scanner.set(containing: $0) }
    sets[sets.firstIndex { $0.stem == "IMG_1" }!].rating = 1
    m = DuplicateDetector.findCopies(in: sets)
    #expect(m.count == 1)
    #expect(m[0].original.stem == "20250503_232705_IMG_1")

    // Im Trash: nie Original
    let trashed = try make("S/Trash/IMG_2.JPG")
    let good = try make("S/Capture/20250503_232705_IMG_2.JPG")
    m = DuplicateDetector.findCopies(in: [trashed, good].compactMap { Scanner.set(containing: $0) })
    #expect(m.count == 1)
    #expect(m[0].original.stem == "20250503_232705_IMG_2")
    #expect(m[0].duplicate.stem == "IMG_2")
}

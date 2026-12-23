import Foundation
import Testing
@testable import FotoSichtungCore

/// Zählt, wie oft wirklich gelesen wird
private final class Reads { var count = 0 }

@Test func hashCacheReadsOnlyNewAndChangedFiles() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("HashCache-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: base) }
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    let photo = base.appendingPathComponent("a.jpg"), store = base.appendingPathComponent("tief/Vergleich.plist")
    func write(_ s: String) throws { try s.write(to: photo, atomically: false, encoding: .utf8) }
    try write("eins")
    let reads = Reads()
    func value(_ c: HashCache, _ p: HashCache.Part = .quick) -> String? { c.value(p, photo) { reads.count += 1; return try FileIdentity.quickHash($0) } }

    // Eben erst geschrieben: lesen ja, merken nein
    let fresh = HashCache(store)
    let first = value(fresh)
    #expect(first != nil && value(fresh) == first && reads.count == 2)

    // Die Änderungszeit lässt sich nicht zurückstellen, also warten
    Thread.sleep(forTimeInterval: 5.1)
    #expect(value(fresh) == first && value(fresh) == first && reads.count == 3)
    // Jeder Prüfwert für sich
    #expect(value(fresh, .head) == first && reads.count == 4)
    fresh.save()

    let next = HashCache(store)
    #expect(value(next) == first && value(next, .head) == first && reads.count == 4)
    // Gleiche Größe und altes Datum, aber anderer Inhalt: Die Änderungszeit verrät es
    let date = try FileManager.default.attributesOfItem(atPath: photo.path)[.modificationDate]!
    try write("zwei")
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: photo.path)
    let second = value(next)
    #expect(second != nil && second != first && reads.count == 5)

    // Unlesbar gewordenes Gedächtnis: neu lesen; fehlende Datei: nil
    try Data("kaputt".utf8).write(to: store)
    #expect(value(HashCache(store)) == second && reads.count == 6)
    try FileManager.default.removeItem(at: photo)
    #expect(value(next) == nil && reads.count == 6)
}

@Test func copiesAreTheSameWithAndWithoutCache() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("HashCache-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: base) }
    let big = Data(repeating: 1, count: 5 << 20)
    var changed = big
    changed[(5 << 20) / 2 + 100] = 9
    let files = ["a/IMG_1.jpg": Data("foto".utf8), "b/IMG_1 2.jpg": Data("foto".utf8), "b/Strand.jpg": Data("foto".utf8), "a/x.jpg": Data("otto".utf8),
                 "a/eins.jpg": big, "b/zwei.jpg": changed, "b/drei.jpg": big]
    for (path, data) in files {
        let u = base.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: u)
    }
    Thread.sleep(forTimeInterval: 5.1)
    let sets = Scanner.scan(root: base, recursive: true)
    let store = base.appendingPathComponent("Vergleich.plist")
    for anyName in [true, false] {
        let plain = Set(DuplicateDetector.findCopies(in: sets, anyName: anyName).map(\.duplicate.id))
        #expect(plain.count == (anyName ? 3 : 1))
        let cache = HashCache(store)
        // Erst lesen, dann aus dem Gedächtnis, dann aus der Datei
        for c in [cache, cache, HashCache(store)] {
            #expect(Set(DuplicateDetector.findCopies(in: sets, anyName: anyName, cache: c).map(\.duplicate.id)) == plain)
            c.save()
        }
    }
}

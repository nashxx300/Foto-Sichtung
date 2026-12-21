import Foundation
import Testing
@testable import FotoSichtungCore

/// Ordner mit Dummy-Dateien im Temp-Verzeichnis (nie im echten Archiv)
private func folder(_ files: [String: String]) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("Schutz-\(UUID().uuidString)", isDirectory: true)
    for (name, text) in files {
        let u = dir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: u)
    }
    return dir
}

private func set(_ name: String, in dir: URL) throws -> PhotoSet {
    let file = dir.appendingPathComponent(name)
    return try #require(Scanner.scanDirectory(file.deletingLastPathComponent()).first { $0.displayName == file.lastPathComponent })
}

// MARK: Bewertungen schreiben

@Test(.enabled(if: Metadata.exiftoolPath != nil, "braucht exiftool (brew install exiftool)"))
func ratingsAreWrittenTogether() throws {
    let dir = try folder(["a.NEF": "a", "a.xmp": Metadata.minimalXMP(rating: 3), "b.NEF": "b", "b.xmp": Metadata.minimalXMP(rating: 0),
                          "c.jpg": "c", "weg.jpg": "w"])
    defer { try? FileManager.default.removeItem(at: dir) }
    let sets = Scanner.scanDirectory(dir)
    try FileManager.default.removeItem(at: dir.appendingPathComponent("weg.jpg"))

    let result = Metadata.writeRatings(1, for: sets)
    #expect(result.count == 4)
    for s in sets where s.stem != "weg" {
        #expect(Metadata.rating(xmpFile: dir.appendingPathComponent(s.stem + ".xmp")) == 1)
        let created = try #require(result[s.id]).get()
        // Nur für das Foto ohne Sidecar entsteht eine neue
        #expect(created?.lastPathComponent == (s.stem == "c" ? "c.xmp" : nil))
    }
    let missing = try #require(sets.first { $0.stem == "weg" })
    let gone = try #require(result[missing.id])
    #expect(throws: ToolError.self) { try gone.get() }
    #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("weg.xmp").path))
}

@Test(.enabled(if: Metadata.exiftoolPath != nil, "braucht exiftool (brew install exiftool)"))
func oneBrokenSidecarDoesNotStopTheOthers() throws {
    let dir = try folder(["a.NEF": "a", "a.xmp": Metadata.minimalXMP(rating: 3), "b.NEF": "b", "b.xmp": "kein XMP"])
    defer { try? FileManager.default.removeItem(at: dir) }
    let a = try set("a.NEF", in: dir), b = try set("b.NEF", in: dir)
    let result = Metadata.writeRatings(1, for: [a, b])
    let good = try #require(result[a.id]), bad = try #require(result[b.id])
    #expect(throws: Never.self) { try good.get() }
    #expect(throws: ToolError.self) { try bad.get() }
    #expect(Metadata.rating(xmpFile: dir.appendingPathComponent("b.xmp")) == nil)
    #expect(Metadata.rating(xmpFile: dir.appendingPathComponent("a.xmp")) == 1)
}

@Test(.enabled(if: Metadata.exiftoolPath != nil, "braucht exiftool (brew install exiftool)"))
func ratingNeverLandsOnPhotoWithOtherCase() throws {
    let dir = try folder(["foo.NEF": "a", "foo.xmp": Metadata.minimalXMP(rating: 4), "FOO.jpg": "b"])
    defer { try? FileManager.default.removeItem(at: dir) }
    // Auf Dateisystemen, die Groß- und Kleinschreibung unterscheiden, sind es einfach zwei Dateien
    guard FileManager.default.fileExists(atPath: dir.appendingPathComponent("FOO.xmp").path) else { return }
    let other = try set("FOO.jpg", in: dir)
    #expect(throws: ToolError.self) { try Metadata.writeRating(1, for: other) }
    #expect(Metadata.rating(xmpFile: dir.appendingPathComponent("foo.xmp")) == 4)
    #expect(Metadata.currentRating(of: other) == nil)
    // Das Foto, dem die Sidecar gehört, lässt sich weiter bewerten
    _ = try Metadata.writeRating(2, for: set("foo.NEF", in: dir))
    #expect(Metadata.rating(xmpFile: dir.appendingPathComponent("foo.xmp")) == 2)
}

// MARK: Vor dem Löschen

@Test func currentRatingSeesChangesSinceScan() throws {
    let dir = try folder(["a.NEF": "a", "a.xmp": Metadata.minimalXMP(rating: 1), "b.NEF": "b", "c.NEF": "c", "c.xmp": Metadata.minimalXMP(rating: 1)])
    defer { try? FileManager.default.removeItem(at: dir) }
    let a = try set("a.NEF", in: dir), b = try set("b.NEF", in: dir), c = try set("c.NEF", in: dir)
    #expect(a.rating == 1 && b.rating == nil)
    // Ein anderes Fotoprogramm ändert die Bewertung bzw. legt eine neue Sidecar an
    try Metadata.minimalXMP(rating: 5).write(to: dir.appendingPathComponent("a.xmp"), atomically: true, encoding: .utf8)
    try Metadata.minimalXMP(rating: 4).write(to: dir.appendingPathComponent("b.xmp"), atomically: true, encoding: .utf8)
    try Metadata.minimalXMP(rating: 0).write(to: dir.appendingPathComponent("c.xmp"), atomically: true, encoding: .utf8)
    let now = Metadata.currentRatings(of: [a, b, c])
    #expect(now[a.id] == .some(5))
    #expect(now[b.id] == .some(4))
    #expect(now[c.id] == .some(nil))
}

@Test func lastCopyWarnsOnlyWhenNothingIsLeft() {
    let links = [("o", "k1"), ("o", "k2"), ("x", "y")]
    func lost(_ deleting: Set<String>, missing: Set<String> = []) -> [[String]] {
        LastCopy.lost(deleting: deleting, links: links) { !missing.contains($0) }
    }
    // Es bleibt etwas übrig
    #expect(lost(["k1", "k2"]).isEmpty)
    #expect(lost(["o", "k1"]).isEmpty)
    #expect(lost(["o", "einzeln"]).isEmpty)
    // Alle Exemplare, auch wenn eines vorher schon verschwunden ist
    #expect(lost(["o", "k1", "k2"]) == [["k1", "k2", "o"]])
    #expect(lost(["o", "k1"], missing: ["k2"]) == [["k1", "o"]])
    #expect(lost(["o", "k1", "k2", "x", "y"]).count == 2)
    // Ein einzelnes Foto zu löschen ist kein Versehen mit Kopie und Original
    #expect(lost(["k1"], missing: ["o", "k2"]).isEmpty)
}

// MARK: Als Original

@Test func preferSwapsOriginalOfDetectedCopies() throws {
    let dir = try folder(["IMG_1.jpg": "eins", "IMG_1 2.jpg": "eins", "IMG_1 3.jpg": "eins"])
    defer { try? FileManager.default.removeItem(at: dir) }
    let found = DuplicateDetector.findCopies(in: Scanner.scanDirectory(dir))
    #expect(Swift.Set(found.map(\.original.displayName)) == ["IMG_1.jpg"])
    let wanted = try set("IMG_1 2.jpg", in: dir).id
    let swapped = DuplicateDetector.prefer([wanted], in: found)
    #expect(Swift.Set(swapped.map(\.original.id)) == [wanted])
    #expect(Swift.Set(swapped.map(\.duplicate.displayName)) == ["IMG_1.jpg", "IMG_1 3.jpg"])
    #expect(swapped.allSatisfy { !Proposal(path: $0.duplicate.id, stars: 1, reason: $0.reason, original: $0.original.id).isVersion })
    #expect(DuplicateDetector.prefer([], in: found) == found)
}

@Test func preferKeepsOriginalWithMoreFiles() throws {
    // Nur das Original hat das RAW: als „Kopie“ ginge es mit verloren
    let dir = try folder(["IMG_1.jpg": "eins", "IMG_1.NEF": "roh", "IMG_1 2.jpg": "eins"])
    defer { try? FileManager.default.removeItem(at: dir) }
    let found = DuplicateDetector.findCopies(in: Scanner.scanDirectory(dir))
    #expect(found.count == 1)
    #expect(try DuplicateDetector.prefer([set("IMG_1 2.jpg", in: dir).id], in: found) == found)
}

// MARK: Nachschlagen

@Test func setIndexFindsAndNeverGuesses() throws {
    let dir = try folder(["a.jpg": "a", "b.jpg": "b", "c.jpg": "c"])
    defer { try? FileManager.default.removeItem(at: dir) }
    var sets = Scanner.scanDirectory(dir).sorted { $0.id < $1.id }
    let index = SetIndex(sets)
    for (i, s) in sets.enumerated() { #expect(index.position(of: s.id, in: sets) == i) }
    #expect(index.position(of: "fehlt", in: sets) == nil)
    // Liste geändert, Index nicht: lieber nichts als ein falsches Foto
    let last = sets[2].id
    sets.removeFirst()
    #expect(index.position(of: last, in: sets) == nil)
    #expect(index.position(of: last, in: []) == nil)
}

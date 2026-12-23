import Foundation
import Testing
@testable import FotoSichtungCore

/// Zwei Sessions und ein Foto direkt im Hauptordner, alles im Temp-Ordner (der über einen Link erreichbar ist: /var → /private/var)
private final class Archive {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("Aktualisieren-\(UUID().uuidString)", isDirectory: true)
    let cache: ReadCache
    init() throws {
        cache = ReadCache(FileManager.default.temporaryDirectory.appendingPathComponent("Aktualisieren-Cache-\(UUID().uuidString)"))
        for f in ["oben.jpg", "S1/Capture/a.jpg", "S1/Capture/b.jpg", "S1/Output/c.jpg", "S10/Capture/d.jpg"] { try write(f, f) }
    }
    deinit { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: cache.base) }
    func write(_ path: String, _ text: String) throws {
        let u = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: u)
    }
    func remove(_ path: String) throws { try FileManager.default.removeItem(at: root.appendingPathComponent(path)) }
    func path(_ p: String) -> String { root.plainPath + "/" + p }
    func scan() -> [PhotoSet] { FotoSichtungCore.Scanner.scan(root: root, recursive: true) }
    func read(_ p: String, isLocal: Bool) -> [PhotoSet]? { FolderRefresh.read(path(p), in: root, isLocal: isLocal, cache: isLocal ? nil : cache) }
}

private func names(_ sets: [PhotoSet]) -> [String] { sets.map(\.stem).sorted() }

@Test(arguments: [true, false]) func refreshGivesTheSameAsScanningEverything(isLocal: Bool) throws {
    let a = try Archive()
    let old = a.scan()
    #expect(old.count == 5)
    // Unverändert: gleiche Ids, nichts gemeldet, Reihenfolge bleibt
    let same = FolderRefresh.merge(old, with: try #require(a.read("S1", isLocal: isLocal)), in: a.path("S1"))
    #expect(same.changes.isEmpty && same.sets.map(\.id) == old.map(\.id))

    // Im Finder gelöscht, dazugelegt, verändert und in einem anderen Programm bewertet; in S10 ebenso, das bleibt unbemerkt
    try a.remove("S1/Capture/a.jpg")
    try a.write("S1/Neu/e.jpg", "e")
    try a.write("S1/Output/c.jpg", "länger als vorher")
    try Metadata.minimalXMP(rating: 4).write(to: a.root.appendingPathComponent("S1/Capture/b.xmp"), atomically: true, encoding: .utf8)
    try a.write("S10/Capture/f.jpg", "f")
    let r = FolderRefresh.merge(old, with: try #require(a.read("S1", isLocal: isLocal)), in: a.path("S1"))
    #expect(names(r.sets) == ["b", "c", "d", "e", "oben"])
    #expect(r.changes.gone.count == 1 && r.changes.added.count == 1 && r.changes.changed.count == 2)
    #expect(r.sets.first { $0.stem == "b" }?.rating == 4 && r.sets.allSatisfy(\.isRead))
    let full = Dictionary(uniqueKeysWithValues: a.scan().map { ($0.id, $0) })
    for s in r.sets { #expect(full[s.id] == s, "\(s.stem)") }
}

@Test(arguments: [true, false]) func refreshTellsGoneFromUnreadable(isLocal: Bool) throws {
    let a = try Archive()
    let old = a.scan()
    // Ganzer Ordner im Finder gelöscht: seine Fotos fallen weg, S10 mit ähnlichem Namen bleibt
    try a.remove("S1")
    let gone = FolderRefresh.merge(old, with: try #require(a.read("S1", isLocal: isLocal)), in: a.path("S1"))
    #expect(names(gone.sets) == ["d", "oben"] && gone.changes.gone.count == 3)
    // Hauptordner weg (Laufwerk abgezogen): keine Aussage, nicht „alles gelöscht“
    try FileManager.default.moveItem(at: a.root, to: a.root.appendingPathExtension("weg"))
    defer { try? FileManager.default.moveItem(at: a.root.appendingPathExtension("weg"), to: a.root) }
    #expect(a.read("S10", isLocal: isLocal) == nil && a.read("S1", isLocal: isLocal) == nil)
    // Außerhalb oder der Hauptordner selbst: nicht hier
    #expect(FolderRefresh.read("/anderswo", in: a.root, isLocal: isLocal, cache: nil) == nil)
    #expect(FolderRefresh.read(a.root.plainPath, in: a.root, isLocal: isLocal, cache: nil) == nil)
}

@Test func refreshKeepsWhatWasJustRated() throws {
    let a = try Archive()
    var old = a.scan()
    let fresh = try #require(a.read("S1", isLocal: true))
    let i = try #require(old.firstIndex { $0.stem == "b" })
    old[i].rating = 1
    let r = FolderRefresh.merge(old, with: fresh, in: a.path("S1"), keep: [old[i].id])
    #expect(r.sets[i].rating == 1 && r.changes.isEmpty)
    #expect(FolderRefresh.merge(old, with: fresh, in: a.path("S1")).sets[i].rating == nil)
}

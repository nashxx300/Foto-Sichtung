import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import FotoSichtungCore

/// Legt eine Session-Struktur mit Dummy-Dateien in einem Temp-Ordner an (nie im echten Archiv).
private func makeSession() throws -> URL {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("FotoSichtungTests-\(UUID().uuidString)")
    let session = root.appendingPathComponent("Ses-001_Test")
    let capture = session.appendingPathComponent("Capture")
    for d in ["Capture", "Selects", "Output", "Trash", "Variants/a 1.landscape", "Variants/stack 1.landscape"] {
        try fm.createDirectory(at: session.appendingPathComponent(d), withIntermediateDirectories: true)
    }
    func write(_ path: String, _ text: String = "x") throws {
        try text.write(to: session.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }
    try write("Capture/a.NEF", String(repeating: "x", count: 2000))
    try write("Capture/a.JPG")
    try write("Capture/a.xmp", Metadata.minimalXMP(rating: 1))
    try write("Capture/a.NEF.edit")
    try write("Capture/b.NEF")
    try write("Capture/b.XMP", "<x:xmpmeta><rdf:Description xmp:Rating=\"4\"/></x:xmpmeta>")
    try write("Capture/notes.txt")
    try write("Variants/a 1.landscape/project.json", #"{"relativePaths":["../Capture/a.NEF"]}"#)
    try write("Variants/stack 1.landscape/project.json", #"{"relativePaths":["../Capture/a.NEF","../Capture/b.NEF"]}"#)
    _ = capture
    return root
}

@Test func scanGroupsSets() throws {
    let root = try makeSession()
    defer { try? FileManager.default.removeItem(at: root) }
    let sets = Scanner.scan(root: root, recursive: true).sorted { $0.stem < $1.stem }

    #expect(sets.map(\.stem) == ["a", "b"])
    let a = sets[0]
    #expect(a.typeLabel == "NEF")
    #expect(a.images.map(\.lastPathComponent) == ["a.NEF", "a.JPG"])
    #expect(Set(a.sidecars.map(\.lastPathComponent)) == ["a.xmp", "a.NEF.edit"])
    #expect(a.rating == 1)
    #expect(a.primarySize == 2000)
    #expect(sets[1].rating == 4)

    // Direkter Scan einer Session findet Capture/Selects/Output/Trash auch bei recursive = false
    let session = root.appendingPathComponent("Ses-001_Test")
    let directSets = Scanner.scan(root: session, recursive: false).sorted { $0.stem < $1.stem }
    #expect(directSets.map(\.stem) == ["a", "b"])
}

@Test(.enabled(if: Metadata.exiftoolPath != nil, "braucht exiftool (brew install exiftool)"))
func writeRatingCreatesAndUpdatesSidecar() throws {
    let root = try makeSession()
    defer { try? FileManager.default.removeItem(at: root) }
    let capture = root.appendingPathComponent("Ses-001_Test/Capture")
    try FileManager.default.removeItem(at: capture.appendingPathComponent("b.XMP"))
    var b = Scanner.scanDirectory(capture).first { $0.stem == "b" }!
    #expect(b.rating == nil)

    let created = try Metadata.writeRating(3, for: b)
    #expect(created?.lastPathComponent == "b.xmp")
    #expect(Metadata.rating(xmpFile: created!) == 3)

    b.sidecars.append(created!)
    #expect(try Metadata.writeRating(1, for: b) == nil)
    #expect(Metadata.rating(xmpFile: created!) == 1)
    // 0 wird ausdrücklich geschrieben, damit eine eingebettete Bewertung nicht durchschlägt
    _ = try Metadata.writeRating(0, for: b)
    #expect(Metadata.rating(xmpFile: created!) == 0)
    #expect(Scanner.scanDirectory(capture).first { $0.stem == "b" }?.rating == nil)
}

@Test func sidecarsGoToImageWithFullFileName() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FotoSichtungTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    for name in ["foo.NEF", "foo.NEF.tif", "foo.NEF.edit", "foo.xmp", "foo.NEF.xmp"] {
        try "x".write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    let sets = Scanner.scanDirectory(dir)
    let raw = try #require(sets.first { $0.stem == "foo" })
    #expect(Set(raw.sidecars.map(\.lastPathComponent)) == ["foo.NEF.edit", "foo.xmp", "foo.NEF.xmp"])
    #expect(raw.xmpSidecar?.lastPathComponent == "foo.xmp")
    let tif = try #require(sets.first { $0.stem == "foo.NEF" })
    #expect(tif.sidecars.isEmpty)
}

@Test func sessionTrashNeedsExistingTrashFolder() throws {
    let root = try makeSession()
    defer { try? FileManager.default.removeItem(at: root) }
    let session = root.appendingPathComponent("Ses-001_Test")
    #expect(Deleter.sessionTrashDir(for: session.appendingPathComponent("Capture")) != nil)
    try FileManager.default.removeItem(at: session.appendingPathComponent("Trash"))
    #expect(Deleter.sessionTrashDir(for: session.appendingPathComponent("Capture")) == nil)
}

@Test func planFindsOwnAndSharedVariants() throws {
    let root = try makeSession()
    defer { try? FileManager.default.removeItem(at: root) }
    let sets = Scanner.scan(root: root, recursive: true)
    let a = sets.filter { $0.stem == "a" }

    let plan = Deleter.plan(a, target: .systemTrash)
    #expect(plan.variants.map(\.lastPathComponent) == ["a 1.landscape"])
    #expect(plan.sharedVariants.map(\.lastPathComponent) == ["stack 1.landscape"])

    let both = Deleter.plan(sets, target: .systemTrash)
    #expect(Set(both.variants.map(\.lastPathComponent)) == ["a 1.landscape", "stack 1.landscape"])
}

@Test func moveToSessionTrash() throws {
    let root = try makeSession()
    defer { try? FileManager.default.removeItem(at: root) }
    let session = root.appendingPathComponent("Ses-001_Test")
    let a = Scanner.scan(root: root, recursive: true).filter { $0.stem == "a" }

    let plan = Deleter.plan(a, target: .sessionTrash)
    #expect(plan.sets.count == 1 && plan.variants.isEmpty)
    let result = Deleter.execute(plan)
    #expect(result.errors.isEmpty)

    let fm = FileManager.default
    for f in ["Trash/a.NEF", "Trash/a.JPG", "Trash/a.xmp", "Trash/a.NEF.edit"] {
        #expect(fm.fileExists(atPath: session.appendingPathComponent(f).path), "\(f) fehlt")
    }
    #expect(!fm.fileExists(atPath: session.appendingPathComponent("Capture/a.NEF").path))
    #expect(fm.fileExists(atPath: session.appendingPathComponent("Capture/b.NEF").path))

    // Was schon im Trash liegt, wird nicht nochmal "in den Session-Trash" verschoben
    let again = Scanner.scan(root: root, recursive: true).filter { $0.stem == "a" }
    #expect(Deleter.plan(again, target: .sessionTrash).skipped.count == 1)
}

@Test func networkVolumeUsesMirroredTrashFolder() throws {
    let root = try makeSession()
    defer { try? FileManager.default.removeItem(at: root) }
    let fm = FileManager.default
    let session = root.appendingPathComponent("Ses-001_Test")
    // Temp-Ordner ist lokal -> normaler macOS-Papierkorb
    #expect(Deleter.networkTrashDir(for: session.appendingPathComponent("Capture/a.NEF")) == nil)

    // Netzlaufwerk simulieren: `root` spielt die Freigabe
    let a = Scanner.scan(root: root, recursive: true).filter { $0.stem == "a" }
    var plan = Deleter.plan(a, target: .systemTrash)
    let trash = root.appendingPathComponent(Deleter.networkTrashName)
    plan.networkTrash = [a[0].id: trash]
    let result = Deleter.execute(plan)
    #expect(result.errors.isEmpty)

    let moved = trash.appendingPathComponent("Ses-001_Test")
    for f in ["Capture/a.NEF", "Capture/a.JPG", "Capture/a.xmp", "Capture/a.NEF.edit",
              "Variants/a 1.landscape/project.json"] {
        #expect(fm.fileExists(atPath: moved.appendingPathComponent(f).path), "\(f) fehlt im Ersatz-Papierkorb")
        #expect(!fm.fileExists(atPath: session.appendingPathComponent(f).path), "\(f) liegt noch am Ursprung")
    }
    #expect(fm.fileExists(atPath: session.appendingPathComponent("Variants/stack 1.landscape").path))
    #expect(fm.fileExists(atPath: session.appendingPathComponent("Capture/b.NEF").path))
    // Der Ersatz-Papierkorb wird nicht mitgescannt
    #expect(Scanner.scan(root: root, recursive: true).allSatisfy { $0.stem != "a" })
}

@Test func matchingKeyStripsExtensions() {
    let dict = ["foo": 1, "foo.NEF": 2]
    #expect(Scanner.matchingKey(for: "foo.NEF.edit", in: dict) == "foo.NEF")
    #expect(Scanner.matchingKey(for: "foo.xmp", in: dict) == "foo")
    #expect(Scanner.matchingKey(for: "bar.xmp", in: dict) == nil)
}

@Test func proposalsLoadAndRemove() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FotoSichtungTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("vorschlaege.json")
    #expect(try Proposals.load(from: file).isEmpty)

    // Format wie qwen-harness/photo_tools.py es schreibt
    let json = """
    {"vorschlaege": [
      {"path": "\(dir.path)/a.NEF", "stars": 1, "reason": "unscharf", "created": "2026-10-29T11:06:22+01:00", "current_rating": null},
      {"path": "\(dir.path)/b.NEF", "stars": 4, "reason": "gut", "created": "2026-10-29T11:06:22+01:00", "current_rating": 2}
    ]}
    """
    try json.write(to: file, atomically: true, encoding: .utf8)
    let loaded = try Proposals.load(from: file)
    #expect(loaded.count == 2)
    #expect(loaded[Proposals.key(dir.path + "/a.NEF")]?.stars == 1)
    #expect(loaded[Proposals.key(dir.path + "/a.NEF")]?.reason == "unscharf")

    try Proposals.remove(paths: [dir.path + "/a.NEF"], from: file)
    let rest = try Proposals.load(from: file)
    #expect(rest.count == 1)
    #expect(rest[Proposals.key(dir.path + "/b.NEF")]?.stars == 4)
    // Zusatzfelder des Harness bleiben erhalten
    #expect(try String(contentsOf: file, encoding: .utf8).contains("current_rating"))
}

@Test func proposalsChangeOriginal() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FotoSichtungTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("vorschlaege.json")

    let orig = "\(dir.path)/Fokusreihe/DSC_4581.NEF"
    let dup = "\(dir.path)/Ses_Session/Capture/Test_0014.NEF"
    let json = """
    {"vorschlaege": [
      {"path": "\(dup)", "stars": 1, "reason": "Duplikat von \(orig)", "original": "\(orig)"}
    ]}
    """
    try json.write(to: file, atomically: true, encoding: .utf8)

    // Original und Duplikat umkehren (Session-Bild soll Original sein)
    try Proposals.changeOriginal(to: dup, in: orig, file: file)
    let loaded = try Proposals.load(from: file)
    #expect(loaded.count == 1)
    let swapped = loaded[Proposals.key(orig)]
    #expect(swapped != nil)
    #expect(swapped?.stars == 1)
    #expect(swapped?.original == dup)
    #expect(swapped?.reason.contains(dup) == true)
}

@Test func changeOriginalNeverProposesRawOfVersionGroup() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FotoSichtungTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("vorschlaege.json")
    let raw = "\(dir.path)/S/Capture/P_0166.ORF"
    let tif = "\(dir.path)/S/Output/P_0166-bearbeitet.tif"
    let dng = "\(dir.path)/S/Output/P_0166-bearbeitet.dng"
    try """
    {"vorschlaege": [
      {"path": "\(tif)", "stars": 1, "reason": "Version von \(raw) (TIFF-Bearbeitung)", "original": "\(raw)"},
      {"path": "\(dng)", "stars": 1, "reason": "Version von \(raw) (DNG (bearbeitet))", "original": "\(raw)"}
    ]}
    """.write(to: file, atomically: true, encoding: .utf8)

    // TIFF zum Original machen: das ORF bekommt KEIN 1★, der DNG zeigt jetzt auf das TIFF
    try Proposals.changeOriginal(to: tif, in: raw, file: file)
    let loaded = try Proposals.load(from: file)
    #expect(loaded[Proposals.key(raw)] == nil)
    #expect(loaded[Proposals.key(tif)] == nil)
    #expect(loaded[Proposals.key(dng)]?.original == tif)

    // Umgekehrt: das TIFF wird zur Version des neuen Originals. Jedes DNG gilt als mögliches Original-RAW (im Zweifel geschützt)
    try Proposals.changeOriginal(to: raw, in: tif, file: file)
    let back = try Proposals.load(from: file)
    #expect(back[Proposals.key(tif)]?.reason.hasPrefix("Version von") == true)
    #expect(Proposals.isOriginalRaw(raw) && Proposals.isOriginalRaw(dng) && !Proposals.isOriginalRaw(tif))
}

@Test func skipsNASFolders() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("FotoSichtungTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    for dir in ["Session", "#recycle/Session", "Session/@eaDir/a.NEF", "#snapshot"] {
        try FileManager.default.createDirectory(at: root.appendingPathComponent(dir), withIntermediateDirectories: true)
    }
    // Original, Kopie im NAS-Papierkorb und NAS-Vorschau - nur das Original zählt
    for path in ["Session/a.NEF", "#recycle/Session/a.NEF", "Session/@eaDir/a.NEF/SYNOPHOTO_THUMB_XL.jpg"] {
        try "x".write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }
    let sets = Scanner.scan(root: root, recursive: true)
    #expect(sets.map(\.displayName) == ["a.NEF"])
    #expect(sets.first?.dir.lastPathComponent == "Session")
}

@Test func skipsCachesAndCatalogPreviewsOfOtherPrograms() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("FotoSichtungTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    for path in ["Reise/a.NEF", "previews.exfoto/0/a.jpg", "Katalog/catalog.pmdb", "Katalog/proxies/000/x#a_NEF#01600.jpg",
                 "Katalog/neben.jpg", "Ohne Katalog/proxies/b.jpg"] {
        let u = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "x".write(to: u, atomically: true, encoding: .utf8)
    }
    // Cache-Paket und Vorschauen des Katalogs fallen weg; Fotos neben der Datenbank und ein gewöhnlicher Ordner „proxies“ bleiben
    let names = Set(Scanner.scan(root: root, recursive: true).map(\.displayName))
    #expect(names == ["a.NEF", "neben.jpg", "b.jpg"])
}

/// Die Abkürzung über den Hauptordner muss dieselben Schlüssel liefern, auch wenn der hinter einem Symlink liegt
@Test func keysFromTheRootMatchSingleLookups() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("FotoSichtungTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: base) }
    for p in ["Echt/a.jpg", "Echt/Müller/Reise/b.jpg", "Woanders/c.jpg"] {
        let u = base.appendingPathComponent(p)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "x".write(to: u, atomically: true, encoding: .utf8)
    }
    try FileManager.default.createSymbolicLink(at: base.appendingPathComponent("Verweis"), withDestinationURL: base.appendingPathComponent("Echt"))
    try FileManager.default.createSymbolicLink(at: base.appendingPathComponent("Echt/Innen"), withDestinationURL: base.appendingPathComponent("Woanders"))
    for root in [base, base.appendingPathComponent("Echt"), base.appendingPathComponent("Verweis/Müller"), base.resolvingSymlinksInPath()] {
        let sets = Scanner.scan(root: root, recursive: true)
        #expect(!sets.isEmpty)
        let single = Dictionary(uniqueKeysWithValues: sets.map { ($0.id, Proposals.key($0.primary.path)) })
        #expect(Proposals.keys(of: sets, scanned: root) == single)
        #expect(Proposals.keys(of: sets) == single)
    }
}

@Test func loadPhaseNamesTheRunningStep() {
    func now(scan: Bool = false, found: Int = 0, read: Int = 0, stars: (Int, Int)? = nil, copies: CopyProgress? = nil) -> LoadPhase? {
        .current(isScanning: scan, found: found, scanned: read, stars: stars, copies: copies)
    }
    #expect(now() == nil)
    // Solange gesucht wird, kennt niemand die Gesamtzahl
    let search = now(scan: true, found: 1234)
    #expect(search?.kind == .search && search?.done == 1234 && search?.fraction == nil && search?.number == 1 && search?.steps == 4)
    let read = now(scan: true, found: 1500, read: 300)
    #expect(read?.kind == .read && read?.fraction == 0.2 && read?.number == 2)
    // Die Kopien sind schon angekündigt, während die Sterne kommen
    #expect(now(stars: (10, 40), copies: CopyProgress(isComparing: true))?.kind == .stars)
    let find = now(copies: CopyProgress(done: 5, total: 10))
    #expect(find?.kind == .findCopies && find?.number == 3 && find?.isLast == false && find?.fraction == 0.5)
    let compare = now(copies: CopyProgress(isComparing: true))
    #expect(compare?.kind == .compareCopies && compare?.fraction == nil && compare?.number == 4 && compare?.isLast == true)
}

/// Muss dasselbe liefern wie `standardizedFileURL`, weil gemerkte Ordner und Auswahlen damit verglichen werden
@Test func plainPathMatchesStandardizedPath() throws {
    let tmp = FileManager.default.temporaryDirectory
    let dir = tmp.appendingPathComponent("FotoSichtungTests-\(UUID().uuidString)/Müller & Söhne/.versteckt", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent().deletingLastPathComponent()) }
    try "x".write(to: dir.appendingPathComponent("a. b.jpg"), atomically: true, encoding: .utf8)
    var urls = [dir, dir.resolvingSymlinksInPath(), URL(fileURLWithPath: "/private" + dir.path), tmp, URL(fileURLWithPath: "/"),
                URL(fileURLWithPath: "/private"), URL(fileURLWithPath: "/Ordner/x/../y/./z//a"), URL(fileURLWithPath: "/Volumes/Netz/A.B/..c/d.")]
    // So kommen sie beim Einlesen an
    urls += (FileManager.default.enumerator(at: tmp.appendingPathComponent(dir.pathComponents[dir.pathComponents.count - 3]), includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? []
    #expect(urls.count >= 10)
    for u in urls {
        #expect(u.plainPath == u.standardizedFileURL.path)
        #expect(u.plainComponents == u.standardizedFileURL.pathComponents)
    }
}

/// Die Datenbank liegt nicht neben `proxies`: dann zählt der Aufbau, gewöhnliche Ordner bleiben sichtbar
@Test func skipsPreviewStoreWithoutDatabase() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("FotoSichtungTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    var paths = ["Kindergarten/neben.jpg", "Kamera/proxies/100/b.jpg", "Kamera/proxies/101/c.jpg"]
    for i in 0..<100 { paths.append("Kindergarten/proxies/\(String(format: "%03x", i * 37))/x#\(i)#01600.jpg") }
    for path in paths {
        let u = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "x".write(to: u, atomically: true, encoding: .utf8)
    }
    #expect(Set(Scanner.scan(root: root, recursive: true).map(\.displayName)) == ["neben.jpg", "b.jpg", "c.jpg"])
    let hex = (0..<100).map { String(format: "%03x", $0 * 37) }
    #expect(FileKinds.isPreviewStore(hex + [".DS_Store", "@eaDir"]))
    // Eine Datei oder ein anderer Ordner darin, zu wenige oder reine Zahlen: könnten Fotos des Nutzers sein
    #expect(!FileKinds.isPreviewStore(hex + ["Urlaub"]) && !FileKinds.isPreviewStore(hex + ["a.jpg"]))
    #expect(!FileKinds.isPreviewStore(Array(hex.prefix(20))) && !FileKinds.isPreviewStore((100..<200).map(String.init)))
}

@Test func scanTellsHowManyFoldersItFound() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("FotoSichtungTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    for d in ["a", "b/c"] { try FileManager.default.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true) }
    let lock = NSLock()
    nonisolated(unsafe) var found = 0, read = 0
    _ = Scanner.report(root: root, recursive: true, found: { n in lock.withLock { found = n } }, progress: { n in lock.withLock { read = n } })
    #expect(found == 4 && read == 4)
}

// MARK: - Sortierung, Filter, Speicheranzeige (reine Werte, keine Dateien)

private func fakeSet(_ path: String, primary: Int64 = 100, total: Int64 = 100,
                     modified: TimeInterval = 0, rating: Int? = nil) -> PhotoSet {
    let url = URL(fileURLWithPath: path)
    return PhotoSet(dir: url.deletingLastPathComponent(), stem: url.deletingPathExtension().lastPathComponent,
                    images: [url], sidecars: [], rating: rating,
                    primarySize: primary, totalSize: total, modified: Date(timeIntervalSince1970: modified))
}

@Test func sortByNameNatural() {
    let sets = [fakeSet("/x/img10.NEF"), fakeSet("/x/img2.NEF"), fakeSet("/x/img1.NEF")]
    #expect(SetSort(field: .name, ascending: true).sorted(sets).map(\.displayName) == ["img1.NEF", "img2.NEF", "img10.NEF"])
    #expect(SetSort(field: .name, ascending: false).sorted(sets).map(\.displayName) == ["img10.NEF", "img2.NEF", "img1.NEF"])
}

@Test func sortBySizeUsesTotalSizeAndStableTies() {
    // c hat die größte Bilddatei, aber das kleinste Set
    let sets = [fakeSet("/x/d.NEF", primary: 10, total: 300), fakeSet("/x/c.NEF", primary: 999, total: 50),
                fakeSet("/x/b.NEF", primary: 10, total: 300), fakeSet("/x/a.NEF", primary: 10, total: 100)]
    #expect(SetSort(field: .size, ascending: true).sorted(sets).map(\.stem) == ["c", "a", "b", "d"])
    // Gleichstand (b, d) bleibt auch absteigend nach Pfad aufsteigend
    #expect(SetSort(field: .size, ascending: false).sorted(sets).map(\.stem) == ["b", "d", "a", "c"])
}

@Test func sortByDateBothDirections() {
    let sets = [fakeSet("/x/b.NEF", modified: 20), fakeSet("/x/a.NEF", modified: 20),
                fakeSet("/x/c.NEF", modified: 10), fakeSet("/x/d.NEF", modified: 30)]
    #expect(SetSort(field: .date, ascending: true).sorted(sets).map(\.stem) == ["c", "a", "b", "d"])
    #expect(SetSort(field: .date, ascending: false).sorted(sets).map(\.stem) == ["d", "a", "b", "c"])
}

@Test func storageByTypeCountsAndBytes() {
    let sets = [fakeSet("/x/a.NEF", total: 1000), fakeSet("/x/b.NEF", total: 500),
                fakeSet("/x/c.jpg", total: 70), fakeSet("/x/d.TIF", total: 5)]
    let stats = StorageStats.byType(sets)
    #expect(stats == [TypeStat(ext: "NEF", count: 2, bytes: 1500), TypeStat(ext: "JPG", count: 1, bytes: 70),
                      TypeStat(ext: "TIF", count: 1, bytes: 5)])
    #expect(StorageStats.total(sets) == StorageTotal(count: 4, bytes: 1575))
    #expect(StorageStats.total([]) == StorageTotal())
}

@Test func filterIgnoringTypeKeepsOtherFilters() {
    let sets = [fakeSet("/x/a.NEF", primary: 30_000_000, total: 31_000_000, rating: 1),
                fakeSet("/x/b.NEF", primary: 5_000_000, total: 6_000_000, rating: 1),
                fakeSet("/x/c.JPG", primary: 30_000_000, total: 30_000_000, rating: 1),
                fakeSet("/x/d.JPG", primary: 30_000_000, total: 30_000_000, rating: 3)]
    // NEF abgewählt, Größe >= 10 MB (Bilddatei), nur 1★
    let filter = SetFilter(types: ["JPG"], minBytes: 10_000_000, rating: .stars(1))
    #expect(sets.filter { filter.matches($0) }.map(\.stem) == ["c"])
    let base = sets.filter { filter.matches($0, ignoringType: true) }
    #expect(base.map(\.stem) == ["a", "c"])
    // Der abgewählte Typ behält seine Zahlen, die Größe zählt das ganze Set
    #expect(StorageStats.byType(base) == [TypeStat(ext: "JPG", count: 1, bytes: 30_000_000),
                                          TypeStat(ext: "NEF", count: 1, bytes: 31_000_000)])

    var named = SetFilter(types: ["NEF", "JPG"], name: "B", onlyIDs: ["/x/b.NEF", "/x/c.JPG"])
    #expect(sets.filter { named.matches($0, ignoringType: true) }.map(\.stem) == ["b"])
    named.maxBytes = 1_000_000
    #expect(sets.filter { named.matches($0, ignoringType: true) }.isEmpty)
}

// MARK: - Vergleichsansicht

private func tempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FotoSichtungTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@Test func proposalOriginalOnlyFromField() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("vorschlaege.json")
    let json = """
    {"vorschlaege": [
      {"path": "/x/a.tif", "stars": 1, "reason": "Version von /arch/a.ORF (TIFF-Bearbeitung)", "original": "/arch/a.ORF"},
      {"path": "/x/b.tif", "stars": 1, "reason": "Version von /arch/b b.ORF (JPG-Export)"},
      {"path": "/x/c.ORF", "stars": 1, "reason": "Duplikat von /arch/c.ORF"},
      {"path": "/x/d.ORF", "stars": 2, "reason": "unscharf"},
      {"path": "/x/e.ORF", "stars": 1, "reason": "Duplikat von /falsch.ORF", "original": "/arch/e.ORF"}
    ]}
    """
    try json.write(to: file, atomically: true, encoding: .utf8)
    let p = try Proposals.load(from: file)
    #expect(p[Proposals.key("/x/a.tif")]?.original == "/arch/a.ORF")
    #expect(p[Proposals.key("/x/a.tif")]?.role == "TIFF-Bearbeitung")
    // Kein Original aus dem Freitext (könnte z.B. OCR-Text mit beliebigem Pfad sein)
    #expect(p[Proposals.key("/x/b.tif")]?.original == nil)
    #expect(p[Proposals.key("/x/b.tif")]?.originalPath == nil)
    #expect(p[Proposals.key("/x/b.tif")]?.role == "JPG-Export")
    #expect(p[Proposals.key("/x/c.ORF")]?.originalPath == nil)
    #expect(p[Proposals.key("/x/c.ORF")]?.role == "Duplikat")
    #expect(Proposals.groups(p.values).map(\.original) == ["/arch/a.ORF", "/arch/e.ORF"])
    #expect(p[Proposals.key("/x/d.ORF")]?.originalPath == nil)
    // Feld hat Vorrang vor dem Grund
    #expect(p[Proposals.key("/x/e.ORF")]?.originalPath == "/arch/e.ORF")
}

@Test func proposalsGroupByOriginal() {
    let ps = [
        Proposal(path: "/x/a2.tif", stars: 1, reason: "Version von /arch/a.ORF (TIFF)", original: "/arch/a.ORF"),
        Proposal(path: "/x/a1.jpg", stars: 1, reason: "egal", original: "/arch/a.ORF"),
        Proposal(path: "/y/b.ORF", stars: 1, reason: "Duplikat von /arch/b.ORF", original: "/arch/b.ORF"),
        Proposal(path: "/y/z.ORF", stars: 1, reason: "Duplikat von /arch/z.ORF"),
        Proposal(path: "/y/c.ORF", stars: 2, reason: "unscharf"),
        Proposal(path: "/arch/d.ORF", stars: 1, reason: "Duplikat von /arch/d.ORF", original: "/arch/d.ORF"),
    ]
    let groups = Proposals.groups(ps)
    #expect(groups.map(\.original) == ["/arch/a.ORF", "/arch/b.ORF"])
    #expect(groups[0].proposals.map(\.path) == ["/x/a1.jpg", "/x/a2.tif"])
    #expect(groups[1].proposals.count == 1)
}

@Test func setContainingFindsImageAndSidecar() throws {
    let root = try makeSession()
    defer { try? FileManager.default.removeItem(at: root) }
    let capture = root.appendingPathComponent("Ses-001_Test/Capture")
    for f in ["a.NEF", "a.JPG", "a.xmp", "a.NEF.edit"] {
        let s = Scanner.set(containing: capture.appendingPathComponent(f))
        #expect(s?.stem == "a", "\(f)")
        #expect(s?.images.count == 2)
        #expect(s?.rating == 1)
    }
    #expect(Scanner.set(containing: capture.appendingPathComponent("b.XMP"))?.stem == "b")
    #expect(Scanner.set(containing: capture.appendingPathComponent("notes.txt")) == nil)
    #expect(Scanner.set(containing: capture.appendingPathComponent("fehlt.NEF")) == nil)
}

@Test func fileIdentityQuickAndFullHash() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    // > 2 MiB, damit Anfang und Ende getrennt gehasht werden und die Mitte nur im vollen Hash steckt
    var bytes = Data((0..<(3 * 1_048_576 + 17)).map { UInt8($0 % 251) })
    let a = dir.appendingPathComponent("a.ORF"), b = dir.appendingPathComponent("b.ORF")
    let c = dir.appendingPathComponent("c.ORF"), d = dir.appendingPathComponent("d.ORF")
    try bytes.write(to: a)
    try bytes.write(to: b)
    bytes[1_500_000] ^= 0xFF  // Mitte geändert, gleiche Größe
    try bytes.write(to: c)
    try Data(bytes.prefix(100)).write(to: d)

    #expect(try FileIdentity.quickHash(a) == FileIdentity.quickHash(b))
    #expect(try FileIdentity.quickHash(a) == FileIdentity.quickHash(c))
    #expect(try FileIdentity.fullHash(a) != FileIdentity.fullHash(c))
    var last = 0.0
    #expect(try FileIdentity.identical(a, b) { last = $0 })
    #expect(last == 1.0)
    #expect(try !FileIdentity.identical(a, c))
    #expect(try !FileIdentity.identical(a, d))
}

@Test func screenshotDetectionAndMediaKindFilter() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let shot1 = dir.appendingPathComponent("Bildschirmfoto 2026-11-03 um 12.00.00.png")
    let shot2 = dir.appendingPathComponent("Screenshot_Snoopy_01.png")
    let raw = dir.appendingPathComponent("DSC_1234.NEF")
    let img = dir.appendingPathComponent("IMG_9999.PNG")

    try Data("fake screenshot".utf8).write(to: shot1)
    try Data("fake snoopy".utf8).write(to: shot2)
    try Data("fake raw".utf8).write(to: raw)
    try Data("fake ios screenshot".utf8).write(to: img)

    #expect(ScreenshotDetector.isScreenshot(shot1))
    #expect(ScreenshotDetector.isScreenshot(shot2))
    #expect(ScreenshotDetector.isScreenshot(img))
    #expect(!ScreenshotDetector.isScreenshot(raw))

    #expect(ScreenshotDetector.isSnoopy(shot2))
    #expect(!ScreenshotDetector.isSnoopy(shot1))

    let setShot = PhotoSet(dir: dir, stem: "Bildschirmfoto 2026-11-03 um 12.00.00", images: [shot1], sidecars: [], rating: nil, primarySize: 10, totalSize: 10, modified: .distantPast)
    let setSnoopy = PhotoSet(dir: dir, stem: "Screenshot_Snoopy_01", images: [shot2], sidecars: [], rating: nil, primarySize: 10, totalSize: 10, modified: .distantPast)
    let setRaw = PhotoSet(dir: dir, stem: "DSC_1234", images: [raw], sidecars: [], rating: nil, primarySize: 10, totalSize: 10, modified: .distantPast)

    let filterAll = SetFilter(types: ["PNG", "NEF"], mediaKind: .all)
    #expect(filterAll.matches(setShot))
    #expect(filterAll.matches(setSnoopy))
    #expect(filterAll.matches(setRaw))

    let filterPhotos = SetFilter(types: ["PNG", "NEF"], mediaKind: .photosOnly)
    #expect(!filterPhotos.matches(setShot))
    #expect(!filterPhotos.matches(setSnoopy))
    #expect(filterPhotos.matches(setRaw))

    let filterScreenshots = SetFilter(types: ["PNG", "NEF"], mediaKind: .screenshotsOnly)
    #expect(filterScreenshots.matches(setShot))
    #expect(filterScreenshots.matches(setSnoopy))
    #expect(!filterScreenshots.matches(setRaw))

    let filterSnoopy = SetFilter(types: ["PNG", "NEF"], mediaKind: .snoopyOnly)
    #expect(!filterSnoopy.matches(setShot))
    #expect(filterSnoopy.matches(setSnoopy))
    #expect(!filterSnoopy.matches(setRaw))
}

@Test func videoDetectionAndLivePhotoFilter() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    // 1. Live Photo Paar: HEIC + MOV
    let heic = dir.appendingPathComponent("IMG_1001.HEIC")
    let movCompanion = dir.appendingPathComponent("IMG_1001.MOV")
    try Data("heic image".utf8).write(to: heic)
    try Data("mov data ... live-photo ...".utf8).write(to: movCompanion)

    // 2. Standalone Fotomodus Clip
    let movSolo = dir.appendingPathComponent("IMG_2002.MOV")
    try Data("mov data ... live-photo ...".utf8).write(to: movSolo)

    // 3. Normales Video ohne Live-Photo Marker
    let mp4Normal = dir.appendingPathComponent("VIDEO_3003.MP4")
    try Data("normal mp4 data without markers".utf8).write(to: mp4Normal)

    let sets = Scanner.scanDirectory(dir)
    #expect(sets.count == 3)

    let livePair = sets.first { $0.stem == "IMG_1001" }
    #expect(livePair != nil)
    #expect(livePair?.primary.lastPathComponent == "IMG_1001.HEIC")
    #expect(livePair?.images.count == 2)
    #expect(livePair?.hasCompanionVideo == true)
    #expect(livePair?.isLivePhoto == true)
    #expect(livePair?.isVideo == false)

    let liveSolo = sets.first { $0.stem == "IMG_2002" }
    #expect(liveSolo != nil)
    #expect(liveSolo?.isVideo == true)
    #expect(liveSolo?.isLivePhoto == true)

    let normalVid = sets.first { $0.stem == "VIDEO_3003" }
    #expect(normalVid != nil)
    #expect(normalVid?.isVideo == true)
    #expect(normalVid?.isLivePhoto == false)

    let filterAll = SetFilter(types: ["HEIC", "MOV", "MP4"], mediaKind: .all)
    #expect(filterAll.matches(livePair!))
    #expect(filterAll.matches(liveSolo!))
    #expect(filterAll.matches(normalVid!))

    let filterPhotos = SetFilter(types: ["HEIC", "MOV", "MP4"], mediaKind: .photosOnly)
    #expect(filterPhotos.matches(livePair!))
    #expect(!filterPhotos.matches(liveSolo!))
    #expect(!filterPhotos.matches(normalVid!))

    let filterVideos = SetFilter(types: ["HEIC", "MOV", "MP4"], mediaKind: .videosOnly)
    #expect(filterVideos.matches(livePair!))
    #expect(filterVideos.matches(liveSolo!))
    #expect(filterVideos.matches(normalVid!))

    let filterLive = SetFilter(types: ["HEIC", "MOV", "MP4"], mediaKind: .livePhotosOnly)
    #expect(filterLive.matches(livePair!))
    #expect(filterLive.matches(liveSolo!))
    #expect(!filterLive.matches(normalVid!))
}

@Test func mediaMetadataReaderAndExifExtraction() throws {
    // 1. Formatierungs-Hilfsfunktionen testen
    #expect(MediaMetadataReader.formatExposureTime(0.002) == "1/500 s")
    #expect(MediaMetadataReader.formatExposureTime(0.5) == "1/2 s")
    #expect(MediaMetadataReader.formatExposureTime(2.0) == "2 s")
    #expect(MediaMetadataReader.formatExposureTime(2.5) == "2.5 s")
    #expect(MediaMetadataReader.formatFNumber(2.8) == "f/2.8")
    #expect(MediaMetadataReader.formatFNumber(4.0) == "f/4")
    #expect(MediaMetadataReader.formatExposureBias(0.0) == "0.0 EV")
    #expect(MediaMetadataReader.formatExposureBias(0.33) == "+0.3 EV")
    #expect(MediaMetadataReader.formatExposureBias(-1.5) == "-1.5 EV")
    #expect(MediaMetadataReader.formatFocalLength(actual: 50.0, kb: 50) == "50 mm")
    #expect(MediaMetadataReader.formatFocalLength(actual: 50.0, kb: 75) == "50 mm (KB: 75 mm)")
    #expect(MediaMetadataReader.formatExposureProgram(3) == "Zeitautomatik (A/Av)")
    #expect(MediaMetadataReader.formatMeteringMode(5) == "Mehrfeld / Matrix")
    #expect(MediaMetadataReader.formatFlash(1) == "Ausgelöst")
    #expect(MediaMetadataReader.formatFlash(0) == "Nicht ausgelöst")
    #expect(MediaMetadataReader.formatWhiteBalance(0) == "Automatisch")

    // 2. Erstelle ein Test-Bild mit echten EXIF- und TIFF-Eigenschaften
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FotoSichtungMetadataTest-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let imageURL = dir.appendingPathComponent("DSC_9999.JPG")
    let sidecarURL = dir.appendingPathComponent("DSC_9999.xmp")
    try Metadata.minimalXMP(rating: 4).write(to: sidecarURL, atomically: true, encoding: .utf8)

    // Minimales CGImage rendern
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: 80, height: 60, bitsPerComponent: 8, bytesPerRow: 80 * 4, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let cgImg = ctx.makeImage()!

    guard let dest = CGImageDestinationCreateWithURL(imageURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
        Issue.record("CGImageDestination konnte nicht erstellt werden")
        return
    }

    let meta: [CFString: Any] = [
        kCGImagePropertyTIFFDictionary: [
            kCGImagePropertyTIFFMake: "Nikon",
            kCGImagePropertyTIFFModel: "Z 8",
            kCGImagePropertyTIFFSoftware: "Ver.2.00"
        ],
        kCGImagePropertyExifDictionary: [
            kCGImagePropertyExifExposureTime: 0.002, // 1/500s
            kCGImagePropertyExifFNumber: 2.8,
            kCGImagePropertyExifISOSpeedRatings: [400],
            kCGImagePropertyExifFocalLength: 50.0,
            kCGImagePropertyExifFocalLenIn35mmFilm: 50,
            kCGImagePropertyExifLensModel: "NIKKOR Z 50mm f/1.8 S",
            kCGImagePropertyExifExposureBiasValue: 0.33,
            kCGImagePropertyExifExposureProgram: 3,
            kCGImagePropertyExifMeteringMode: 5,
            kCGImagePropertyExifFlash: 0,
            kCGImagePropertyExifWhiteBalance: 0
        ],
        kCGImagePropertyGPSDictionary: [
            kCGImagePropertyGPSLatitude: 48.137,
            kCGImagePropertyGPSLatitudeRef: "N",
            kCGImagePropertyGPSLongitude: 11.575,
            kCGImagePropertyGPSLongitudeRef: "E",
            kCGImagePropertyGPSAltitude: 520.0
        ]
    ]

    CGImageDestinationAddImage(dest, cgImg, meta as CFDictionary)
    #expect(CGImageDestinationFinalize(dest))

    // Set einlesen
    let sets = Scanner.scanDirectory(dir)
    #expect(sets.count == 1)
    let set = sets[0]
    #expect(set.rating == 4)

    // Metadaten über MediaMetadataReader lesen
    let mediaMeta = MediaMetadataReader.read(for: set)
    #expect(mediaMeta.fileName == "DSC_9999.JPG")
    #expect(mediaMeta.primaryURL.standardizedFileURL == imageURL.standardizedFileURL)
    #expect(mediaMeta.directoryPath.contains("FotoSichtungMetadataTest-"))
    #expect(mediaMeta.rating == 4)
    #expect(mediaMeta.filesInSet.count == 2) // JPG + xmp

    #expect(mediaMeta.hasExif == true)
    #expect(mediaMeta.cameraMake == "Nikon")
    #expect(mediaMeta.cameraModel == "Z 8")
    #expect(mediaMeta.lensModel == "NIKKOR Z 50mm f/1.8 S")
    #expect(mediaMeta.exposureTimeString == "1/500 s")
    #expect(mediaMeta.fNumberString == "f/2.8")
    #expect(mediaMeta.iso == 400)
    #expect(mediaMeta.isoString == "ISO 400")
    #expect(mediaMeta.focalLengthString == "50 mm")
    #expect(mediaMeta.exposureBiasString == "+0.3 EV")
    #expect(mediaMeta.exposureProgram == "Zeitautomatik (A/Av)")
    #expect(mediaMeta.meteringMode == "Mehrfeld / Matrix")
    #expect(mediaMeta.flash == "Nicht ausgelöst")
    #expect(mediaMeta.whiteBalance == "Automatisch")

    #expect(mediaMeta.hasGPS == true)
    #expect(mediaMeta.latitude != nil)
    #expect(mediaMeta.longitude != nil)
    #expect(mediaMeta.altitude == 520.0)
    #expect(mediaMeta.appleMapsURL != nil)
}

@Test func jpegExportWithoutExifIsNoScreenshot() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FotoSichtungTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    // 4:3 und 16:9 ohne Kamera-EXIF - typisch für Exporte, die ihr EXIF verloren haben
    for (name, w, h) in [("P1010001.jpg", 400, 300), ("Export_16zu9.jpg", 640, 360)] {
        let ctx = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let url = dir.appendingPathComponent(name)
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), nil)
        #expect(CGImageDestinationFinalize(dest))
        #expect(!ScreenshotDetector.isScreenshot(url), "\(name) als Screenshot erkannt")
    }
}

@Test func mediaTraitsAreReadOnceAtScan() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FotoSichtungTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try Data("heic".utf8).write(to: dir.appendingPathComponent("IMG_1.HEIC"))
    try Data("mov ... live-photo ...".utf8).write(to: dir.appendingPathComponent("IMG_1.MOV"))
    try Data("mov ... live-photo ...".utf8).write(to: dir.appendingPathComponent("IMG_2.MOV"))
    try Data("png".utf8).write(to: dir.appendingPathComponent("Bildschirmfoto 1.png"))
    try Data("png".utf8).write(to: dir.appendingPathComponent("Grafik.png"))
    let sets = Scanner.scanDirectory(dir)
    // Gespeichert, nicht berechnet: auch ohne die Videodateien bleiben die Werte gleich
    for f in ["IMG_1.MOV", "IMG_2.MOV"] { try FileManager.default.removeItem(at: dir.appendingPathComponent(f)) }
    #expect(sets.first { $0.stem == "IMG_1" }?.isLivePhoto == true)
    #expect(sets.first { $0.stem == "IMG_2" }?.isLivePhoto == true)
    #expect(sets.first { $0.stem == "Grafik" }?.isLivePhoto == false)

    // Mit vorab erkannten Screenshots entscheidet der Filter allein danach (kein Dateizugriff)
    let shot = try #require(sets.first { $0.stem == "Bildschirmfoto 1" })
    let grafik = try #require(sets.first { $0.stem == "Grafik" })
    let filter = SetFilter(types: ["PNG"], mediaKind: .screenshotsOnly, screenshotIDs: [grafik.id])
    #expect(filter.matches(grafik))
    #expect(!filter.matches(shot))
    let photos = SetFilter(types: ["PNG"], mediaKind: .photosOnly, screenshotIDs: [grafik.id])
    #expect(photos.matches(shot) && !photos.matches(grafik))
}

// MARK: - Sicherheit: Löschen

/// Erste Datei in `dir`, deren Name auf `suffix` endet
private func file(in dir: URL, endingWith suffix: String) -> String? {
    (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.first { $0.hasSuffix(suffix) }
}

@Test func collisionPrefixCountsUpAndCoversAllTargets() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let targets = ["a.NEF", "a.xmp"].map { dir.appendingPathComponent($0) }
    #expect(Deleter.collisionPrefix(for: targets, now: 100) == "")
    try "x".write(to: dir.appendingPathComponent("a.xmp"), atomically: true, encoding: .utf8)
    #expect(Deleter.collisionPrefix(for: targets, now: 100) == "100_")
    try "x".write(to: dir.appendingPathComponent("100_a.NEF"), atomically: true, encoding: .utf8)
    #expect(Deleter.collisionPrefix(for: targets, now: 100) == "100_2_")
    try "x".write(to: dir.appendingPathComponent("100_2_a.xmp"), atomically: true, encoding: .utf8)
    #expect(Deleter.collisionPrefix(for: targets, now: 100) == "100_3_")
}

@Test func collisionKeepsSetTogetherInSessionTrash() throws {
    let root = try makeSession()
    defer { try? FileManager.default.removeItem(at: root) }
    let fm = FileManager.default
    let session = root.appendingPathComponent("Ses-001_Test")
    let trash = session.appendingPathComponent("Trash")
    // Fremdes a.NEF liegt schon im Trash - nur das RAW kollidiert
    try "fremd".write(to: trash.appendingPathComponent("a.NEF"), atomically: true, encoding: .utf8)

    let a = Scanner.scan(root: root, recursive: true).filter { $0.stem == "a" }
    let result = Deleter.execute(Deleter.plan(a, target: .sessionTrash))
    #expect(result.errors.isEmpty)
    #expect(result.done.count == 1)
    #expect(try String(contentsOf: trash.appendingPathComponent("a.NEF"), encoding: .utf8) == "fremd")
    #expect(!fm.fileExists(atPath: trash.appendingPathComponent("a.xmp").path), "Sidecar darf nicht ans fremde RAW")

    let nef = try #require(file(in: trash, endingWith: "_a.NEF"))
    let prefix = String(nef.dropLast("a.NEF".count))
    #expect(!prefix.isEmpty)
    for f in ["a.JPG", "a.xmp", "a.NEF.edit"] {
        #expect(fm.fileExists(atPath: trash.appendingPathComponent(prefix + f).path), "\(prefix + f) fehlt")
    }
}

@Test func collisionOfSidecarPrefixesWholeSet() throws {
    let root = try makeSession()
    defer { try? FileManager.default.removeItem(at: root) }
    let fm = FileManager.default
    let session = root.appendingPathComponent("Ses-001_Test")
    let trash = session.appendingPathComponent("Trash")
    try "alt".write(to: trash.appendingPathComponent("a.NEF.edit"), atomically: true, encoding: .utf8)

    let a = Scanner.scan(root: root, recursive: true).filter { $0.stem == "a" }
    let result = Deleter.execute(Deleter.plan(a, target: .sessionTrash))
    #expect(result.errors.isEmpty)
    #expect(!fm.fileExists(atPath: trash.appendingPathComponent("a.NEF").path))
    let nef = try #require(file(in: trash, endingWith: "_a.NEF"))
    let prefix = String(nef.dropLast("a.NEF".count))
    #expect(fm.fileExists(atPath: trash.appendingPathComponent(prefix + "a.xmp").path))
    #expect(fm.fileExists(atPath: trash.appendingPathComponent(prefix + "a.NEF.edit").path))
    #expect(try String(contentsOf: trash.appendingPathComponent("a.NEF.edit"), encoding: .utf8) == "alt")
}

@Test func collisionInNetworkTrashKeepsSetTogether() throws {
    let root = try makeSession()
    defer { try? FileManager.default.removeItem(at: root) }
    let fm = FileManager.default
    let trash = root.appendingPathComponent(Deleter.networkTrashName)
    let mirrored = trash.appendingPathComponent("Ses-001_Test/Capture")
    try fm.createDirectory(at: mirrored, withIntermediateDirectories: true)
    try "fremd".write(to: mirrored.appendingPathComponent("a.NEF"), atomically: true, encoding: .utf8)

    let a = Scanner.scan(root: root, recursive: true).filter { $0.stem == "a" }
    var plan = Deleter.plan(a, target: .systemTrash)
    plan.networkTrash = [a[0].id: trash]
    let result = Deleter.execute(plan)
    #expect(result.errors.isEmpty)
    let nef = try #require(file(in: mirrored, endingWith: "_a.NEF"))
    let prefix = String(nef.dropLast("a.NEF".count))
    #expect(fm.fileExists(atPath: mirrored.appendingPathComponent(prefix + "a.xmp").path))
    #expect(!fm.fileExists(atPath: mirrored.appendingPathComponent("a.xmp").path))
}

@Test func symlinkedSessionTrashIsRejected() throws {
    let root = try makeSession()
    let outside = try tempDir()
    defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: outside) }
    let fm = FileManager.default
    let session = root.appendingPathComponent("Ses-001_Test")
    try fm.removeItem(at: session.appendingPathComponent("Trash"))
    try fm.createSymbolicLink(at: session.appendingPathComponent("Trash"), withDestinationURL: outside)
    #expect(Deleter.sessionTrashDir(for: session.appendingPathComponent("Capture")) == nil)
    let a = Scanner.scan(root: root, recursive: true).filter { $0.stem == "a" }
    #expect(Deleter.plan(a, target: .sessionTrash).skipped.count == 1)
}

@Test func symlinkedNetworkTrashIsRejected() throws {
    let root = try makeSession()
    let outside = try tempDir()
    defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: outside) }
    let fm = FileManager.default
    let session = root.appendingPathComponent("Ses-001_Test")
    let a = Scanner.scan(root: root, recursive: true).filter { $0.stem == "a" }

    // 1) Der Ersatz-Papierkorb selbst ist ein Symlink nach außen
    let trash = root.appendingPathComponent(Deleter.networkTrashName)
    try fm.createSymbolicLink(at: trash, withDestinationURL: outside)
    var plan = Deleter.plan(a, target: .systemTrash)
    plan.networkTrash = [a[0].id: trash]
    var result = Deleter.execute(plan)
    #expect(result.done.isEmpty && !result.errors.isEmpty)
    #expect(fm.fileExists(atPath: session.appendingPathComponent("Capture/a.NEF").path))
    #expect(try fm.contentsOfDirectory(atPath: outside.path).isEmpty)

    // 2) Ein Unterordner im Ersatz-Papierkorb zeigt nach außen
    try fm.removeItem(at: trash)
    try fm.createDirectory(at: trash, withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: trash.appendingPathComponent("Ses-001_Test"), withDestinationURL: outside)
    result = Deleter.execute(plan)
    #expect(result.done.isEmpty && !result.errors.isEmpty)
    #expect(fm.fileExists(atPath: session.appendingPathComponent("Capture/a.NEF").path))
    #expect(try fm.contentsOfDirectory(atPath: outside.path).allSatisfy { !$0.contains("a.") })
}

@Test func missingPrimaryIsErrorAndKeepsVariant() throws {
    let root = try makeSession()
    defer { try? FileManager.default.removeItem(at: root) }
    let fm = FileManager.default
    let session = root.appendingPathComponent("Ses-001_Test")
    let a = Scanner.scan(root: root, recursive: true).filter { $0.stem == "a" }
    var plan = Deleter.plan(a, target: .systemTrash)
    #expect(plan.variants.count == 1)
    plan.networkTrash = [a[0].id: root.appendingPathComponent(Deleter.networkTrashName)]
    // Hauptbild ist zwischen Planen und Ausführen verschwunden
    try fm.removeItem(at: session.appendingPathComponent("Capture/a.NEF"))
    let result = Deleter.execute(plan)
    #expect(result.done.isEmpty)
    #expect(result.errors.contains { $0.contains("a.NEF") && $0.contains("fehlt") })
    #expect(fm.fileExists(atPath: session.appendingPathComponent("Variants/a 1.landscape/project.json").path))
    #expect(fm.fileExists(atPath: session.appendingPathComponent("Capture/a.JPG").path))
}

@Test func brokenProjectJsonKeepsVariant() throws {
    let root = try makeSession()
    defer { try? FileManager.default.removeItem(at: root) }
    let fm = FileManager.default
    let session = root.appendingPathComponent("Ses-001_Test")
    let a = Scanner.scan(root: root, recursive: true).filter { $0.stem == "a" }
    var plan = Deleter.plan(a, target: .systemTrash)
    #expect(plan.variants.map(\.lastPathComponent) == ["a 1.landscape"])
    plan.networkTrash = [a[0].id: root.appendingPathComponent(Deleter.networkTrashName)]
    // project.json wird bis zur Ausführung leer/kaputt -> keine Verweise = behalten
    try "".write(to: session.appendingPathComponent("Variants/a 1.landscape/project.json"), atomically: true, encoding: .utf8)
    let result = Deleter.execute(plan)
    #expect(result.done.count == 1)
    #expect(result.errors.contains { $0.contains("a 1.landscape") })
    #expect(fm.fileExists(atPath: session.appendingPathComponent("Variants/a 1.landscape").path))
}

@Test func referencesUnionRelativePathsAndFrames() throws {
    let root = try makeSession()
    defer { try? FileManager.default.removeItem(at: root) }
    let session = root.appendingPathComponent("Ses-001_Test")
    let variants = session.appendingPathComponent("Variants")
    let pkg = variants.appendingPathComponent("mix 1.landscape")
    try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
    let b = session.appendingPathComponent("Capture/b.NEF").standardizedFileURL
    try """
    {"relativePaths": ["../Capture/a.NEF"], "frames": [{"info": {"url": "\(b.absoluteString)"}}]}
    """.write(to: pkg.appendingPathComponent("project.json"), atomically: true, encoding: .utf8)
    let refs = Deleter.references(of: pkg, variantsDir: variants)
    #expect(refs == [session.appendingPathComponent("Capture/a.NEF").standardizedFileURL.path, b.path])
    // Nur a löschen: die Variante verweist auch auf b -> geteilt, bleibt
    let a = Scanner.scan(root: root, recursive: true).filter { $0.stem == "a" }
    #expect(Deleter.plan(a, target: .systemTrash).sharedVariants.map(\.lastPathComponent).contains("mix 1.landscape"))
}

// MARK: - Sicherheit: Vorschläge

@Test func checkedProposalsOnlyInsideRoots() throws {
    let dir = try tempDir()
    let outside = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: outside) }
    let fm = FileManager.default
    let allowed = dir.appendingPathComponent("Erlaubt")
    try fm.createDirectory(at: allowed, withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: allowed.appendingPathComponent("link"), withDestinationURL: outside)
    try "x".write(to: outside.appendingPathComponent("da.NEF"), atomically: true, encoding: .utf8)
    let file = dir.appendingPathComponent("vorschlaege.json")
    let a = allowed.path
    try """
    {"vorschlaege": [
      {"path": "\(a)/ok.NEF", "stars": 1, "reason": "unscharf"},
      {"path": "\(a)/hoch.NEF", "stars": 9, "reason": "x"},
      {"path": "\(a)/tief.NEF", "stars": -3, "reason": "x"},
      {"path": "\(a)/kopie.NEF", "stars": 1, "reason": "Duplikat", "original": "\(a)/orig.NEF"},
      {"path": "\(outside.path)/fremd.NEF", "stars": 1, "reason": "x"},
      {"path": "\(a)/../\(outside.lastPathComponent)/punkt.NEF", "stars": 1, "reason": "x"},
      {"path": "\(a)/link/symlink.NEF", "stars": 1, "reason": "x"},
      {"path": "\(a)/link/da.NEF", "stars": 1, "reason": "x"},
      {"path": "Erlaubt/relativ.NEF", "stars": 1, "reason": "x"},
      {"path": "\(a)/k2.NEF", "stars": 1, "reason": "Duplikat", "original": "\(outside.path)/o.NEF"},
      {"path": "\(a)/k3.NEF", "stars": 1, "reason": "Duplikat", "original": "\(a)/../x/o.NEF"}
    ]}
    """.write(to: file, atomically: true, encoding: .utf8)
    let (p, rejected) = try Proposals.loadChecked(from: file, roots: [allowed])
    #expect(Set(p.values.map { URL(fileURLWithPath: $0.path).lastPathComponent })
            == ["ok.NEF", "hoch.NEF", "tief.NEF", "kopie.NEF"])
    #expect(rejected == 7)
    #expect(p[Proposals.key(a + "/hoch.NEF")]?.stars == 5)
    #expect(p[Proposals.key(a + "/tief.NEF")]?.stars == 0)
    // Ohne Roots ist nichts erlaubt, "/" zählt nie als Root
    #expect(try Proposals.loadChecked(from: file, roots: []).proposals.isEmpty)
    #expect(try Proposals.loadChecked(from: file, roots: [URL(fileURLWithPath: "/")]).proposals.isEmpty)
}

@Test func allowedRootsFromFotoRootsJson() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let cfg = dir.appendingPathComponent("foto_roots.json")
    try """
    {"ordner": {"Archiv": "/Volumes/Archiv/Sessions", "Bilder": "~/Pictures",
                "NAS": {"pfad": "/Volumes/photo", "hinweis": "x"}, "Böse": "relativ/pfad"},
     "spiegel": []}
    """.write(to: cfg, atomically: true, encoding: .utf8)
    let roots = Set(Proposals.allowedRoots(configFile: cfg).map(\.path))
    let pictures = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures").path
    #expect(roots == ["/Volumes/Archiv/Sessions", pictures, "/Volumes/photo"])

    // Fehlt die Datei: nur „Bilder“
    let defaults = Set(Proposals.allowedRoots(configFile: dir.appendingPathComponent("fehlt.json")).map(\.path))
    #expect(defaults == [pictures])
}

@Test func allowedRootsMergesLocalFile() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let cfg = dir.appendingPathComponent("foto_roots.json")
    let local = dir.appendingPathComponent("foto_roots.local.json")
    let a = dir.appendingPathComponent("a").path, b = dir.appendingPathComponent("b").path
    let c = dir.appendingPathComponent("c").path, d = dir.appendingPathComponent("d").path
    try """
    {"ordner": {"Bilder": "\(a)", "Karte": {"pfad": "\(b)"}},
     "spiegel": [{"ordner": "Karte/x", "von": "Archiv"}]}
    """.write(to: cfg, atomically: true, encoding: .utf8)
    func roots(_ localFile: URL?) -> Set<String> {
        Set(Proposals.allowedRoots(configFile: cfg, localFile: localFile).map(\.path))
    }
    // Lokale Datei fehlt: nur gemeinsame Ordner
    #expect(roots(local) == [a, b])
    #expect(roots(nil) == [a, b])
    // Lokale Einträge ergänzen und ersetzen gleichnamige (Groß-/Kleinschreibung egal)
    try """
    {"ordner": {"Archiv": "\(c)", "karte": {"pfad": "\(d)", "hinweis": "x"}}, "volle_pruefung_budget_gb": 2}
    """.write(to: local, atomically: true, encoding: .utf8)
    #expect(roots(local) == [a, c, d])
    // Nur Spiegel/Budget, keine Ordner: nichts ändert sich
    try #"{"spiegel": []}"#.write(to: local, atomically: true, encoding: .utf8)
    #expect(roots(local) == [a, b])
    // Kaputte lokale Datei bzw. ein ungültiger Eintrag: lokale Datei ganz ignoriert
    for kaputt in ["{kein json", "[]", #"{"ordner": {"X": "relativ/pfad"}}"#,
                   "{\"ordner\": {\"Neu\": \"\(c)\", \"Karte\": 5}}"] {
        try kaputt.write(to: local, atomically: true, encoding: .utf8)
        #expect(roots(local) == [a, b])
    }
}

@Test func rule1bBlocksRawVersionsAndLivePhotos() {
    func set(_ names: [String]) -> PhotoSet {
        PhotoSet(dir: URL(fileURLWithPath: "/x"), stem: "a", images: names.map { URL(fileURLWithPath: "/x/" + $0) },
                 sidecars: [], rating: nil, primarySize: 0, totalSize: 0, modified: .distantPast)
    }
    let version = Proposal(path: "/x/a.NEF", stars: 1, reason: "Version von /y/a.tif (RAW)", original: "/y/a.tif")
    #expect(Proposals.rule1bViolation(version, set: set(["a.NEF"]), isVersionOriginal: false) != nil)
    // Byte-gleiches Duplikat eines RAW darf weg
    let dup = Proposal(path: "/x/a.NEF", stars: 1, reason: "Duplikat von /y/a.NEF", original: "/y/a.NEF")
    #expect(Proposals.rule1bViolation(dup, set: set(["a.NEF"]), isVersionOriginal: false) == nil)
    // Ebenso Kopien, die die App selbst erkannt hat - so heißen deren Gründe
    for reason in ["Zeitstempel-Kopie von a.NEF (25.0 MB)", "Exaktes Duplikat von a.NEF (25.0 MB)"] {
        let found = Proposal(path: "/x/a.NEF", stars: 1, reason: reason, original: "/y/a.NEF")
        #expect(!found.isVersion)
        #expect(Proposals.rule1bViolation(found, set: set(["a.NEF"]), isVersionOriginal: false) == nil)
    }
    #expect(version.isVersion)
    #expect(Proposal(path: "/x/a.NEF", stars: 1, reason: "Fast gleich", original: "/y/a.NEF").isVersion)
    // Original einer Versionsgruppe nie
    #expect(Proposals.rule1bViolation(dup, set: set(["a.NEF"]), isVersionOriginal: true) != nil)
    // Live-Photo: Foto + Video in einem Set
    let live = Proposal(path: "/x/a.HEIC", stars: 1, reason: "iPhone-Fotomodus Live-Photo Clip")
    #expect(Proposals.rule1bViolation(live, set: set(["a.HEIC", "a.MOV"]), isVersionOriginal: false) != nil)
    #expect(Proposals.rule1bViolation(live, set: set(["a.MOV"]), isVersionOriginal: false) == nil)
    // Normale Bewertung ohne Gruppe und andere Sterne sind nicht betroffen
    let blur = Proposal(path: "/x/a.NEF", stars: 1, reason: "unscharf")
    #expect(Proposals.rule1bViolation(blur, set: set(["a.NEF"]), isVersionOriginal: false) == nil)
    let four = Proposal(path: "/x/a.NEF", stars: 4, reason: "Version von /y/a.tif", original: "/y/a.tif")
    #expect(Proposals.rule1bViolation(four, set: set(["a.NEF", "a.MOV"]), isVersionOriginal: true) == nil)
}

/// Minimale QuickTime-Datei: ftyp, mdat, dann moov mit mvhd (wie bei iPhone-Videos am Dateiende)
private func quickTimeFile(version: UInt8, timescale: UInt32, duration: UInt64, extra: String = "") -> Data {
    func atom(_ type: String, _ body: [UInt8]) -> [UInt8] {
        let n = UInt32(8 + body.count)
        return [UInt8(n >> 24), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)] + Array(type.utf8) + body
    }
    func be(_ v: UInt64, _ bytes: Int) -> [UInt8] { (0..<bytes).reversed().map { UInt8(v >> (8 * UInt64($0)) & 0xFF) } }
    let mvhd = version == 1
        ? [1, 0, 0, 0] + be(0, 8) + be(0, 8) + be(UInt64(timescale), 4) + be(duration, 8) + [UInt8](repeating: 0, count: 80)
        : [0, 0, 0, 0] + be(0, 4) + be(0, 4) + be(UInt64(timescale), 4) + be(duration, 4) + [UInt8](repeating: 0, count: 80)
    let file = atom("ftyp", Array("qt  ".utf8) + be(0, 4)) + atom("mdat", [UInt8](repeating: 7, count: 100))
        + atom("moov", atom("mvhd", mvhd) + atom("udta", Array(extra.utf8)))
    return Data(file)
}

@Test func videoTraitsReadQuickTimeAtoms() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FotoSichtungTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    func traits(_ name: String, _ data: Data) throws -> (duration: Double?, livePhotoClip: Bool) {
        let u = dir.appendingPathComponent(name)
        try data.write(to: u)
        return VideoDetector.traits(u)
    }

    let long = try traits("lang.MOV", quickTimeFile(version: 0, timescale: 600, duration: 6000))
    #expect(long.duration == 10)
    #expect(!long.livePhotoClip)
    let long64 = try traits("lang64.MP4", quickTimeFile(version: 1, timescale: 1000, duration: 125_500))
    #expect(long64.duration == 125.5)
    #expect(!long64.livePhotoClip)
    // Kurzclip und Live-Photo-Kennung im moov
    #expect(try traits("kurz.MOV", quickTimeFile(version: 0, timescale: 600, duration: 1500)).livePhotoClip)
    let tagged = try traits("live.MOV", quickTimeFile(version: 0, timescale: 600, duration: 6000,
                                                       extra: "com.apple.quicktime.content.identifier"))
    #expect(tagged.livePhotoClip)
    // Kaputte Datei: keine Dauer, kein Live-Clip, kein Absturz
    let broken = try traits("kaputt.MOV", Data("kein video".utf8))
    #expect(broken.duration == nil)
    #expect(!broken.livePhotoClip)
}

/// Absichtlich präparierte Videos aus fremden Ordnern dürfen die App nicht abbrechen (früher: Überlauf, Lesen hinter dem Ende)
@Test func preparedVideosDoNotCrash() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FotoSichtungTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    func be(_ v: UInt64, _ bytes: Int) -> [UInt8] { (0..<bytes).reversed().map { UInt8(v >> (8 * UInt64($0)) & 0xFF) } }
    func atom(_ type: String, _ body: [UInt8] = []) -> [UInt8] { be(UInt64(8 + body.count), 4) + Array(type.utf8) + body }
    func check(_ name: String, _ bytes: [UInt8]) throws {
        let u = dir.appendingPathComponent(name)
        try Data(bytes).write(to: u)
        let t = VideoDetector.traits(u)
        #expect(t.duration == nil && !t.livePhotoClip)
        #expect(VideoDetector.details(u) == nil)
    }
    let table = atom("stbl", atom("stsd", be(0, 16)) + atom("stts", be(0, 8)))
    let media = atom("hdlr", be(0, 8) + Array("vide".utf8)) + atom("minf", table)

    // 64-Bit-Länge, die mit dem Anfang zusammen über die größte Zahl hinausgeht
    try check("ueberlauf.MOV", atom("free") + be(1, 4) + Array("mdat".utf8) + be(UInt64.max, 8) + be(0, 64))
    // Leeres tkhd bzw. mdhd ganz am Ende der Daten
    try check("leeres-tkhd.MOV", atom("moov", atom("trak", atom("mdia", atom("mdhd", be(0, 20)) + media) + atom("tkhd"))))
    try check("leeres-mdhd.MOV", atom("moov", atom("trak", atom("tkhd", be(0, 84)) + atom("mdia", media + atom("mdhd")))))
}

@Test func duplicateDetectorTimestampPairs() throws {
    // 1. Prefix-Stripping
    #expect(DuplicateDetector.stripTimestampPrefix(from: "20250503_232705_IMG_2014") == "IMG_2014")
    #expect(DuplicateDetector.stripTimestampPrefix(from: "2025-05-03_23-27-05_IMG_2014") == "IMG_2014")
    #expect(DuplicateDetector.stripTimestampPrefix(from: "20250503_IMG_2014") == "IMG_2014")
    #expect(DuplicateDetector.stripTimestampPrefix(from: "2025-05-03_IMG_2014") == "IMG_2014")
    #expect(DuplicateDetector.stripTimestampPrefix(from: "IMG_2014") == nil)

    #expect(DuplicateDetector.isTimestampPair(stemA: "20250503_232705_IMG_2014", stemB: "IMG_2014"))
    #expect(DuplicateDetector.isTimestampPair(stemA: "IMG_2014", stemB: "20250503_232705_IMG_2014"))
    #expect(!DuplicateDetector.isTimestampPair(stemA: "IMG_2014", stemB: "IMG_2015"))

    // 2. Scan und Erkennung in Verzeichnis
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FotoSichtungTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let content = quickTimeFile(version: 0, timescale: 600, duration: 43800) // ~73s wie 1:13
    try content.write(to: dir.appendingPathComponent("IMG_2014.MOV"))
    try content.write(to: dir.appendingPathComponent("20250503_232705_IMG_2014.MOV"))
    try content.write(to: dir.appendingPathComponent("20250503_IMG_2014.MOV"))
    try content.write(to: dir.appendingPathComponent("2025-05-03_23-27-05_IMG_2014.MOV"))

    let sets = Scanner.scanDirectory(dir)
    #expect(sets.count == 4)

    let matches = DuplicateDetector.findCopies(in: sets)
    #expect(matches.count == 3)
    for m in matches {
        #expect(m.original.stem == "IMG_2014")
        #expect(m.reason.contains("Zeitstempel-Kopie von IMG_2014.MOV"))
    }
    let dupStems = Set(matches.map(\.duplicate.stem))
    #expect(dupStems == ["20250503_232705_IMG_2014", "20250503_IMG_2014", "2025-05-03_23-27-05_IMG_2014"])
}

@Test func duplicateDetectorWithLivePhotoCompanionVideo() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FotoSichtungTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    // Foto (HEIC/JPG) + Begleitvideo (MOV) für das Original IMG_2014
    let dummyPhoto = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46])
    try dummyPhoto.write(to: dir.appendingPathComponent("IMG_2014.JPG"))

    let videoContent = quickTimeFile(version: 0, timescale: 600, duration: 43800)
    try videoContent.write(to: dir.appendingPathComponent("IMG_2014.MOV"))

    // Zeitstempel-Kopie nur vom Video
    try videoContent.write(to: dir.appendingPathComponent("20250503_232705_IMG_2014.MOV"))

    let sets = Scanner.scanDirectory(dir)
    // IMG_2014 wird zu 1 Set (Foto + Begleitvideo), plus das separate Zeitstempel-Video
    #expect(sets.count == 2)
    let origSet = sets.first { $0.stem == "IMG_2014" }
    #expect(origSet?.hasCompanionVideo == true)
    #expect(origSet?.isVideo == false) // Primärdatei ist das Foto

    let matches = DuplicateDetector.findCopies(in: sets)
    #expect(matches.count == 1)
    #expect(matches[0].original.stem == "IMG_2014")
    #expect(matches[0].duplicate.stem == "20250503_232705_IMG_2014")
    #expect(matches[0].reason.contains("Zeitstempel-Kopie von IMG_2014.MOV"))
}

// MARK: - Tastatur-Navigation „Nebeneinander“

private let pairNav = PairNavigation(rows: [
    .init(original: "o1", copies: ["a1", "a2"]),
    .init(original: nil, copies: []),          // nichts davon in der Ansicht
    .init(original: "o2", copies: ["b1"]),
    .init(original: "o3", copies: []),         // Kopien liegen außerhalb des Ordners
    .init(original: nil, copies: ["c1"]),      // Original liegt außerhalb des Ordners
])

@Test func pairNavigationEntryPrefersCopy() {
    #expect(pairNav.rows.count == 4)
    #expect(pairNav.entry(nil) == "a1")
    #expect(pairNav.entry("unsichtbar") == "a1")
    #expect(pairNav.entry("o2") == "o2")
    #expect(PairNavigation(rows: [.init(original: "o", copies: [])]).entry(nil) == "o")
    #expect(PairNavigation(rows: []).entry("x") == nil)
}

@Test func pairNavigationArrows() {
    #expect(pairNav.step(from: "a2", by: 1) == "o2")
    #expect(pairNav.step(from: "o1", by: -1) == "o1")
    #expect(pairNav.step(from: "c1", by: 1) == "c1")
    #expect(pairNav.stepRow(from: "a2", by: 1) == "b1")
    #expect(pairNav.stepRow(from: "o1", by: 1) == "o2")
    #expect(pairNav.stepRow(from: "b1", by: 1) == "o3")
    #expect(pairNav.stepRow(from: "a2", by: -1) == "a2")
}

@Test func pairNavigationAdvanceNeverLandsOnOriginal() {
    #expect(pairNav.nextCopy(after: "a1") == "a2")
    #expect(pairNav.nextCopy(after: "a2") == "b1")
    #expect(pairNav.nextCopy(after: "b1") == "c1")
    #expect(pairNav.nextCopy(after: "c1") == nil)
}

@Test func unreadableFileIsNoTimestampDuplicate() throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("FotoSichtungTests-\(UUID().uuidString)")
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let orig = dir.appendingPathComponent("IMG_1.JPG")
    let copy = dir.appendingPathComponent("20250503_232705_IMG_1.JPG")
    try Data(repeating: 1, count: 5000).write(to: orig)
    try Data(repeating: 1, count: 5000).write(to: copy)
    let sets = [orig, copy].compactMap { Scanner.set(containing: $0) }
    #expect(DuplicateDetector.findCopies(in: sets).count == 1)
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: copy.path)
    #expect(DuplicateDetector.findCopies(in: sets).isEmpty)
}

// MARK: - Schutz und Sprache für Einsteiger

@Test func cloudFoldersAreRecognized() throws {
    let fm = FileManager.default
    let home = fm.temporaryDirectory.appendingPathComponent("FotoSichtungTests-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: home) }
    func make(_ rel: String) throws -> URL {
        let u = home.appendingPathComponent(rel)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: u)
        return u
    }
    let icloud = try make("Library/Mobile Documents/com~apple~CloudDocs/a.jpg")
    let onedrive = try make("Library/CloudStorage/OneDrive-Personal/a.jpg")
    let local = try make("Pictures/a.jpg")
    #expect(CloudStorage.of(icloud, home: home) == .iCloud)
    #expect(CloudStorage.of(onedrive, home: home) == .other("OneDrive"))
    #expect(CloudStorage.of(local, home: home) == nil)
    #expect(CloudStorage.of(icloud, home: home.appendingPathComponent("anderswo")) == nil)
    #expect(!CloudStorage.isPlaceholder(local))
}

@Test func photosLibraryIsFoundButNotScanned() throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("FotoSichtungTests-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: dir) }
    let lib = dir.appendingPathComponent("Fotomediathek.photoslibrary")
    let inner = lib.appendingPathComponent("originals/0")
    try fm.createDirectory(at: inner, withIntermediateDirectories: true)
    try Data([1]).write(to: inner.appendingPathComponent("a.jpg"))
    #expect(PhotosLibrary.inFolder(dir).map(\.lastPathComponent) == ["Fotomediathek.photoslibrary"])
    #expect(PhotosLibrary.contains(inner) && PhotosLibrary.contains(lib) && !PhotosLibrary.contains(dir))
    #expect(Scanner.scan(root: dir, recursive: true) { _ in }.isEmpty)
}

@Test func mediaCountText() {
    #expect(MediaCount.text(photos: 0, videos: 0) == "0 Fotos")
    #expect(MediaCount.text(photos: 1, videos: 0) == "1 Foto")
    #expect(MediaCount.text(photos: 0, videos: 1) == "1 Video")
    #expect(MediaCount.text(photos: 0, videos: 4) == "4 Videos")
    #expect(MediaCount.text(photos: 2, videos: 3) == "5 Fotos und Videos")
}

@Test func proposalsRestoreKeepsAllFieldsAndNewerEntries() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("vorschlaege-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    try Data(#"{"vorschlaege":[{"path":"/x/a.jpg","stars":1,"reason":"alt","created":"2026"},{"path":"/x/b.jpg","stars":1,"reason":"b"}]}"#.utf8).write(to: file)
    let saved = Proposals.entries(paths: ["/x/a.jpg"], in: file)
    #expect(saved.count == 1)
    try Proposals.remove(paths: ["/x/a.jpg"], from: file)
    #expect(Proposals.entries(paths: ["/x/a.jpg"], in: file).isEmpty)
    try Proposals.restore(saved, to: file)
    try Proposals.restore(saved, to: file)  // doppelt: kein zweiter Eintrag
    let back = Proposals.entries(paths: ["/x/a.jpg", "/x/b.jpg"], in: file)
    #expect(back.count == 2)
    #expect(back.contains { $0["created"] as? String == "2026" })
}

@Test func proposalRoleIgnoresSize() {
    #expect(Proposal(path: "/x/a.jpg", stars: 1, reason: "Zeitstempel-Kopie von a.JPG (3.2 MB)").role == nil)
    #expect(Proposal(path: "/x/a.jpg", stars: 1, reason: "Duplikat von a.JPG (3,2 MB)").role == "Duplikat")
    #expect(Proposal(path: "/x/a.tif", stars: 1, reason: "Version von a.ORF (TIFF-Bearbeitung)").role == "TIFF-Bearbeitung")
}

@Test func proposalOrigin() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Herkunft-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let orig = dir.appendingPathComponent("a.jpg").path, copy = dir.appendingPathComponent("b.jpg").path
    try Data("x".utf8).write(to: URL(fileURLWithPath: orig))
    try Data("x".utf8).write(to: URL(fileURLWithPath: copy))
    let file = dir.appendingPathComponent("vorschlaege.json")
    let json: [String: Any] = ["vorschlaege": [
        ["path": copy, "stars": 1, "reason": "Duplikat von \(orig)", "original": orig, "created": "2026-11-03T12:21:47.223420+01:00"],
        ["path": orig, "stars": 1, "reason": "Screenshot"],
    ]]
    try JSONSerialization.data(withJSONObject: json).write(to: file)
    let p = try Proposals.load(from: file)
    let dup = try #require(p[Proposals.key(copy)])
    #expect(dup.foundBy == "von der KI-Suche am 3. November 2026 gefunden")
    #expect(dup.why == "Kopie von a.jpg")
    #expect(p[Proposals.key(orig)]?.source == .saved(nil))
    #expect(p[Proposals.key(orig)]?.why == "Als Bildschirmfoto erkannt")
    #expect(Proposals.date("2026-11-03T10:11:06+01:00") != nil && Proposals.date("2026-11-03T09:11:06Z") != nil)
}

// MARK: - Zwei Ordner vergleichen

/// Zwei Ordner L und R in einem Temp-Ordner; `files` = relativer Pfad -> Inhalt
private func makeFolders(_ files: [String: String]) throws -> (base: URL, left: URL, right: URL) {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("Ordnervergleich-\(UUID().uuidString)")
    for d in ["L", "R"] { try FileManager.default.createDirectory(at: base.appendingPathComponent(d), withIntermediateDirectories: true) }
    for (path, text) in files {
        let u = base.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: u)
    }
    return (base, base.appendingPathComponent("L"), base.appendingPathComponent("R"))
}

private func compare(_ f: (base: URL, left: URL, right: URL), mirrors: [FolderComparison.Mirror] = []) async throws -> FolderComparison {
    try await FolderComparison.run(left: f.left, right: f.right, mirrors: mirrors) { _ in }
}

@Test func folderComparisonGroups() async throws {
    let f = try makeFolders([
        "L/a.jpg": "gleich", "R/unter/anders.jpg": "gleich",     // anderer Name, gleicher Inhalt
        "L/b.jpg": "AAAAAA", "R/b.jpg": "BBBBBB",                // gleicher Name und Größe, anderer Inhalt
        "L/c.NEF": "raw", "L/c.jpg": "klein1", "R/c.jpg": "klein1", // RAW fehlt rechts
        "R/nur.jpg": "nur rechts",
    ])
    defer { try? FileManager.default.removeItem(at: f.base) }
    let c = try await compare(f)
    #expect(c.inBoth(.left).map(\.stem) == ["a"])
    #expect(Set(c.inBoth(.right).map(\.stem)) == ["anders", "c"])
    #expect(Set(c.only(.left).map(\.stem)) == ["b", "c"])
    #expect(Set(c.only(.right).map(\.stem)) == ["b", "nur"])
    let raw = try #require(c.only(.left).first { $0.stem == "c" })
    #expect(c.partlyMissing(raw, .left).map(\.lastPathComponent) == ["c.NEF"])
    #expect(!c.isContained(.left) && !c.isContained(.right))
    // „c“ steht mit Gegenstück unter „In beiden“ und zählt deshalb nicht als „nur links“, bleibt aber gesperrt
    #expect(c.more(.left).map(\.stem) == ["c"] && c.alone(.left).map(\.stem) == ["b"])
    #expect(c.more(.right).isEmpty && Set(c.alone(.right).map(\.stem)) == ["b", "nur"])
    #expect(c.blocker(raw.id, .left) != nil && c.bulkBlocker(raw.id, .left) != nil)
    #expect(FolderComparison.kinds(["a.NEF", "a.jpeg", "a.JPG", "a.mov"].map { URL(fileURLWithPath: "/" + $0) }) == ["RAW", "JPG", "MOV"])
    var after = c
    after.remove([try #require(c.inBoth(.right).first { $0.stem == "c" }).id])
    #expect(after.more(.left).isEmpty && Set(after.alone(.left).map(\.stem)) == ["b", "c"])
    // Links mit RAW darf nicht weg, das JPG rechts schon
    #expect(c.blocker(raw.id, .left) != nil)
    #expect(c.blocker(try #require(c.inBoth(.right).first { $0.stem == "c" }).id, .right, onDisk: true) == nil)
    #expect(c.rows.count == 2)
}

private final class StepLog: @unchecked Sendable {
    private let lock = NSLock()
    private var steps: [FolderComparison.Progress.Step] = []
    func add(_ s: FolderComparison.Progress.Step) { lock.withLock { steps.append(s) } }
    var all: [FolderComparison.Progress.Step] { lock.withLock { steps } }
}

@Test func folderComparisonReportsStepsForTheRemainingTime() async throws {
    // Jede Seite gleichmäßig verteilt, nichts fehlt oder kommt doppelt
    #expect(FolderComparison.mixed(["a", "b", "c", "d"], ["1", "2"]) == ["a", "1", "b", "c", "2", "d"])
    #expect(FolderComparison.mixed([], ["1", "2"]) == ["1", "2"] && FolderComparison.mixed(["a"], []) == ["a"])
    let many = FolderComparison.mixed((0..<1000).map { "l\($0)" }, (0..<10).map { "r\($0)" })
    #expect(Set(many).count == 1010 && many.prefix(505).filter { $0.hasPrefix("r") }.count == 5)

    let big = String(repeating: "x", count: 3 << 20)
    let f = try makeFolders(["L/a.jpg": big, "R/a.jpg": big, "L/b.jpg": "klein", "R/b.jpg": "klein"])
    defer { try? FileManager.default.removeItem(at: f.base) }
    let seen = StepLog()
    let c = try await FolderComparison.run(left: f.left, right: f.right) { p in
        if let s = p.step { seen.add(s) }
    }
    #expect(c.isContained(.left) && c.isContained(.right))
    let steps = seen.all
    #expect(steps.filter { $0.number == 1 }.map(\.done) == [1, 2, 3, 4] && steps.first?.total == 4)
    #expect(steps.filter { $0.number == 2 }.map(\.done) == [3 << 20, 6 << 20])
    #expect(steps.last?.isLast == true && steps.last?.done == steps.last?.total)
}

@Test func folderComparisonLargeFilesDifferInTheMiddle() async throws {
    let big = String(repeating: "x", count: 3 << 20)
    var changed = Array(big.utf8)
    changed[changed.count / 2] = UInt8(ascii: "y")
    let f = try makeFolders(["L/gross.jpg": big, "R/gross.jpg": String(decoding: changed, as: UTF8.self),
                             "L/gleich.jpg": big + "1", "R/gleich.jpg": big + "1"])
    defer { try? FileManager.default.removeItem(at: f.base) }
    let c = try await compare(f)
    #expect(c.inBoth(.left).map(\.stem) == ["gleich"] && c.only(.left).map(\.stem) == ["gross"])
}

@Test func folderComparisonNeverRejectsBothCopies() async throws {
    let f = try makeFolders(["L/a.jpg": "eins", "R/a.jpg": "eins", "L/b.jpg": "zwei!", "R/b.jpg": "zwei!",
                             "R/Trash/c.jpg": "drei...", "L/c.jpg": "drei..."])
    defer { try? FileManager.default.removeItem(at: f.base) }
    var c = try await compare(f)
    // Exemplar im Trash zählt nicht als vorhanden
    #expect(c.ignoredInTrash == 1 && c.only(.left).map(\.stem) == ["c"])
    #expect(c.isContained(.right))
    var a = try #require(c.inBoth(.left).first { $0.stem == "a" })
    let aRight = try #require(c.inBoth(.right).first { $0.stem == "a" })
    #expect(c.blocker(aRight.id, .right) == nil)
    a.rating = 1
    c.update(a)
    #expect(c.blocker(aRight.id, .right) == "drüben schon aussortiert")
    // Nach dem Löschen links ist das Foto nur noch rechts
    c.remove([a.id])
    #expect(c.only(.right).map(\.stem) == ["a"] && c.blocker(aRight.id, .right) != nil)
    // Gegenstück verschwindet oder ändert sich nach dem Vergleich
    let b = try #require(c.inBoth(.left).first { $0.stem == "b" })
    #expect(c.blocker(b.id, .left, onDisk: true) == nil)
    try Data("neu!!".utf8).write(to: f.right.appendingPathComponent("b.jpg"))
    #expect(c.blocker(b.id, .left, onDisk: true) != nil)
    try FileManager.default.removeItem(at: f.right.appendingPathComponent("b.jpg"))
    #expect(c.blocker(b.id, .left, onDisk: true) != nil)
}

@Test func folderComparisonProtectsWorkAndLivePhotos() async throws {
    let f = try makeFolders([
        "L/stern.jpg": "s1", "L/stern.xmp": Metadata.minimalXMP(rating: 4), "R/stern.jpg": "s1",
        "L/edit.NEF": "e12", "L/edit.NEF.edit": "Bearbeitung", "R/edit.NEF": "e12",
        "L/live.HEIC": "l123", "L/live.MOV": "v1234", "R/live.HEIC": "l123", "R/live.MOV": "v1234",
        "L/leer.jpg": "x12345", "L/leer.xmp": Metadata.minimalXMP(rating: 0), "R/leer.jpg": "x12345",
    ])
    defer { try? FileManager.default.removeItem(at: f.base) }
    let c = try await compare(f)
    let blocked = Dictionary(uniqueKeysWithValues: c.inBoth(.left).map { ($0.stem, c.bulkBlocker($0.id, .left)) })
    #expect(blocked.count == 4)
    #expect(blocked["stern"]! == "hat mehr Sterne als das andere")
    #expect(blocked["edit"]! == "hat Bearbeitungen, die drüben fehlen")
    #expect(blocked["live"]! == "Live-Foto")
    #expect(blocked["leer"]! == nil)
    // Rechts liegt nichts Besonderes, dort darf alles außer dem Live-Foto weg
    #expect(Set(c.inBoth(.right).filter { c.bulkBlocker($0.id, .right) == nil }.map(\.stem)) == ["stern", "edit", "leer"])
    // Einzeln ist es eine bewusste Entscheidung, der Inhalt bleibt drüben erhalten
    #expect(c.inBoth(.left).allSatisfy { c.blocker($0.id, .left) == nil })
}

@Test func folderComparisonDespiteEditsOnlySkipsEdits() async throws {
    let xmp = String(repeating: "Stichwort ", count: 300)
    let f = try makeFolders([
        "L/edit.NEF": "e12", "L/edit.NEF.edit": "Bearbeitung", "L/edit.xmp": xmp, "R/edit.NEF": "e12",
        "L/neuer.NEF": "n123", "L/neuer.NEF.edit": "neu", "R/neuer.NEF": "n123", "R/neuer.NEF.edit": "alt",
        "L/stern.NEF": "s1234", "L/stern.NEF.edit": "x", "L/stern.xmp": Metadata.minimalXMP(rating: 4), "R/stern.NEF": "s1234",
        "L/live.HEIC": "l12345", "L/live.MOV": "v123456", "L/live.HEIC.edit": "x", "R/live.HEIC": "l12345", "R/live.MOV": "v123456",
        "L/weg.NEF": "w1234567", "L/weg.NEF.edit": "x", "R/weg.NEF": "w1234567", "R/weg.xmp": Metadata.minimalXMP(rating: 1),
        "L/Variants/v.landscape/project.json": #"{"relativePaths":["../lp.NEF"]}"#, "L/lp.NEF": "p12345678", "L/lp.NEF.edit": "x", "R/lp.NEF": "p12345678",
    ])
    defer { try? FileManager.default.removeItem(at: f.base) }
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -9000)], ofItemAtPath: f.right.appendingPathComponent("neuer.NEF.edit").path)
    var c = try await compare(f)
    func id(_ stem: String) -> String { c.all(.left).first { $0.stem == stem }!.id }
    func free(_ despite: Bool) -> Set<String> { Set(c.inBoth(.left).filter { c.bulkBlocker($0.id, .left, onDisk: true, despiteEdits: despite) == nil }.map(\.stem)) }
    #expect(free(false).isEmpty && free(true) == ["edit", "neuer"])
    #expect(Set((c.lostEdits[id("edit")] ?? []).map(\.lastPathComponent)) == ["edit.NEF.edit", "edit.xmp"])
    #expect(c.lostEdits[id("neuer")]?.map(\.lastPathComponent) == ["neuer.NEF.edit"])
    // Mehr Sterne wiegen schwerer als Bearbeitungen: dafür gilt der Knopf nicht
    #expect(c.lostEdits[id("stern")] == nil && c.lostEdits[id("lp")] == nil)
    // Der ganze Ordner bleibt weiter gesperrt
    #expect(c.removalBlockers(.left)["hat Bearbeitungen, die drüben fehlen"] != nil)
    // Nach dem Vergleich kommt etwas dazu: Stichwörter hier, bessere Sterne beim anderen Foto
    try Data(xmp.utf8).write(to: f.left.appendingPathComponent("neuer.xmp"))
    try Data(Metadata.minimalXMP(rating: 5).utf8).write(to: f.left.appendingPathComponent("edit.xmp"))
    c.reloadRatings()
    c.reloadWork([id("edit"), id("neuer")], .left)
    #expect(c.lostEdits[id("neuer")]?.map(\.lastPathComponent).sorted() == ["neuer.NEF.edit", "neuer.xmp"])
    #expect(free(true) == ["neuer"] && c.extraWork[id("edit")] == "hat mehr Sterne als das andere")
}

@Test func folderComparisonRefusesBadPairsAndBackups() async throws {
    let f = try makeFolders(["L/a.jpg": "eins", "R/a.jpg": "eins", "L/unter/b.jpg": "b"])
    defer { try? FileManager.default.removeItem(at: f.base) }
    #expect(FolderComparison.problem(left: f.left, right: f.left) != nil)
    #expect(FolderComparison.problem(left: f.left, right: f.left.appendingPathComponent("unter")) != nil)
    #expect(FolderComparison.problem(left: f.base, right: f.right) != nil)
    let link = f.base.appendingPathComponent("Link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: f.left)
    #expect(FolderComparison.problem(left: f.left, right: link) != nil)
    #expect(FolderComparison.problem(left: f.left, right: f.right) == nil)

    // spiegel aus foto_roots.json: Kopien in der Sicherung sind gewollt
    let cfg = f.base.appendingPathComponent("foto_roots.json")
    try JSONSerialization.data(withJSONObject: ["ordner": ["NAS": f.base.path],
                                                "spiegel": [["ordner": "nas/R", "von": "Archiv"]]]).write(to: cfg)
    let mirrors = Proposals.mirrors(configFile: cfg, fallback: ["Archiv": f.left])
    #expect(mirrors.count == 1)
    let c = try await compare(f, mirrors: mirrors)
    #expect(c.isBackupPair && c.inBoth(.left).count == 1)
    #expect(c.blocker(c.inBoth(.left)[0].id, .left) != nil && c.blocker(c.inBoth(.right)[0].id, .right) != nil)
}

@Test func folderComparisonUnreadableIsNotMissing() async throws {
    let f = try makeFolders(["L/a.jpg": "gleich", "R/a.jpg": "gleich"])
    let locked = f.right.appendingPathComponent("a.jpg").path
    defer { try? FileManager.default.removeItem(at: f.base) }
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
    let c = try await compare(f)
    #expect(c.unchecked(.left).count == 1 && c.unchecked(.right).count == 1)
    #expect(c.only(.left).isEmpty && !c.isContained(.left) && c.blocker(c.unchecked(.left)[0].id, .left) != nil)
}

// MARK: - Platz schaffen

@Test func copySuffixes() {
    for name in ["IMG_1 2", "IMG_1 (1)", "IMG_1(3)", "IMG_1 Kopie", "IMG_1 Kopie 2", "IMG_1 copy", "IMG_1 - Copy", "IMG_1 - Kopie (2)",
                 "20250503_232705_IMG_1 2"] {
        #expect(DuplicateDetector.baseStem(name) == "IMG_1", "\(name)")
    }
    for name in ["IMG_1", "IMG_12", "DSC-2", "Urlaub 2025"] { #expect(DuplicateDetector.baseStem(name) == name) }
}

@Test func findCopiesChecksAllFilesAndTrash() throws {
    let f = try makeFolders([
        "L/a.jpg": "gleich", "L/a 2.jpg": "gleich", "L/a (1).jpg": "anders",
        // zweites Paar mit gleichem Grundnamen, das nicht dem ersten Original entspricht
        "R/a.jpg": "anders",
        // Kopie hat zusätzlich das RAW: darf nicht als Kopie gelten
        "L/b.jpg": "bbb", "L/b 2.jpg": "bbb", "L/b 2.NEF": "raw",
        // Exemplar im Trash ist nie das Original
        "L/Trash/c.jpg": "ccc", "L/Capture/lang/c.jpg": "ccc",
    ])
    defer { try? FileManager.default.removeItem(at: f.base) }
    let m = DuplicateDetector.findCopies(in: Scanner.scan(root: f.base, recursive: true))
    let pairs = Set(m.map { "\($0.duplicate.dir.lastPathComponent)/\($0.duplicate.stem)<\($0.original.dir.lastPathComponent)/\($0.original.stem)" })
    #expect(pairs == ["L/a 2<L/a", "L/a (1)<R/a", "Trash/c<lang/c"])
    let first = try #require(m.first { $0.duplicate.stem == "a 2" })
    #expect(DuplicateDetector.isExactCopy(first.duplicate, of: first.original))
    #expect(!DuplicateDetector.isExactCopy(first.duplicate, of: first.duplicate))
    try Data("gleicX".utf8).write(to: first.original.primary)
    #expect(!DuplicateDetector.isExactCopy(first.duplicate, of: first.original))
}

@Test func spaceOverviewCounts() {
    func set(_ name: String, _ size: Int64, rating: Int? = nil) -> PhotoSet {
        let u = URL(fileURLWithPath: "/x/\(name)")
        return PhotoSet(dir: u.deletingLastPathComponent(), stem: u.deletingPathExtension().lastPathComponent, images: [u], sidecars: [],
                        rating: rating, primarySize: size, totalSize: size, modified: .distantPast)
    }
    let sets = [set("gross.mov", 60_000_000), set("klein.mov", 10_000_000), set("riesig.tif", 90_000_000, rating: 1), set("shot.png", 5)]
    let o = SpaceOverview(sets: sets, copyIDs: ["/x/klein.mov"], screenshotIDs: ["/x/shot.png", "/x/weg.png"])
    #expect(o.total.count == 4)
    #expect(o.largeVideos == StorageTotal(count: 1, bytes: 60_000_000))
    #expect(o.copies == StorageTotal(count: 1, bytes: 10_000_000))
    #expect(o.screenshots.count == 1 && o.rejected.bytes == 90_000_000)
    #expect(DiskSpace(name: "", free: 5, total: 100).isTight && !DiskSpace(name: "", free: 50, total: 100).isTight)
    #expect(!DiskSpace(name: "", free: 174_000_000_000, total: 2_000_000_000_000).isTight)
    #expect(DiskSpace(of: FileManager.default.temporaryDirectory) != nil)
}

@Test func shareFilePrefersReadableVersion() {
    func file(_ names: String...) -> String {
        let dir = URL(fileURLWithPath: "/x")
        return PhotoSet(dir: dir, stem: "a", images: names.map { dir.appendingPathComponent($0) }, sidecars: [],
                        rating: nil, primarySize: 0, totalSize: 0, modified: .distantPast).shareFile.lastPathComponent
    }
    #expect(file("a.NEF", "a.TIF", "a.JPG") == "a.JPG" && file("a.NEF") == "a.NEF" && file("a.DNG", "a.heic", "a.mov") == "a.heic")
    #expect(file("a.mov") == "a.mov" && file("a.mov", "a.jpg") == "a.mov")
}

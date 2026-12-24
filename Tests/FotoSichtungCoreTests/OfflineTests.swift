import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import FotoSichtungCore

/// Dummy-Laufwerk, Ablage und Hilfen in einem eigenen Temp-Ordner
private struct Fixture {
    let base: URL, photos: URL, store: OfflineStore
    var storeDir: URL { base.appendingPathComponent("Ablage") }

    init() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("FotoSichtungOffline-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp.appendingPathComponent("Platte"), withIntermediateDirectories: true)
        // Ohne Verweise im Pfad, sonst heißen dieselben Dateien einmal /var und einmal /private/var
        base = URL(fileURLWithPath: String(cString: realpath(tmp.path, nil)), isDirectory: true)
        photos = base.appendingPathComponent("Platte", isDirectory: true)
        store = OfflineStore(base.appendingPathComponent("Ablage"))
    }

    func clean() { try? FileManager.default.removeItem(at: base) }

    func write(_ path: String, _ text: String = "x") throws {
        let u = photos.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: u, atomically: true, encoding: .utf8)
    }

    func picture(_ path: String, width: Int = 2400, height: Int = 1600, gray: CGFloat = 0.5, type: UTType = .jpeg) throws {
        let u = photos.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        let c = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        c.setFillColor(red: gray, green: gray, blue: gray, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let out = try #require(CGImageDestinationCreateWithURL(u as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(out, try #require(c.makeImage()), nil)
        #expect(CGImageDestinationFinalize(out))
    }

    func report() -> FotoSichtungCore.Scanner.Report { Scanner.report(root: photos, recursive: true) }

    func index(_ sets: [PhotoSet], volume: VolumeID? = nil, scanned: Date = Date(), copies: [DuplicateDetector.DuplicateMatch] = []) throws -> OfflineIndex {
        let here = try #require(VolumeID(of: photos))
        return try #require(OfflineIndex(root: photos, volume: volume ?? here, recursive: true, scanned: scanned, sets: sets, copies: copies))
    }

    /// Alles auf der „Platte“ mit Größe und Datum - um zu zeigen, dass sie unberührt bleibt
    func snapshot() throws -> [String: [FileAttributeKey: String]] {
        var all: [String: [FileAttributeKey: String]] = [:]
        for p in try FileManager.default.subpathsOfDirectory(atPath: photos.path) {
            let a = try FileManager.default.attributesOfItem(atPath: photos.appendingPathComponent(p).path)
            all[p] = [.size: "\(a[.size]!)", .modificationDate: "\((a[.modificationDate] as! Date).timeIntervalSinceReferenceDate)"]
        }
        return all
    }
}

private func gray(_ image: CGImage) throws -> Int {
    var pixel = [UInt8](repeating: 0, count: 4)
    let c = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    c.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return Int(pixel[0])
}

@Test func offlineListComesBackUnchanged() throws {
    let f = try Fixture()
    defer { f.clean() }
    try f.write("S1/Capture/a.NEF", "original")
    try f.write("S1/Capture/a.xmp", Metadata.minimalXMP(rating: 3))
    try f.write("S1/Capture/ä b (1).JPG")
    try f.write("S2/a.NEF", "original")
    try f.write("direkt.jpg")
    var sets = f.report().sets
    let i = try #require(sets.firstIndex { $0.stem == "a" && $0.dir.lastPathComponent == "Capture" })
    sets[i].color = ColorMarks(xmp: true)
    sets[i].color.set("Andere", false)
    sets[i].color.isComplete = false
    sets[i].videoDuration = 2.5
    sets[i].isLivePhoto = true
    let copies = DuplicateDetector.findCopies(in: sets)
    #expect(copies.count == 1 && sets[i].rating == 3)

    let before = try f.snapshot()
    let volume = try #require(VolumeID(of: f.photos))
    let shot = BurstSeries.Entry(size: 1, modified: sets[i].modified, info: ShotInfo(time: 5, camera: "K"))
    let index = try #require(OfflineIndex(root: f.photos, volume: volume, recursive: true, scanned: Date(), sets: sets, copies: copies,
                                          shots: [sets[i].id: shot], screenshots: [sets[0].id: true]))
    let entry = try f.store.save(index)
    // Liest auch, wenn die Platte fehlt
    try FileManager.default.moveItem(at: f.photos, to: f.base.appendingPathComponent("weg"))
    let found = try #require(f.store.entry(for: f.photos))
    #expect(found == entry && found.head.count == 4)
    let c = try #require(f.store.load(found.id)).content()
    #expect(c.sets.map(\.id) == sets.map(\.id))
    #expect(zip(c.sets, sets).allSatisfy { a, b in
        a.allFiles.map(\.path) == b.allFiles.map(\.path) && a.dir.standardizedFileURL.path == b.dir.standardizedFileURL.path && a.stem == b.stem
            && a.rating == b.rating && a.color == b.color && a.primarySize == b.primarySize && a.totalSize == b.totalSize
            && a.modified == b.modified && a.videoDuration == b.videoDuration && a.isLivePhoto == b.isLivePhoto
    })
    #expect(c.copies.map { [$0.original.id, $0.duplicate.id, $0.reason] } == copies.map { [$0.original.id, $0.duplicate.id, $0.reason] })
    #expect(c.shots == [sets[i].id: shot] && c.screenshots == [sets[0].id: true])
    // Auf der Platte selbst hat sich nichts geändert
    try FileManager.default.moveItem(at: f.base.appendingPathComponent("weg"), to: f.photos)
    #expect(try f.snapshot() == before)
}

@Test func missingDriveIsNotAnEmptyFolder() throws {
    let f = try Fixture()
    defer { f.clean() }
    try f.write("S1/a.jpg")
    try f.write("S1/a.xmp", Metadata.minimalXMP(rating: 2))
    let full = f.report()
    #expect(full.sets.count == 1 && full.unreadable.isEmpty && full.denied.isEmpty)
    let index = try f.index(full.sets)
    #expect(index.canBeReplaced(by: full, recursive: true))
    // „Unterordner einbeziehen“ ausgeschaltet: das ist nicht der ganze Ordner
    #expect(!index.canBeReplaced(by: full, recursive: false))

    // Leer, aber lesbar: Die Fotos sind wirklich weg
    try FileManager.default.removeItem(at: f.photos.appendingPathComponent("S1"))
    let empty = f.report()
    #expect(empty.sets.isEmpty && index.canBeReplaced(by: empty, recursive: true))
    // Abgezogen
    try FileManager.default.moveItem(at: f.photos, to: f.base.appendingPathComponent("weg"))
    let gone = f.report()
    #expect(gone.sets.isEmpty && !gone.unreadable.isEmpty && !index.canBeReplaced(by: gone, recursive: true))
}

@Test func driveLostWhileReadingIsNoticed() throws {
    let f = try Fixture()
    defer { f.clean() }
    for i in 0..<5 { try f.write("S\(i)/a.jpg") }
    let away = f.base.appendingPathComponent("weg")
    // Nach dem ersten fertigen Ordner verschwindet die Platte
    let r = Scanner.report(root: f.photos, recursive: true, progress: { n in if n == 1 { try? FileManager.default.moveItem(at: f.photos, to: away) } })
    #expect(!r.unreadable.isEmpty)
}

@Test func lockedFoldersOnlyCountIfPhotosWereKnownThere() throws {
    let f = try Fixture()
    defer { f.clean() }
    try f.write("offen/a.jpg")
    try f.write("zu/b.jpg")
    let locked = f.photos.appendingPathComponent("zu")
    let all = f.report().sets
    let withB = try f.index(all), withoutB = try f.index(all.filter { $0.stem == "a" })
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
    let r = f.report()
    #expect(r.sets.map(\.stem) == ["a"] && !r.denied.isEmpty && r.unreadable.isEmpty)
    #expect(!withB.canBeReplaced(by: r, recursive: true))
    #expect(withoutB.canBeReplaced(by: r, recursive: true))

    // Gesperrte XMP: keine Sterne gelesen, das darf die bekannten nicht überschreiben
    try f.write("offen/a.xmp", Metadata.minimalXMP(rating: 4))
    let withStars = try f.index(f.report().sets)
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: f.photos.appendingPathComponent("offen/a.xmp").path)
    #expect(!withStars.canBeReplaced(by: f.report(), recursive: true))
}

@Test func damagedOrForeignListsAreIgnored() throws {
    let f = try Fixture()
    defer { f.clean() }
    try f.write("a.jpg")
    let index = try f.index(f.report().sets)
    let id = try f.store.save(index).id
    let list = f.storeDir.appendingPathComponent("\(id)/liste.plist")
    #expect(f.store.load(id) == index)

    func damage(_ change: (inout [String: Any]) -> Void) throws -> OfflineIndex? {
        try f.store.save(index)
        var plist = try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: list), format: nil) as? [String: Any])
        change(&plist)
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: list)
        return f.store.load(id)
    }
    func photo(_ p: inout [String: Any], _ key: String, _ value: Any) {
        var all = p["photos"] as! [[String: Any]]
        all[0][key] = value
        p["photos"] = all
    }
    #expect(try damage { _ in } != nil)
    #expect(try damage { photo(&$0, "images", ["../../fremd.jpg"]) } == nil)
    #expect(try damage { photo(&$0, "dir", "/etc") } == nil)
    #expect(try damage { photo(&$0, "images", [String]()) } == nil)
    #expect(try damage { $0["copies"] = [["original": 0, "duplicate": 7, "reason": "x"]] } == nil)
    #expect(try damage { p in var h = p["head"] as! [String: Any]; h["version"] = 99; p["head"] = h } == nil)
    try Data("kaputt".utf8).write(to: list)
    #expect(f.store.load(id) == nil)
    #expect(f.store.load("../Platte") == nil)
}

@Test func sameNamedOtherDriveIsNotConfused() throws {
    let f = try Fixture()
    defer { f.clean() }
    try f.write("a.jpg")
    let sets = f.report().sets
    let other = VolumeID(uuid: "ANDERE", server: nil, name: "Platte")
    let old = try f.store.save(try f.index(sets, volume: other, scanned: Date(timeIntervalSince1970: 1)))
    // Eine andere Platte steckt gerade unter demselben Namen
    #expect(f.store.entry(for: f.photos) == nil)
    let mine = try f.store.save(try f.index(sets))
    #expect(mine.id != old.id && f.store.entries().count == 2 && f.store.entry(for: f.photos) == mine)
    #expect(OfflineStore.connection(mine.head) == .connected && OfflineStore.connection(old.head) == .driveMissing)
    // Keine der beiden da: die zuletzt eingelesene. Hier ist nur der Ordner weg, sein Laufwerk noch da
    try FileManager.default.moveItem(at: f.photos, to: f.base.appendingPathComponent("weg"))
    #expect(f.store.entry(for: f.photos) == mine)
    #expect(OfflineStore.connection(mine.head) == .folderMissing && OfflineStore.connection(old.head) == .driveMissing)

    #expect(VolumeID(uuid: "A", server: nil, name: "x").isSame(as: VolumeID(uuid: "A", server: nil, name: "umbenannt")))
    #expect(!VolumeID(uuid: "A", server: nil, name: "x").isSame(as: VolumeID(uuid: nil, server: nil, name: "x")))
    #expect(!VolumeID(uuid: nil, server: "nas/fotos", name: "x").isSame(as: VolumeID(uuid: nil, server: "nas/privat", name: "x")))
}

@Test func previewsAreMadeOnceAndFollowThePhoto() async throws {
    let f = try Fixture()
    defer { f.clean() }
    try f.picture("quer.jpg", gray: 0.2)
    try f.picture("hoch.png", width: 900, height: 2000, type: .png)
    try f.picture("klein.jpg", width: 300, height: 200)
    let before = try f.snapshot()
    let previews = try #require(f.store.previews(String(repeating: "a", count: 24)))
    let sets = f.report().sets
    func key(_ stem: String, _ sets: [PhotoSet]) throws -> PreviewStore.Key {
        let s = try #require(sets.first { $0.stem == stem })
        return try #require(PreviewStore.Key(s, root: f.photos))
    }
    #expect(await previews.fill(sets, root: f.photos) == .init(made: 3))
    #expect(try f.snapshot() == before)
    let quer = try key("quer", sets)
    let sizes = try ["quer", "hoch", "klein"].map { n in try [480, 1600].map { e in
        let i = try #require(previews.image(try key(n, sets), edge: e))
        return [i.width, i.height]
    } }
    #expect(sizes == [[[480, 320], [1600, 1067]], [[216, 480], [720, 1600]], [[300, 200], [300, 200]]])
    #expect(previews.size() > 0)

    // Zweites Mal: nichts zu tun. Danach ersetzt: neues Bild, das alte wird entfernt
    #expect(await previews.fill(sets, root: f.photos) == .init(known: 3))
    try f.picture("quer.jpg", width: 2000, height: 2000, gray: 0.8)
    try FileManager.default.removeItem(at: f.photos.appendingPathComponent("klein.jpg"))
    let now = f.report().sets
    let neu = try key("quer", now)
    #expect(neu != quer && previews.image(neu, edge: 480) == nil)
    #expect(await previews.fill(now, root: f.photos) == .init(made: 1, known: 1))
    let small = try #require(previews.image(neu, edge: 480))
    #expect(abs(try gray(small) - 204) < 6)
    #expect(previews.prune(keeping: Set(now.compactMap { PreviewStore.Key($0, root: f.photos) })) == 6)
    // Angaben für die Info-Spalte, auch zu dem neuen Bild
    #expect(previews.info(neu)?.pixelWidth == 2000 && previews.info(neu)?.fileName == "quer.jpg" && previews.info(quer) == nil)
    #expect(previews.image(quer, edge: 1600) == nil && previews.image(neu, edge: 1600) != nil)
    let excluded = try URL(fileURLWithPath: previews.dir.path).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
    #expect(excluded == true)
}

@Test func previewsStopWhenDriveOrSpaceIsGone() async throws {
    let f = try Fixture()
    defer { f.clean() }
    for i in 0..<6 { try f.picture("b\(i).jpg", width: 600, height: 400, gray: CGFloat(i) / 10) }
    try f.write("defekt.jpg", "kein Bild")
    let sets = f.report().sets
    let previews = try #require(f.store.previews(String(repeating: "b", count: 24)))

    #expect(await previews.fill(sets, root: f.photos, free: { PreviewStore.reserve - 1 }) == .init(stop: .diskFull))
    let away = f.base.appendingPathComponent("weg")
    try FileManager.default.moveItem(at: f.photos, to: away)
    let gone = await previews.fill(sets, root: f.photos, parallel: 1)
    #expect(gone == .init(stop: .sourceGone))
    try FileManager.default.moveItem(at: away, to: f.photos)

    // Abgebrochen und fortgesetzt
    let task = Task { await previews.fill(sets, root: f.photos, parallel: 1, progress: { p in if p.done == 2 { withUnsafeCurrentTask { $0?.cancel() } } }) }
    let part = await task.value
    #expect(part.stop == .cancelled && part.made + part.withoutPreview < 7)
    let rest = await previews.fill(sets, root: f.photos)
    #expect(rest.stop == nil && rest.known + rest.made + rest.withoutPreview == 7)
    // „defekt.jpg“ hat keine Vorschau und wird nicht jedes Mal wieder geöffnet
    #expect(await previews.fill(sets, root: f.photos) == .init(known: 7))
}

@Test func removingOfflineDataTouchesOnlyTheStore() throws {
    let f = try Fixture()
    defer { f.clean() }
    try f.write("a.jpg")
    let before = try f.snapshot()
    let id = try f.store.save(try f.index(f.report().sets)).id
    try f.store.remove("../Platte")
    try f.store.remove("")
    #expect(try f.snapshot() == before && f.store.entries().count == 1)
    try f.store.remove(id)
    #expect(try f.snapshot() == before && f.store.entries().isEmpty)
    // Fotos außerhalb des Ordners: lieber gar keine Liste
    #expect(OfflineIndex(root: f.photos.appendingPathComponent("Unter"), volume: VolumeID(uuid: "A", server: nil, name: ""), recursive: true,
                         scanned: Date(), sets: f.report().sets) == nil)
}

@Test func previewSizeCanChangeLater() async throws {
    let f = try Fixture()
    defer { f.clean() }
    try f.picture("a.jpg")
    let sets = f.report().sets
    let key = try #require(PreviewStore.Key(sets[0], root: f.photos))
    let id = try f.store.save(f.index(sets)).id
    #expect(f.store.options(id) == .init(edge: 1600, paused: false))
    func fill(_ edge: Int) async throws -> (PreviewStore.Result, Int?) {
        try f.store.setOptions(.init(edge: edge), for: id)
        let p = try #require(f.store.previews(id))
        return (await p.fill(sets, root: f.photos), p.image(key, edge: 1600)?.width)
    }
    #expect(try await fill(1600) == (.init(made: 1), 1600))
    // Kleiner geht ohne das Foto: hier fehlt sogar das Laufwerk
    let away = f.base.appendingPathComponent("weg")
    try FileManager.default.moveItem(at: f.photos, to: away)
    #expect(try await fill(1024) == (.init(made: 1), 1024))
    #expect(try await fill(480) == (.init(made: 1), 480))
    #expect(try await fill(480) == (.init(known: 1), 480))
    // Größer braucht das Foto; bis dahin bleibt das kleine
    #expect(try await fill(1600) == (.init(stop: .sourceGone), 480))
    try FileManager.default.moveItem(at: away, to: f.photos)
    #expect(try await fill(1600) == (.init(made: 1), 1600))
    // Die Wahl übersteht das Auffrischen der Liste
    try f.store.setOptions(.init(edge: 1024, paused: true), for: id)
    #expect(try f.store.save(f.index(sets)).options == .init(edge: 1024, paused: true))
    #expect(f.store.entries().map(\.options) == [.init(edge: 1024, paused: true)])
}

@Test func offlineDataMovesToAnotherPlace() async throws {
    let f = try Fixture()
    defer { f.clean() }
    try f.picture("a.jpg")
    try f.picture("Sub/b.jpg")
    let sets = f.report().sets
    let entry = try f.store.save(f.index(sets, scanned: Date(timeIntervalSinceReferenceDate: 1000)))
    try f.store.setOptions(.init(edge: 1024, paused: true), for: entry.id)
    _ = await f.store.previews(entry.id)?.fill(sets, root: f.photos)
    let place = f.base.appendingPathComponent("Anderer Ort")
    try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
    let other = OfflineStore.at(place)
    #expect(other.base.lastPathComponent == OfflineStore.folderName && OfflineStore.at(other.base).base.path == other.base.path)
    #expect(other.place.path == place.path && f.store.problem(movingTo: place) == nil)
    #expect(f.store.problem(movingTo: f.base.appendingPathComponent("gibt es nicht")) == .notWritable)

    func content(_ s: OfflineStore) throws -> [String: Data] {
        var all: [String: Data] = [:]
        for p in try FileManager.default.subpathsOfDirectory(atPath: s.base.path) { all[p] = try? Data(contentsOf: s.base.appendingPathComponent(p)) }
        return all
    }
    let before = try content(f.store)
    // Abgebrochen: am neuen Ort bleibt nichts Halbes, der alte ist unverändert
    let cancelled = Task { withUnsafeCurrentTask { $0?.cancel() }; try f.store.copy(to: other) }
    await #expect(throws: CancellationError.self) { try await cancelled.value }
    #expect(try FileManager.default.contentsOfDirectory(atPath: other.base.path) == [] && content(f.store) == before)

    try f.store.copy(to: other)
    #expect(try content(other) == before && content(f.store) == before && before.count >= 9)
    #expect(other.entries().map(\.options) == [.init(edge: 1024, paused: true)])
    // Dort liegt schon ein neuerer Stand: Der bleibt
    let newer = try other.save(f.index(sets, scanned: Date(timeIntervalSinceReferenceDate: 2000)))
    try f.store.copy(to: other)
    #expect(other.entries() == [OfflineStore.Entry(id: newer.id, head: newer.head, options: .init(edge: 1024, paused: true))])
    // Ein gewählter Ort mitten unter Fotos: Die Vorschaubilder tauchen nicht als Fotos auf
    try f.store.copy(to: OfflineStore.at(f.photos))
    #expect(f.report().sets.count == 2)
}

@Test func marksAreCheckedBeforeTheyReachTheDrive() throws {
    let f = try Fixture()
    defer { f.clean() }
    func xmp(_ stem: String, _ stars: Int) throws { try f.write("\(stem).xmp", "<x:xmpmeta><rdf:Description xmp:Rating=\"\(stars)\"/></x:xmpmeta>") }
    for n in ["frei", "anders", "weg", "neu", "gleich", "orig", "kopie", "orig2", "kopie2", "orig3", "kopie3", "zurueck"] { try f.write("\(n).jpg", n) }
    let sets = f.report().sets
    func photo(_ stem: String) throws -> PhotoSet { try #require(sets.first { $0.stem == stem }) }
    var marks: OfflineMarks = [:]
    func mark(_ stem: String, _ stars: Int, original: String? = nil) throws {
        var m = OfflineMark(try photo(stem))
        m.rate(stars)
        if let original { m.settle(relyingOn: try photo(original), root: f.photos) }
        marks["\(stem).jpg"] = m
    }
    try mark("frei", 1); try mark("anders", 1); try mark("weg", 1); try mark("neu", 4); try mark("gleich", 5)
    try mark("kopie", 1, original: "orig")
    // Das Original wird im selben Durchgang aussortiert bzw. fehlt inzwischen
    try mark("kopie2", 1, original: "orig2"); try mark("orig2", 1)
    try mark("kopie3", 1, original: "orig3")
    // Zurückgenommen: nichts zu merken
    var back = OfflineMark(try photo("zurueck"))
    back.rate(1); back.rate(0)
    #expect(back.isEmpty)

    // Speichern und unverändert zurücklesen
    let id = try f.store.save(f.index(sets)).id
    #expect(f.store.marks(id) == [:])
    try f.store.setMarks(marks, for: id)
    #expect(f.store.marks(id) == marks)
    try f.store.save(f.index(sets))
    #expect(f.store.marks(id) == marks)

    // Inzwischen auf dem Laufwerk passiert
    try xmp("anders", 4); try xmp("gleich", 5)
    try FileManager.default.removeItem(at: f.photos.appendingPathComponent("weg.jpg"))
    try FileManager.default.removeItem(at: f.photos.appendingPathComponent("orig3.jpg"))
    try f.write("neu.jpg", "neuer Inhalt")
    let before = try f.snapshot()
    let check = OfflineMarksCheck(marks, sets: f.report().sets, root: f.photos)
    #expect(check.ready.map(\.path) == ["frei.jpg", "gleich.jpg", "kopie.jpg", "orig2.jpg"])
    #expect(check.conflicts.map(\.path) == ["anders.jpg"] && check.conflicts[0].set.rating == 4)
    #expect(check.blocked.map(\.path) == ["kopie2.jpg", "kopie3.jpg"])
    #expect(check.lost == ["neu.jpg", "weg.jpg"])
    #expect(try f.snapshot() == before)

    // Zeitzone verschoben (FAT-Karte): weiter dieselbe Datei
    let file = f.photos.appendingPathComponent("frei.jpg")
    try FileManager.default.setAttributes([.modificationDate: try photo("frei").modified.addingTimeInterval(9 * 3600)], ofItemAtPath: file.path)
    #expect(OfflineMarksCheck(marks, sets: f.report().sets, root: f.photos).ready.map(\.path).contains("frei.jpg"))
    try FileManager.default.setAttributes([.modificationDate: try photo("frei").modified.addingTimeInterval(500)], ofItemAtPath: file.path)
    #expect(OfflineMarksCheck(marks, sets: f.report().sets, root: f.photos).lost.contains("frei.jpg"))

    // Umzug: Auch wenn dort schon ein neuerer Stand liegt, geht keine Markierung verloren
    let other = OfflineStore.at(f.base)
    try other.save(f.index(sets, scanned: Date().addingTimeInterval(1000)))
    try other.setMarks(["dort.jpg": back], for: id)
    try f.store.copy(to: other)
    #expect(other.marks(id) == marks.merging(["dort.jpg": back]) { a, _ in a })

    // Beschädigt ist nicht dasselbe wie leer
    let plist = f.storeDir.appendingPathComponent("\(id)/markierungen.plist")
    try Data("kaputt".utf8).write(to: plist)
    #expect(f.store.marks(id) == nil)
    #expect(throws: (any Error).self) { try f.store.copy(to: other) }
    try f.store.setMarks([:], for: id)
    #expect(!FileManager.default.fileExists(atPath: plist.path))
}

@Test func paceUsesTheLastMinute() {
    var p = Pace()
    let t = Date(timeIntervalSince1970: 0)
    #expect(p.remaining(done: 0, total: 1000, now: t) == nil)
    #expect(p.remaining(done: 10, total: 1000, now: t + 5) == nil)
    // Zuerst schnell, dann 1 Foto je Sekunde
    #expect(p.remaining(done: 100, total: 1000, now: t + 10) == 90)
    for i in 1...120 { _ = p.remaining(done: 100 + i, total: 1000, now: t + 10 + Double(i)) }
    #expect(p.remaining(done: 221, total: 1000, now: t + 131) == 779)
    // Neuer Durchgang fängt von vorn an
    #expect(p.remaining(done: 0, total: 50, now: t + 140) == nil)
}

/// Kurzer Film, gedreht wie vom iPhone im Hochformat
private func makeMovie(_ url: URL, frames: Int = 45, fps: Int32 = 30) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 240])
    input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 240, ty: 0)
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 240])
    writer.add(input)
    #expect(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    for i in 0..<frames {
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_32BGRA, nil, &buffer)
        #expect(adaptor.append(try #require(buffer), withPresentationTime: CMTime(value: Int64(i), timescale: fps)))
    }
    input.markAsFinished()
    await writer.finishWriting()
    #expect(writer.status == .completed)
}

@Test func videoDetailsMatchAVFoundation() async throws {
    let f = try Fixture()
    defer { f.clean() }
    let url = f.photos.appendingPathComponent("IMG_1.mov")
    try await makeMovie(url)
    let own = try #require(VideoDetector.details(url))
    #expect(own.width == 240 && own.height == 320 && own.audioTracks == 0)
    let a = MediaMetadataReader.readVideoDetails(url: url), b = MediaMetadataReader.readWithAVFoundation(url: url)
    #expect(a.dimensions == b.dimensions && a.codec == b.codec && a.audioChannels == b.audioChannels)
    #expect(abs((a.duration ?? 0) - (b.duration ?? 9)) < 0.01 && abs((a.frameRate ?? 0) - (b.frameRate ?? 99)) < 0.1)
    // Kaputte Dateien führen nicht zum Absturz
    let good = try Data(contentsOf: url)
    for cut in stride(from: 0, to: good.count, by: max(good.count / 200, 1)) {
        try good.prefix(cut).write(to: url)
        _ = VideoDetector.details(url)
    }
    let moov = try #require(good.range(of: Data("moov".utf8))).lowerBound
    for i in stride(from: moov, to: good.count, by: 7) {
        var bad = good
        bad[i] ^= 0xff
        try bad.write(to: url)
        _ = VideoDetector.details(url)
    }
}

@Test func picturesComeFirstAndVideoDetailsFollow() async throws {
    let f = try Fixture()
    defer { f.clean() }
    try f.picture("IMG_1.jpg", width: 900, height: 600)
    try f.picture("IMG_2.jpg", width: 900, height: 600)
    try await makeMovie(f.photos.appendingPathComponent("IMG_1.mov"))
    let sets = f.report().sets
    #expect(sets.count == 2)
    let live = try #require(sets.first { $0.stem == "IMG_1" }), key = try #require(PreviewStore.Key(live, root: f.photos))
    #expect(live.companionVideo != nil)
    let previews = try #require(f.store.previews(String(repeating: "c", count: 24)))

    // Angehalten, sobald alle Bilder da sind: das Bild ist da, die Angaben noch nicht
    let stopped = await Task { await previews.fill(sets, root: f.photos, parallel: 1, progress: { p in
        if p.step == .images, p.done == p.total { withUnsafeCurrentTask { $0?.cancel() } }
    }) }.value
    #expect(stopped == .init(made: 1, stop: .cancelled))
    #expect(previews.image(key, edge: 480) != nil && previews.info(key) == nil)

    let written = try #require(previews.imageDate(key))
    #expect(await previews.fill(sets, root: f.photos) == .init(made: 1, known: 1))
    #expect(previews.imageDate(key) == written)
    // Dasselbe wie beim direkten Lesen
    let info = try #require(previews.info(key))
    #expect(info == MediaMetadataReader.read(for: live))
    #expect(info.videoDimensions == "240 × 320" && info.pixelWidth == 900)
    #expect(await previews.fill(sets, root: f.photos) == .init(known: 2))
}

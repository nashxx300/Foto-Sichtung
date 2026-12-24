import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import FotoSichtungCore

private let fm = FileManager.default

/// Dummy-Session in einem Temp-Ordner, wird am Ende samt Umgebung entfernt
private final class Dummy {
    let base: URL
    let session: URL

    init(_ name: String = "Ses-001_Test", _ files: [String: String] = [:]) throws {
        base = SessionCopy.real(fm.temporaryDirectory).appendingPathComponent("GrueneAuswahl-\(UUID().uuidString)")
        session = base.appendingPathComponent(name)
        for a in SessionCopy.areas { try fm.createDirectory(at: session.appendingPathComponent(a), withIntermediateDirectories: true) }
        for (path, text) in files { try write(path, text) }
    }

    deinit { try? fm.removeItem(at: base) }

    func url(_ path: String) -> URL { session.appendingPathComponent(path) }

    func write(_ path: String, _ text: String) throws {
        let u = url(path)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: u)
    }

    /// Echtes kleines JPG mit Aufnahmezeit
    func jpg(_ path: String, _ time: String, gray: CGFloat = 0.5) throws {
        let u = url(path)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: gray, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let d = CGImageDestinationCreateWithURL(u as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(d, ctx.makeImage()!, [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: time]] as CFDictionary)
        #expect(CGImageDestinationFinalize(d))
    }

    /// Alle Dateien unter `root` (Pfad -> Inhalt, Änderungszeit)
    func snapshot(_ root: URL, skip: String? = nil) -> [String: String] {
        var out: [String: String] = [:]
        let en = fm.enumerator(atPath: root.path)
        while let p = en?.nextObject() as? String {
            if let skip, p == skip { en?.skipDescendants(); continue }
            let u = root.appendingPathComponent(p)
            let a = try? fm.attributesOfItem(atPath: u.path)
            let date = (a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let isFile = a?[.type] as? FileAttributeType == .typeRegular
            out[p] = isFile ? "\(date) \((try? Data(contentsOf: u).base64EncodedString()) ?? "?")" : "Ordner"
        }
        return out
    }

    func names(_ root: URL) -> Set<String> { Set(snapshot(root).filter { $0.value != "Ordner" && $0.key != SessionCopy.markerName }.keys) }
    var target: URL { SessionCopy.destination(for: session) }
}

private func xmp(_ label: String? = nil, rating: Int = 3) -> String {
    "<x xmp:Rating=\"\(rating)\"\(label.map { " xmp:Label=\"\($0)\"" } ?? "")/>"
}
/// Begleitdatei eines anderen Programms - ihr Inhalt zählt für die Farbe nicht
private func edit(_ label: String?) -> String { "Einstellungen" + (label.map { " Label = \"\($0)\"" } ?? "") }
private func stems(_ items: [SessionCopyPlan.Item]) -> [String] { items.map(\.set.stem).sorted() }

// MARK: - Farbe

@Test func greenFromXMP() throws {
    let d = try Dummy("S", [
        "Capture/attr.NEF": "1", "Capture/attr.XMP": xmp("Green"),
        "Capture/elem.NEF": "2", "Capture/elem.xmp": "<xmp:Rating>3</xmp:Rating><xmp:Label>Green</xmp:Label>",
        "Capture/none.NEF": "3", "Capture/none.xmp": xmp("None"),
        "Capture/rot.NEF": "4", "Capture/rot.xmp": xmp("Red"),
        // Nur die XMP zählt, nicht der Inhalt anderer Begleitdateien
        "Capture/fremd.NEF": "5", "Capture/fremd.xmp": xmp("None"), "Capture/fremd.NEF.edit": edit("Green"),
        "Capture/ohne.NEF": "6", "Capture/ohne.NEF.edit": edit(nil),
        "Capture/beides.NEF": "7", "Capture/beides.xmp": xmp("Green"), "Capture/beides.NEF.edit": edit("None"),
    ])
    let s = Dictionary(uniqueKeysWithValues: Scanner.scan(root: d.session, recursive: true).map { ($0.stem, $0) })
    #expect(Set(s.values.filter(\.isGreen).map(\.stem)) == ["attr", "elem", "beides"])
    #expect(s["ohne"]?.color == ColorMarks() && s["none"]?.color == ColorMarks(xmp: false))
    #expect(s["attr"]?.rating == 3 && s["elem"]?.rating == 3)

    // Filter und Ergebnis benutzen dasselbe Merkmal
    let filter = SetFilter(types: ["NEF"], greenOnly: true)
    #expect(Set(s.values.filter { filter.matches($0) }.map(\.stem)) == Set(s.values.filter(\.isGreen).map(\.stem)))
    #expect(stems(try SessionCopy.plan(session: d.session).photos) == s.values.filter(\.isGreen).map(\.stem).sorted())
}

// MARK: - _Gruen_Auswahl überspringen

@Test func greenSelectionIsSkippedUnlessChosen() throws {
    let d = try Dummy("S", ["Capture/a.jpg": "1"])
    let inner = "_Gruen_Auswahl/S_Gruen/Capture/a.jpg"
    try d.write(inner, "1")
    #expect(Scanner.scan(root: d.base, recursive: true).count == 1)
    #expect(Scanner.scan(root: d.session, recursive: true).count == 1)
    #expect(Scanner.scan(root: d.url("_Gruen_Auswahl"), recursive: true).count == 1)
    #expect(Scanner.scan(root: d.url("_Gruen_Auswahl/S_Gruen"), recursive: true).count == 1)

    // In _Trash_Sichtung muss man den gespiegelten Trash einer Auswahl sehen, denn delete_one_star.sh erfasst ihn
    let review = d.base.appendingPathComponent("_Trash_Sichtung")
    let mirrored = review.appendingPathComponent("S/_Gruen_Auswahl/S_Gruen/Trash")
    try fm.createDirectory(at: mirrored, withIntermediateDirectories: true)
    try Data("x".utf8).write(to: mirrored.appendingPathComponent("weg.jpg"))
    #expect(Scanner.scan(root: review, recursive: true).map(\.stem) == ["weg"])
    #expect(Scanner.scan(root: review.appendingPathComponent("S"), recursive: true).map(\.stem) == ["weg"])
    #expect(Scanner.scan(root: d.base, recursive: true).map(\.stem) == ["a"])
}

@Test func greenCopiesAreNeverDuplicates() async throws {
    let d = try Dummy("S", ["Capture/a.jpg": "gleich"])
    try d.write("_Gruen_Auswahl/S_Gruen/Capture/a.jpg", "gleich")
    try d.write("_Gruen_Auswahl/S_Gruen_2026-12-08/Capture/a.jpg", "gleich")
    let all = Scanner.scan(root: d.session, recursive: true) + Scanner.scan(root: d.url("_Gruen_Auswahl"), recursive: true)
    #expect(all.count == 3 && DuplicateDetector.findCopies(in: all).isEmpty)

    // Ordnervergleich: Original gegen Auswahl an anderer Stelle
    let copy = d.url("_Gruen_Auswahl/S_Gruen")
    for (left, right, original) in [(d.url("Capture"), copy, FolderComparison.Side.left), (copy, d.url("Capture"), .right)] {
        let c = try await FolderComparison.run(left: left, right: right) { _ in }
        let o = try #require(c.inBoth(original).first), k = try #require(c.inBoth(original.other).first)
        #expect(c.blocker(o.id, original) == "drüben nur in einer grünen Auswahl")
        #expect(c.bulkBlocker(o.id, original) != nil)
        // Die Kopie darf man einzeln aussortieren, aber nie massenhaft
        #expect(c.blocker(k.id, original.other) == nil && c.bulkBlocker(k.id, original.other) != nil)
    }
    // Auch über einen Symlink gewählt
    let link = d.base.appendingPathComponent("Verweis")
    try fm.createSymbolicLink(at: link, withDestinationURL: copy.appendingPathComponent("Capture"))
    let c = try await FolderComparison.run(left: d.url("Capture"), right: link.resolvingSymlinksInPath()) { _ in }
    #expect(c.inBoth(.left).allSatisfy { c.blocker($0.id, .left) != nil })
}

@Test func sessionTrashAndVariantsStayInsideSelection() throws {
    let d = try Dummy("S", ["_Gruen_Auswahl/S_Gruen/Capture/a.jpg": "1", "Variants/a 1.landscape/project.json": "{}"])
    try fm.createDirectory(at: d.url("_Gruen_Auswahl/S_Gruen/Trash"), withIntermediateDirectories: true)
    #expect(Deleter.sessionTrashDir(for: d.url("_Gruen_Auswahl/S_Gruen/Capture")).map { SessionCopy.real($0).path } == d.url("_Gruen_Auswahl/S_Gruen/Trash").path)
    #expect(Deleter.variantsDir(for: d.url("_Gruen_Auswahl/S_Gruen/Capture")) == nil)
    #expect(Deleter.variantsDir(for: d.url("Capture")) != nil)
}

// MARK: - Planen

@Test func planFindsPhotosExportsAndVersions() throws {
    let d = try Dummy("S", [
        "Capture/foto_1.NEF": "raw1", "Capture/foto_1.XMP": xmp("Green"),
        "Capture/foto_1_2.NEF": "raw12", "Capture/foto_1_2.XMP": xmp("None"),   // eigenes Foto, nicht grün
        "Capture/Vögel/vogel.NEF": "v", "Capture/Vögel/vogel.XMP": xmp("Green"),
        "Capture/Bearbeitet JPG/vogel.jpg": "v-jpg",                                   // gleichnamige Version im Nachbarordner
        "Capture/weg.NEF": "w", "Capture/weg.XMP": xmp("Green", rating: 1),
        "Trash/muell.NEF": "m", "Trash/muell.XMP": xmp("Green"),
        "lose.NEF": "l", "lose.XMP": xmp("Green"),
        "Output/Web/foto_1.jpg": "e1", "Output/foto_1 1.jpg": "e2", "Output/foto_1-bearbeitet_rauschfrei.jpg": "e3",
        "Output/foto_1_2.jpg": "gehoert zu foto_1_2", "Output/foto_10.jpg": "fremd",
        "Output/weg.jpg": "w", "Output/allein.jpg": "a", "Output/allein.xmp": xmp("Green"),
        "Output/foto_1 stern.jpg": "x", "Output/foto_1 stern.xmp": xmp(rating: 1),
    ])
    var p = try SessionCopy.plan(session: d.session)
    #expect(stems(p.photos) == ["foto_1", "vogel"])
    #expect(stems(p.versions.filter(\.isExport).map(\.item)) == ["foto_1", "foto_1 1", "foto_1-bearbeitet_rauschfrei"])
    #expect(stems(p.versions.filter { !$0.isExport }.map(\.item)) == ["vogel"])
    // Exporte mit Zusatz im Namen und ohne lesbare Aufnahmezeit sind nur unsicher
    #expect(stems(p.uncertain.map(\.item)) == ["foto_1 1", "foto_1-bearbeitet_rauschfrei"] && stems(p.orphans) == ["allein"])
    #expect(p.rejected.map(\.stem) == ["weg"] && p.outside.map(\.stem) == ["lose"])
    #expect(stems(p.withoutExport) == ["vogel"] && p.blocker == nil && !p.destinationExists)
    #expect(p.exportsToCopy == 1 && p.fileCount == 2 + 2 + 1 + 1)
    #expect(p.bytes == p.files.reduce(0) { $0 + (FileIdentity.size($1.source) ?? 0) })

    // Abwahl nimmt die Exporte mit, Waisen nur auf Wunsch
    let foto = try #require(p.photos.first { $0.set.stem == "foto_1" }).id
    p.setSelected(false, foto)
    #expect(p.exportsToCopy == 0 && p.fileCount == 3)
    #expect(p.versions(of: foto).count == 3 && p.versions(of: foto).allSatisfy { !p.isSelected($0) })
    p.setSelected(true, p.orphans[0].id)
    #expect(p.fileCount == 5 && p.exportsToCopy == 1)
    for i in p.photos { p.setSelected(false, i.id) }
    p.setSelected(false, p.orphans[0].id)
    #expect(p.blocker == "Es ist kein Foto ausgewählt.")
}

@Test func captureTimeDecides() throws {
    let d = try Dummy("S")
    let t1 = "2026:08:04 10:00:00", t2 = "2026:08:04 11:00:00"
    try d.jpg("Capture/A/img.jpg", t1); try d.write("Capture/A/img.xmp", xmp("Green"))
    try d.jpg("Capture/B/img.jpg", t2)                         // anderes Foto, gleicher Kameraname
    try d.jpg("Output/img.jpg", t1, gray: 0.1)                 // sicher
    try d.jpg("Output/Web/img.jpg", t2, gray: 0.2)             // gehört zu B, für A also nur unsicher
    try d.jpg("Output/img-fremd.jpg", "2020:01:01 00:00:00")   // Name passt, Zeit nicht
    try d.jpg("Capture/A/img-bearbeitet.jpg", t1, gray: 0.3)          // Version, belegt durch die Zeit
    try d.jpg("Output/img-bearbeitet.jpg", t1, gray: 0.4)             // Export der Version
    try d.write("Capture/A/img-ohnezeit.tif", "x")             // ähnlicher Name ohne Beleg
    var p = try SessionCopy.plan(session: d.session)
    func paths(_ v: [SessionCopyPlan.Version]) -> [String] { v.map { $0.item.set.primary.path.replacingOccurrences(of: d.session.path + "/", with: "") }.sorted() }
    #expect(stems(p.photos) == ["img"])
    #expect(paths(p.versions.filter { !$0.isUncertain }) == ["Capture/A/img-bearbeitet.jpg", "Output/img-bearbeitet.jpg", "Output/img.jpg"])
    #expect(paths(p.uncertain) == ["Capture/A/img-ohnezeit.tif", "Capture/B/img.jpg", "Output/Web/img.jpg", "Output/img-fremd.jpg"])
    #expect(p.fileCount == 5)
    let u = try #require(p.uncertain.first { $0.isExport })
    p.setSelected(true, u.id)
    #expect(p.isSelected(u) && p.fileCount == 6)
    p.setSelected(false, p.photos[0].id)
    #expect(!p.isSelected(u) && p.fileCount == 0)
}

@Test func sessionAndDestinationProblems() throws {
    let d = try Dummy("S", ["Capture/a.NEF": "1", "Capture/a.xmp": xmp("Green")])
    #expect(SessionCopy.sessionRoot(for: d.session)?.path == d.session.path)
    #expect(SessionCopy.sessionRoot(for: d.url("Output/Web"))?.path == d.session.path)
    #expect(SessionCopy.sessionRoot(for: d.base) == nil)
    #expect(SessionCopy.problem(session: d.session) == nil && SessionCopy.problem(session: d.base) != nil)
    #expect(d.target.path == d.url("_Gruen_Auswahl/S_Gruen").path)

    func bad(_ u: URL) -> Bool { SessionCopy.problem(destination: u, session: d.session) != nil }
    func dest(_ folder: URL) -> URL { SessionCopy.destination(for: d.session, in: folder) }
    let other = d.base.appendingPathComponent("Andere"), usb = d.base.appendingPathComponent("USB")
    for u in [other.appendingPathComponent("Output/x"), other.appendingPathComponent("Capture"), usb,
              d.base.appendingPathComponent("F.photoslibrary/originals"), d.base.appendingPathComponent("#recycle"),
              d.base.appendingPathComponent("_Trash_Sichtung")] {
        try fm.createDirectory(at: u, withIntermediateDirectories: true)
    }
    #expect(!bad(d.target) && !bad(dest(usb)))
    #expect(dest(usb).path == usb.appendingPathComponent("_Gruen_Auswahl/S_Gruen").path)
    #expect(dest(d.url("_Gruen_Auswahl/S_Gruen/Capture")).path == d.target.path)
    for u in [d.url("Capture"), d.url("Output"), other.appendingPathComponent("Output/x"), d.base.appendingPathComponent("F.photoslibrary/originals"),
              d.base.appendingPathComponent("#recycle"), d.base.appendingPathComponent("_Trash_Sichtung"), usb.appendingPathComponent("gibtsnicht")] {
        #expect(bad(dest(u)), "\(u.path)")
    }
    #expect(bad(d.session) && bad(d.base) && bad(d.url("Kopie")) && bad(usb.appendingPathComponent("S_Gruen")))
    // Symlink als Auswahlordner
    let l = d.base.appendingPathComponent("L"); try fm.createDirectory(at: l, withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: l.appendingPathComponent("_Gruen_Auswahl"), withDestinationURL: usb)
    #expect(bad(dest(l)))
    // Aus einer Auswahl keine weitere Auswahl, aus _Trash_Sichtung auch nicht
    _ = try SessionCopy.execute(try SessionCopy.plan(session: d.session))
    #expect(SessionCopy.problem(session: d.target) == "Das ist schon eine grüne Auswahl.")
    #expect(throws: ToolError.self) { try SessionCopy.plan(session: d.base) }
}

// MARK: - Kopieren

@Test func copyCreatesCompleteSessionAndKeepsOriginal() throws {
    let d = try Dummy("S", [
        "Capture/a.NEF": "raw", "Capture/a.XMP": xmp("Green"), "Capture/a.NEF.edit": edit("Green"), "Capture/a.einst": "einst",
        "Capture/nein.NEF": "x", "Capture/nein.XMP": xmp("None"), "Capture/nein.NEF.edit": edit("Green"),
        "Output/JPEG Full Size/a.jpg": "jpg",
    ])
    let old = Date(timeIntervalSince1970: 1_700_000_000)
    try fm.setAttributes([.modificationDate: old], ofItemAtPath: d.url("Capture/a.NEF").path)
    try fm.setAttributes([.immutable: true], ofItemAtPath: d.url("Capture/a.NEF").path)   // im Finder geschützt
    defer { try? fm.setAttributes([.immutable: false], ofItemAtPath: d.url("Capture/a.NEF").path) }
    #expect(setxattr(d.url("Capture/a.NEF").path, "test.finder", "x", 1, 0, XATTR_NOFOLLOW) != 0)
    #expect(setxattr(d.url("Output/JPEG Full Size/a.jpg").path, "test.finder", "x", 1, 0, 0) == 0)
    let before = d.snapshot(d.session)
    let p = try SessionCopy.plan(session: d.session)
    #expect(d.snapshot(d.session) == before)   // Planen schreibt nichts
    final class Log: @unchecked Sendable { var last = 0.0; var rising = true }
    let log = Log()
    let r = try SessionCopy.execute(p) { if let f = $0.fraction { log.rising = log.rising && f >= log.last; log.last = f } }
    #expect(log.rising && log.last == 1)
    #expect(r.destination.path == d.target.path && r.photoCount == 1 && r.fileCount == 5)
    #expect(d.names(d.target) == ["Capture/a.NEF", "Capture/a.XMP", "Capture/a.NEF.edit", "Capture/a.einst", "Output/JPEG Full Size/a.jpg"])
    for a in SessionCopy.areas { #expect(fm.fileExists(atPath: d.target.appendingPathComponent(a).path)) }
    #expect(d.snapshot(d.session, skip: "_Gruen_Auswahl") == before)
    #expect(try fm.attributesOfItem(atPath: d.target.appendingPathComponent("Capture/a.NEF").path)[.modificationDate] as? Date == old)
    #expect(getxattr(d.target.appendingPathComponent("Output/JPEG Full Size/a.jpg").path, "test.finder", nil, 0, 0, 0) == 1)
    #expect(try fm.contentsOfDirectory(atPath: d.url("_Gruen_Auswahl").path) == ["S_Gruen"])   // kein Zwischenordner übrig

    // Zweiter Lauf: nichts Neues, und die Auswahl kopiert sich nicht selbst
    let again = try SessionCopy.plan(session: d.session)
    #expect(again.photos.count == 1 && again.photos[0].status == .present && again.destinationExists)
    #expect(again.blocker == "Es gibt nichts Neues zu kopieren." && again.noLongerGreen.isEmpty)
    #expect(throws: ToolError.self) { try SessionCopy.execute(again) }
}

@Test func symlinksAreNeverCopied() throws {
    let d = try Dummy("S", ["Capture/a.NEF": "1", "Capture/a.xmp": xmp("Green")])
    let outside = d.base.appendingPathComponent("Fremd"); try fm.createDirectory(at: outside.appendingPathComponent("Settings1"), withIntermediateDirectories: true)
    try Data("geheim".utf8).write(to: outside.appendingPathComponent("b.NEF"))
    try Data("geheim".utf8).write(to: outside.appendingPathComponent("Settings1/c.jpg"))
    try Data(xmp("Green").utf8).write(to: outside.appendingPathComponent("Settings1/c.xmp"))
    try fm.createSymbolicLink(at: d.url("Capture/a.NEF.edit"), withDestinationURL: outside.appendingPathComponent("b.NEF"))
    try fm.createSymbolicLink(at: d.url("Capture/b.NEF"), withDestinationURL: outside.appendingPathComponent("b.NEF"))
    try d.write("Capture/b.xmp", xmp("Green"))
    try fm.createSymbolicLink(at: d.url("Capture/Extern"), withDestinationURL: outside)
    let p = try SessionCopy.plan(session: d.session)
    #expect(stems(p.photos) == ["a"])
    _ = try SessionCopy.execute(p)
    #expect(d.names(d.target) == ["Capture/a.NEF", "Capture/a.xmp"])

    // Nach der Vorschau gegen einen Symlink getauscht
    let e = try Dummy("S", ["Capture/a.NEF": "1", "Capture/a.xmp": xmp("Green")])
    let q = try SessionCopy.plan(session: e.session)
    try fm.removeItem(at: e.url("Capture/a.NEF"))
    try fm.createSymbolicLink(at: e.url("Capture/a.NEF"), withDestinationURL: outside.appendingPathComponent("b.NEF"))
    #expect(throws: ToolError.self) { try SessionCopy.execute(q) }
    #expect(!fm.fileExists(atPath: e.url("_Gruen_Auswahl").path))
}

@Test func cancelAndErrorsLeaveNothingBehind() async throws {
    var files: [String: String] = [:]
    for i in 1...30 { files["Capture/f\(i).NEF"] = "raw\(i)"; files["Capture/f\(i).xmp"] = xmp("Green") }
    let d = try Dummy("S", files)
    let before = d.snapshot(d.base)
    let p = try SessionCopy.plan(session: d.session)

    // Mitten im Kopieren abbrechen
    final class Box: @unchecked Sendable { var task: Task<SessionCopyResult, Error>?; var count = 0 }
    let box = Box(), gate = DispatchSemaphore(value: 0)
    func waitForStart() { gate.wait() }
    box.task = Task.detached {
        waitForStart()
        return try SessionCopy.execute(p) { _ in box.count += 1; if box.count == 20 { box.task?.cancel() } }
    }
    gate.signal()
    await #expect(throws: CancellationError.self) { try await box.task!.value }
    #expect(box.count == 20 && d.snapshot(d.base) == before)

    // Original während des Kopierens geändert
    final class Once: @unchecked Sendable { var done = false }
    let once = Once(), victim = d.url("Capture/f30.NEF")
    #expect(throws: ToolError.self) {
        try SessionCopy.execute(p) { _ in if !once.done { once.done = true; try? Data("anders!".utf8).write(to: victim) } }
    }
    #expect(!fm.fileExists(atPath: d.url("_Gruen_Auswahl").path))
    #expect(throws: ToolError.self) { try SessionCopy.execute(p) }   // Vorschau ist veraltet
}

@Test func neverOverwritesWhenDestinationAppears() throws {
    let d = try Dummy("S", ["Capture/a.NEF": "1", "Capture/a.xmp": xmp("Green")])
    let p = try SessionCopy.plan(session: d.session)
    #expect(throws: ToolError.self) {
        try SessionCopy.execute(p, progress: { _ in }, beforePlacing: { try d.write("_Gruen_Auswahl/S_Gruen/Capture/a.NEF", "fremd") })
    }
    #expect(d.names(d.target) == ["Capture/a.NEF"])
    #expect(try String(contentsOf: d.target.appendingPathComponent("Capture/a.NEF"), encoding: .utf8) == "fremd")

    // Beim Ergänzen: kommt eine Datei dazwischen, wird alles zurückgenommen
    let e = try Dummy("S", ["Capture/a.NEF": "1", "Capture/a.xmp": xmp("Green")])
    _ = try SessionCopy.execute(try SessionCopy.plan(session: e.session))
    try e.write("Capture/Neu/b.NEF", "2"); try e.write("Capture/Neu/b.xmp", xmp("Green"))
    try e.write("Selects/c.NEF", "3"); try e.write("Selects/c.xmp", xmp("Green"))
    let q = try SessionCopy.plan(session: e.session)
    #expect(stems(q.photosToCopy) == ["b", "c"])
    let before = e.names(e.target)
    #expect(throws: ToolError.self) {
        try SessionCopy.execute(q, progress: { _ in }, beforePlacing: { try e.write("_Gruen_Auswahl/S_Gruen/Selects/c.xmp", "fremd") })
    }
    #expect(e.names(e.target) == before.union(["Selects/c.xmp"]))
    #expect(!fm.fileExists(atPath: e.target.appendingPathComponent("Capture/Neu").path))
}

@Test func supplementKeepsWorkInCopy() throws {
    var files: [String: String] = [:]
    for n in ["bleibt", "kopie", "original", "bearb", "sidecar", "entgruent"] { files["Capture/\(n).NEF"] = "raw-\(n)"; files["Capture/\(n).xmp"] = xmp("Green") }
    let d = try Dummy("S", files)
    _ = try SessionCopy.execute(try SessionCopy.plan(session: d.session))
    func inCopy(_ p: String) -> URL { d.target.appendingPathComponent(p) }
    // In der Kopie bewertet: gleiche Größe und gleiches Datum (exiftool -P)
    let date = try #require(try fm.attributesOfItem(atPath: inCopy("Capture/kopie.xmp").path)[.modificationDate] as? Date)
    try Data(xmp("Green", rating: 5).utf8).write(to: inCopy("Capture/kopie.xmp"))
    try fm.setAttributes([.modificationDate: date], ofItemAtPath: inCopy("Capture/kopie.xmp").path)
    try Data("edit".utf8).write(to: inCopy("Capture/bearb.NEF.edit"))                 // nur in der Kopie bearbeitet ...
    try d.write("Capture/bearb.einst", "einst")                                          // ... und im Original kam etwas dazu
    try d.write("Capture/original.xmp", xmp("Green", rating: 4))                    // im Original weiterbearbeitet
    try d.write("Capture/original.NEF.edit", edit("Green"))
    try d.write("Capture/sidecar.NEF.edit", edit("Green"))                            // Original ergänzt, Kopie unberührt
    try d.write("Capture/entgruent.xmp", xmp("None"))
    try d.write("Capture/neu.NEF", "raw-neu"); try d.write("Capture/neu.xmp", xmp("Green"))
    try d.write("Output/bleibt.jpg", "export")
    let copyBefore = d.snapshot(d.target)

    let p = try SessionCopy.plan(session: d.session)
    let status = Dictionary(uniqueKeysWithValues: p.photos.map { ($0.set.stem, $0.status) })
    #expect(status["bleibt"] == .present && status["neu"] == .new && status["sidecar"] == .incomplete)
    #expect(status["kopie"] == .changed(["kopie.xmp"]) && status["original"] == .changed(["original.xmp"]))
    #expect(status["bearb"] == .changed(["bearb.NEF.edit"]))
    #expect(stems(p.changed) == ["bearb", "kopie", "original"])
    #expect(p.noLongerGreen.map(\.stem) == ["entgruent"])
    #expect(stems(p.photosToCopy) == ["neu", "sidecar"] && p.exportsToCopy == 1)
    _ = try SessionCopy.execute(p)
    let after = d.snapshot(d.target)
    #expect(Set(after.keys).subtracting(copyBefore.keys) == ["Capture/neu.NEF", "Capture/neu.xmp", "Capture/sidecar.NEF.edit", "Output/bleibt.jpg"])
    for (k, v) in copyBefore { #expect(after[k] == v, "\(k)") }

    // Zweite Auswahl mit Datum nimmt den neuen Stand
    let day = Date(timeIntervalSince1970: 1_796_731_200)
    let dated = SessionCopy.destination(for: d.session, date: day)
    #expect(dated.lastPathComponent.hasPrefix("S_Gruen_2026-12-0"))
    let q = try SessionCopy.plan(session: d.session, destination: dated)
    #expect(q.photos.allSatisfy { $0.status == .new } && q.photos.count == 6)
    _ = try SessionCopy.execute(q)
    #expect(try Data(contentsOf: dated.appendingPathComponent("Capture/original.xmp")) == Data(contentsOf: d.url("Capture/original.xmp")))
    #expect(SessionCopy.destination(for: d.session, date: day).lastPathComponent == dated.lastPathComponent + "_2")
}

@Test func sameNamedSessionsNeverMix() throws {
    let d = try Dummy("S", ["Capture/a.NEF": "1", "Capture/a.xmp": xmp("Green")])
    let e = try Dummy("S", ["Capture/b.NEF": "2", "Capture/b.xmp": xmp("Green")])
    let usb = d.base.appendingPathComponent("USB"); try fm.createDirectory(at: usb, withIntermediateDirectories: true)
    let target = SessionCopy.destination(for: d.session, in: usb)
    _ = try SessionCopy.execute(try SessionCopy.plan(session: d.session, destination: target))
    #expect(try SessionCopy.plan(session: d.session, destination: target).photos[0].status == .present)
    #expect(throws: ToolError.self) { try SessionCopy.plan(session: e.session, destination: SessionCopy.destination(for: e.session, in: usb)) }
}

// MARK: - Nachbesserungen

@Test func similarExportWithoutTimeIsUncertain() throws {
    let d = try Dummy("S")
    let t = "2026:08:04 10:00:00"
    try d.jpg("Capture/img.jpg", t); try d.write("Capture/img.xmp", xmp("Green"))
    try d.write("Output/img-ohnezeit.jpg", "kein Bild")      // Zusatz im Namen, keine lesbare Aufnahmezeit
    try d.write("Output/IMG.jpg", "kein Bild")               // gleicher Name (nur Schreibweise): sicher
    try d.jpg("Output/img-zeit.jpg", t, gray: 0.2)           // Zusatz, aber gleiche Aufnahmezeit: sicher
    let p = try SessionCopy.plan(session: d.session)
    func names(_ v: [SessionCopyPlan.Version]) -> [String] { v.map { $0.item.set.primary.lastPathComponent }.sorted() }
    #expect(names(p.uncertain) == ["img-ohnezeit.jpg"])
    #expect(names(p.versions.filter { !$0.isUncertain }) == ["IMG.jpg", "img-zeit.jpg"])
}

@Test func exportMatchingIgnoresCase() throws {
    let d = try Dummy("S", ["Capture/foto_0231.NEF": "raw", "Capture/foto_0231.xmp": xmp("Green"), "Output/FOTO_0231.jpg": "e"])
    let p = try SessionCopy.plan(session: d.session)
    #expect(p.orphans.isEmpty && p.versions.count == 1 && !p.versions[0].isUncertain && p.versions[0].isExport)
    #expect(p.versions[0].owners == p.photos.map(\.id))
}

@Test func replanKeepsOnlyUserChoices() throws {
    let d = try Dummy("S")
    let t = "2026:08:04 10:00:00"
    try d.jpg("Capture/a.jpg", t); try d.write("Capture/a.xmp", xmp("Green"))
    try d.jpg("Capture/b.jpg", "2026:08:04 11:00:00"); try d.write("Capture/b.xmp", xmp("Green"))
    try d.write("Output/a-fremd.jpg", "x")                   // unsicher: nicht vorausgewählt
    var old = try SessionCopy.plan(session: d.session)
    let b = try #require(old.photos.first { $0.set.stem == "b" }).id
    let unsure = try #require(old.uncertain.first).id
    #expect(old.choices.isEmpty && !old.isSelected(unsure))
    old.setSelected(false, b)
    #expect(old.choices == [b: false])
    // Neu planen: nur die echte Abwahl wird übernommen, die Vorgabe „unsicher = aus“ bleibt Vorgabe
    var new = try SessionCopy.plan(session: d.session)
    for (id, on) in old.choices { new.setSelected(on, id) }
    #expect(!new.isSelected(b) && !new.isSelected(unsure) && new.choices == [b: false])
    // Hat der Nutzer die unsichere Version selbst angehakt, bleibt das so
    old.setSelected(true, unsure)
    var again = try SessionCopy.plan(session: d.session)
    for (id, on) in old.choices { again.setSelected(on, id) }
    #expect(again.isSelected(unsure))
}

@Test func changedCompanionFilesAbortBeforeCopying() throws {
    let d = try Dummy("S", ["Capture/a.NEF": "raw", "Capture/a.xmp": xmp("Green"), "Capture/a.NEF.edit": edit("Green")])
    // Neue Begleitdatei nach der Vorschau
    let p = try SessionCopy.plan(session: d.session)
    try d.write("Capture/a.einst", "neu")
    let before = d.snapshot(d.session)
    #expect(throws: ToolError.self) { try SessionCopy.execute(p) }
    #expect(d.snapshot(d.session) == before && !fm.fileExists(atPath: d.target.path))
    // Geänderte Begleitdatei nach der Vorschau
    let q = try SessionCopy.plan(session: d.session)
    try d.write("Capture/a.NEF.edit", edit("Green") + "\n// mehr")
    #expect(throws: ToolError.self) { try SessionCopy.execute(q) }
    #expect(!fm.fileExists(atPath: d.target.path))
    // Frischer Plan geht
    _ = try SessionCopy.execute(try SessionCopy.plan(session: d.session))
    #expect(d.names(d.target).contains("Capture/a.einst"))
}

@Test func aclIsRemovedOnlyFromCopy() throws {
    let d = try Dummy("S", ["Capture/a.NEF": "raw", "Capture/a.xmp": xmp("Green")])
    let src = d.url("Capture/a.NEF")
    func chmod(_ args: [String]) throws {
        let pr = Process()
        pr.executableURL = URL(fileURLWithPath: "/bin/chmod")
        pr.arguments = args
        try pr.run(); pr.waitUntilExit()
        #expect(pr.terminationStatus == 0)
    }
    func hasACL(_ u: URL) -> Bool {
        guard let a = acl_get_file(u.path, ACL_TYPE_EXTENDED) else { return false }
        acl_free(UnsafeMutableRawPointer(a))
        return true
    }
    try chmod(["+a", "everyone deny delete", src.path])
    defer { try? chmod(["-N", src.path]) }   // damit der Temp-Ordner wieder entfernt werden kann
    #expect(hasACL(src))
    _ = try SessionCopy.execute(try SessionCopy.plan(session: d.session))
    #expect(hasACL(src))                                              // Original unberührt
    #expect(!hasACL(d.target.appendingPathComponent("Capture/a.NEF")))
    // Ergänzen klappt und die Kopie lässt sich aufräumen
    try d.write("Capture/a.NEF.edit", edit("Green"))
    _ = try SessionCopy.execute(try SessionCopy.plan(session: d.session))
    #expect(d.names(d.target).contains("Capture/a.NEF.edit"))
    try fm.removeItem(at: d.target)
}

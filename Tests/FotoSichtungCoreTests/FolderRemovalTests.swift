import Foundation
import Testing
@testable import FotoSichtungCore

/// Dummy-Ordner im Temp-Verzeichnis; `files` = relativer Pfad -> Inhalt. Gelöscht wird nur in einen Ersatz-Papierkorb darin.
private struct Dummy {
    let base: URL
    var left: URL { base.appendingPathComponent("Kopien") }
    var right: URL { base.appendingPathComponent("Session") }
    var trash: URL { base.appendingPathComponent(Deleter.networkTrashName) }

    init(_ files: [String: String]) throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("GanzerOrdner-\(UUID().uuidString)")
        for (path, text) in files { try add(path, text) }
    }

    func add(_ path: String, _ text: String) throws {
        let u = base.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: u)
    }

    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: base.appendingPathComponent(path).path) }
    func compare() async throws -> FolderComparison { try await FolderComparison.run(left: left, right: right) { _ in } }
    func remove() { try? FileManager.default.removeItem(at: base) }

    /// Plan, der nie den echten Papierkorb anfasst
    func plan(_ sets: [PhotoSet]) -> DeletePlan {
        var plan = Deleter.plan(folder: left, sets: sets)
        plan.folderTrash = trash
        for s in sets { plan.networkTrash[s.id] = trash }
        return plan
    }
}

@Test func folderRemovalMovesWholeFolder() async throws {
    let d = try Dummy(["Kopien/DSC_1.NEF": "eins", "Kopien/tief/DSC_2.NEF": "zwei!", "Kopien/tief/DSC_2.xmp": "<x/>",
                       "Kopien/.DS_Store": "x", "Kopien/tief/@eaDir/DSC_2.NEF/thumb.jpg": "t",
                       "Session/Capture/Neu_1.NEF": "eins", "Session/Capture/Neu_2.NEF": "zwei!"])
    defer { d.remove() }
    let c = try await d.compare()
    #expect(c.isContained(.left) && c.removalBlockers(.left, onDisk: true).isEmpty)
    let plan = d.plan(c.all(.left))
    #expect(plan.removesFolder)
    let r = Deleter.execute(plan)
    #expect(r.errors.isEmpty && r.done.count == 2 && r.removedFolder?.path == d.left.path)
    #expect(!d.exists("Kopien"))
    #expect(d.exists("\(Deleter.networkTrashName)/Kopien/tief/DSC_2.xmp"))
    #expect(d.exists("Session/Capture/Neu_1.NEF") && d.exists("Session/Capture/Neu_2.NEF"))
}

@Test func folderRemovalKeepsFolderWithOtherFiles() async throws {
    let d = try Dummy(["Kopien/a.jpg": "eins", "Kopien/Rechnung.pdf": "wichtig", "Kopien/.geheim": "x", "Session/b.jpg": "eins"])
    defer { d.remove() }
    let plan = d.plan(try await d.compare().all(.left))
    #expect(plan.folderLeftovers.map(\.lastPathComponent) == [".geheim", "Rechnung.pdf"] && !plan.removesFolder)
    let r = Deleter.execute(plan)
    #expect(r.done.count == 1 && r.removedFolder == nil)
    #expect(d.exists("Kopien/Rechnung.pdf") && !d.exists("Kopien/a.jpg"))
}

@Test func folderRemovalStopsWhenSomethingChanged() async throws {
    let d = try Dummy(["Kopien/a.jpg": "eins", "Session/b.jpg": "eins"])
    defer { d.remove() }
    let plan = d.plan(try await d.compare().all(.left))
    try d.add("Kopien/neu.jpg", "gerade dazugekommen")
    let r = Deleter.execute(plan)
    #expect(r.done.isEmpty && r.errors.count == 1 && r.removedFolder == nil)
    #expect(d.exists("Kopien/a.jpg") && d.exists("Kopien/neu.jpg"))
}

@Test func folderRemovalNeedsSafeCounterparts() async throws {
    // Eines fehlt drüben
    let d = try Dummy(["Kopien/a.jpg": "eins", "Kopien/b.jpg": "nur hier", "Session/a.jpg": "eins"])
    defer { d.remove() }
    #expect(try await d.compare().removalBlockers(.left).values.reduce(0, +) == 1)
    // Drüben schon aussortiert, bzw. nur im Trash
    let e = try Dummy(["Kopien/a.jpg": "eins", "Kopien/b.jpg": "zwei!", "Session/a.jpg": "eins", "Session/Trash/b.jpg": "zwei!",
                       "Session/a.xmp": #"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:Description xmp:Rating="1"/></x:xmpmeta>"#])
    defer { e.remove() }
    #expect(try await e.compare().removalBlockers(.left).values.reduce(0, +) == 2)
    // Drüben seit dem Vergleich gelöscht
    let g = try Dummy(["Kopien/a.jpg": "eins", "Session/a.jpg": "eins"])
    defer { g.remove() }
    let c = try await g.compare()
    try FileManager.default.removeItem(at: g.base.appendingPathComponent("Session/a.jpg"))
    #expect(c.removalBlockers(.left).isEmpty && !c.removalBlockers(.left, onDisk: true).isEmpty)
}

@Test func folderRemovalSeesTrashPhotosAndLinks() async throws {
    // Fotos in einem Trash darin werden nicht verglichen - dann darf der Ordner nicht als Ganzes weg
    let d = try Dummy(["Kopien/a.jpg": "eins", "Kopien/Trash/x.jpg": "nie verglichen", "Session/a.jpg": "eins"])
    defer { d.remove() }
    try FileManager.default.createSymbolicLink(at: d.left.appendingPathComponent("Verweis"), withDestinationURL: d.right)
    #expect(d.plan(try await d.compare().all(.left)).folderLeftovers.map(\.lastPathComponent) == ["x.jpg", "Verweis"])
}

@Test func folderRemovalProtectedPlaces() throws {
    let d = try Dummy(["Bilder/Urlaub/a.jpg": "x", "Bilder/S/Capture/a.jpg": "x"])
    defer { d.remove() }
    let places = [d.base.appendingPathComponent("Bilder")]
    #expect(FolderRemoval.problem(d.base.appendingPathComponent("Bilder/Urlaub"), protected: places) == nil)
    #expect(FolderRemoval.problem(d.base.appendingPathComponent("bilder"), protected: places) != nil)
    #expect(FolderRemoval.problem(d.base, protected: places) != nil)
    #expect(FolderRemoval.problem(d.base.appendingPathComponent("Bilder/S/Capture"), protected: places) != nil)
    #expect(FolderRemoval.problem(URL(fileURLWithPath: "/"), protected: []) != nil)
    #expect(FolderRemoval.problem(URL(fileURLWithPath: "/Volumes"), protected: []) != nil)
    let link = d.base.appendingPathComponent("Link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: d.base.appendingPathComponent("Bilder/Urlaub"))
    #expect(FolderRemoval.problem(link, protected: []) != nil)
}

@Test func folderRemovalCounterpart() {
    func u(_ p: String) -> URL { URL(fileURLWithPath: p) }
    let folder = u("/P/Kopien")
    #expect(FolderRemoval.counterpart(of: folder, originals: [u("/P/S/Capture/1.NEF"), u("/P/S/Capture/2.NEF")])?.path == "/P/S/Capture")
    #expect(FolderRemoval.counterpart(of: folder, originals: [u("/P/S/Capture/1.NEF"), u("/P/S/Output/2.jpg")])?.path == "/P/S")
    // Gemeinsam wäre nur /P, und darin liegt der Ordner selbst
    #expect(FolderRemoval.counterpart(of: folder, originals: [u("/P/A/1.jpg"), u("/P/B/2.jpg"), u("/P/B/3.jpg")])?.path == "/P/B")
    #expect(FolderRemoval.counterpart(of: folder, originals: [u("/P/Kopien/1.jpg")]) == nil)
    #expect(FolderRemoval.counterpart(of: folder, originals: [u("/P/1.jpg")]) == nil)
}

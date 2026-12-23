import Foundation
import Testing
@testable import FotoSichtungCore

@Test func folderTreeCollapsesAndCounts() {
    let t = FolderTree(root: "/A", counts: ["/A": 5, "/A/S1/Capture": 10, "/A/S1/Output/Web": 3, "/A/S2/Capture": 7, "/A/2024/S3/Capture": 1,
                                            "/A/2024/S3/Capture/Tag 1": 2, "/AB/fremd": 9])
    func text(_ r: FolderTree.Row) -> String { String(repeating: ">", count: r.depth) + r.node.parts.joined(separator: "/") + " \(r.node.count)" }
    #expect(t.rows { _ in false }.map(text) == ["2024/S3/Capture 3", "S1 13", "S2/Capture 7"])
    #expect(t.rows { _ in true }.map(text) == ["2024/S3/Capture 3", ">Tag 1 2", "S1 13", ">Capture 10", ">Output/Web 3", "S2/Capture 7"])
    #expect(t.nodes[1].id == "/A/S1" && t.nodes[1].own == 0 && t.nodes[2].id == "/A/S2/Capture" && t.nodes[0].own == 1)
    #expect(FolderTree(root: "/", counts: ["/x": 1]).nodes.map(\.id) == ["/x"])
}

@Test func folderValuesAddUpToParents() {
    let sums = FolderTree.withParents([("/A", 5), ("/A/S1/Capture", 10), ("/A/S1/Output", 3), ("/A/S2", 7)] as [(String, Int64)])
    #expect(sums == ["/A": 25, "/A/S1": 13, "/A/S1/Capture": 10, "/A/S1/Output": 3, "/A/S2": 7])
}

@Test func shotDataStoreRoundTrip() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Merken-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = BurstSeries.Store(dir.appendingPathComponent("x/aufnahmedaten.plist"))
    #expect(store.load().isEmpty)
    let date = Date(timeIntervalSinceReferenceDate: 812_345_678.123_456)
    let a = ["/a": BurstSeries.Entry(size: 3, modified: date, info: ShotInfo(time: 1.25, hasFraction: true, camera: "Z8", exposure: 0.01))]
    store.save(a, known: [:])
    store.save(["/b": BurstSeries.Entry(size: 4, modified: date, info: nil)], known: store.load())
    let back = store.load()
    // Das Datum muss exakt zurückkommen, sonst würde jedes Foto neu gelesen
    #expect(back.count == 2 && back["/a"]?.modified == date && back["/a"]?.info == a["/a"]?.info && back["/b"]?.info == nil)
    try Data("kaputt".utf8).write(to: dir.appendingPathComponent("x/aufnahmedaten.plist"))
    #expect(store.load().isEmpty)
}

@Test func groupsCountOncePerFolder() {
    // Original in S1, Kopie in S2 · beide in S1/Capture · drei Exemplare
    let n = FolderTree.groupsPerFolder([["/A/S1/Capture", "/A/S2/Capture"], ["/A/S1/Capture"], ["/A/S1/Capture", "/A/S1/Output", "/A"], []])
    #expect(n == ["/A": 3, "/A/S1": 3, "/A/S1/Capture": 3, "/A/S1/Output": 1, "/A/S2": 1, "/A/S2/Capture": 1])
}

@Test func folderLabelsTellCopiesApart() {
    func names(_ dirs: String...) -> [String] { let t = FolderLabel.texts(for: dirs); return dirs.map { t[$0] ?? "?" } }
    #expect(names("/Volumes/SSD/Fotos/2025/Urlaub/Capture", "/Volumes/SSD/Fotos/Urlaub/Capture") == ["2025 / Urlaub / Capture", "Fotos / Urlaub / Capture"])
    #expect(names("/Volumes/SSD/A/Capture", "/Volumes/SSD/B/Capture") == ["A / Capture", "B / Capture"])
    // Beide im selben Ordner, ganz oben, und ein Pfad als Ende des anderen
    #expect(names("/Volumes/SSD/A/Capture", "/Volumes/SSD/A/Capture") == ["A / Capture", "A / Capture"])
    #expect(names("/Volumes/SSD", "/") == ["SSD", ""] && names("/Volumes/X/Y", "/Volumes/Z/X/Y") == ["X / Y", "Z / X / Y"])
    // Weit oben verschieden: gekürzt, aber nur, solange es eindeutig bleibt
    #expect(names("/V/1/S/a/b/c", "/V/2/S/a/b/c") == ["1 / … / b / c", "2 / … / b / c"])
    #expect(Set(names("/V/1/S/a/b/c", "/V/2/S/a/b/c", "/V/1/T/a/b/c")).count == 3)
    // Nur im weggelassenen Anfang verschieden
    #expect(Set(names("/Volumes/Fotos/x", "/Pictures/Fotos/x")).count == 2)
}

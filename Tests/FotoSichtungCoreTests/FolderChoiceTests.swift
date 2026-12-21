import Foundation
import Testing
@testable import FotoSichtungCore

@Test func folderChoiceRules() {
    var c = FolderChoice(root: "/A")
    #expect(c.isEverything && c.includes("/A") && c.includes("/A/S1/Capture"))
    // Gilt für alles darunter, aber nicht für Ordner mit ähnlichem Namen
    c.set("/A/S1", false)
    #expect(!c.includes("/A/S1") && !c.includes("/A/S1/Capture/Tag") && c.includes("/A/S10") && c.includes("/A"))
    // Ein Unterordner darf abweichen, auch neue Ordner folgen dem darüber
    c.set("/A/S1/Capture", true)
    #expect(c.includes("/A/S1/Capture/Tag") && !c.includes("/A/S1/Output"))
    // Der ganze Ordner entscheidet neu und räumt alte Angaben auf
    c.set("/A/S1", true)
    #expect(c.isEverything)
    // Hauptordner: nur die Fotos direkt darin
    c.set("/A", false)
    #expect(!c.includes("/A") && c.includes("/A/S1"))
    c.set("/A", true)
    c.set("/B/fremd", false)
    #expect(c.isEverything && c.includes("/B/fremd"))
    // Gespeichert und wieder geladen
    c.set("/A/S2", false)
    #expect(FolderChoice(root: "/A", rules: c.rules) == c)
    #expect(!FolderChoice(root: "/", rules: ["x": false]).includes("/x/y"))
}

@Test func folderChoiceSplitKeepsOrder() {
    func photo(_ dir: String, _ n: Int) -> PhotoSet {
        let d = URL(fileURLWithPath: dir, isDirectory: true)
        return PhotoSet(dir: d, stem: "f\(n)", images: [d.appendingPathComponent("f\(n).jpg")], sidecars: [],
                        rating: nil, primarySize: 1, totalSize: 1, modified: .distantPast)
    }
    let all = [photo("/A", 1), photo("/A/S1/Capture", 2), photo("/A/S2", 3), photo("/A/S1/Capture", 4), photo("/A/S2", 5)]
    var c = FolderChoice(root: "/A")
    #expect(c.split(all).included == all && c.split(all).excluded.isEmpty)
    c.set("/A/S1", false)
    #expect(c.split(all).included.map(\.stem) == ["f1", "f3", "f5"] && c.split(all).excluded.map(\.stem) == ["f2", "f4"])
}

@Test func collapsedNodeKnowsItsTopFolder() {
    let t = FolderTree(root: "/A", counts: ["/A/2024/S3/Capture": 1, "/A/S1/Capture": 2, "/A/S1/Output": 1])
    #expect(t.nodes.map(\.id) == ["/A/2024/S3/Capture", "/A/S1"] && t.nodes.map(\.top) == ["/A/2024", "/A/S1"])
    #expect(t.nodes[1].children.map(\.top) == ["/A/S1/Capture", "/A/S1/Output"])
}

import Foundation
import Testing
@testable import FotoSichtungCore

@Suite struct CopyCleanupTests {
    private func member(_ path: String, rating: Int? = nil, inView: Bool = true) -> CopyCleanup.Member {
        let u = URL(fileURLWithPath: path)
        return .init(path: path, set: inView ? PhotoSet(dir: u.deletingLastPathComponent(), stem: u.deletingPathExtension().lastPathComponent, images: [u],
                                                       sidecars: [], rating: rating, primarySize: 5, totalSize: 5, modified: .distantPast) : nil)
    }
    private func plan(_ steps: [CopyCleanup.Step]) -> [String: [String]] { Dictionary(uniqueKeysWithValues: steps.map { ($0.reject.id, $0.keepers) }) }

    /// Der Fall aus der Rückmeldung: Im Sicherungsordner liegt mal die Kopie, mal das „Original“
    @Test func folderGoesWhicheverIsTheOriginal() {
        let groups = [[member("/x/Fotos/05/a.jpg"), member("/x/Stick/05/a.jpg")],
                      [member("/x/Stick/08/b.jpg"), member("/x/Fotos/08/b.jpg")]]
        #expect(plan(CopyCleanup.steps(groups, .folder("/x/Stick"))) == ["/x/Stick/05/a.jpg": ["/x/Fotos/05/a.jpg"], "/x/Stick/08/b.jpg": ["/x/Fotos/08/b.jpg"]])
        #expect(plan(CopyCleanup.steps(groups, .copies)) == ["/x/Stick/05/a.jpg": ["/x/Fotos/05/a.jpg"], "/x/Fotos/08/b.jpg": ["/x/Stick/08/b.jpg"]])
        let options = CopyCleanup.options(groups)
        #expect(options.map(\.choice) == [.copies, .folder("/x/Fotos"), .folder("/x/Stick")])
        #expect(options.map(\.count) == [2, 2, 2] && options[2].bytes == 10)
    }

    /// Gibt es ein Foto nur im gewählten Ordner (auch mehrfach), bleibt es
    @Test func nothingWithoutAKeeperOutside() {
        let twice = [member("/x/Stick/a.jpg"), member("/x/Stick/sub/a.jpg")]
        #expect(CopyCleanup.steps([twice], .folder("/x/Stick")).isEmpty)
        // „Stick 2“ liegt nicht in „Stick“
        #expect(plan(CopyCleanup.steps([[member("/x/Stick/a.jpg"), member("/x/Stick 2/a.jpg")]], .folder("/x/Stick"))) == ["/x/Stick/a.jpg": ["/x/Stick 2/a.jpg"]])
        // Das andere Exemplar ist schon aussortiert oder abgelehnt
        for r in [1, -1] { #expect(CopyCleanup.steps([[member("/x/Fotos/a.jpg", rating: r), member("/x/Stick/a.jpg")]], .folder("/x/Stick")).isEmpty) }
        // Liegt eines im Ordner, aber nicht in der Ansicht, ist es kein Ersatz außerhalb
        #expect(CopyCleanup.steps([[member("/x/Stick/b/a.jpg", inView: false), member("/x/Stick/a.jpg")]], .folder("/x/Stick")).isEmpty)
    }

    @Test func onlyWhatIsInViewAndOpenGoes() {
        let group = [member("/x/Fotos/a.jpg", inView: false), member("/x/Stick/a.jpg"), member("/x/Stick/a 2.jpg", rating: 1)]
        #expect(plan(CopyCleanup.steps([group], .copies)) == ["/x/Stick/a.jpg": ["/x/Fotos/a.jpg"]])
        #expect(CopyCleanup.steps([group], .folder("/x/Fotos")).isEmpty)
        #expect(CopyCleanup.options([group]).map(\.choice) == [.copies, .folder("/x/Stick")])
    }

    /// Sind Original und Kopie markiert, bleibt kein Exemplar - das meldet der leere Eintrag
    @Test func selectionOfAWholeGroupHasNoKeeper() {
        let a = member("/x/a.jpg"), b = member("/x/a 2.jpg"), c = member("/x/a 3.jpg")
        #expect(plan(CopyCleanup.steps([[a, b]], .selected(["/x/a.jpg", "/x/a 2.jpg"]))) == ["/x/a.jpg": [], "/x/a 2.jpg": []])
        #expect(plan(CopyCleanup.steps([[a, b, c]], .selected(["/x/a.jpg", "/x/a 2.jpg"]))) == ["/x/a.jpg": ["/x/a 3.jpg"], "/x/a 2.jpg": ["/x/a 3.jpg"]])
        // Im selben Ordner gibt es keine Ordner zu wählen
        #expect(CopyCleanup.options([[a, b]]).map(\.choice) == [.copies])
    }

    /// ⇧-Klick nimmt nur Karten derselben Art: Kopien bis zur Kopie, nie nebenbei die Originale
    @Test func rangeStaysWithCopies() {
        let nav = PairNavigation(rows: [.init(original: "A", copies: ["a1", "a2"]), .init(original: "B", copies: ["b1"]), .init(original: "C", copies: ["c1"])])
        #expect(nav.range(from: "a2", to: "c1") == ["a2", "b1", "c1"])
        #expect(nav.range(from: "c1", to: "a1") == ["a1", "a2", "b1", "c1"])
        #expect(nav.range(from: "A", to: "C") == ["A", "B", "C"])
        #expect(nav.range(from: "a1", to: "B") == ["a1", "a2", "B"])
        #expect(nav.range(from: "weg", to: "b1") == ["b1"])
        #expect(nav.copies == ["a1", "a2", "b1", "c1"])
    }
}

/// Links ist ein Unterordner gewählt: Karten aus anderen Ordnern sind erreichbar, aber nichts nimmt sie ungefragt mit
@Test func pairNavigationGuests() {
    let rows: [PairNavigation.Row] = [.init(original: "A", copies: ["a1", "a2"]), .init(original: "B", copies: ["b1"]), .init(original: "C", copies: ["c1"])]
    let nav = PairNavigation(rows: rows, guests: ["A", "a1", "B", "c1"])
    #expect(nav.copies == ["a2", "b1"] && nav.ids.count == 7)
    #expect(nav.entry(nil) == "a2" && nav.entry("a1") == "a1" && nav.step(from: "A", by: 1) == "a1")
    // Von selbst nur auf Kopien der Ansicht
    #expect(nav.nextCopy(after: "a1") == "a2" && nav.nextCopy(after: "a2") == "b1" && nav.nextCopy(after: "b1") == nil)
    #expect(nav.nextCopy(outside: ["A", "a1", "a2"], after: "a1") == "b1" && nav.nextCopy(outside: ["B", "b1", "a2"], after: "b1") == nil)
    // Der Ordner enthält nur Originale: lieber eine Kopie nebenan als ein Original
    let originals = PairNavigation(rows: rows, guests: ["a1", "a2", "b1", "c1"])
    #expect(originals.copies.isEmpty && originals.entry(nil) == "a1" && originals.nextCopy(after: "a2") == "b1")
}

import Foundation
import Testing
@testable import FotoSichtungCore

@Suite struct OriginalHintsTests {
    private func photo(_ path: String, rating: Int? = nil, extra: [String] = [], sidecars: [String] = [], date: Double = 1000) -> PhotoSet {
        let u = URL(fileURLWithPath: path), dir = u.deletingLastPathComponent()
        return PhotoSet(dir: dir, stem: u.deletingPathExtension().lastPathComponent, images: [u] + extra.map(dir.appendingPathComponent),
                        sidecars: sidecars.map(dir.appendingPathComponent), rating: rating, primarySize: 1, totalSize: 1,
                        modified: Date(timeIntervalSince1970: date))
    }

    @Test func equalCopiesHaveNoHints() {
        let a = photo("/x/a/IMG_1.JPG"), b = photo("/x/b/IMG_1.JPG", date: 1001)
        #expect(OriginalHints.hints(for: a, comparedTo: [b]).isEmpty)
        #expect(OriginalHints.hints(for: b, comparedTo: [a]).isEmpty)
        #expect(OriginalHints.hints(for: a, comparedTo: []).isEmpty)
    }

    @Test func namesWhatIsBetter() {
        let good = photo("/x/S/Capture/IMG_1.NEF", rating: 3, extra: ["IMG_1.JPG"], sidecars: ["IMG_1.NEF.abc"], date: 1000)
        let copy = photo("/x/lose/IMG_1 2.NEF", rating: 2, date: 5000)
        #expect(OriginalHints.hints(for: good, comparedTo: [copy]) == OriginalHints.Hint.allCases)
        #expect(OriginalHints.hints(for: copy, comparedTo: [good]).isEmpty)
    }

    /// Bei drei Exemplaren zählt nur, was es allen anderen voraus hat; 1★ ist kein Pluspunkt
    @Test func mustBeatEveryOther() {
        let a = photo("/x/a/IMG_1.JPG", rating: 3), b = photo("/x/b/IMG_1.JPG", rating: 3), c = photo("/x/c/IMG_1 2.JPG", rating: 1), d = photo("/x/d/IMG_1 3.JPG")
        #expect(OriginalHints.hints(for: a, comparedTo: [b, c]).isEmpty)
        #expect(OriginalHints.hints(for: a, comparedTo: [c]) == [.stars, .name])
        #expect(OriginalHints.hints(for: c, comparedTo: [d]).isEmpty)
    }
}

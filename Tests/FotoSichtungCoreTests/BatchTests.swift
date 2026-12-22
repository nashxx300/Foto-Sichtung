import Foundation
import Testing
@testable import FotoSichtungCore

@Suite struct BatchTests {
    @Test func runsOnceAfterTheOutermost() {
        var b = Batch()
        let r1 = b.runsNow()
        #expect(r1)
        b.begin()
        let r2 = b.runsNow()
        #expect(!r2)
        b.begin()
        let r3 = b.runsNow()
        #expect(!r3)
        let inner = b.end()
        #expect(!inner)
        let outer = b.end()
        #expect(outer)
        let r4 = b.runsNow()
        #expect(r4)
        // Nichts vorgemerkt: auch am Ende nichts zu tun
        b.begin()
        let idle = b.end()
        #expect(!idle)
    }

    /// Darauf verlässt sich das Nachlesen vom Netzlaufwerk: Es sortiert und zählt nicht neu, wenn Sterne dazukommen
    @Test(arguments: SortField.allCases) func readingKeepsOrderAndTypes(field: SortField) {
        let dir = URL(fileURLWithPath: "/Fotos")
        var sets = (0..<50).map { i in
            PhotoSet(dir: dir, stem: "IMG_\(i)", images: [dir.appendingPathComponent("IMG_\(i).\(i % 3 == 0 ? "MOV" : "JPG")")], sidecars: [], rating: nil,
                     primarySize: Int64(i % 7), totalSize: Int64(i % 7), modified: Date(timeIntervalSince1970: Double(i % 5)))
        }
        for i in sets.indices { sets[i].isRead = false }
        let sort = SetSort(field: field, ascending: false)
        let (order, types) = (sort.sorted(sets).map(\.id), StorageStats.byType(sets))
        for i in sets.indices {
            var read = sets[i]
            read.rating = 5 - i % 5
            read.videoDuration = Double(i)
            read.isLivePhoto = i % 2 == 0
            Reading(read).apply(to: &sets[i])
        }
        let unread = sets.filter { !$0.isRead }
        #expect(unread.isEmpty)
        #expect(sort.sorted(sets).map(\.id) == order)
        #expect(StorageStats.byType(sets) == types)
    }
}

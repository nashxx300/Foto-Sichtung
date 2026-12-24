import Foundation
import Testing
@testable import FotoSichtung
@testable import FotoSichtungCore

/// Vom Aussortieren bis zum Löschdialog. Ausgeführt wird nur das Verschieben in den Trash-Ordner der Dummy-Session.
extension AppTests {
    @MainActor struct DeleteTests {
        /// Ein anderes Programm hat einem Foto inzwischen Sterne gegeben: Es bleibt
        @Test func planReadsStarsFreshFromDisk() async throws {
            let folder = try PhotoFolder()
            defer { folder.remove() }
            for i in 0..<3 { try folder.photo("IMG_\(i).jpg", motif: i) }
            let library = try await Library.opened(folder.url)
            library.rate(1, ids: library.sets.map(\.id))
            await library.ratingsWritten()
            try folder.stars("IMG_1.xmp", 4)

            let plan = try await library.deletePlanForRejected()
            #expect(plan.sets.map(\.stem).sorted() == ["IMG_0", "IMG_2"] && plan.lastCopies.isEmpty)
            #expect(try library.rating("IMG_1.jpg") == 4 && library.notice != nil)
            #expect(library.sets.count == 3 && folder.exists("IMG_0.jpg") && folder.exists("IMG_0.xmp"))
        }

        @Test func planWarnsBeforeTheLastCopy() async throws {
            let folder = try PhotoFolder()
            defer { folder.remove() }
            for place in ["A", "B"] { for i in 0..<2 { try folder.photo("\(place)/IMG_\(i).jpg", motif: i) } }
            let library = try await Library.opened(folder.url)
            library.show(.copies)
            #expect(library.comparisonGroups.count == 2)

            // Eine Kopie weg: Ihr Original bleibt, keine Warnung
            let copy = try #require(library.cursor)
            library.reject()
            #expect(await waitUntil { library.loaded(copy)?.rating == 1 })
            await library.ratingsWritten()
            library.show(.everything)
            #expect(try await library.deletePlanForRejected().lastCopies.isEmpty)

            // Beide Exemplare des anderen Fotos: erlaubt, aber mit Warnung
            let group = try #require(library.comparisonGroups.first { g in library.members(of: g)?.allSatisfy { $0.rating != 1 } == true })
            library.rejectGroup(group.id)
            await library.ratingsWritten()
            let plan = try await library.deletePlanForRejected()
            #expect(plan.sets.count == 3 && plan.lastCopies.count == 1 && plan.lastCopies.first?.count == 2)
        }

        @Test func sessionTrashTakesTheWholePhoto() async throws {
            let folder = try PhotoFolder()
            defer { folder.remove() }
            for i in 0..<3 { try folder.photo("S/Capture/IMG_\(i).jpg", motif: i) }
            for i in 0..<2 { try folder.photo("S/Capture/IMG_\(i).NEF", motif: i + 10) }
            // Die App legt nie selbst einen Trash-Ordner an
            try FileManager.default.createDirectory(at: folder["S/Trash"], withIntermediateDirectories: true)
            let library = try await Library.opened(folder.url)
            library.rate(1, ids: library.sets.filter { $0.stem != "IMG_2" }.map(\.id))
            await library.ratingsWritten()
            let plan = try await library.deletePlanForRejected(.sessionTrash)
            #expect(plan.sets.count == 2)

            // Eines davon ist im Finder geschützt: Es bleibt vollständig liegen, das andere geht
            #expect(chflags(folder["S/Capture/IMG_1.jpg"].path, UInt32(UF_IMMUTABLE)) == 0)
            defer { chflags(folder["S/Capture/IMG_1.jpg"].path, 0) }
            library.execute(plan)
            #expect(await waitUntil { !library.isBusy })
            for file in ["IMG_0.NEF", "IMG_0.jpg", "IMG_0.xmp"] {
                #expect(folder.exists("S/Trash/\(file)") && !folder.exists("S/Capture/\(file)"), "\(file)")
            }
            for file in ["IMG_1.NEF", "IMG_1.jpg", "IMG_1.xmp"] {
                #expect(folder.exists("S/Capture/\(file)") && !folder.exists("S/Trash/\(file)"), "\(file)")
            }
            #expect(library.sets.map(\.stem).sorted() == ["IMG_1", "IMG_2"] && library.errorMessage?.contains("IMG_1") == true)
        }
    }
}

import Foundation
import Testing
@testable import FotoSichtung
@testable import FotoSichtungCore

/// Doppelte Fotos in „Nebeneinander“
extension AppTests {
    @MainActor struct CopiesTests {
        private let places = ["A/Capture", "B/Selects", "C/Capture"]

        /// Vier Fotos, jedes in drei Ordnern. `original` ist der Ordner, den die App als Original nimmt, `copies` die beiden anderen.
        private func opened() async throws -> (library: Library, folder: PhotoFolder, original: String, copies: [String]) {
            let folder = try PhotoFolder("Kopien")
            for place in places { for i in 0..<4 { try folder.photo("\(place)/IMG_\(i).jpg", motif: i) } }
            let library = try await Library.opened(folder.url)
            #expect(library.timestampDuplicatesCount == 8 && library.comparisonGroups.count == 4)
            let first = try #require(library.comparisonGroups.first).original
            let original = try #require(places.first { first.contains("/\($0)/") })
            return (library, folder, original, places.filter { $0 != original })
        }

        /// Links ist ein Ordner gewählt, eine Karte der Gruppe liegt in einem anderen: Sie lässt sich trotzdem aussortieren
        @Test func cardFromAnotherFolderCanBeRejected() async throws {
            let (library, folder, _, copies) = try await opened()
            defer { folder.remove() }
            library.showFolder(folder[copies[0]].deletingLastPathComponent())
            library.show(.copies)
            #expect(library.visible.count == 4 && library.visibleComparisonGroups.count == 4)

            let guest = try library.id("\(copies[1])/IMG_0.jpg")
            library.clickPair(guest)
            #expect(library.targetIDs == [guest])
            library.reject()
            #expect(await waitUntil { library.loaded(guest)?.rating == 1 })
            await library.ratingsWritten()
            #expect(library.rejected == ["IMG_0.jpg"] && folder.onDisk(copies[1], stars: 1) == ["IMG_0"])

            // Von selbst geht es nur im gewählten Ordner weiter, und ⌘A nimmt nur dessen Fotos
            #expect(library.cursorSet?.primary.path.contains(copies[0]) == true)
            library.selectAll()
            #expect(library.selection.count == 4 && library.selection.allSatisfy { $0.contains(copies[0]) })
        }

        @Test func oneCopyAlwaysRemainsWhenSeveralAreSelected() async throws {
            let (library, folder, original, copies) = try await opened()
            defer { folder.remove() }
            library.show(.copies)
            let all = try ([original] + copies).map { try library.id("\($0)/IMG_2.jpg") }
            library.activate(all[0])
            all.dropFirst().forEach { library.togglePair($0) }
            #expect(library.targetIDs.count == 3)
            library.reject()
            #expect(await waitUntil { !library.isBusy && !library.acceptingProposals && library.notice != nil })
            await library.ratingsWritten()
            #expect(all.contains { library.loaded($0)?.rating != 1 })
        }

        /// „Beide aussortieren“ gilt für genau eine Gruppe und lässt sich zurücknehmen
        @Test(hasExiftool) func wholeGroupIsRejectedOnRequest() async throws {
            let (library, folder, _, _) = try await opened()
            defer { folder.remove() }
            library.show(.copies)
            library.rejectGroup(try #require(library.comparisonGroups.first).id)
            await library.ratingsWritten()
            #expect(library.rejected.count == 3 && Set(library.rejected).count == 1 && folder.onDisk(stars: 1).count == 3)
            await library.undo()
            await library.ratingsWritten()
            #expect(library.rejected.isEmpty && folder.onDisk(stars: 1).isEmpty && library.comparisonGroups.count == 4)
        }

        /// Die Zahl „N doppelt“ links muss zu dem passen, was „Nebeneinander“ zeigt
        @Test func numbersInTheSidebarMatchTheView() async throws {
            let folder = try PhotoFolder()
            defer { folder.remove() }
            for i in 0..<5 {
                try folder.photo("2025/Urlaub/IMG_\(i).jpg", motif: i)
                try folder.photo("Sicherung/Urlaub/IMG_\(i).jpg", motif: i)
            }
            try folder.photo("Anderes/X.jpg", motif: 99)
            let library = try await Library.opened(folder.url)
            for place in ["2025/Urlaub", "Sicherung/Urlaub"] {
                library.showFolder(folder[place])
                library.show(.copies)
                #expect(library.folderList.doubled[folder[place].path] == 5 && library.visibleComparisonGroups.count == 5, "\(place)")
            }
            #expect(library.folderList.doubled[folder["Anderes"].path] == nil)
        }
    }
}

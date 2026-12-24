import Foundation
import Testing
@testable import FotoSichtung
@testable import FotoSichtungCore

/// Gleiches Foto, andere Qualität: Hier entscheidet das Aussehen, deshalb muss immer eine Fassung bleiben
extension AppTests {
    @MainActor struct QualityTests {
        private func opened() async throws -> (Library, QualityModel, PhotoFolder) {
            let folder = try PhotoFolder("Qualitaet")
            for i in 0..<4 {
                try folder.photo("Handy/IMG_\(i).jpg", motif: i + 20, width: 1600, quality: 0.9)
                try folder.photo("Chat/WA_\(i).jpg", motif: i + 20, width: 1000, quality: 0.5)
            }
            let library = try await Library.opened(folder.url)
            library.searchQuality()
            try #require(await waitUntil { library.quality?.result != nil })
            let model = try #require(library.quality)
            #expect(model.result?.groups.count == 4)
            // Aussortiert wird nur, solange das Fenster offen ist
            library.openQuality()
            return (library, model, folder)
        }

        private func group(_ model: QualityModel, _ i: Int) throws -> QualityGroups.Group {
            try #require(model.result?.groups.first { $0.id.hasSuffix("IMG_\(i).jpg") })
        }

        @Test(hasExiftool) func onlyCheckedGroupsAreRejected() async throws {
            let (library, model, folder) = try await opened()
            defer { folder.remove() }
            for i in 0..<3 { model.setMark(true, try group(model, i)) }
            model.setMark(false, try group(model, 2))
            await model.rejectMarked(lib: library)
            await library.ratingsWritten()
            #expect(library.rejected == ["WA_0.jpg", "WA_1.jpg"] && folder.onDisk(stars: 1) == ["WA_0", "WA_1"])
            await library.undo()
            await library.ratingsWritten()
            #expect(library.rejected.isEmpty && folder.onDisk(stars: 1).isEmpty)
        }

        /// Die bessere Fassung ist inzwischen aussortiert, verändert oder weg: Die schlechtere bleibt
        @Test func changedOnDiskIsSkipped() async throws {
            let (library, model, folder) = try await opened()
            defer { folder.remove() }
            for i in 0..<4 { model.setMark(true, try group(model, i)) }
            try folder.stars("Handy/IMG_0.xmp", 1)
            try folder.photo("Handy/IMG_1.jpg", motif: 77, width: 1600, quality: 0.9)
            try FileManager.default.removeItem(at: folder["Handy/IMG_2.jpg"])
            await model.rejectMarked(lib: library)
            await library.ratingsWritten()
            #expect(folder.onDisk("Chat", stars: 1) == ["WA_3"] && model.notice != nil)
        }
    }
}

import Foundation
import Testing
@testable import FotoSichtung
@testable import FotoSichtungCore

/// Sterne vergeben, Rückgängig und Wiederholen: Was die App zeigt, muss auch in den Dateien stehen
extension AppTests {
    @MainActor struct RatingTests {
        @Test(hasExiftool) func undoAndRedoReachTheFiles() async throws {
            let folder = try PhotoFolder()
            defer { folder.remove() }
            for i in 0..<3 { try folder.photo("IMG_\(i).jpg", motif: i) }
            try folder.stars("IMG_1.xmp", 3)
            let library = try await Library.opened(folder.url)
            #expect(try library.rating("IMG_0.jpg") == nil && library.rating("IMG_1.jpg") == 3)

            library.rate(5, ids: [try library.id("IMG_0.jpg"), try library.id("IMG_1.jpg")])
            await library.ratingsWritten()
            #expect(folder.onDisk(stars: 5) == ["IMG_0", "IMG_1"])

            await library.undo()
            await library.ratingsWritten()
            #expect(folder.onDisk(stars: 5).isEmpty && folder.onDisk(stars: 3) == ["IMG_1"])
            #expect(try library.rating("IMG_0.jpg") == nil && library.rating("IMG_1.jpg") == 3)

            await library.redo()
            await library.ratingsWritten()
            #expect(folder.onDisk(stars: 5) == ["IMG_0", "IMG_1"] && library.undoStack.count == 1)
            #expect(!library.hasUnfinishedWork && library.errorMessage == nil)
        }

        /// Schnell hintereinander getippt: Der letzte Druck gewinnt, auch auf der Platte
        @Test(hasExiftool) func quickRatingsKeepTheirOrder() async throws {
            let folder = try PhotoFolder()
            defer { folder.remove() }
            for i in 0..<4 { try folder.photo("IMG_\(i).jpg", motif: i) }
            let library = try await Library.opened(folder.url)
            for stars in [1, 5, 2, 4, 3] {
                for s in library.sets { library.rate(stars, ids: [s.id]) }
            }
            #expect(library.hasUnfinishedWork)
            await library.ratingsWritten()
            #expect(folder.onDisk(stars: 3).count == 4 && library.sets.allSatisfy { $0.rating == 3 })
            #expect(library.pendingRatings.isEmpty && !library.hasUnfinishedWork)
        }

        @Test func photosOutsideTheOpenFolderAreRefused() async throws {
            let folder = try PhotoFolder()
            defer { folder.remove() }
            try folder.photo("Offen/a.jpg", motif: 1)
            try folder.photo("Woanders/b.jpg", motif: 2)
            let library = try await Library.opened(folder["Offen"])
            let written = await library.setRatings(1, for: Scanner.scan(root: folder["Woanders"], recursive: true)) { _ in true }
            #expect(written.isEmpty && library.errorMessage != nil)
            #expect(folder.onDisk("Woanders", stars: 1).isEmpty && !folder.exists("Woanders/b.xmp"))
        }
    }
}

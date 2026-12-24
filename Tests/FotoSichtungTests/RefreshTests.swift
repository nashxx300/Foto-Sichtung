import Foundation
import Testing
@testable import FotoSichtung
@testable import FotoSichtungCore

/// „Aktualisieren“ an einem Unterordner, nachdem im Finder aufgeräumt wurde
extension AppTests {
    @MainActor struct RefreshTests {
        private func opened() async throws -> (Library, PhotoFolder) {
            let folder = try PhotoFolder("Aktualisieren")
            for i in 0..<6 {
                try folder.photo("Orig/IMG_\(i).jpg", motif: i)
                try folder.photo("Kopie/IMG_\(i).jpg", motif: i)
            }
            try folder.photo("Rest/Y.jpg", motif: 91)
            let library = try await Library.opened(folder.url)
            #expect(library.sets.count == 13 && library.timestampDuplicatesCount == 6)
            return (library, folder)
        }

        @Test func deletedInTheFinder() async throws {
            let (library, folder) = try await opened()
            defer { folder.remove() }
            for i in 0..<4 { try FileManager.default.removeItem(at: folder["Kopie/IMG_\(i).jpg"]) }
            library.refresh(folder: folder["Kopie"].path)
            try await library.settled()
            #expect(library.sets.count == 9 && library.timestampDuplicatesCount == 2)

            // Dasselbe Ergebnis wie beim vollständigen Einlesen
            let ids = Set(library.sets.map(\.id))
            library.rescan()
            try await library.settled()
            #expect(Set(library.sets.map(\.id)) == ids && library.timestampDuplicatesCount == 2)
        }

        /// Der Ordner mit den Originalen ist weg: Die Kopien sind jetzt die letzten Exemplare und keine Vorschläge mehr
        @Test func originalsAreGone() async throws {
            let (library, folder) = try await opened()
            defer { folder.remove() }
            let first = try #require(library.comparisonGroups.first).original
            let original = first.contains("/Orig/") ? "Orig" : "Kopie"
            library.showFolder(folder[original])
            try FileManager.default.removeItem(at: folder[original])
            library.refresh(folder: folder[original].path)
            try await library.settled()
            #expect(library.sets.count == 7 && library.timestampDuplicatesCount == 0 && library.proposals.isEmpty)
            #expect(library.selectedFolderURL == nil)
        }

        @Test func ratingDuringRefreshIsKept() async throws {
            let (library, folder) = try await opened()
            defer { folder.remove() }
            let photo = try #require(library.sets.first { $0.stem == "Y" })
            library.refresh(folder: folder["Rest"].path)
            _ = await library.setRating(3, for: photo)
            try await library.settled()
            await library.ratingsWritten()
            #expect(library.loaded(photo.id)?.rating == 3 && folder.onDisk("Rest", stars: 3) == ["Y"])
        }

        /// Links abgewählte Ordner zählen nirgends mit
        @Test func excludedFoldersStayExcluded() async throws {
            let (library, folder) = try await opened()
            defer { folder.remove() }
            library.include(false, folder: folder["Kopie"].path)
            #expect(library.sets.count == 7 && library.excludedSets.count == 6)
            try FileManager.default.removeItem(at: folder["Kopie/IMG_0.jpg"])
            library.refresh(folder: folder["Kopie"].path)
            try await library.settled()
            #expect(library.sets.count == 7 && library.excludedSets.count == 5 && library.timestampDuplicatesCount == 0)
            library.includeAll(true)
            #expect(library.sets.count == 12)
        }
    }
}

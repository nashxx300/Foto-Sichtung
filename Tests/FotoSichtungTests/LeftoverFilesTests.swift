import Foundation
import Testing
@testable import FotoSichtung
@testable import FotoSichtungCore

/// Begleitdateien ohne Foto und TIFFs, deren RAW noch da ist
extension AppTests {
    @MainActor struct LeftoverFilesTests {
        private func opened(_ folder: PhotoFolder) async throws -> Library {
            let library = try await Library.opened(folder.url)
            try #require(await waitUntil { library.orphans.result != nil })
            return library
        }

        /// Zwei XMP-Dateien ohne Foto, eine dritte, deren Foto in einen anderen Ordner umgezogen ist
        private func folderWithOrphans() throws -> PhotoFolder {
            let folder = try PhotoFolder("Verwaist")
            for i in 0..<3 { try folder.photo("S/Capture/A_\(i).jpg", motif: i) }
            try folder.photo("S/Selects/umzug.jpg", motif: 50)
            for name in ["A_0", "weg", "weg2", "umzug"] { try folder.write("S/Capture/\(name).xmp", Data(repeating: 120, count: 4000)) }
            return folder
        }

        @Test func returnedPhotosKeepTheirFiles() async throws {
            let folder = try folderWithOrphans()
            defer { folder.remove() }
            let library = try await opened(folder), found = try #require(library.orphans.result)
            #expect(found.of(.edits).count == 2 && found.of(.moved).count == 1)

            // Nichts gewählt, oder das Foto liegt woanders: Es geht nichts weg
            await library.deleteOrphans([])
            await library.deleteOrphans([.moved])
            #expect(folder.exists("S/Capture/umzug.xmp") && library.orphans.result?.files.count == 3)

            // Die Fotos sind inzwischen wieder da: Direkt vor dem Löschen fällt das auf
            for name in ["weg", "weg2"] { try folder.photo("S/Capture/\(name).jpg", motif: 60) }
            await library.deleteOrphans([.edits])
            #expect(await waitUntil { !library.orphans.searching })
            #expect(folder.exists("S/Capture/weg.xmp") && folder.exists("S/Capture/weg2.xmp"))
            #expect(library.orphans.result?.of(.edits).isEmpty == true && !library.isBusy && !library.hasUnfinishedWork)
        }

        /// Gleich danach ein anderer Ordner: Dort dürfen die Funde des alten nicht auftauchen
        @Test func resultOfTheOldFolderIsDropped() async throws {
            let folder = try folderWithOrphans(), other = try PhotoFolder("Anderer")
            defer {
                folder.remove()
                other.remove()
            }
            try other.photo("IMG.jpg", motif: 70)
            for name in ["weg", "weg2"] { try folder.photo("S/Capture/\(name).jpg", motif: 60) }
            let library = try await opened(folder)
            // Die beiden Fotos wieder weg, damit es etwas zu prüfen gibt, und beim Löschen sind sie zurück
            for name in ["weg", "weg2"] { try FileManager.default.removeItem(at: folder["S/Capture/\(name).jpg"]) }
            library.searchOrphans()
            #expect(await waitUntil { library.orphans.result?.of(.edits).count == 2 && !library.orphans.searching })
            for name in ["weg", "weg2"] { try folder.photo("S/Capture/\(name).jpg", motif: 60) }

            await library.deleteOrphans([.edits])
            library.open(other.url)
            try await library.settled()
            #expect(await waitUntil { library.orphans.result != nil && !library.orphans.searching })
            try? await Task.sleep(for: .milliseconds(200))
            #expect(library.orphans.result?.files.isEmpty == true)
        }
    }
}

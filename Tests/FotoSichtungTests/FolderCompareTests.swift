import Foundation
import Testing
@testable import FotoSichtung
@testable import FotoSichtungCore

/// Zwei Ordner vergleichen und aussortieren, was auf der anderen Seite sicher vorhanden ist
extension AppTests {
    @MainActor struct FolderCompareTests {
        private func compare(_ library: Library, _ left: URL, _ right: URL) async throws -> FolderCompareModel {
            library.openFolderCompare(left: left, right: right)
            let model = try #require(library.folderCompare)
            if model.result == nil { model.start(lib: library) }
            try #require(await waitUntil { model.result != nil })
            return model
        }

        @Test(hasExiftool) func rejectAllIsOneStep() async throws {
            let folder = try PhotoFolder()
            defer { folder.remove() }
            for i in 0..<60 {
                for side in ["Alt", "Neu"] {
                    try folder.photo("\(side)/IMG_\(i).jpg", motif: i, width: 120)
                    if i % 3 == 0 { try folder.stars("\(side)/IMG_\(i).xmp", 3) }
                }
            }
            let library = try await Library.opened(folder.url)
            let model = try await compare(library, folder["Alt"], folder["Neu"])
            #expect(model.bulk[.left]?.ids.count == 60)

            await model.rejectAll(.left, lib: library)
            #expect(folder.onDisk("Alt", stars: 1).count == 60 && folder.onDisk("Neu", stars: 1).isEmpty)
            #expect(library.undoStack.count == 1 && library.pendingRatings.isEmpty && library.errorMessage == nil)

            // Jetzt sind rechts die letzten Exemplare: Dort geht nichts mehr weg
            await model.rejectAll(.right, lib: library)
            #expect(folder.onDisk("Neu", stars: 1).isEmpty)

            await library.undo()
            await library.ratingsWritten()
            #expect(folder.onDisk("Alt", stars: 1).isEmpty && folder.onDisk("Alt", stars: 3).count == 20)
        }

        /// Links nur das JPG, rechts RAW und JPG: Das rechte Foto hat mehr und bleibt
        @Test func photoWithRawIsMore() async throws {
            let folder = try PhotoFolder()
            defer { folder.remove() }
            for i in 0..<4 { try folder.photo("Foto/P\(i).JPG", motif: i) }
            for i in 1..<5 {
                try folder.photo("Sicherung/P\(i).JPG", motif: i)
                try folder.photo("Sicherung/P\(i).RW2", motif: i + 50)
            }
            let library = try await Library.opened(folder.url)
            let model = try await compare(library, folder["Foto"], folder["Sicherung"])
            let result = try #require(model.result)
            #expect(result.rows.count == 3 && result.more(.right).count == 3)
            #expect(result.alone(.left).count == 1 && result.alone(.right).count == 1)
            #expect(model.bulk[.left]?.ids.count == 3 && model.bulk[.right]?.ids.isEmpty == true)
        }

        /// Fotos mit eigenen Bearbeitungen bleiben bei „Alle aussortieren“ liegen und gehen nur auf ausdrücklichen Wunsch
        @Test func editedPhotosNeedAnExtraDecision() async throws {
            let folder = try PhotoFolder()
            defer { folder.remove() }
            for i in 0..<6 { for side in ["Alt", "Neu"] { try folder.photo("\(side)/IMG_\(i).jpg", motif: i) } }
            for i in 0..<4 { try folder.write("Alt/IMG_\(i).jpg.edit", Data("Bearbeitung \(i)".utf8)) }
            let library = try await Library.opened(folder.url)
            let model = try await compare(library, folder["Alt"], folder["Neu"])
            #expect(model.bulk[.left]?.ids.count == 2 && model.bulk[.left]?.edited.count == 4)
            await model.rejectAll(.left, lib: library)
            #expect(folder.onDisk("Alt", stars: 1) == ["IMG_4", "IMG_5"])
            await model.rejectEdited(.left, lib: library)
            #expect(folder.onDisk("Alt", stars: 1).count == 6 && folder.onDisk("Neu", stars: 1).isEmpty)
            #expect(folder.exists("Alt/IMG_0.jpg.edit"))
        }
    }
}

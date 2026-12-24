import Foundation
import ImageIO
import Testing
@testable import FotoSichtung
@testable import FotoSichtungCore

/// Serienaufnahmen: Serien erkennen, Panoramen sperren
extension AppTests {
    @MainActor struct SeriesTests {
        private func photo(_ folder: PhotoFolder, _ name: String, _ image: CGImage, second: Int) throws {
            let time = String(format: "2024:05:01 10:%02d:%02d", second / 60, second % 60)
            let data = NSMutableData()
            let out = try #require(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
            CGImageDestinationAddImage(out, image, [
                kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: time, kCGImagePropertyExifExposureTime: 0.005],
                kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Test", kCGImagePropertyTIFFMake: "Test"],
            ] as CFDictionary)
            #expect(CGImageDestinationFinalize(out))
            try folder.write(name, data as Data)
        }

        /// Viermal fast derselbe Ausschnitt, und viermal ein Schwenk von links nach rechts
        private func opened() async throws -> (Library, PhotoFolder) {
            let folder = try PhotoFolder("Serien")
            let still = picture(motif: 4, width: 3000), wide = picture(motif: 3, width: 3000)
            func cut(_ image: CGImage, _ x: Int) throws -> CGImage {
                try #require(image.cropping(to: CGRect(x: x, y: 300, width: 800, height: 1200)))
            }
            for i in 0..<4 {
                try photo(folder, "Capture/serie_\(i).jpg", cut(still, 500 + i * 4), second: i)
                try photo(folder, "Capture/schwenk_\(i).jpg", cut(wide, i * 300), second: 100 + i)
            }
            let library = try await Library.opened(folder.url)
            // Erst suchen lassen: Vorher öffnet sich das Fenster nicht, und ohne Fenster wird nichts aussortiert
            try #require(await waitUntil { library.series.searched && library.series.lookProgress == nil && library.series.series.count == 2 })
            library.openSeriesView()
            #expect(library.seriesOpen)
            return (library, folder)
        }

        private func series(_ library: Library, _ name: String) throws -> BurstSeries {
            try #require(library.series.series.first { $0.id.contains(name) })
        }

        @Test(hasExiftool) func restOfASeriesIsRejected() async throws {
            let (library, folder) = try await opened()
            defer { folder.remove() }
            let model = library.series, series = try series(library, "serie_")
            #expect(model.kind(series) == .burst && model.lock(series) == nil)
            model.open(series, lib: library)

            // Ohne ein behaltenes Foto geht nichts weg
            await model.rejectRest(lib: library)
            await library.ratingsWritten()
            #expect(library.rejected.isEmpty)

            model.toggle(series.shots[1].id, in: series, lib: library)
            await model.rejectRest(lib: library)
            await library.ratingsWritten()
            #expect(library.rejected.count == 3 && folder.onDisk(stars: 1).count == 3, "\(model.notice ?? "-")")
            await library.undo()
            await library.ratingsWritten()
            #expect(library.rejected.isEmpty)
        }

        @Test func panoramaIsLockedUntilReleased() async throws {
            let (library, folder) = try await opened()
            defer { folder.remove() }
            let model = library.series, pan = try series(library, "schwenk_")
            #expect(await waitUntil { model.kind(pan) == .panorama })
            model.open(pan, lib: library)
            model.toggle(pan.shots[0].id, in: pan, lib: library)
            await model.rejectRest(lib: library)
            await model.rejectWhole(lib: library)
            await library.ratingsWritten()
            #expect(library.rejected.isEmpty && model.lock(pan) != nil)

            model.unlock(pan)
            await model.rejectRest(lib: library)
            await library.ratingsWritten()
            #expect(library.rejected.count == 3, "\(model.notice ?? "-")")
        }
    }
}

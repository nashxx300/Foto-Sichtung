import AppKit
import SwiftUI
import Testing
@testable import FotoSichtung
@testable import FotoSichtungCore

/// Die App selbst: `Library` und die Ansichten, mit Dummy-Fotos in Temp-Ordnern.
///
/// Alle Tests hängen als Erweiterung an dieser Suite und laufen deshalb nacheinander: Sie teilen sich Einstellungen und
/// Zwischenspeicher. In den Papierkorb des Mac verschieben sie nichts, geprüft wird der Löschplan.
@MainActor @Suite(.serialized, .timeLimit(.minutes(2))) struct AppTests {
    @Test func testsNeverTouchRealData() {
        let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        #expect(AppFolders.support.path.hasPrefix(temp) && AppFolders.caches.path.hasPrefix(temp))
        #expect(Library.offlineStore.base.path.hasPrefix(temp) && Library.proposalsFile.path.hasPrefix(temp))
        #expect(!Library.hasArchive && !Library.hasQwen)
        // Auch die Einstellungen (`UserDefaults`) sind andere als die der App
        #expect(Bundle.main.bundleIdentifier != "local.foto-tools.fotosichtung")
    }
}

/// Bewertungen in vorhandenen XMP-Dateien ändert nur exiftool
let hasExiftool = ConditionTrait.enabled(if: Metadata.exiftoolPath != nil, "braucht exiftool (brew install exiftool)")

// MARK: - Dummy-Fotos

/// Ordner mit Dummy-Fotos im Temp-Ordner
struct PhotoFolder {
    let url: URL

    init(_ name: String = #function) throws {
        let plain = name.prefix { $0.isLetter }
        url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("\(plain)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func remove() { try? FileManager.default.removeItem(at: url) }

    subscript(_ path: String) -> URL { url.appendingPathComponent(path) }

    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: self[path].path) }

    func write(_ path: String, _ data: Data) throws {
        try FileManager.default.createDirectory(at: self[path].deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: self[path])
    }

    /// Gleiche Nummer = gleiches Motiv; auch die Datei ist dieselbe, wenn Breite und Qualität gleich sind
    func photo(_ path: String, motif: Int, width: Int = 300, quality: Double = 0.8) throws {
        try write(path, jpeg(motif: motif, width: width, quality: quality))
    }

    /// Wie von einem anderen Fotoprogramm geschrieben
    func stars(_ path: String, _ stars: Int) throws { try write(path, Data(Metadata.minimalXMP(rating: stars).utf8)) }

    /// Dateinamen (ohne Endung) der Fotos, die auf der Platte so viele Sterne haben
    func onDisk(_ folder: String = "", stars: Int?) -> [String] {
        Scanner.scan(root: self[folder], recursive: true).filter { Metadata.currentRating(of: $0) == stars }.map(\.stem).sorted()
    }
}

/// Buntes Zufallsbild, bei gleicher Nummer immer dasselbe
func picture(motif: Int, width: Int) -> CGImage {
    let height = width * 3 / 4
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    var state = UInt64(motif) &* 0x9E37_79B9_7F4A_7C15 | 1
    func random() -> Double {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Double(state % 10_000) / 10_000
    }
    context.setFillColor(CGColor(srgbRed: 0.5, green: 0.6, blue: 0.7, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    for _ in 0..<120 {
        context.setFillColor(CGColor(srgbRed: random(), green: random(), blue: random(), alpha: 1))
        let size = (0.03 + random() * 0.12) * Double(width)
        let x = random() * Double(width) - size / 2, y = random() * Double(height) - size / 2
        context.fillEllipse(in: CGRect(x: x, y: y, width: size, height: size * 0.8))
    }
    return context.makeImage()!
}

func jpeg(motif: Int, width: Int, quality: Double) -> Data {
    NSBitmapImageRep(cgImage: picture(motif: motif, width: width)).representation(using: .jpeg, properties: [.compressionFactor: quality])!
}

// MARK: - App ohne Fenster

/// Wartet, bis die Bedingung gilt; false nach Ablauf der Zeit
@MainActor func waitUntil(_ seconds: Double = 30, _ condition: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

/// Einstellungen eines früheren Tests vergessen: zuletzt geöffneter Ordner, zugeklappte Abschnitte …
@MainActor func resetSettings() {
    _ = cleanUpAtExit
    for key in UserDefaults.standard.dictionaryRepresentation().keys where ownSettings.contains(where: key.hasPrefix) {
        UserDefaults.standard.removeObject(forKey: key)
    }
}
/// Die eigenen Daten der App (`AppFolders`) nach dem letzten Test wegräumen
private let cleanUpAtExit: Void = {
    atexit { if let folder = AppFolders.testFolder { try? FileManager.default.removeItem(at: folder) } }
}()
private let ownSettings = ["root", "recursive", "sort", "thumbSize", "sidebar", "series", "offline", "folderChoices"]

extension Library {
    /// Neue App, Ordner geöffnet und fertig eingelesen, auch die Suche nach Kopien
    static func opened(_ folder: URL) async throws -> Library {
        resetSettings()
        let library = Library()
        library.open(folder)
        try await library.settled()
        return library
    }

    func settled() async throws {
        try #require(await waitUntil { !isScanning && !sets.isEmpty && refreshing == nil && !copiesPending && renamedSearch == .finished })
    }

    /// Foto, dessen Pfad so endet, z.B. „A/IMG_1.jpg“
    func id(_ path: String) throws -> String { try #require(sets.first { $0.primary.path.hasSuffix("/" + path) }?.id, "\(path)") }

    func rating(_ path: String) throws -> Int? { try loaded(id(path))?.rating }

    /// Dateinamen der aussortierten Fotos
    var rejected: [String] { sets.filter { $0.rating == 1 }.map(\.displayName).sorted() }

    /// Bereitet das Löschen vor, wie der Knopf „Aussortierte löschen“
    func deletePlanForRejected(_ target: DeleteTarget = .systemTrash) async throws -> DeletePlan {
        prepareDelete(target, selectionOnly: false)
        try #require(await waitUntil { deletePlan != nil })
        defer { deletePlan = nil }
        return try #require(deletePlan)
    }
}

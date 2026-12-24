import AppKit
import SwiftUI
import Testing
@testable import FotoSichtung
@testable import FotoSichtungCore

/// Die Ansichten in einem Fenster außerhalb des Bildschirms
@MainActor private final class OffscreenWindow {
    private let window: NSWindow
    private let content: NSView

    init(_ view: some View, _ library: Library, width: CGFloat, height: CGFloat) {
        _ = NSApplication.shared
        content = NSHostingView(rootView: view.environment(library).frame(width: width, height: height))
        window = NSWindow(contentRect: .init(x: -5000, y: -5000, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        window.orderBack(nil)
    }

    func close() { window.close() }

    /// Zeilen der ersten Liste in der Ansicht
    var rows: Int {
        content.layoutSubtreeIfNeeded()
        func table(_ v: NSView) -> NSTableView? { (v as? NSTableView) ?? v.subviews.lazy.compactMap { table($0) }.first }
        return table(content)?.numberOfRows ?? 0
    }

    /// Anzahl verschiedener Farben im gezeichneten Bild (Stichprobe): 1 = leer
    var colors: Int {
        content.layoutSubtreeIfNeeded()
        guard let image = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return 0 }
        content.cacheDisplay(in: content.bounds, to: image)
        var seen = Set<String>()
        for x in stride(from: 0, to: image.pixelsWide, by: 7) {
            for y in stride(from: 0, to: image.pixelsHigh, by: 7) { seen.insert(image.colorAt(x: x, y: y)?.description ?? "") }
        }
        return seen.count
    }
}

extension AppTests {
    @MainActor struct ViewTests {
        /// Zwei Ordner mit denselben Fotos
        private func opened() async throws -> (Library, PhotoFolder) {
            let folder = try PhotoFolder("Ansicht")
            for place in ["A/Capture", "B/Capture"] { for i in 0..<4 { try folder.photo("\(place)/IMG_\(i).jpg", motif: i) } }
            return (try await Library.opened(folder.url), folder)
        }

        private func draws(_ name: String, _ view: some View, _ library: Library, width: CGFloat = 1000, height: CGFloat = 700) async {
            let window = OffscreenWindow(view, library, width: width, height: height)
            defer { window.close() }
            #expect(await waitUntil(10) { window.colors > 3 }, "\(name) bleibt leer")
        }

        @Test func mainViewsDrawSomething() async throws {
            let (library, folder) = try await opened()
            defer { folder.remove() }
            await draws("Platz schaffen", OverviewView(), library)
            library.show(.everything)
            await draws("Raster", PhotoGrid(), library)
            await draws("Informationen", FileInfoSheet(set: library.sets[0]), library)
            library.show(.copies)
            await draws("Nebeneinander", PhotoGrid(), library)
            library.loupeOpen = true
            await draws("Großansicht", LoupeView(), library)
            library.loupeOpen = false
        }

        @Test func toolsDrawSomething() async throws {
            let (library, folder) = try await opened()
            defer { folder.remove() }
            await draws("Hilfe", HelpView(), library)
            await draws("Tastenkürzel", ShortcutPanelView(), library, width: 400)
            await draws("Offline", OfflineSheet(), library, width: 600)
            await draws("Verwaiste Dateien", OrphanSheet(), library, width: 640)
            await draws("Serien", SeriesView(model: library.series), library)
            await draws("Ordnervergleich", FolderCompareView(model: FolderCompareModel(left: folder["A"], right: folder["B"])), library)
            library.rate(1, ids: [library.sets[0].id])
            await library.ratingsWritten()
            library.show(.everything)
            let plan = try await library.deletePlanForRejected()
            await draws("Löschdialog", DeleteSheet(plan: plan), library, width: 620)
        }

        /// macOS zeigte die Zeilen eines aufgeklappten Abschnitts manchmal nicht mehr an (behoben in 1.6.4)
        @Test func sidebarSectionsOpenAgain() async throws {
            let (library, folder) = try await opened()
            defer { folder.remove() }
            // Eigene Einstellungen im Temp-Ordner: Ein zweiter Testlauf nebenher klappte sonst dieselben Abschnitte auf und zu
            let settings = try #require(UserDefaults(suiteName: folder["Einstellungen"].path))
            let window = OffscreenWindow(Sidebar().defaultAppStorage(settings), library, width: 360, height: 700)
            defer { window.close() }
            #expect(await waitUntil(10) { window.rows > 5 })
            let open = window.rows
            for _ in 0..<4 {
                withAnimation(Theme.snappy) { settings.set(false, forKey: "sidebarTopicsOpen") }
                #expect(await waitUntil(5) { window.rows < open - 3 })
                withAnimation(Theme.snappy) { settings.set(true, forKey: "sidebarTopicsOpen") }
                #expect(await waitUntil(5) { window.rows == open })
            }
        }
    }
}

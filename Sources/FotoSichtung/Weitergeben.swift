import AppKit
import FotoSichtungCore
import SwiftUI

/// Fotos aus der App in ein anderes Programm oder in den Finder ziehen.
/// Erlaubt ist nur Kopieren: Mit SwiftUIs `onDrag` könnte der Finder das Original verschieben oder in den Papierkorb legen,
/// ohne Bewertung und Begleitdateien. Außerdem nimmt `onDrag` immer nur ein Foto mit.
@MainActor
final class DragOut: NSObject, NSDraggingSource {
    static let shared = DragOut()
    private(set) var active = false
    /// Ohne Laufwerk gibt es nichts zu kopieren
    var allowed = true
    private weak var window: NSWindow?

    private override init() {
        super.init()
        // Bliebe die Endmeldung einmal aus, wäre sonst bis zum Neustart kein Ziehen mehr möglich
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            MainActor.assumeIsolated { DragOut.shared.active = false }
            return event
        }
    }

    /// Aus einer laufenden Ziehgeste aufrufen; weitere Aufrufe während des Ziehens bewirken nichts
    func begin(_ urls: [URL]) {
        guard allowed, !active, !urls.isEmpty, let event = NSApp.currentEvent, event.type == .leftMouseDragged,
              let view = event.window?.contentView else { return }
        let at = view.convert(event.locationInWindow, from: nil)
        let items = urls.enumerated().map { i, url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            // Nur die obersten Bilder sind im Stapel zu sehen
            let image = i < 5 ? Thumbnails.shared.cached(for: url, size: Thumbnails.gridSize) ?? NSWorkspace.shared.icon(forFile: url.path) : nil
            let size = image?.size ?? NSSize(width: 1, height: 1), fit = 120 / max(size.width, size.height, 1)
            let shown = NSSize(width: size.width * fit, height: size.height * fit)
            item.setDraggingFrame(NSRect(x: at.x - shown.width / 2, y: at.y - shown.height / 2, width: shown.width, height: shown.height), contents: image)
            return item
        }
        active = true
        window = event.window
        let session = view.beginDraggingSession(with: items, event: event, source: self)
        session.draggingFormation = .pile
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    /// Sonst machte ⌘ beim Loslassen aus dem Kopieren ein Verschieben
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        active = false
        // Das Loslassen hat das Ziehen verbraucht. Ohne diese Meldung hält SwiftUI die Geste für noch nicht beendet
        guard let window,
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: window.convertPoint(fromScreen: screenPoint), modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                          context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return }
        NSApp.postEvent(up, atStart: false)
    }
}

/// Teilen-Menü des Systems (AirDrop, Nachrichten, Mail …)
@MainActor
enum Sharing {
    private static var picker: NSSharingServicePicker?

    static func show(_ urls: [URL]) {
        guard !urls.isEmpty, let window = NSApp.keyWindow ?? NSApp.mainWindow, let view = window.contentView else { return }
        // Neben dem Mauszeiger; aus der Menüleiste liegt er außerhalb, dann in der Mitte
        var at = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if !view.bounds.insetBy(dx: 1, dy: 1).contains(at) { at = NSPoint(x: view.bounds.midX, y: view.bounds.midY) }
        let p = NSSharingServicePicker(items: urls)
        picker = p
        p.show(relativeTo: NSRect(x: at.x, y: at.y, width: 1, height: 1), of: view, preferredEdge: .minY)
    }
}

struct ShareButton: View {
    @Environment(Library.self) private var lib
    let count: Int

    var body: some View {
        Button { lib.share(lib.targetIDs) } label: { Label("Teilen", systemImage: "square.and.arrow.up").labelStyle(.iconOnly) }
            .disabled(count == 0 || lib.isOffline)
            .help(count > 1 ? "\(count) Fotos teilen, zum Beispiel per AirDrop, Nachrichten oder Mail" : "Teilen, zum Beispiel per AirDrop, Nachrichten oder Mail")
    }
}

extension Library {
    /// Teilt die gut lesbare Fassung (JPG/HEIC neben dem RAW, wenn es eine gibt)
    func share(_ ids: [String]) { withFiles { Sharing.show(ids.compactMap { selectable($0)?.shareFile }) } }

    /// Zieht genau das gezeigte Foto - oder die ganze Auswahl, wenn es dazugehört
    func dragOut(_ id: String) {
        guard !DragOut.shared.active else { return }
        DragOut.shared.begin(menuTargets(for: id).compactMap { shown($0)?.primary })
    }
}

extension View {
    /// Mit der Maus herausziehen; Klicks und Doppelklicks bleiben, wie sie sind
    func dragsOut(_ start: @escaping () -> Void) -> some View {
        simultaneousGesture(DragGesture(minimumDistance: 6).onChanged { _ in start() })
    }
}

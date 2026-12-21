import FotoSichtungCore
import SwiftUI

/// Grüne Auswahl: Session-Kopie, Wege zwischen Session und Auswahl, Farben nachlesen
extension Library {
    // MARK: - Grüne Auswahl

    /// Verständlicher Name für die Ordner der grünen Auswahl
    static func folderName(_ name: String) -> String { name == FileKinds.greenSelectionName ? String(localized: "Grüne Auswahl") : name }
    static func folderName(_ url: URL) -> String { folderName(url.lastPathComponent) }

    var rootIsGreenSelection: Bool { root.map(FileKinds.isInGreenSelection) ?? false }

    func updateGreenSession() {
        greenSession = (selectedFolderURL ?? root).flatMap(SessionCopy.sessionRoot(for:)).flatMap { SessionCopy.problem(session: $0) == nil ? $0 : nil }
        greenSelections = greenSession.map { Self.selections(in: $0) } ?? []
        greenSourceSession = nil
        if let root, let i = root.pathComponents.lastIndex(of: FileKinds.greenSelectionName) {
            let above = URL(fileURLWithPath: NSString.path(withComponents: Array(root.pathComponents[..<i])), isDirectory: true)
            if SessionCopy.sessionRoot(for: above) == above, SessionCopy.problem(session: above) == nil { greenSourceSession = above }
        }
    }

    static func selections(in session: URL) -> [URL] {
        let dir = session.appendingPathComponent(FileKinds.greenSelectionName, isDirectory: true)
        return ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .filter { SessionCopy.sessionRoot(for: $0) == $0 }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    var canCopyGreenSelection: Bool {
        greenSession != nil && !isOffline && sessionCopy == nil && !isBusy && deletePlan == nil && pipelineStep == nil && inspectingSet == nil
            && comparisonID == nil && !toolOpen && !confirmAcceptAll
    }

    func openSessionCopy() {
        guard canCopyGreenSelection, let session = greenSession else { return }
        loupeOpen = false
        let model = SessionCopyModel(session: session)
        sessionCopy = model
        model.start(lib: self)
    }

    /// Wartet, bis eben vergebene Sterne in den Dateien stehen - die Auswahl wird von der Platte gelesen
    func ratingsWritten() async {
        while !pendingRatings.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// Während des Kopierens nichts verändern und nicht neu einlesen
    func beginSessionCopy() { isBusy = true }
    func endSessionCopy() {
        isBusy = false
        updateGreenSession()
        catchUpRescan()
    }

    /// Auf Netzlaufwerken liest der Scanner teure Farbquellen nur, wenn die XMP nichts sagt. Für den Filter
    /// „Grün markiert“ den Rest nachlesen. Das Ergebnis gilt nur für den Stand, für den es gelesen wurde.
    func completeColorsIfNeeded() {
        guard greenOnly, !isCompletingColors, !isScanning, !contentPending, !isOffline else { return }
        let todo = sets.filter { !$0.color.isComplete }
        guard !todo.isEmpty else { return }
        isCompletingColors = true
        let generation = scanGeneration
        Task {
            let found = await Task.detached(priority: .userInitiated) { Scanner.completeColors(todo) }.value
            isCompletingColors = false
            // Inzwischen neu eingelesen: von vorn (läuft das Einlesen noch, stößt es das am Ende selbst an)
            guard generation == scanGeneration else { completeColorsIfNeeded(); return }
            for i in sets.indices { if let c = found[sets[i].id] { sets[i].color = c } }
            updateTypeCounts()
            applyFilters()
        }
    }
}

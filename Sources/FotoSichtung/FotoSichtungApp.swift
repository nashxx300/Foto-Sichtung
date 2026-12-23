import SwiftUI
import FotoSichtungCore

@main
struct FotoSichtungApp: App {
    @State private var library = Library()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @AppStorage(DisplayPrefs.pathBar) private var showPathBar = false
    @AppStorage(DisplayPrefs.fileTypes) private var showFileTypes = false

    init() {
        // Nötig, wenn ohne App-Bundle gestartet (swift run): sonst kein Fenster im Vordergrund
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        WindowGroup("Foto-Sichtung") {
            ContentView()
                .environment(library)
                .frame(minWidth: 1000, minHeight: 650)
                .onAppear { delegate.library = library }
        }
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            CommandGroup(after: .appSettings) {
                SprachMenue()
            }
            CommandGroup(replacing: .help) {
                HelpMenuButton()
            }
            CommandGroup(replacing: .newItem) {
                Button("Ordner öffnen …") { library.chooseFolder() }.keyboardShortcut(Shortcuts.key(.openFolder)).disabled(library.sessionCopy != nil)
                Button("Neu einlesen") { library.rescan() }.keyboardShortcut(Shortcuts.key(.rescan)).disabled(library.sessionCopy != nil)
                Divider()
                Button("Offline verfügbar machen …") {
                    guard library.root != nil, library.sessionCopy == nil, !library.toolOpen, library.comparisonID == nil else { NSSound.beep(); return }
                    library.offlineSheet = true
                }
                Button("Offline-Daten verwalten …") {
                    guard library.sessionCopy == nil, !library.toolOpen, library.comparisonID == nil else { NSSound.beep(); return }
                    library.offlineManager = true
                }
                Button("Grüne Auswahl als Session kopieren …") { library.openSessionCopy() }
                    .disabled(!library.canCopyGreenSelection)
            }
            CommandGroup(replacing: .undoRedo) {
                Button(library.undoLabel.map { "Rückgängig: \($0)" } ?? "Rückgängig") { undo() }
                    .keyboardShortcut("z")
                Button(library.redoLabel.map { "Wiederholen: \($0)" } ?? "Wiederholen") { redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
            }
            CommandGroup(before: .sidebar) {
                let blocked = library.root == nil || library.comparisonID != nil || library.toolOpen || library.sessionCopy != nil
                Button("Platz schaffen") { library.page = .overview }.keyboardShortcut(Shortcuts.key(.overview)).disabled(blocked)
                Button("Raster") { library.page = .grid }.keyboardShortcut(Shortcuts.key(.grid)).disabled(blocked)
                Button("Nebeneinander") { library.page = .pairs }.keyboardShortcut(Shortcuts.key(.pairs)).disabled(blocked)
                Divider()
                Toggle("Unterordner einbeziehen", isOn: $library.recursive).disabled(library.sessionCopy != nil)
                Toggle("Pfadleiste einblenden", isOn: $showPathBar).keyboardShortcut(Shortcuts.key(.pathBar))
                Toggle("Dateityp auf Vorschaubildern", isOn: $showFileTypes)
                Divider()
            }
            // Was man mit dem gewählten Foto machen kann. Einzeltasten stehen im Titel: als Menükürzel
            // würden sie auch beim Tippen im Suchfeld auslösen.
            CommandMenu("Foto") {
                // Immer anklickbar: in der Menüleiste aktualisiert SwiftUI gesperrte Einträge nicht zuverlässig.
                // Ob es gerade ein Foto gibt, prüft `photoAction` beim Auslösen.
                Button("Informationen ein-/ausblenden") { photoAction(needsPhoto: false) { library.toggleInfo() } }
                    .keyboardShortcut(Shortcuts.key(.infoMenu))
                Button("Großansicht (\(Shortcuts.label(.loupe)))") { photoAction { library.loupeOpen.toggle() } }
                Button("Mit Kopie vergleichen (\(Shortcuts.label(.compare)))") { photoAction { library.openComparison() } }
                Button("Zum Original machen (\(Shortcuts.label(.makeOriginal)))") { photoAction { pairAction { Task { await library.makeSelectedOriginal() } } } }
                Button("Original und Kopien aussortieren (\(Shortcuts.label(.rejectGroup)))") { photoAction { pairAction { library.rejectSelectedGroup() } } }
                Divider()
                Button("Behalten (\(Shortcuts.label(.keep)))") { photoAction { library.keepSelected() } }
                Button("Aussortieren (\(Shortcuts.label(.reject)))") { photoAction { library.reject() } }
                Menu("Sterne") {
                    ForEach(1...5, id: \.self) { n in
                        Button(String(repeating: "★", count: n) + " (\(n))") { photoAction { library.rate(n) } }
                    }
                    Divider()
                    Button("Bewertung entfernen (0)") { photoAction { library.rate(0) } }
                }
                Divider()
                Button("Teilen …") { photoAction { library.share(library.targetIDs) } }
                Button("Im Finder zeigen") {
                    photoAction { library.withFiles { if let s = library.cursorSet { NSWorkspace.shared.activateFileViewerSelecting([s.primary]) } } }
                }
                .keyboardShortcut(Shortcuts.key(.showInFinder))
                Button("Pfad kopieren") { photoAction { if let s = library.cursorSet { library.copyPath(for: s) } } }
            }
            CommandMenu("Aufräumen") {
                Button("Zwei Ordner vergleichen …") { library.openFolderCompare() }
                    .keyboardShortcut(Shortcuts.key(.compareFolders))
                    .disabled(library.isBusy || library.toolOpen || library.sessionCopy != nil)
                Divider()
                Button("Aussortierte löschen …") { library.prepareDelete(.systemTrash, selectionOnly: false) }
                    .disabled(library.isBusy || library.toolOpen || library.sessionCopy != nil || library.showOverview || library.oneStarInView.count == 0)
                Button("Auswahl löschen …") { library.prepareDelete(.systemTrash, selectionOnly: true) }
                    .disabled(library.isBusy || library.toolOpen || library.sessionCopy != nil || library.showOverview || library.selection.isEmpty)
                Divider()
                Toggle("Nach Bewertung weiterspringen", isOn: $library.autoAdvance)
                if Library.hasArchive {
                    Divider()
                    Button("Aussortierte in Session-Trash …") { library.prepareDelete(.sessionTrash, selectionOnly: false) }
                        .disabled(library.isBusy || library.toolOpen || library.sessionCopy != nil || library.showOverview || library.oneStarInView.count == 0)
                    Menu("Aufräum-Pipeline (Archiv)") {
                        ForEach(PipelineStep.allCases) { step in
                            Button { library.withFiles { library.pipelineStep = step } } label: { Label(step.title, systemImage: step.icon) }
                        }
                    }
                    .disabled(library.sessionCopy != nil)
                }
            }
            CommandGroup(after: .pasteboard) {
                Button("Alle auswählen") { library.selectAll() }.keyboardShortcut("a")
                Button("Auswahl aufheben") { library.deselectAll() }.keyboardShortcut(Shortcuts.key(.deselect))
            }
        }

        Window("Foto-Sichtung Hilfe", id: HelpView.windowID) {
            HelpView()
        }
        .defaultSize(width: 900, height: 640)
    }

    /// Menü „Foto“: nur in der Fotoansicht (nicht über Startseite, Vergleich, Werkzeugen oder beim Kopieren)
    private func photoAction(needsPhoto: Bool = true, _ action: () -> Void) {
        let blocked = library.root == nil || library.showOverview || library.comparisonID != nil
            || library.toolOpen || library.sessionCopy != nil || library.isBusy
        guard !blocked, !needsPhoto || library.cursorSet != nil else { NSSound.beep(); return }
        action()
    }

    /// Nur in „Nebeneinander“, wo man alle Exemplare sieht
    private func pairAction(_ action: () -> Void) {
        guard library.viewMode == .pairs, !library.loupeOpen, library.comparisonGroup(for: library.cursorSet) != nil else { NSSound.beep(); return }
        action()
    }

    /// ⇧⌘Z im Suchfeld gilt dem Text, sonst dem zuletzt rückgängig gemachten Schritt
    private func redo() {
        if let text = NSApp.keyWindow?.firstResponder as? NSTextView {
            text.undoManager?.redo()
        } else {
            Task { await library.redo() }
        }
    }

    /// ⌘Z im Suchfeld gilt dem Text, sonst der letzten Bewertung
    private func undo() {
        if let text = NSApp.keyWindow?.firstResponder as? NSTextView {
            text.undoManager?.undo()
        } else {
            Task { await library.undo() }
        }
    }
}

/// Beenden, während eine Session kopiert wird: erst fragen, dann sauber abbrechen. Der Zwischenordner wird dabei entfernt.
/// Bewertungen, die noch nicht in den Dateien stehen, werden vorher fertig geschrieben.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var library: Library?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let copy = library?.sessionCopy, copy.isCopying else {
            // Eben vergebene Sterne und laufendes Löschen erst fertig machen, sonst gehen sie verloren
            guard let library, library.hasUnfinishedWork else { return .terminateNow }
            Task {
                await library.finishWork()
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        let alert = NSAlert()
        alert.messageText = String(localized: "Es wird gerade eine Session kopiert.")
        alert.informativeText = String(localized: "Wenn du jetzt beendest, wird das Kopieren abgebrochen. Die ursprüngliche Session bleibt unverändert, es bleibt keine halbe Kopie zurück.")
        alert.addButton(withTitle: String(localized: "Weiter kopieren"))
        alert.addButton(withTitle: String(localized: "Abbrechen und beenden"))
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        Task {
            await copy.cancelAndWait()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

/// Menü Hilfe → Hilfe-Fenster (openWindow gibt es nur in einer View)
private struct HelpMenuButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Foto-Sichtung Hilfe") { openWindow(id: HelpView.windowID) }
            .keyboardShortcut(Shortcuts.key(.help))
        Button("Tastenkürzel ein-/ausblenden") { ShortcutPanel.toggle() }
            .keyboardShortcut(Shortcuts.key(.shortcuts))
        // Nur in der veröffentlichten Fassung, die eigene setzt den Link auf nil
        if let link = Erweiterungen.spendenlink {
            Divider()
            Button("Kaffee spendieren …") { openURL(link) }
        }
    }

    @Environment(\.openURL) private var openURL
}

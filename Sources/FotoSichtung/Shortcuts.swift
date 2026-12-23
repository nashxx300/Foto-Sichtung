import AppKit
import FotoSichtungCore
import SwiftUI

/// Die gültigen Tastenkürzel. Menüs, Knöpfe, Tastenbehandlung und Texte fragen alle hier nach - nie eine änderbare Taste
/// fest in einen Text schreiben, sonst stimmt er nicht mehr, sobald jemand sie ändert.
@MainActor @Observable
final class Shortcuts {
    static let shared = Shortcuts()
    private static let store = "tastenkuerzel"

    private(set) var bindings: KeyBindings {
        didSet {
            UserDefaults.standard.set(bindings.saved, forKey: Self.store)
            Task { await Self.refreshMenus() }
        }
    }
    /// Wartet gerade auf die neue Taste für dieses Kürzel
    private(set) var recording: ShortcutAction?
    /// Getippte Taste, die schon zu einem anderen Kürzel gehört: erst fragen, dann tauschen
    private(set) var clash: (stroke: KeyStroke, owner: ShortcutAction)?
    private(set) var hint: String?
    @ObservationIgnored private var monitor: Any?

    private init() { bindings = KeyBindings(saved: UserDefaults.standard.dictionary(forKey: Self.store) as? [String: String] ?? [:]) }

    /// SwiftUI baut Menüs erst beim Aufklappen neu, bis dahin gälte noch die alte Taste. Wann es die Änderung selbst schon
    /// kennt, ist nicht festgelegt, deshalb mehrmals.
    private static func refreshMenus() async {
        for pause in [50, 200, 500] {
            try? await Task.sleep(for: .milliseconds(pause))
            NSApplication.shared.mainMenu?.items.compactMap(\.submenu).forEach { $0.delegate?.menuNeedsUpdate?($0) }
        }
    }

    // MARK: Abfragen

    static func label(_ action: ShortcutAction) -> String { shared.bindings[action].label }

    /// Für `.keyboardShortcut` an Menüeinträgen und Knöpfen
    static func key(_ action: ShortcutAction) -> KeyboardShortcut {
        let s = shared.bindings[action]
        var m: EventModifiers = []
        if s.shift { m.insert(.shift) }
        if s.command { m.insert(.command) }
        if s.option { m.insert(.option) }
        if s.control { m.insert(.control) }
        return KeyboardShortcut(KeyEquivalent(s.key), modifiers: m)
    }

    /// Was die Taste auslöst; `available` = was es in dieser Ansicht gibt
    static func action(_ press: KeyPress, where available: (ShortcutAction) -> Bool = { _ in true }) -> ShortcutAction? {
        let m = press.modifiers
        // Mit ⌘ und ⌥ steht in `characters` ein anderes Zeichen
        guard let c = m.isDisjoint(with: [.command, .option, .control]) ? press.characters.first : press.key.character else { return nil }
        let stroke = KeyStroke(c, shift: m.contains(.shift), command: m.contains(.command), option: m.contains(.option), control: m.contains(.control))
        return shared.bindings.action(for: stroke, where: available)
    }

    // MARK: Ändern

    func record(_ action: ShortcutAction) {
        stop()
        recording = action
        // Vor den Menüs, sonst löste ⌘O gleich „Ordner öffnen“ aus. Das Fenster braucht dafür keinen Tastaturfokus.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { Shortcuts.shared.typed(event) }
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
        clash = nil
        hint = nil
    }

    private func typed(_ event: NSEvent) {
        guard !event.isARepeat, let action = recording else { return }
        if event.keyCode == 53 { stop(); return }   // Esc
        guard let c = event.charactersIgnoringModifiers?.first else { return }
        let m = event.modifierFlags
        typed(KeyStroke(c, shift: m.contains(.shift), command: m.contains(.command), option: m.contains(.option), control: m.contains(.control)), for: action)
    }

    func typed(_ stroke: KeyStroke, for action: ShortcutAction) {
        clash = nil
        switch bindings.problem(stroke, for: action) {
        case nil:
            bindings.assign(stroke, to: action)
            stop()
        case .needsPlainKey?: hint = String(localized: "Hier geht nur eine einzelne Taste, auch mit ⇧.")
        case .needsCommand?: hint = String(localized: "Hier muss ⌘ dabei sein, sonst löst es beim Tippen im Suchfeld aus.")
        case .reserved?: hint = String(localized: "\(stroke.label) ist fest vergeben. Bitte eine andere Taste.")
        case let .taken(owner)?:
            clash = (stroke, owner)
            hint = String(localized: "\(stroke.label) gehört schon zu „\(owner.title)“.")
        }
    }

    /// Das andere Kürzel bekommt die bisherige Taste
    func swap() {
        guard let recording, let clash else { return }
        bindings.assign(clash.stroke, to: recording)
        stop()
    }

    func reset(_ action: ShortcutAction) { stop(); bindings.reset(action) }
    func resetAll() { stop(); bindings.resetAll() }
}

extension ShortcutAction {
    var title: String {
        switch self {
        case .reject: String(localized: "Aussortieren")
        case .keep: String(localized: "Behalten")
        case .acceptProposal: String(localized: "Vorschlag übernehmen")
        case .loupe: String(localized: "Großansicht")
        case .play: String(localized: "Video abspielen / anhalten")
        case .info: String(localized: "Info-Spalte ein/aus")
        case .infoMenu: String(localized: "Info-Spalte ein/aus (Menü)")
        case .compare: String(localized: "Original und Kopie vergleichen")
        case .makeOriginal: String(localized: "Zum Original machen")
        case .rejectGroup: String(localized: "Original und Kopien aussortieren")
        case .showInFinder: String(localized: "Im Finder zeigen")
        case .deselect: String(localized: "Auswahl aufheben")
        case .openFolder: String(localized: "Ordner öffnen")
        case .rescan: String(localized: "Ordner neu einlesen")
        case .overview: String(localized: "Platz schaffen")
        case .grid: String(localized: "Raster")
        case .pairs: String(localized: "Nebeneinander")
        case .compareFolders: String(localized: "Zwei Ordner vergleichen")
        case .pathBar: String(localized: "Pfadleiste einblenden")
        case .help: String(localized: "Hilfe")
        case .shortcuts: String(localized: "Tastenkürzel")
        }
    }
}

extension KeyCap {
    /// Mit der gültigen Taste
    @MainActor init(_ action: ShortcutAction, label: LocalizedStringKey? = nil) {
        self.init(key: "\(Shortcuts.label(action))", label: label)
    }
}

/// Alle Tastenkürzel, im schwebenden Fenster und in der Hilfe. Ein Klick auf eine Taste ändert sie.
struct ShortcutList: View {
    private enum Row: Identifiable {
        case action(ShortcutAction)
        case fixed(LocalizedStringKey, String)

        var id: String {
            switch self {
            case let .action(a): a.rawValue
            case let .fixed(_, title): "fest " + title
            }
        }
    }

    private var sections: [(title: LocalizedStringKey, rows: [Row])] {
        [("Bewerten", [.action(.reject), .fixed("⌫", String(localized: "Aussortieren")), .action(.keep),
                       .fixed("1 … 5", String(localized: "Sterne vergeben")), .fixed("0", String(localized: "Bewertung entfernen")),
                       .action(.acceptProposal), .fixed("⌘Z / ⇧⌘Z", String(localized: "Rückgängig / Wiederholen"))]),
         ("Ansehen", [.fixed("← → ↑ ↓", String(localized: "Foto wechseln")), .action(.loupe),
                      .fixed("+ / −", String(localized: "Großansicht vergrößern / verkleinern")), .action(.play),
                      .action(.info), .action(.infoMenu), .fixed("Esc", String(localized: "Schließen bzw. Auswahl aufheben"))]),
         ("Doppelte Fotos", [.action(.pairs), .action(.compare), .action(.makeOriginal), .action(.rejectGroup)]),
         ("Auswählen", [.fixed("⌘A", String(localized: "Alle auswählen")), .action(.deselect),
                        .fixed("⇧ + Pfeil", String(localized: "Mehrere Fotos nacheinander auswählen")),
                        .fixed("⌘⌫", String(localized: "Auswahl löschen (mit Rückfrage)"))]),
         ("Ordner und Ansichten", [.action(.openFolder), .action(.rescan), .action(.overview), .action(.grid), .action(.compareFolders),
                                   .action(.showInFinder), .action(.pathBar), .action(.shortcuts), .action(.help)])]
    }

    var body: some View {
        let keys = Shortcuts.shared
        VStack(alignment: .leading, spacing: Theme.s4) {
            ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                VStack(alignment: .leading, spacing: Theme.s1) {
                    Text(section.title).font(.headline)
                    VStack(spacing: 0) {
                        ForEach(section.rows) { row in
                            switch row {
                            case let .action(a): EditableRow(action: a)
                            case let .fixed(key, title):
                                HStack(spacing: Theme.s2) {
                                    Text(title).fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: Theme.s2)
                                    KeyCap(key: key).fixedSize()
                                }
                                .padding(.vertical, 3)
                            }
                        }
                    }
                }
            }
            HStack {
                Text("Umrandete Tasten kannst du anklicken und ändern.").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Theme.s2)
                Button("Alle zurücksetzen") { keys.resetAll() }.controlSize(.small).disabled(keys.bindings.isStandard).fixedSize()
            }
        }
        .onDisappear { keys.stop() }
    }

    private struct EditableRow: View {
        let action: ShortcutAction

        var body: some View {
            let keys = Shortcuts.shared, isRecording = keys.recording == action
            VStack(alignment: .leading, spacing: Theme.s1) {
                HStack(spacing: Theme.s2) {
                    Text(action.title).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Theme.s2)
                    if !keys.bindings.isStandard(action), !isRecording {
                        Button { keys.reset(action) } label: { Image(systemName: "arrow.counterclockwise") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                            .help("Zurück zu \(action.standard.label)")
                            .accessibilityLabel(Text("Zurück zu \(action.standard.label)"))
                    }
                    Button { isRecording ? keys.stop() : keys.record(action) } label: {
                        Text(isRecording ? String(localized: "Taste drücken …") : keys.bindings[action].label)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(isRecording ? Color.white : .primary)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 4).fill(isRecording ? Color.accentColor : Color.accentColor.opacity(0.10)))
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.accentColor.opacity(0.6), lineWidth: 1))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help(isRecording ? "Abbrechen (Esc)" : "Anklicken, um die Taste zu ändern")
                }
                if isRecording, let hint = keys.hint {
                    HStack(alignment: .firstTextBaseline, spacing: Theme.s2) {
                        Text(hint).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        if keys.clash != nil { Button("Tauschen") { keys.swap() }.controlSize(.small).fixedSize() }
                    }
                }
            }
            .padding(.vertical, 3)
        }
    }
}

/// Schwebt über den Fenstern der App und nimmt ihnen den Tastaturfokus nicht weg: Man kann hinschauen und weiterarbeiten.
/// Ein eigenes `NSPanel`, weil SwiftUI schwebende Fenster erst ab macOS 15 kennt.
@MainActor
enum ShortcutPanel {
    private static var panel: NSPanel?

    static func toggle() {
        if let panel, panel.isVisible { panel.close() } else { show() }
    }

    static func show() {
        let p = panel ?? make()
        panel = p
        p.orderFront(nil)
    }

    private static func make() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 620),
                        styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false)
        p.title = String(localized: "Tastenkürzel")
        p.isFloatingPanel = true
        p.becomesKeyOnlyIfNeeded = true
        p.isReleasedWhenClosed = false
        p.contentMinSize = NSSize(width: 300, height: 240)
        p.contentViewController = NSHostingController(rootView: ShortcutPanelView())
        p.setContentSize(NSSize(width: 340, height: 620))
        // Beim ersten Mal rechts oben, danach dort, wo man es hingeschoben hat
        if !p.setFrameUsingName("Tastenkuerzel"), let area = (NSApp.mainWindow?.screen ?? .main)?.visibleFrame {
            p.setFrameTopLeftPoint(NSPoint(x: area.maxX - p.frame.width - 24, y: area.maxY - 24))
        }
        p.setFrameAutosaveName("Tastenkuerzel")
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: p, queue: .main) { _ in
            MainActor.assumeIsolated { Shortcuts.shared.stop() }
        }
        return p
    }
}

struct ShortcutPanelView: View {
    var body: some View {
        ScrollView { ShortcutList().padding(Theme.s4) }
            .frame(minWidth: 300, minHeight: 240)
    }
}

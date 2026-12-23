import Foundation

/// Eine Taste mit Zusatztasten. Buchstaben stehen klein da, ⇧ zählt nur bei ihnen: „?“ ist auf jeder Tastatur woanders,
/// deshalb gilt sonst das getippte Zeichen.
public struct KeyStroke: Hashable, Sendable {
    public let key: Character
    public let shift: Bool
    public let command: Bool
    public let option: Bool
    public let control: Bool

    public init(_ key: Character, shift: Bool = false, command: Bool = false, option: Bool = false, control: Bool = false) {
        let small = key.lowercased()
        self.key = small.count == 1 ? Character(small) : key
        self.shift = shift && key.isLetter
        self.command = command
        self.option = option
        self.control = control
    }

    /// Zum Speichern, z.B. „cmd+shift+r“
    public var code: String {
        ((control ? ["ctrl"] : []) + (option ? ["alt"] : []) + (shift ? ["shift"] : []) + (command ? ["cmd"] : []) + [key == " " ? "space" : String(key)])
            .joined(separator: "+")
    }

    public init?(code: String) {
        var parts = code.split(separator: "+").map(String.init)
        guard let last = parts.popLast(), Set(parts).isSubset(of: ["ctrl", "alt", "shift", "cmd"]) else { return nil }
        let name = last == "space" ? " " : last
        guard name.count == 1 else { return nil }
        self.init(Character(name), shift: parts.contains("shift"), command: parts.contains("cmd"), option: parts.contains("alt"), control: parts.contains("ctrl"))
    }

    /// Wie in den Menüs: „⇧⌘R“
    public var label: String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "")
            + (key == " " ? String(localized: "Leertaste") : key.uppercased().count == 1 ? key.uppercased() : String(key))
    }
}

/// Was sich mit einer selbst gewählten Taste auslösen lässt
public enum ShortcutAction: String, CaseIterable, Sendable {
    // Einzeltasten: gelten, wenn Fotos zu sehen sind
    case reject, keep, acceptProposal, loupe, play, info, compare, makeOriginal, rejectGroup
    // Menübefehle: immer mit ⌘, sonst lösten sie beim Tippen im Suchfeld aus
    case infoMenu, showInFinder, deselect, openFolder, rescan, overview, grid, pairs, compareFolders, pathBar, help, shortcuts

    public var isMenu: Bool {
        switch self {
        case .reject, .keep, .acceptProposal, .loupe, .play, .info, .compare, .makeOriginal, .rejectGroup: false
        default: true
        }
    }

    public var standard: KeyStroke {
        switch self {
        case .reject: KeyStroke("x")
        case .keep: KeyStroke("v")
        case .acceptProposal: KeyStroke("a")
        case .loupe: KeyStroke(" ")
        case .play: KeyStroke("p")
        case .info: KeyStroke("i")
        case .compare: KeyStroke("c")
        case .makeOriginal: KeyStroke("t")
        case .rejectGroup: KeyStroke("x", shift: true)
        case .infoMenu: KeyStroke("i", command: true)
        case .showInFinder: KeyStroke("r", shift: true, command: true)
        case .deselect: KeyStroke("d", command: true)
        case .openFolder: KeyStroke("o", command: true)
        case .rescan: KeyStroke("r", command: true)
        case .overview: KeyStroke("0", command: true)
        case .grid: KeyStroke("1", command: true)
        case .pairs: KeyStroke("2", command: true)
        case .compareFolders: KeyStroke("3", command: true)
        case .pathBar: KeyStroke("p", command: true, option: true)
        case .help: KeyStroke("?", command: true)
        case .shortcuts: KeyStroke("k", command: true)
        }
    }
}

/// Alle Tastenkürzel, selbst gewählte vor den mitgelieferten. Jede Taste löst höchstens eines aus, und jedes behält immer
/// eine Taste.
public struct KeyBindings: Equatable, Sendable {
    public enum Problem: Equatable, Sendable {
        /// Einzeltaste mit ⌘, ⌥ oder ⌃
        case needsPlainKey
        /// Menübefehl ohne ⌘
        case needsCommand
        /// Ziffern, Zoom und was macOS selbst braucht
        case reserved
        case taken(ShortcutAction)
    }

    private var custom: [ShortcutAction: KeyStroke] = [:]

    public init() {}

    /// Unbekanntes und Unerlaubtes fällt weg. Kommt mit einer neuen Version ein Kürzel dazu, dessen Taste schon selbst
    /// vergeben ist, gilt für das selbst gewählte wieder der Standard.
    public init(saved: [String: String]) {
        for (name, code) in saved {
            guard let action = ShortcutAction(rawValue: name), let stroke = KeyStroke(code: code), Self.isAllowed(stroke, for: action) == nil else { continue }
            custom[action] = stroke
        }
        while let twice = ShortcutAction.allCases.first(where: { a in custom[a] != nil && ShortcutAction.allCases.contains { $0 != a && self[$0] == self[a] } }) {
            custom[twice] = nil
        }
        tidy()
    }

    /// Nur, was vom Standard abweicht
    public var saved: [String: String] { Dictionary(uniqueKeysWithValues: custom.map { ($0.key.rawValue, $0.value.code) }) }

    public subscript(_ action: ShortcutAction) -> KeyStroke { custom[action] ?? action.standard }

    public var isStandard: Bool { custom.isEmpty }
    public func isStandard(_ action: ShortcutAction) -> Bool { custom[action] == nil }

    public func problem(_ stroke: KeyStroke, for action: ShortcutAction) -> Problem? {
        if let p = Self.isAllowed(stroke, for: action) { return p }
        return ShortcutAction.allCases.first { $0 != action && self[$0] == stroke }.map(Problem.taken)
    }

    /// Gehört die Taste schon zu einem anderen Kürzel, bekommt dieses die bisherige. false = nicht erlaubt, nichts geändert
    @discardableResult
    public mutating func assign(_ stroke: KeyStroke, to action: ShortcutAction) -> Bool {
        let old = self[action]
        switch problem(stroke, for: action) {
        case nil: break
        case let .taken(other)?: custom[other] = old
        default: return false
        }
        custom[action] = stroke
        tidy()
        return true
    }

    public mutating func reset(_ action: ShortcutAction) { assign(action.standard, to: action) }
    public mutating func resetAll() { custom = [:] }

    /// Was die gedrückte Taste auslöst. `available` = was es in dieser Ansicht gibt; ein ⇧ zu viel stört nur, wenn es dort
    /// etwas anderes bedeutet.
    public func action(for stroke: KeyStroke, where available: (ShortcutAction) -> Bool = { _ in true }) -> ShortcutAction? {
        func find(_ s: KeyStroke) -> ShortcutAction? { ShortcutAction.allCases.first { self[$0] == s && available($0) } }
        if let exact = find(stroke) { return exact }
        guard stroke.shift, !stroke.command, !stroke.option, !stroke.control else { return nil }
        return find(KeyStroke(stroke.key))
    }

    private mutating func tidy() { custom = custom.filter { $0.key.standard != $0.value } }

    /// Kopieren, Rückgängig, Beenden, Fenster … gehören macOS
    private static let system = Set("acfhmnqvwxz")

    private static func isAllowed(_ s: KeyStroke, for action: ShortcutAction) -> Problem? {
        let isSimple = s.key.isLetter || s.key.isASCII && s.key.isNumber
        if action.isMenu {
            guard s.command else { return .needsCommand }
            guard isSimple || "?.;#/".contains(s.key) else { return .reserved }
            // Mit ⌃ schaltet macOS Vollbild und Seitenleiste
            return system.contains(s.key) || s.control || (s.key == "s" && s.option) ? .reserved : nil
        }
        guard !s.command, !s.option, !s.control else { return .needsPlainKey }
        // 0–5 sind die Sterne
        return isSimple && !"012345".contains(s.key) || " .,;#".contains(s.key) ? nil : .reserved
    }
}

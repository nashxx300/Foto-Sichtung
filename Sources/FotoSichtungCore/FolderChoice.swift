import Foundation

/// Welche Unterordner mitgenommen werden. Eine Angabe gilt für den Ordner und alles darunter, bis ein tieferer Ordner
/// etwas anderes sagt. Ohne Angabe ist ein Ordner dabei - neue Ordner bleiben also nie unbemerkt außen vor.
public struct FolderChoice: Equatable, Sendable {
    /// Schlüssel für Fotos, die direkt im Hauptordner liegen
    public static let own = "."

    /// Standardisierter Pfad des Hauptordners
    public let root: String
    /// Pfad ab dem Hauptordner -> dabei?
    public private(set) var rules: [String: Bool]

    public init(root: String, rules: [String: Bool] = [:]) {
        self.root = root
        self.rules = rules
    }

    public var isEverything: Bool { rules.isEmpty }

    private func relative(_ path: String) -> String? {
        if path == root { return Self.own }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : nil
    }

    private func value(_ key: String) -> Bool {
        if key == Self.own { return rules[key] ?? true }
        var parts = key.split(separator: "/")
        while !parts.isEmpty {
            if let r = rules[parts.joined(separator: "/")] { return r }
            parts.removeLast()
        }
        return true
    }

    /// `dir`: standardisierter Pfad
    public func includes(_ dir: String) -> Bool { relative(dir).map(value) ?? true }

    /// Ordner samt allem darunter mitnehmen oder nicht; der Hauptordner meint nur die Fotos direkt darin
    public mutating func set(_ path: String, _ on: Bool) {
        guard let key = relative(path) else { return }
        rules = rules.filter { $0.key != key && !$0.key.hasPrefix(key + "/") }
        if value(key) != on { rules[key] = on }
    }

    /// Teilt eingelesene Fotos auf, die Reihenfolge bleibt
    public func split(_ sets: [PhotoSet]) -> (included: [PhotoSet], excluded: [PhotoSet]) {
        guard !isEverything else { return (sets, []) }
        var known: [URL: Bool] = [:]
        var result: (included: [PhotoSet], excluded: [PhotoSet]) = ([], [])
        for s in sets {
            let on = known[s.dir] ?? includes(s.dir.standardizedFileURL.path)
            known[s.dir] = on
            if on { result.included.append(s) } else { result.excluded.append(s) }
        }
        return result
    }
}

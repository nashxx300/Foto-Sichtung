import Foundation

/// Unterordner als Baum: Ein Archiv mit Hunderten Ordnern bleibt so übersichtlich. Ein Ordner zählt alles, was darunter
/// liegt. Ordner ohne eigene Fotos und mit nur einem Unterordner werden zusammengezogen („Session/Capture“).
public struct FolderTree: Sendable {
    public struct Node: Identifiable, Hashable, Sendable {
        /// Standardisierter Pfad
        public let id: String
        /// Pfad ab dem darüberliegenden Knoten
        public let parts: [String]
        /// Fotos darin samt Unterordnern
        public let count: Int
        /// Fotos direkt darin
        public let own: Int
        public let children: [Node]
        /// Oberster Ordner der zusammengezogenen Kette („Session“ bei „Session/Capture“)
        public var top: String { parts.dropLast().reduce(id) { p, _ in (p as NSString).deletingLastPathComponent } }
    }

    public struct Row: Identifiable, Hashable, Sendable {
        public let node: Node
        public let depth: Int
        public var id: String { node.id }
    }

    public let nodes: [Node]

    /// `counts`: Fotos je Ordner (standardisierter Pfad). Der Hauptordner selbst gehört nicht dazu.
    public init(root: String, counts: [String: Int]) {
        final class Build { var own = 0; var children: [String: Build] = [:] }
        let top = Build()
        let prefix = root.hasSuffix("/") ? root : root + "/"
        for (path, n) in counts where path.hasPrefix(prefix) {
            var at = top
            for part in path.dropFirst(prefix.count).split(separator: "/").map(String.init) {
                let next = at.children[part] ?? Build()
                at.children[part] = next
                at = next
            }
            at.own += n
        }
        func make(_ b: Build, _ path: String) -> [Node] {
            b.children.map { name, child in
                var parts = [name], at = child
                while at.own == 0, at.children.count == 1, let (n, only) = at.children.first { parts.append(n); at = only }
                let here = path + parts.joined(separator: "/")
                let below = make(at, here + "/")
                return Node(id: here, parts: parts, count: at.own + below.reduce(0) { $0 + $1.count }, own: at.own, children: below)
            }
            .sorted { $0.parts.joined(separator: "/").localizedStandardCompare($1.parts.joined(separator: "/")) == .orderedAscending }
        }
        nodes = make(top, prefix)
    }

    /// Werte je Ordner (Pfad), aufsummiert für jeden Ordner darüber
    public static func withParents<N: AdditiveArithmetic>(_ values: [(path: String, value: N)]) -> [String: N] {
        var out: [String: N] = [:]
        for v in values {
            var path = v.path
            while path != "/", !path.isEmpty {
                out[path, default: .zero] += v.value
                path = (path as NSString).deletingLastPathComponent
            }
        }
        return out
    }

    /// Gruppen je Ordner (Pfad): In wie vielen kommt der Ordner oder etwas darunter vor? Jede zählt je Ordner einmal, auch wenn
    /// mehrere Exemplare darin liegen. `groups`: die Ordner der Exemplare
    public static func groupsPerFolder(_ groups: [Set<String>]) -> [String: Int] {
        var out: [String: Int] = [:]
        for dirs in groups {
            for path in withParents(dirs.map { ($0, 1) }).keys { out[path, default: 0] += 1 }
        }
        return out
    }

    /// Sichtbare Zeilen; `isOpen` entscheidet, was aufgeklappt ist
    public func rows(isOpen: (Node) -> Bool) -> [Row] {
        var out: [Row] = []
        func walk(_ list: [Node], _ depth: Int) {
            for n in list {
                out.append(Row(node: n, depth: depth))
                if !n.children.isEmpty, isOpen(n) { walk(n.children, depth + 1) }
            }
        }
        walk(nodes, 0)
        return out
    }

    /// Alle Knoten zusammen (aufgeklappt)
    public var size: Int { rows { _ in true }.count }
}

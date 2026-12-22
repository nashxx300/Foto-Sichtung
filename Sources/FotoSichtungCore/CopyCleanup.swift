import Foundation

/// „Alle Kopien aussortieren“ in „Nebeneinander“: welche Exemplare weg sollen und welche dafür bleiben müssen. Plant nur,
/// ohne Dateizugriff - vor dem Aussortieren wird jedes Exemplar noch einmal mit dem bleibenden verglichen.
public enum CopyCleanup {
    /// Ein Exemplar einer Gruppe gleicher Fotos
    public struct Member: Sendable {
        public let path: String
        /// nil = liegt nicht in der Ansicht: darf bleiben, aber nicht aussortiert werden
        public let set: PhotoSet?

        public init(path: String, set: PhotoSet?) {
            self.path = path
            self.set = set
        }
    }

    public enum Choice: Hashable, Sendable {
        /// Überall die Kopien, das Original bleibt
        case copies
        /// Alles in diesem Ordner (Pfad), was es außerhalb auch gibt - auch wenn die App es für das Original hält
        case folder(String)
        /// Genau diese Sets (Ids)
        case selected(Set<String>)
    }

    public struct Step: Sendable {
        public let reject: PhotoSet
        /// Pfade der Exemplare, die bleiben, das Original zuerst. Leer = es bliebe keines.
        public let keepers: [String]
    }

    public struct Option: Identifiable, Sendable {
        public let choice: Choice
        public let photos: Int
        public let videos: Int
        public let bytes: Int64
        public var id: Choice { choice }
        public var count: Int { photos + videos }

        init(_ choice: Choice, _ sets: [PhotoSet]) {
            self.choice = choice
            videos = sets.count { $0.isVideo }
            photos = sets.count - videos
            bytes = sets.reduce(0) { $0 + $1.totalSize }
        }
    }

    /// `groups`: je Gruppe das Original zuerst. Schon Aussortiertes ist erledigt und zählt auch nicht als bleibend.
    public static func steps(_ groups: [[Member]], _ choice: Choice) -> [Step] {
        var seen = Set<String>()
        return groups.flatMap { group -> [Step] in
            let goes = group.indices.filter { i in
                guard let s = group[i].set else {
                    // Außerhalb der Ansicht, aber im gewählten Ordner: bleibt zwar, ist aber kein Ersatz „außerhalb“
                    if case .folder(let dir) = choice { return isInside(group[i].path, dir) }
                    return false
                }
                switch choice {
                case .copies: return i > 0
                case .folder(let dir): return isInside(group[i].path, dir)
                case .selected(let ids): return ids.contains(s.id)
                }
            }
            let gone = Set(goes)
            let keepers = group.indices.filter { !gone.contains($0) && group[$0].set?.rating != 1 && group[$0].set?.rating != -1 }.map { group[$0].path }
            return goes.compactMap { i in
                guard let s = group[i].set, s.rating != 1, seen.insert(s.id).inserted else { return nil }
                if keepers.isEmpty, case .folder = choice { return nil }
                return Step(reject: s, keepers: keepers)
            }
        }
    }

    /// Auswahl für den Dialog: zuerst „die Kopien“, dann die Ordner, in denen sich Exemplare einer Gruppe unterscheiden
    /// („Backup“ bei „Fotos/Reise/a.jpg“ und „Backup/Reise/a.jpg“), der mit den meisten Fotos zuerst
    public static func options(_ groups: [[Member]]) -> [Option] {
        var sides = Set<String>()
        for group in groups {
            let dirs = group.map { Array(URL(fileURLWithPath: $0.path).deletingLastPathComponent().pathComponents) }
            guard var common = dirs.first?.count else { continue }
            for d in dirs.dropFirst() { common = min(common, zip(dirs[0], d).prefix { $0 == $1 }.count) }
            for d in dirs where d.count > common { sides.insert(NSString.path(withComponents: Array(d.prefix(common + 1)))) }
        }
        var sets: [String: [PhotoSet]] = [:]
        for group in groups {
            // Nur Ordner, die über einem Exemplar dieser Gruppe liegen
            var candidates = Set<String>()
            for m in group {
                var dir = (m.path as NSString).deletingLastPathComponent
                while dir != "/", !dir.isEmpty {
                    if sides.contains(dir) { candidates.insert(dir) }
                    dir = (dir as NSString).deletingLastPathComponent
                }
            }
            for dir in candidates { sets[dir, default: []] += steps([group], .folder(dir)).map(\.reject) }
        }
        let folders = sets.filter { !$0.value.isEmpty }.map { Option(.folder($0.key), $0.value) }.sorted { a, b in
            guard a.count == b.count, case .folder(let x) = a.choice, case .folder(let y) = b.choice else { return a.count > b.count }
            return x.localizedStandardCompare(y) == .orderedAscending
        }
        let copies = Option(.copies, steps(groups, .copies).filter { !$0.keepers.isEmpty }.map(\.reject))
        return (copies.count > 0 ? [copies] : []) + folders
    }

    private static func isInside(_ path: String, _ dir: String) -> Bool { path.hasPrefix(dir.hasSuffix("/") ? dir : dir + "/") }
}

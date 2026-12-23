import Foundation

/// Einen einzelnen Unterordner frisch von der Platte lesen und in die vorhandene Liste einsetzen - nach dem Aufräumen im
/// Finder oder in einem anderen Programm, ohne den ganzen Hauptordner neu einzulesen.
public enum FolderRefresh {
    /// Was sich gegenüber der alten Liste geändert hat
    public struct Changes: Equatable, Sendable {
        /// Nicht mehr im Ordner
        public var gone: Set<String> = []
        public var added: Set<String> = []
        /// Andere Dateien, Größe, Datum oder Sterne
        public var changed: Set<String> = []
        public var isEmpty: Bool { gone.isEmpty && added.isEmpty && changed.isEmpty }
    }

    /// Alle Fotos im Ordner `path` (`plainPath`) samt Unterordnern, Sterne schon gelesen. Leer, wenn es den Ordner nicht mehr gibt.
    /// nil = nicht sicher lesbar (Laufwerk weg, Netz unterbrochen): dann die alte Liste behalten, sonst sähe das wie gelöscht aus.
    /// `cache` nur auf Netzlaufwerken. Blockiert - im Hintergrund aufrufen.
    public static func read(_ path: String, in root: URL, isLocal: Bool, cache: ReadCache?) -> [PhotoSet]? {
        guard let inside = OfflineIndex.relative(path, to: root.plainPath), !inside.isEmpty, let before = Scanner.identity(root) else { return nil }
        // Vom Hauptordner aus, damit die Pfade (und damit die Ids) dieselben sind wie beim ganzen Einlesen
        let folder = root.appendingPathComponent(inside, isDirectory: true)
        var st = stat()
        if stat(folder.path, &st) != 0 {
            let isMissing = errno == ENOENT || errno == ENOTDIR
            return isMissing && Scanner.identity(root) == before ? [] : nil
        }
        var report = isLocal ? Scanner.report(root: folder, recursive: true) : Scanner.list(root: folder, recursive: true, cache: cache)
        if !isLocal {
            var news: [String: Reading] = [:]
            let result = ContentReader(report, root: folder, cache: cache).run(pause: 0.2) { found, _ in news.merge(found) { _, new in new } }
            guard !result.isLost, !result.isCancelled else { return nil }
            report.unreadable += result.unreadable
            for i in report.sets.indices { news[report.sets[i].id]?.apply(to: &report.sets[i]) }
            // Ohne Lesefehler ungelesen heißt: in der Zwischenzeit gelöscht
            if report.unreadable.isEmpty { report.sets.removeAll { !$0.isRead } }
        }
        guard report.unreadable.isEmpty, Scanner.identity(root) == before else { return nil }
        return report.sets
    }

    /// Liegt der Ordner `dir` in `path` (beide `plainPath`)?
    public static func contains(_ path: String, _ dir: String) -> Bool { dir == path || dir.hasPrefix(path + "/") }

    /// Ersetzt in `old` alles aus `path` durch `fresh`. Bekannte Fotos behalten ihren Platz, neue kommen ans Ende.
    /// `keep`: Fotos, deren Stand in der Liste neuer ist als der gelesene (eben bewertet).
    public static func merge(_ old: [PhotoSet], with fresh: [PhotoSet], in path: String, keep: Set<String> = []) -> (sets: [PhotoSet], changes: Changes) {
        var changes = Changes()
        var open = Dictionary(fresh.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var inFolder: [URL: Bool] = [:]
        var out: [PhotoSet] = []
        out.reserveCapacity(old.count)
        for s in old {
            let hit = inFolder[s.dir] ?? contains(path, s.dir.plainPath)
            inFolder[s.dir] = hit
            guard hit else { out.append(s); continue }
            guard let new = open.removeValue(forKey: s.id) else { changes.gone.insert(s.id); continue }
            if keep.contains(s.id) { out.append(s); continue }
            if differs(s, new) { changes.changed.insert(s.id) }
            out.append(new)
        }
        for s in fresh where open.removeValue(forKey: s.id) != nil {
            changes.added.insert(s.id)
            out.append(s)
        }
        return (out, changes)
    }

    private static func differs(_ a: PhotoSet, _ b: PhotoSet) -> Bool {
        a.rating != b.rating || a.primarySize != b.primarySize || a.totalSize != b.totalSize || a.modified != b.modified
            || Set(a.allFiles.map(\.path)) != Set(b.allFiles.map(\.path))
    }
}

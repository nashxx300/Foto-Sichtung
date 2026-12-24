import Foundation

/// Begleitdateien (Sterne, Bearbeitungen, Vorschauen), neben denen ihr Foto fehlt - meist weil es im Finder oder in einem
/// anderen Programm gelöscht, verschoben oder umbenannt wurde. Entschieden wird nur über Dateinamen, geöffnet wird nichts.
/// Im Zweifel ist eine Datei nicht verwaist: Jede unbekannte Datei gleichen Namens gilt als ihr Foto.
public struct OrphanFiles: Sendable {
    public enum Kind: Sendable, CaseIterable, Hashable {
        /// Vorschauen aus Begleitordnern - entstehen von selbst neu
        case previews
        /// Zweitfassung, die ein Abgleich angelegt hat; Foto und eigentliche Datei sind da
        case conflicts
        /// Bearbeitungen, deren Foto es im ganzen geöffneten Ordner nicht mehr gibt
        case edits
        /// Das Foto liegt (wohl) anderswo - vielleicht nur verschoben, deshalb nie auf einmal löschen
        case moved
    }

    public struct File: Hashable, Sendable, Identifiable {
        public let url: URL
        public let size: Int64
        public let kind: Kind
        /// Wo ein Foto dieses Namens liegt
        public let photo: URL?
        public var id: URL { url }
        /// Ordner des fehlenden Fotos
        public let folder: URL
    }

    public private(set) var files: [File] = []
    /// Ein Teil ließ sich nicht lesen: Dann kann jedes Foto noch da sein
    public private(set) var isIncomplete = false

    public func of(_ kind: Kind) -> [File] { files.filter { $0.kind == kind } }

    public static func total(_ files: [File]) -> StorageTotal {
        StorageTotal(count: files.count, bytes: files.reduce(0) { $0 + $1.size })
    }

    private struct Entry {
        let url: URL
        let name: String
        let size: Int64
        var ext: String { url.pathExtension.lowercased() }
    }

    private struct Folder {
        let dir: URL
        var files: [Entry] = []
        /// Alles, was ein Foto sein könnte: Namen mit und ohne Endung, klein geschrieben
        var names = Set<String>()
        var stems = Set<String>()
        var hasMedia = false
    }

    /// `includes`: Ordner, aus denen gemeldet wird. Gesucht werden die Fotos trotzdem überall.
    public static func find(root: URL, recursive: Bool = true, includes: (URL) -> Bool = { _ in true }) -> OrphanFiles {
        var result = OrphanFiles()
        result.isIncomplete = !recursive
        let dirs = Scanner.directories(root: root, recursive: recursive, failed: { _, _ in result.isIncomplete = true })
        var folders: [Folder] = []
        var photos: [String: URL] = [:]
        for dir in dirs {
            if Task.isCancelled { return OrphanFiles() }
            guard let folder = read(dir, photos: &photos) else { result.isIncomplete = true; continue }
            folders.append(folder)
        }
        let sideTypes = Erweiterungen.begleitendungen.union(["xmp"])
        for f in folders where includes(f.dir) {
            if Task.isCancelled { return OrphanFiles() }
            // XMP-Dateien gibt es auch als Vorlagen in ganz anderen Ordnern
            if f.hasMedia || isPhotoFolder(f.dir) {
                let beside = Set(f.files.map(\.name))
                for e in f.files where sideTypes.contains(e.ext) {
                    result.add(e, f, beside: beside, own: f.names.union(f.stems), photos: photos, preview: false)
                }
            }
            for b in Erweiterungen.begleitordner {
                let sub = f.dir.appendingPathComponent(b.name, isDirectory: true)
                guard !Deleter.isSymlink(sub), b.erkennen(sub) else { continue }
                guard let inside = tree(sub) else { result.isIncomplete = true; continue }
                for (_, entries) in inside {
                    let beside = Set(entries.map(\.name))
                    for e in entries where b.endungen.contains(e.ext) || e.ext == "xmp" {
                        // „<Bilddateiname>.<…>“ - nur solche Dateien gehören zu einem Foto
                        let relative = e.url.plainComponents.dropFirst(f.dir.plainComponents.count)
                        result.add(e, f, beside: beside, own: f.names, photos: photos,
                                   preview: Erweiterungen.istVorschau(Array(relative)), needsImageName: true)
                    }
                }
            }
        }
        // Fehlt ein Teil, ist „gibt es nicht mehr“ nicht belegt
        if result.isIncomplete {
            result.files = result.files.map { $0.kind == .edits ? File(url: $0.url, size: $0.size, kind: .moved, photo: nil, folder: $0.folder) : $0 }
        }
        result.files.sort { $0.url.path < $1.url.path }
        return result
    }

    private mutating func add(_ e: Entry, _ f: Folder, beside: Set<String>, own: Set<String>, photos: [String: URL], preview: Bool,
                              needsImageName: Bool = false) {
        let conflict = Self.conflictBases(e.name)
        // „conflict“ in unbekannter Schreibweise: lieber nicht anfassen
        if conflict == nil, e.name.contains("conflict") { return }
        let bases = conflict ?? [e.name]
        let prefixes = bases.flatMap(Self.prefixes)
        if needsImageName, !prefixes.contains(where: { FileKinds.isMedia(($0 as NSString).pathExtension) }) { return }
        func note(_ kind: Kind, _ photo: URL? = nil) { files.append(File(url: e.url, size: e.size, kind: kind, photo: photo, folder: f.dir)) }
        if prefixes.contains(where: own.contains) {
            guard conflict != nil else { return }
            if preview { note(.previews) } else if bases.contains(where: beside.contains) { note(.conflicts) }
            return
        }
        if preview { note(.previews); return }
        if let photo = prefixes.lazy.compactMap({ photos[$0] }).first { note(.moved, photo); return }
        // Gleicher Name mit anderer, unbekannter Endung
        if prefixes.contains(where: { f.stems.contains($0) }) { note(.moved); return }
        note(.edits)
    }

    /// „foto.NEF.cos“ -> „foto.nef“, „foto“
    private static func prefixes(_ name: String) -> [String] {
        var out: [String] = [], rest = name
        while let dot = rest.lastIndex(of: "."), dot > rest.startIndex {
            rest = String(rest[..<dot])
            out.append(rest)
        }
        return out
    }

    private static let conflict = try! NSRegularExpression(pattern: #"^(.+)_[a-z]{3}-\d{2}-\d{6}-\d{4}_[a-z]*conflict[^.]*(\.[^.]+)$"#)

    /// „foto_Mein_Mac_Aug-02-225427-2026_Conflict.xmp“ -> alles, was die eigentliche Datei sein kann: Der Rechnername darf selbst
    /// Unterstriche enthalten. nil = keine Konfliktkopie
    static func conflictBases(_ name: String) -> [String]? {
        let name = name.lowercased()
        guard let m = conflict.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
              let head = Range(m.range(at: 1), in: name), let ext = Range(m.range(at: 2), in: name) else { return nil }
        let whole = name[head]
        let bases = whole.indices.filter { whole[$0] == "_" && $0 > whole.startIndex }.map { String(whole[..<$0]) + name[ext] }
        return bases.isEmpty ? nil : bases
    }

    // MARK: Lesen

    private static let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]

    private static func read(_ dir: URL, photos: inout [String: URL]) -> Folder? {
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys) else { return nil }
        let sideTypes = Erweiterungen.begleitendungen.union(["xmp"])
        var f = Folder(dir: dir)
        for u in items {
            var name = u.lastPathComponent.lowercased()
            if name.hasPrefix(".") {
                // Platzhalter einer Datei, die nur in der Cloud liegt: „.foto.NEF.icloud“
                guard name.hasSuffix(".icloud"), !name.hasPrefix("._") else { continue }
                name = String(name.dropFirst().dropLast(7))
            }
            let ext = (name as NSString).pathExtension
            if sideTypes.contains(ext) {
                guard let e = entry(u) else { continue }
                f.files.append(e)
                continue
            }
            f.names.insert(name)
            f.stems.formUnion(prefixes(name))
            guard FileKinds.isMedia(ext) else { continue }
            f.hasMedia = true
            for key in [name, (name as NSString).deletingPathExtension] where photos[key] == nil { photos[key] = u }
        }
        return f
    }

    private static func entry(_ u: URL) -> Entry? {
        guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { return nil }
        return Entry(url: u, name: u.lastPathComponent.lowercased(), size: Int64(v.fileSize ?? 0))
    }

    /// Dateien eines Begleitordners je Unterordner, nil = nicht ganz lesbar
    private static func tree(_ sub: URL) -> [URL: [Entry]]? {
        var ok = true
        var out: [URL: [Entry]] = [:]
        let en = FileManager.default.enumerator(at: sub, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) { _, _ in ok = false; return true }
        while let u = en?.nextObject() as? URL {
            if let e = entry(u) { out[u.deletingLastPathComponent(), default: []].append(e) }
        }
        return ok && en != nil ? out : nil
    }

    private static func isPhotoFolder(_ dir: URL) -> Bool {
        dir.plainComponents.contains { ["capture", "selects", "output", "trash"].contains($0.lowercased()) }
    }

    // MARK: Löschen

    public struct Removal: Sendable {
        public var done = Set<URL>()
        public var errors: [String] = []
    }

    /// In den Papierkorb (auf Netzlaufwerken in den Ersatz-Papierkorb), nie endgültig. Vorher mit `find` frisch prüfen.
    /// `trash` nur für Tests.
    public static func remove(_ files: [File], trash: URL? = nil, progress: (@Sendable (Int) -> Void)? = nil) -> Removal {
        var result = Removal(), seen = 0
        for (dir, group) in Dictionary(grouping: files, by: { $0.url.deletingLastPathComponent() }).sorted(by: { $0.key.path < $1.key.path }) {
            let network = Deleter.networkTrashDir(for: dir)
            for f in group {
                do {
                    if let trash {
                        try Deleter.moveSet([(f.url, trash)], base: trash)
                    } else if let network {
                        try Deleter.moveSet([(f.url, try Deleter.mirroredDir(for: f.url, in: network))], base: network)
                    } else {
                        try FileManager.default.trashItem(at: f.url, resultingItemURL: nil)
                    }
                    result.done.insert(f.url)
                } catch {
                    result.errors.append("\(f.url.lastPathComponent): \(error.localizedDescription)")
                }
                seen += 1
                if seen % 25 == 0 { progress?(seen) }
            }
        }
        return result
    }
}

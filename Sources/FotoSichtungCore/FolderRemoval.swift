import Foundation

/// Einen ganzen Ordner löschen, dessen Fotos alle nachweislich woanders liegen (`FolderComparison.removalBlockers`).
/// Hier steht nur, ob der **Ordner selbst** mit weg darf: nie, wenn darin noch etwas liegt, das nicht zu den
/// geprüften Fotos gehört, und nie ein Ordner, den Mac, Archiv oder eine Session brauchen.
public enum FolderRemoval {
    /// Dateien, die Finder, Windows und NAS-Systeme von selbst anlegen. Andere versteckte Dateien zählen als Inhalt.
    static func isSystemFile(_ name: String) -> Bool {
        [".DS_Store", ".localized", "Icon\r", "Thumbs.db", "desktop.ini", "@eaDir"].contains(name) || name.hasPrefix("._")
    }

    /// Was außer den Dateien von `sets` noch im Ordner liegt (mit Unterordnern). Was sich nicht lesen lässt, zählt mit:
    /// im Zweifel bleibt der Ordner.
    public static func leftovers(in folder: URL, besides sets: [PhotoSet]) -> [URL] {
        let fm = FileManager.default
        var realDirs: [URL: String] = [:]
        func path(_ file: URL) -> String {
            let dir = file.deletingLastPathComponent()
            let real = realDirs[dir] ?? dir.resolvingSymlinksInPath().path
            realDirs[dir] = real
            return (real + "/" + file.lastPathComponent).precomposedStringWithCanonicalMapping
        }
        let known = Set(sets.flatMap(\.allFiles).map(path))
        var rest: [URL] = []
        var open = [folder]
        while let dir = open.popLast() {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
                rest.append(dir)
                continue
            }
            for item in items where !isSystemFile(item.lastPathComponent) {
                let v = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if v?.isDirectory == true, v?.isSymbolicLink != true {
                    open.append(item)
                } else if !known.contains(path(item)) {
                    rest.append(item)
                }
            }
        }
        return rest.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// Warum dieser Ordner nicht als Ganzes gelöscht werden darf, sonst nil. `protected`: Orte wie „Bilder“ oder das
    /// Archiv - weder sie selbst noch ein Ordner, der sie enthält.
    public static func problem(_ folder: URL, protected: [URL]) -> String? {
        if Deleter.isSymlink(folder) { return String(localized: "Das ist nur ein Verweis auf einen anderen Ordner.") }
        if PhotosLibrary.contains(folder) { return String(localized: "Der Ordner gehört zur Fotos-App.") }
        let real = folder.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        if real.count < 3 || (try? folder.resourceValues(forKeys: [.isVolumeKey]))?.isVolume == true {
            return String(localized: "Das ist ein ganzes Laufwerk.")
        }
        // Das Mac-Dateisystem unterscheidet Groß- und Kleinschreibung nicht
        let lower = real.map { $0.lowercased() }
        if protected.contains(where: {
            $0.resolvingSymlinksInPath().standardizedFileURL.pathComponents.map { $0.lowercased() }.starts(with: lower)
        }) { return String(localized: "„\(folder.lastPathComponent)“ ist ein fester Ort und bleibt.") }
        if ["capture", "selects", "output", "trash", "variants"].contains(lower.last ?? "") {
            return String(localized: "„\(folder.lastPathComponent)“ gehört zu einer Session und wird dort gebraucht.")
        }
        return nil
    }

    /// Ordner, mit dem man `folder` vergleichen muss, um seine Originale zu finden: der gemeinsame Ordner aller
    /// Originale. Enthält der auch `folder` selbst, der Ordner mit den meisten Originalen.
    public static func counterpart(of folder: URL, originals: [URL]) -> URL? {
        let own = folder.standardizedFileURL.pathComponents
        let dirs = originals.map { $0.deletingLastPathComponent().standardizedFileURL.pathComponents }.filter { !$0.starts(with: own) }
        guard var common = dirs.first else { return nil }
        for d in dirs { common = zip(common, d).prefix { $0 == $1 }.map(\.0) }
        if !own.starts(with: common) { return URL(fileURLWithPath: NSString.path(withComponents: common)) }
        let counts = Dictionary(dirs.map { (NSString.path(withComponents: $0), 1) }, uniquingKeysWith: +)
        return counts.filter { !own.starts(with: URL(fileURLWithPath: $0.key).pathComponents) }
            .max { ($0.value, $1.key) < ($1.value, $0.key) }.map { URL(fileURLWithPath: $0.key) }
    }
}

import Foundation

/// `Trash`-Ordner der Sessions: Bildbearbeitungsprogramme legen Gelöschtes dort nur ab. Es belegt weiter Platz, bis es
/// jemand wirklich löscht.
public struct SessionTrash: Identifiable, Hashable, Sendable {
    /// Der `Trash`-Ordner selbst, auch für Fotos in Ordnern darin
    public let folder: URL
    public var total: StorageTotal
    public var id: String { folder.standardizedFileURL.path }
    /// Ordner, zu dem der Papierkorb gehört
    public var session: URL { folder.deletingLastPathComponent() }

    /// `Trash`-Ordner, in dem `dir` liegt oder der es selbst ist
    public static func folder(of dir: URL) -> URL? {
        let comps = dir.standardizedFileURL.pathComponents
        guard let i = comps.firstIndex(of: "Trash") else { return nil }
        return URL(fileURLWithPath: NSString.path(withComponents: Array(comps[...i])), isDirectory: true)
    }

    /// Alle, in denen Fotos liegen, die größten zuerst
    public static func all(in sets: [PhotoSet]) -> [SessionTrash] {
        var folders: [URL: URL?] = [:], found: [String: SessionTrash] = [:]
        for s in sets {
            // Je Ordner nur einmal nachsehen - für jedes von 30.000 Fotos einzeln dauerte es zu lange
            let known = folders[s.dir]
            let trash = known ?? folder(of: s.dir)
            if known == nil { folders[s.dir] = .some(trash) }
            guard let trash else { continue }
            found[trash.path, default: SessionTrash(folder: trash, total: .init())].total.add(s)
        }
        return found.values.sorted { $0.total.bytes != $1.total.bytes ? $0.total.bytes > $1.total.bytes : $0.id < $1.id }
    }

    /// „Alle löschen“ lässt dieses Foto liegen: mit 2 oder mehr Sternen oder grün will man es wohl behalten
    public static func keeps(_ s: PhotoSet) -> Bool { (s.rating ?? 0) >= 2 || s.isGreen }
}

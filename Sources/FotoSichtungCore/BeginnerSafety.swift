import Foundation

/// Cloud-Ordner (iCloud Drive, OneDrive, Dropbox, …): Löschen wirkt dort auf allen Geräten.
public enum CloudStorage: Equatable, Sendable {
    case iCloud
    /// Anbieter unter `~/Library/CloudStorage/<Name>-…`
    case other(String)

    public var name: String {
        switch self {
        case .iCloud: "iCloud Drive"
        case .other(let name): name
        }
    }

    /// nil = kein (erkennbarer) Cloud-Ordner. Das iCloud-Merkmal wird nur unter `home` abgefragt, damit auf
    /// Netzlaufwerken kein zusätzlicher Dateizugriff entsteht.
    public static func of(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> CloudStorage? {
        let comps = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let homeComps = home.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        guard comps.starts(with: homeComps) else { return nil }
        let rest = Array(comps.dropFirst(homeComps.count))
        if rest.starts(with: ["Library", "Mobile Documents"]) { return .iCloud }
        if rest.starts(with: ["Library", "CloudStorage"]), rest.count > 2 {
            return .other(rest[2].split(separator: "-").first.map(String.init) ?? rest[2])
        }
        // „Schreibtisch & Dokumente“ in iCloud liegen weiter unter ~/Desktop und ~/Documents
        return FileManager.default.isUbiquitousItem(at: url) ? .iCloud : nil
    }

    /// Datei liegt nur in der Cloud, belegt hier also keinen Platz (Löschen schafft keinen)
    public static func isPlaceholder(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && st.st_flags & UInt32(SF_DATALESS) != 0
    }
}

/// Mediathek der Apple-Fotos-App. Ihre Dateien darf die App nie anfassen - sie wird nur erkannt, damit
/// niemand vor „Keine Fotos gefunden“ steht.
public enum PhotosLibrary {
    public static let ext = "photoslibrary"

    /// Mediatheken direkt in `folder`
    public static func inFolder(_ folder: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return items.filter { $0.pathExtension.lowercased() == ext }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// `url` ist eine Mediathek oder liegt darin
    public static func contains(_ url: URL) -> Bool {
        url.resolvingSymlinksInPath().pathComponents.contains { ($0 as NSString).pathExtension.lowercased() == ext }
    }
}

/// „3 Fotos“, „1 Video“, „5 Fotos und Videos“ - statt „Sets“
public enum MediaCount {
    public static func text(photos: Int, videos: Int) -> String {
        switch (photos, videos) {
        case (_, 0): photos == 1 ? String(localized: "1 Foto") : String(localized: "\(photos) Fotos")
        case (0, _): videos == 1 ? String(localized: "1 Video") : String(localized: "\(videos) Videos")
        default: String(localized: "\(photos + videos) Fotos und Videos")
        }
    }

    public static func text(_ sets: some Sequence<PhotoSet>) -> String {
        var photos = 0, videos = 0
        for s in sets { if s.isVideo { videos += 1 } else { photos += 1 } }
        return text(photos: photos, videos: videos)
    }
}

import Foundation
import ImageIO

/// Was „Grüne Auswahl als Session kopieren“ tun würde. Nur ein Wert: Die Auswahl darf geändert werden, erst
/// `SessionCopy.execute` schreibt. Die ursprüngliche Session wird immer nur gelesen.
public struct SessionCopyPlan: Identifiable, Sendable {
    /// Stand eines Sets in einer schon vorhandenen Auswahl
    public enum Status: Equatable, Sendable {
        /// Fehlt dort noch ganz
        case new
        /// Alles dort ist unverändert, im Original kamen Dateien dazu (z.B. eine neue Sidecar) - nur diese werden ergänzt
        case incomplete
        /// Vollständig und gleich
        case present
        /// Original oder Kopie wurde inzwischen geändert (Dateinamen) - bleibt, wie es ist, und wird nur gemeldet
        case changed([String])
    }

    struct File: Sendable {
        let source: URL
        /// Pfad ab der Session, z.B. ["Capture", "foto.xmp"] oder ["Capture", "<Begleitordner>", "…", "foto.NEF.xyz"]
        let relative: [String]
        let stamp: FolderComparison.Stamp
    }

    public struct Item: Identifiable, Sendable {
        public let set: PhotoSet
        public let status: Status
        /// Noch zu kopierende Dateien (leer bei `.present` und `.changed`)
        let files: [File]
        /// Alle Dateien des Sets in der Session beim Planen (zum Prüfen vor dem Kopieren)
        let all: [File]
        public var id: String { self.set.id }
        public var bytes: Int64 { files.reduce(0) { $0 + $1.stamp.size } }
        public var fileCount: Int { files.count }
    }

    /// Export in `Output` oder gleichnamige Version in `Capture`/`Selects` zu einem grünen Foto
    public struct Version: Identifiable, Sendable {
        public let item: Item
        /// Grüne Fotos (`photos`), zu denen sie gehört
        public let owners: [String]
        public let isExport: Bool
        /// Der Name passt, die Aufnahmezeit nicht (oder sie fehlt bei einem nur ähnlichen Namen) - nicht vorausgewählt
        public let isUncertain: Bool
        public var id: String { item.id }
    }

    public let id = UUID()
    public let session: URL
    public let destination: URL
    /// Die Auswahl gibt es schon, sie wird nur ergänzt
    public let destinationExists: Bool

    /// Grüne Fotos aus `Capture` und `Selects`, nach Pfad sortiert
    public let photos: [Item]
    public let versions: [Version]
    /// Grüne Exporte ohne grünes Original - nicht vorausgewählt
    public let orphans: [Item]
    /// Grün, aber zugleich aussortiert (1★ oder abgelehnt) - werden nie kopiert
    public let rejected: [PhotoSet]
    /// Grün, liegt aber weder in `Capture` noch in `Selects` oder `Output` - wird nicht kopiert
    public let outside: [PhotoSet]
    /// Liegt in der vorhandenen Auswahl, ist im Original aber nicht mehr grün oder aussortiert (Sets der Kopie) - bleibt dort
    public let noLongerGreen: [PhotoSet]

    public let disk: DiskSpace?
    /// Original und Kopie teilen sich auf derselben SSD zunächst den Speicher (APFS-Klon)
    public let sharesStorage: Bool
    /// Session-Datei (`Erweiterungen.sessiondatei`), falls eindeutig
    public let sessionFile: URL?

    /// Abgewählte Fotos bzw. Versionen und zusätzlich angehakte unsichere Versionen und `orphans` (Set-ids)
    private var excluded: Set<String> = []
    private var included: Set<String> = []
    /// Nur, was der Nutzer selbst an- oder abgewählt hat (Set-id -> an/aus) - für ein neu geplantes Ergebnis
    public private(set) var choices: [String: Bool] = [:]
    private let uncertainIDs: Set<String>
    /// Session-Datei unter dem neuen Session-Namen mitkopieren
    public var includeSessionFile = false

    init(session: URL, destination: URL, destinationExists: Bool, photos: [Item], versions: [Version], orphans: [Item],
         rejected: [PhotoSet], outside: [PhotoSet], noLongerGreen: [PhotoSet], disk: DiskSpace?, sharesStorage: Bool,
         sessionFile: URL?) {
        self.session = session
        self.destination = destination
        self.destinationExists = destinationExists
        self.photos = photos
        self.versions = versions
        self.orphans = orphans
        self.rejected = rejected
        self.outside = outside
        self.noLongerGreen = noLongerGreen
        self.disk = disk
        self.sharesStorage = sharesStorage
        self.sessionFile = sessionFile
        uncertainIDs = Set(versions.filter(\.isUncertain).map(\.id) + orphans.map(\.id))
    }

    // MARK: Auswahl

    /// Für Fotos, Versionen und `orphans`. Versionen hängen zusätzlich an ihrem Foto: Wird es abgewählt, bleiben sie weg.
    public mutating func setSelected(_ on: Bool, _ id: String) {
        choices[id] = on
        if uncertainIDs.contains(id) {
            if on { included.insert(id) } else { included.remove(id) }
        } else {
            if on { excluded.remove(id) } else { excluded.insert(id) }
        }
    }

    public func isSelected(_ id: String) -> Bool { uncertainIDs.contains(id) ? included.contains(id) : !excluded.contains(id) }
    public func isSelected(_ v: Version) -> Bool { isSelected(v.id) && v.owners.contains { isSelected($0) } }

    public var selectedPhotos: [Item] { photos.filter { isSelected($0.id) } }
    public func versions(of photoID: String) -> [Version] { versions.filter { $0.owners.contains(photoID) } }
    public var uncertain: [Version] { versions.filter(\.isUncertain) }

    /// Ausgewählte Fotos ohne sicheren Export in `Output`
    public var withoutExport: [Item] {
        let exported = Set(versions.filter { $0.isExport && !$0.isUncertain }.flatMap(\.owners))
        return selectedPhotos.filter { !exported.contains($0.id) }
    }

    /// Fotos, bei denen sich die Farbquellen widersprechen (Text in `set.color.conflict`)
    public var conflicts: [Item] { photos.filter { $0.set.color.conflict != nil } }

    /// Alle gewählten Sets, auch solche ohne zu kopierende Dateien (zum Prüfen vor dem Kopieren)
    var selectedItems: [Item] {
        selectedPhotos + versions.filter { isSelected($0) }.map(\.item) + orphans.filter { isSelected($0.id) }
    }

    /// In der vorhandenen Auswahl anders als im Original - werden nicht überschrieben
    public var changed: [Item] {
        selectedItems.filter { if case .changed = $0.status { true } else { false } }
    }

    // MARK: Umfang

    /// Zu kopierende Dateien samt Ziel ab der neuen Session
    var files: [File] {
        var out = selectedItems.flatMap(\.files)
        if let f = sessionFileToCopy { out.append(f) }
        return out
    }

    private var sessionFileToCopy: File? {
        guard includeSessionFile, let db = sessionFile, let ext = Erweiterungen.sessiondatei?.endung,
              let stamp = FolderComparison.Stamp(db.path) else { return nil }
        let name = destination.lastPathComponent + "." + ext
        guard !SessionCopy.exists(destination.appendingPathComponent(name)) else { return nil }
        return File(source: db, relative: [name], stamp: stamp)
    }

    /// Fotos, von denen wirklich etwas kopiert wird (bei einer vorhandenen Auswahl nur die neuen und ergänzten)
    public var photosToCopy: [Item] { selectedPhotos.filter { !$0.files.isEmpty } }
    public var exportsToCopy: Int {
        versions.filter { $0.isExport && isSelected($0) && !$0.item.files.isEmpty }.count
            + orphans.filter { isSelected($0.id) && !$0.files.isEmpty }.count
    }
    public var fileCount: Int { files.count }
    public var bytes: Int64 { files.reduce(0) { $0 + $1.stamp.size } }
    public var cloudOnly: [URL] { files.map(\.source).filter(CloudStorage.isPlaceholder) }

    /// Warum jetzt nicht kopiert werden kann, sonst nil. Hängt von der Auswahl ab.
    public var blocker: String? {
        let files = files
        if photos.isEmpty && orphans.isEmpty { return String(localized: "In dieser Session ist kein Foto grün markiert.") }
        if files.isEmpty {
            return destinationExists ? String(localized: "Es gibt nichts Neues zu kopieren.") : String(localized: "Es ist kein Foto ausgewählt.")
        }
        if includeSessionFile, let p = SessionCopy.sessionFileProblem(sessionFile) { return p }
        let cloud = files.filter { CloudStorage.isPlaceholder($0.source) }.count
        if cloud > 0 {
            return cloud == 1 ? String(localized: "1 Datei liegt nur in der Cloud. Bitte zuerst im Finder laden (Rechtsklick → „Jetzt laden“).")
                : String(localized: "\(cloud) Dateien liegen nur in der Cloud. Bitte zuerst im Finder laden (Rechtsklick → „Jetzt laden“).")
        }
        // Etwas Luft lassen - eine randvolle Platte macht auch andere Programme unbrauchbar
        if !sharesStorage, let disk, disk.free < bytes + 500_000_000 { return String(localized: "Auf „\(disk.name)“ ist nicht genug Platz frei.") }
        return nil
    }
}

public struct SessionCopyResult: Sendable {
    public let destination: URL
    public let photoCount: Int
    public let fileCount: Int
    public let bytes: Int64
}

/// Kopiert die grün markierten Fotos einer Session samt Bearbeitungen und Exporten als eigene Session.
public enum SessionCopy {
    static let areas = ["Capture", "Selects", "Output", "Trash"]
    /// Merkt sich, aus welcher Session eine Auswahl stammt - damit an einem gemeinsamen Ziel nie zwei gleichnamige
    /// Sessions ineinander kopiert werden
    static let markerName = ".gruene_auswahl.json"

    // MARK: Session und Ziel

    /// Session zu einem Ordner: er selbst oder die Session, in deren Capture/Selects/Output/Trash er liegt
    public static func sessionRoot(for folder: URL) -> URL? {
        if isDirectory(folder.appendingPathComponent("Capture")) { return folder }
        let comps = folder.pathComponents
        guard let i = comps.lastIndex(where: areas.contains), i > 1 else { return nil }
        let root = URL(fileURLWithPath: NSString.path(withComponents: Array(comps[..<i])), isDirectory: true)
        return isDirectory(root.appendingPathComponent("Capture")) ? root : nil
    }

    /// Warum aus diesem Ordner keine Auswahl kopiert werden kann, sonst nil
    public static func problem(session: URL) -> String? {
        if PhotosLibrary.contains(session) { return String(localized: "Das ist die Mediathek der Fotos-App. Ihre Dateien darf nur die Fotos-App selbst anfassen.") }
        guard isDirectory(session.appendingPathComponent("Capture")) else { return String(localized: "Das ist keine Session: Es fehlt der Ordner „Capture“.") }
        if areas.contains(where: { Deleter.isSymlink(session.appendingPathComponent($0)) }) {
            return String(localized: "Ein Ordner dieser Session ist nur ein Verweis auf einen anderen Ort.")
        }
        if FileKinds.isInGreenSelection(real(session)) { return String(localized: "Das ist schon eine grüne Auswahl.") }
        if FolderComparison.isInTrash(real(session).appendingPathComponent("x")) { return String(localized: "Diese Session liegt in einem Papierkorb-Ordner.") }
        return nil
    }

    /// `<Session>/_Gruen_Auswahl/<Session-Name>_Gruen`; `folder` = anderer Ort, `date` = weitere Auswahl mit Datum im
    /// Namen (bei Bedarf `_2`, `_3` …). `_Gruen_Auswahl` gehört an jedem Ort dazu, daran erkennen App, Qwen-Werkzeuge
    /// und Skripte die gewollten Kopien.
    public static func destination(for session: URL, in folder: URL? = nil, date: Date? = nil) -> URL {
        var parent = folder ?? session
        if FileKinds.isInGreenSelection(parent) {
            while parent.lastPathComponent != FileKinds.greenSelectionName { parent.deleteLastPathComponent() }
        } else {
            parent.appendPathComponent(FileKinds.greenSelectionName, isDirectory: true)
        }
        let name = session.lastPathComponent + "_Gruen"
        guard let date else { return parent.appendingPathComponent(name, isDirectory: true) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let dated = "\(name)_\(f.string(from: date))"
        var n = 1
        while true {
            let u = parent.appendingPathComponent(n == 1 ? dated : "\(dated)_\(n)", isDirectory: true)
            if !exists(u) { return u }
            n += 1
        }
    }

    /// Warum an dieses Ziel nicht kopiert werden kann, sonst nil
    public static func problem(destination: URL, session: URL) -> String? {
        if PhotosLibrary.contains(destination) || PhotosLibrary.contains(real(destination)) {
            return String(localized: "In die Mediathek der Fotos-App darf nur die Fotos-App selbst schreiben.")
        }
        let parent = destination.deletingLastPathComponent()
        guard parent.lastPathComponent == FileKinds.greenSelectionName else { return String(localized: "Die Auswahl muss in einem Ordner „\(FileKinds.greenSelectionName)“ liegen.") }
        if Deleter.isSymlink(destination) || Deleter.isSymlink(parent) {
            return String(localized: "Der Zielordner ist nur ein Verweis auf einen anderen Ort.")
        }
        let dest = real(destination), comps = dest.pathComponents, src = real(session).pathComponents
        guard !src.starts(with: comps) else { return String(localized: "Das Ziel enthält die Session selbst.") }
        if FolderComparison.isInTrash(dest) { return String(localized: "Das Ziel liegt in einem Papierkorb-Ordner.") }
        if comps.dropLast().contains(where: FileKinds.skippedDirNames.contains) { return String(localized: "Diesen Ordner liest die App nicht ein. Bitte einen anderen wählen.") }
        if comps.starts(with: src), comps[src.count] != FileKinds.greenSelectionName {
            return String(localized: "Innerhalb der Session geht nur der Ordner „\(FileKinds.greenSelectionName)“.")
        }
        // Nicht in die Arbeitsordner irgendeiner anderen Session
        for i in comps.indices.dropFirst(2) where i < comps.count - 1 {
            let above = URL(fileURLWithPath: NSString.path(withComponents: Array(comps[..<i])))
            if (areas.contains(comps[i]) && isDirectory(above.appendingPathComponent("Capture")))
                || Erweiterungen.istBegleitordner(above.appendingPathComponent(comps[i])) {
                return String(localized: "Das Ziel liegt im Ordner „\(comps[i])“ einer Session.")
            }
        }
        // Nur `_Gruen_Auswahl` selbst wird angelegt, der gewählte Ort muss da sein
        let place = !exists(parent) ? parent.deletingLastPathComponent() : parent
        guard isDirectory(place) else { return String(localized: "Der Zielordner „\(place.lastPathComponent)“ ist nicht vorhanden.") }
        guard access(place.path, W_OK) == 0 else { return String(localized: "In „\(place.lastPathComponent)“ darf die App nichts anlegen.") }
        guard exists(destination) else { return nil }
        guard isDirectory(destination), access(destination.path, W_OK) == 0 else { return String(localized: "„\(destination.lastPathComponent)“ gibt es schon und lässt sich nicht ergänzen.") }
        for a in areas {
            let u = destination.appendingPathComponent(a)
            if exists(u), !isDirectory(u) || Deleter.isSymlink(u) { return String(localized: "„\(a)“ in der vorhandenen Auswahl ist kein normaler Ordner.") }
        }
        // In der eigenen Session ist die Herkunft klar, anderswo muss sie belegt sein
        if !comps.starts(with: src), origin(of: destination) != real(session).path {
            return String(localized: "„\(destination.lastPathComponent)“ gibt es dort schon und gehört nicht zu dieser Session.")
        }
        return nil
    }

    private static func origin(of destination: URL) -> String? {
        guard let data = try? Data(contentsOf: destination.appendingPathComponent(markerName)),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return nil }
        return json["session"]
    }

    private static func findSessionFile(_ session: URL) -> URL? {
        guard let ext = Erweiterungen.sessiondatei?.endung.lowercased() else { return nil }
        let all = ((try? FileManager.default.contentsOfDirectory(at: session, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .filter { $0.pathExtension.lowercased() == ext && FolderComparison.Stamp($0.path) != nil }
        return all.first { $0.deletingPathExtension().lastPathComponent == session.lastPathComponent } ?? (all.count == 1 ? all[0] : nil)
    }

    /// Die Session-Datei ist eine SQLite-Datenbank. Stehen Änderungen noch in einer Begleitdatei, wäre eine Kopie
    /// der Hauptdatei allein unvollständig.
    public static func sessionFileProblem(_ db: URL?) -> String? {
        let programm = Erweiterungen.sessiondatei?.programm
        guard let db else {
            return programm.map { String(localized: "Diese Session hat keine eindeutige Session-Datei von \($0).") }
                ?? String(localized: "Diese Session hat keine eindeutige Session-Datei.")
        }
        let pending = ["-wal", "-journal"].contains { (FileIdentity.size(URL(fileURLWithPath: db.path + $0)) ?? 0) > 0 }
        guard pending else { return nil }
        return programm.map { String(localized: "Die Session ist gerade in \($0) geöffnet. Bitte dort schließen.") }
            ?? String(localized: "Die Session ist gerade in einem Programm geöffnet. Bitte dort schließen.")
    }

    // MARK: Planen

    /// Liest die Session (nur lesend) und stellt die Kopie zusammen. Im Hintergrund aufrufen, abbrechbar über die Task.
    public static func plan(session: URL, destination chosen: URL? = nil) throws -> SessionCopyPlan {
        if let p = problem(session: session) { throw ToolError(p) }
        let destination = chosen ?? Self.destination(for: session)
        if let p = problem(destination: destination, session: session) { throw ToolError(p) }

        let paths = Paths(root: session)
        var originals: [PhotoSet] = [], exports: [PhotoSet] = [], rejected: [PhotoSet] = [], outside: [PhotoSet] = []
        let scanned = Scanner.scan(root: session, recursive: true)
        let colors = Scanner.completeColors(scanned)
        try Task.checkCancellation()
        for var s in scanned.sorted(by: { $0.id.localizedStandardCompare($1.id) == .orderedAscending }) {
            if let c = colors[s.id] { s.color = c }
            guard let rel = paths.relative(s.dir), !rel.contains("Trash"), !rel.contains(FileKinds.greenSelectionName) else { continue }
            let area = rel.first
            guard area == "Capture" || area == "Selects" || area == "Output" else {
                if s.isGreen { outside.append(s) }
                continue
            }
            if s.rating == 1 || s.rating == -1 {
                // Als Namensgeber zählt auch ein aussortiertes Original, sonst landete sein Export beim Nachbarn
                if s.isGreen { rejected.append(s) }
                if area != "Output" { originals.append(s) }
            } else if area == "Output" {
                exports.append(s)
            } else {
                originals.append(s)
            }
        }

        // Zu welchem grünen Foto gehört ein Set? Zuerst Versionen in Capture/Selects (kurze Namen zuerst, damit
        // „foto“ -> „foto-bearbeitet“ -> Export „foto-bearbeitet.jpg“ verkettet), dann Exporte.
        var times = CaptureTimes()
        // Groß-/Kleinschreibung zählt nicht: „foto_0231“ und „FOTO_0231.jpg“ sind dasselbe Foto
        let byStem = Dictionary(grouping: originals, by: { $0.stem.lowercased() })
        let isPhoto = { (s: PhotoSet) in s.isGreen && s.rating != 1 && s.rating != -1 }
        var links: [String: Link] = [:]
        for s in originals where isPhoto(s) { links[s.id] = Link(owners: [s.id], uncertain: false) }
        for s in originals.sorted(by: { ($0.stem.count, $0.id) < ($1.stem.count, $1.id) }) where !s.isGreen && s.rating != 1 && s.rating != -1 {
            try Task.checkCancellation()
            links[s.id] = link(s, byStem: byStem, links: links, isExport: false, times: &times)
        }
        let photoSets = originals.filter(isPhoto)

        let dest = Existing(destination)
        func item(_ s: PhotoSet) throws -> SessionCopyPlan.Item {
            try Task.checkCancellation()
            return dest.item(s, files: try paths.files(of: s))
        }
        var versions: [SessionCopyPlan.Version] = []
        for s in originals where !isPhoto(s) {
            guard let l = links[s.id] else { continue }
            versions.append(.init(item: try item(s), owners: l.owners, isExport: false, isUncertain: l.uncertain))
        }
        var orphans: [SessionCopyPlan.Item] = []
        for s in exports {
            if let l = link(s, byStem: byStem, links: links, isExport: true, times: &times) {
                versions.append(.init(item: try item(s), owners: l.owners, isExport: true, isUncertain: l.uncertain))
            } else if s.isGreen {
                orphans.append(try item(s))
            }
        }

        // Was in der vorhandenen Auswahl liegt, im Original aber nicht mehr dazugehört
        let expected = Set((photoSets + versions.map(\.item.set)).compactMap { s in paths.relative(s.dir).map { key($0, s.stem) } })
        let known = Set(originals.compactMap { s in paths.relative(s.dir).map { key($0, s.stem) } })
        let noLonger = dest.sets.filter { s in
            guard let rel = dest.relative(s.dir), rel.first == "Capture" || rel.first == "Selects" else { return false }
            let k = key(rel, s.stem)
            return known.contains(k) && !expected.contains(k)
        }

        let volume = existingAncestor(destination)
        let keys: Set<URLResourceKey> = [.volumeSupportsFileCloningKey]
        let clones = (try? volume.resourceValues(forKeys: keys))?.volumeSupportsFileCloning == true && device(volume) == device(session)
        return SessionCopyPlan(
            session: session, destination: destination, destinationExists: exists(destination),
            photos: try photoSets.map(item), versions: versions, orphans: orphans, rejected: rejected, outside: outside,
            noLongerGreen: noLonger, disk: DiskSpace(of: volume), sharesStorage: clones, sessionFile: findSessionFile(session))
    }

    private struct Link {
        var owners: [String]
        var uncertain: Bool
    }

    /// Namensgeber von `s`: gleicher Name oder Name plus Zusatz nach Leerzeichen, „-“ oder „_“, der längste gewinnt.
    /// Gesucht wird unter **allen** Originalen, auch nicht grünen - sonst käme „foto_2.jpg“ zu „foto“, obwohl es ein
    /// eigenes Foto „foto_2“ gibt. nil = gehört zu keinem grünen Foto.
    private static func link(_ s: PhotoSet, byStem: [String: [PhotoSet]], links: [String: Link], isExport: Bool,
                             times: inout CaptureTimes) -> Link? {
        var name = Substring(s.stem)
        while true {
            let candidates = (byStem[String(name).lowercased()] ?? []).filter { $0.id != s.id }
            // Ein gleichnamiges Nicht-Grünes zählt nur für Exporte als Namensgeber; für eine Version im Nachbarordner
            // sind beide nur Geschwister desselben Fotos
            let usable = isExport || name.count < s.stem.count ? candidates : candidates.filter { $0.isGreen }
            if !usable.isEmpty {
                let linked = usable.filter { links[$0.id] != nil }
                guard !linked.isEmpty else { return nil }
                let mine = times.of(s)
                let same = usable.filter { mine != nil && times.of($0) == mine }
                let open = usable.filter { mine == nil || times.of($0) == nil }
                let certain = !same.isEmpty ? same : open
                // Ein bloß ähnlicher Name (Zusatz nach Leerzeichen, „-“, „_“) ist noch kein Beleg - da muss die
                // Aufnahmezeit es belegen, auch bei Exporten. Ohne lesbare Zeit bleibt er unsicher (nicht vorausgewählt).
                let proven = name.count == s.stem.count || !same.isEmpty
                let hits = (certain.isEmpty ? linked : certain).compactMap { links[$0.id] }
                guard !hits.isEmpty else { return nil }
                let owners = Array(Set(hits.flatMap(\.owners))).sorted()
                return Link(owners: owners, uncertain: certain.isEmpty || !proven || hits.allSatisfy(\.uncertain))
            }
            // Ein Kamera-RAW mit Zusatz im Namen ist ein eigenes Foto, keine Version (ein DNG dagegen kann aus der
            // Bearbeitung stammen)
            let ext = s.primary.pathExtension.lowercased()
            if !isExport, FileKinds.isRaw(ext), ext != "dng" { return nil }
            guard let cut = name.lastIndex(where: { " -_".contains($0) }), cut > name.startIndex else { return nil }
            name = name[..<cut]
        }
    }

    /// Aufnahmezeit (nur EXIF DateTimeOriginal - das TIFF-Datum ist bei Exporten oft der Zeitpunkt des Exports)
    private struct CaptureTimes {
        private var cache: [String: String?] = [:]

        mutating func of(_ s: PhotoSet) -> String? {
            if let known = cache[s.id] { return known }
            let v = Self.read(s.primary)
            cache[s.id] = .some(v)
            return v
        }

        private static func read(_ url: URL) -> String? {
            guard !FileKinds.isVideo(url.pathExtension), !CloudStorage.isPlaceholder(url),
                  let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] else { return nil }
            return exif[kCGImagePropertyExifDateTimeOriginal] as? String
        }
    }

    private static func key(_ relative: [String], _ stem: String) -> String { (relative + [stem]).joined(separator: "/").lowercased() }

    /// Pfade relativ zu einem Ordner, mit aufgelösten Symlinks (`/var` und `/private/var`, verlinkte Unterordner)
    private final class Paths {
        let root: [String]
        private var dirs: [URL: [String]?] = [:]
        init(root: URL) { self.root = real(root).pathComponents }

        /// nil = liegt (über einen Symlink) außerhalb
        func relative(_ dir: URL) -> [String]? {
            if let known = dirs[dir] { return known }
            let comps = real(dir).pathComponents
            let rel = comps.starts(with: root) ? Array(comps.dropFirst(root.count)) : nil
            dirs[dir] = .some(rel)
            return rel
        }

        /// Dateien des Sets ohne Vorschauen aus Begleitordnern. Symlinks und alles außerhalb der Session bleiben weg.
        func files(of s: PhotoSet) throws -> [SessionCopyPlan.File] {
            try s.allFiles.compactMap { f in
                guard let rel = relative(f.deletingLastPathComponent()) else { return nil }
                if Erweiterungen.istVorschau(rel) { return nil }
                guard let stamp = FolderComparison.Stamp(f.path) else {
                    if Deleter.isSymlink(f) { return nil }
                    throw ToolError(String(localized: "„\(f.lastPathComponent)“ ist nicht lesbar. Bitte neu einlesen."))
                }
                return .init(source: f, relative: rel + [f.lastPathComponent], stamp: stamp)
            }
        }
    }

    /// Vorhandene Auswahl
    private struct Existing {
        let root: URL
        let sets: [PhotoSet]
        private let paths: Paths
        private let names: [String: [String]]

        init(_ root: URL) {
            self.root = root
            paths = Paths(root: root)
            sets = exists(root) ? Scanner.scan(root: root, recursive: true) : []
            // Alle Dateinamen je Ordner, auch ohne Bild (verwaiste Sidecars)
            var names: [String: [String]] = [:]
            let en = exists(root) ? FileManager.default.enumerator(atPath: root.path) : nil
            while let p = en?.nextObject() as? String {
                names[(p as NSString).deletingLastPathComponent.lowercased(), default: []].append((p as NSString).lastPathComponent)
            }
            self.names = names
        }

        func relative(_ dir: URL) -> [String]? { paths.relative(dir) }

        func item(_ s: PhotoSet, files: [SessionCopyPlan.File]) -> SessionCopyPlan.Item {
            func result(_ status: SessionCopyPlan.Status, _ todo: [SessionCopyPlan.File]) -> SessionCopyPlan.Item {
                .init(set: s, status: status, files: todo, all: files)
            }
            let missing = files.filter { !exists(target($0)) }
            let there = files.filter { exists(target($0)) }
            let foreign = foreignFiles(s, files)
            if there.isEmpty && foreign.isEmpty { return result(.new, files) }
            let different = there.filter { !same($0, target($0)) }.map { $0.source.lastPathComponent }
            if !different.isEmpty { return result(.changed(different), []) }
            if missing.isEmpty { return result(foreign.isEmpty ? .present : .changed(foreign), []) }
            // Eine neue Datei neben fremde Bearbeitungen zu legen, ergäbe ein Set aus zwei Ständen
            return foreign.isEmpty ? result(.incomplete, missing) : result(.changed(foreign), [])
        }

        private func target(_ f: SessionCopyPlan.File) -> URL { f.relative.reduce(root) { $0.appendingPathComponent($1) } }

        /// Dateien dieses Fotos, die es nur in der Kopie gibt (dort bearbeitet)
        private func foreignFiles(_ s: PhotoSet, _ files: [SessionCopyPlan.File]) -> [String] {
            guard let image = files.first else { return [] }
            let dir = image.relative.dropLast().joined(separator: "/").lowercased()
            let own = Set(files.map { $0.relative.joined(separator: "/").lowercased() })
            let prefix = s.stem.lowercased() + "."
            // „foto.NEF.tif“ ist ein eigenes Foto, dessen Dateien zählen hier nicht
            let others = sets.filter { $0.stem != s.stem && $0.stem.lowercased().hasPrefix(prefix) }.map { $0.stem.lowercased() + "." }
            // Auch in den Begleitordnern, ohne deren Vorschauen
            let folders = Erweiterungen.begleitordner.map { dir + "/" + $0.name.lowercased() + "/" }
            let previews = Erweiterungen.vorschauordner.map { "/" + $0.lowercased() }
            let sub = names.filter { k, _ in folders.contains { k.hasPrefix($0) } && !previews.contains { k.contains($0) } }
            return ([dir: names[dir] ?? []].merging(sub) { a, _ in a }).flatMap { d, list in
                list.filter { n in
                    let l = n.lowercased()
                    return l.hasPrefix(prefix) && !own.contains(d + "/" + l) && !others.contains { l.hasPrefix($0) }
                }
            }.sorted()
        }

        /// Kleine Dateien (Sidecars) immer nach Inhalt: exiftool lässt Datum und oft auch die Größe gleich
        private func same(_ f: SessionCopyPlan.File, _ copy: URL) -> Bool {
            guard let c = FolderComparison.Stamp(copy.path), c.size == f.stamp.size else { return false }
            if c.size > 4_000_000, c.seconds == f.stamp.seconds { return true }
            guard !CloudStorage.isPlaceholder(f.source), !CloudStorage.isPlaceholder(copy) else { return c.seconds == f.stamp.seconds }
            return (try? FileIdentity.identical(f.source, copy)) == true
        }
    }

    // MARK: Kopieren

    /// Kopiert zuerst alles in einen Zwischenordner auf demselben Laufwerk, vergleicht jede Datei mit dem Original und
    /// stellt erst dann die fertige Session an ihren Platz. Überschreibt nie. Im Hintergrund aufrufen; wird die Task
    /// abgebrochen (`CancellationError`) oder geht etwas schief, bleibt alles, wie es war.
    public static func execute(_ plan: SessionCopyPlan, progress: @Sendable (FolderComparison.Progress) -> Void = { _ in }) throws -> SessionCopyResult {
        try execute(plan, progress: progress, beforePlacing: {})
    }

    /// `beforePlacing` nur für Tests: zwischen Prüfen und Einsetzen
    static func execute(_ plan: SessionCopyPlan, progress: @Sendable (FolderComparison.Progress) -> Void,
                        beforePlacing: () throws -> Void) throws -> SessionCopyResult {
        let fm = FileManager.default
        if let p = problem(session: plan.session) ?? problem(destination: plan.destination, session: plan.session) ?? plan.blocker { throw ToolError(p) }
        guard exists(plan.destination) == plan.destinationExists else { throw ToolError(String(localized: "Das Ziel hat sich seit der Vorschau geändert. Bitte neu öffnen.")) }
        try verifyUnchanged(plan)
        let files = plan.files
        let bytes = files.reduce(0) { $0 + $1.stamp.size }
        let total = Double(max(bytes, 1))

        let parent = plan.destination.deletingLastPathComponent()
        let madeParent = !exists(parent)
        if madeParent { try fm.createDirectory(at: parent, withIntermediateDirectories: false) }
        var finished = false
        defer { if madeParent && !finished { rmdir(parent.path) } }   // nur, wenn leer
        let staging = try stagingFolder(near: parent)
        defer { removeStaging(staging) }
        let staged = staging.appendingPathComponent(plan.destination.lastPathComponent, isDirectory: true)
        for a in areas { try fm.createDirectory(at: staged.appendingPathComponent(a), withIntermediateDirectories: true) }

        var done: Int64 = 0
        for (n, f) in files.enumerated() {
            try Task.checkCancellation()
            progress(.init(text: String(localized: "Kopiere Datei \(n + 1) von \(files.count) …"), fraction: Double(done) / total))
            let copy = f.relative.reduce(staged) { $0.appendingPathComponent($1) }
            let name = f.source.lastPathComponent
            func changed() -> ToolError { ToolError(String(localized: "„\(name)“ hat sich seit der Vorschau geändert. Bitte neu öffnen.")) }
            // lstat: Ein inzwischen untergeschobener Symlink hat keinen Stamp
            guard FolderComparison.Stamp(f.source.path) == f.stamp, !CloudStorage.isPlaceholder(f.source) else { throw changed() }
            try fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: f.source, to: copy)
            // Im Finder geschützte Dateien ließen sich sonst weder einsetzen noch aufräumen
            unlock(copy)
            removeACL(copy)
            guard try FileIdentity.identical(f.source, copy) else { throw ToolError(String(localized: "„\(name)“ wurde nicht richtig kopiert.")) }
            guard FolderComparison.Stamp(f.source.path) == f.stamp else { throw changed() }
            done += f.stamp.size
        }
        if plan.includeSessionFile, let p = sessionFileProblem(plan.sessionFile) { throw ToolError(p) }
        try verifyUnchanged(plan)   // auch während des Kopierens kann etwas dazukommen
        try Task.checkCancellation()
        try beforePlacing()
        progress(.init(text: String(localized: "Stelle die Session fertig …"), fraction: 1))

        let marker = try JSONSerialization.data(withJSONObject: ["session": real(plan.session).path], options: [.sortedKeys, .withoutEscapingSlashes])
        if plan.destinationExists {
            try merge(files, from: staged, into: plan.destination)
            let m = plan.destination.appendingPathComponent(markerName)
            if !exists(m) { try? marker.write(to: m) }
        } else {
            try marker.write(to: staged.appendingPathComponent(markerName))
            try place(staged, at: plan.destination)
        }
        finished = true
        return SessionCopyResult(destination: plan.destination, photoCount: plan.photosToCopy.count, fileCount: files.count, bytes: bytes)
    }

    /// Liest die Sets der Vorschau erneut (nur lesend): Sind Dateien dazugekommen, weggefallen oder geändert
    /// (z.B. eine neue .XMP), stimmt die Vorschau nicht mehr - dann wird nichts kopiert.
    static func verifyUnchanged(_ plan: SessionCopyPlan) throws {
        let paths = Paths(root: plan.session)
        for item in plan.selectedItems {
            try Task.checkCancellation()
            let old = Dictionary(item.all.map { ($0.relative.joined(separator: "/"), $0.stamp) }, uniquingKeysWith: { a, _ in a })
            let now = Scanner.scanDirectory(item.set.dir).first { $0.id == item.set.id }
            let fresh = try now.map { try paths.files(of: $0) } ?? []
            let new = Dictionary(fresh.map { ($0.relative.joined(separator: "/"), $0.stamp) }, uniquingKeysWith: { a, _ in a })
            guard old == new else {
                throw ToolError(String(localized: "„\(item.set.displayName)“ hat sich seit der Vorschau geändert (Dateien dazugekommen oder verändert). Bitte neu öffnen."))
            }
        }
    }

    /// Setzt die geprüften Dateien in eine vorhandene Auswahl ein - alle oder keine
    private static func merge(_ files: [SessionCopyPlan.File], from staged: URL, into dest: URL) throws {
        var moved: [(from: URL, to: URL)] = []
        var madeDirs: [URL] = []
        do {
            let base = real(dest).pathComponents
            for dirs in areas.map({ [$0] }) + files.map({ Array($0.relative.dropLast()) }) {
                var dir = dest
                for c in dirs {
                    dir.appendPathComponent(c, isDirectory: true)
                    if !exists(dir) {
                        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
                        madeDirs.append(dir)
                    }
                }
                guard isDirectory(dir), real(dir).pathComponents.starts(with: base) else {
                    throw ToolError(String(localized: "„\(dir.lastPathComponent)“ in der vorhandenen Auswahl ist kein normaler Ordner."))
                }
            }
            for f in files {
                let from = f.relative.reduce(staged) { $0.appendingPathComponent($1) }
                let to = f.relative.reduce(dest) { $0.appendingPathComponent($1) }
                try place(from, at: to)
                moved.append((from, to))
            }
        } catch {
            for m in moved.reversed() { try? place(m.to, at: m.from) }
            for d in madeDirs.reversed() { rmdir(d.path) }   // nur, wenn leer
            throw error
        }
    }

    /// Umbenennen ohne Überschreiben. `RENAME_EXCL` prüft und verschiebt in einem Schritt; kann das Laufwerk das nicht
    /// (manche Netzlaufwerke), prüft `moveItem` unmittelbar davor.
    private static func place(_ from: URL, at to: URL) throws {
        if renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 { return }
        guard errno == ENOTSUP || errno == EINVAL else {
            throw ToolError(errno == EEXIST ? String(localized: "„\(to.lastPathComponent)“ gibt es am Ziel inzwischen schon. Es wurde nichts überschrieben.")
                            : String(localized: "„\(to.lastPathComponent)“ konnte nicht angelegt werden: \(String(cString: strerror(errno)))"))
        }
        try FileManager.default.moveItem(at: from, to: to)
    }

    /// Eigener, leerer Ordner auf dem Laufwerk des Ziels. Möglichst der Ersatzordner des Systems: Der liegt nicht im
    /// Archiv, also lädt ein Cloud- oder NAS-Abgleich keine halbfertigen Kopien hoch.
    private static func stagingFolder(near parent: URL) throws -> URL {
        let fm = FileManager.default
        if let u = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: parent, create: true) {
            if device(u) == device(parent) { return u }
            rmdir(u.path)
        }
        let u = parent.appendingPathComponent(".unfertig-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: u, withIntermediateDirectories: false)
        return u
    }

    /// Entfernt ausschließlich den in `stagingFolder` angelegten Ordner mit den eigenen Kopien
    private static func removeStaging(_ staging: URL) {
        try? FileManager.default.removeItem(at: staging)
    }

    /// Entfernt Zugriffsrechte-Listen (z.B. „deny delete“), die beim Kopieren vom Original mitkamen - nur an der Kopie.
    /// Sonst ließe sich die Auswahl später weder ergänzen noch aufräumen.
    private static func removeACL(_ url: URL) {
        guard let empty = acl_init(0) else { return }
        defer { acl_free(UnsafeMutableRawPointer(empty)) }
        _ = acl_set_file(url.path, ACL_TYPE_EXTENDED, empty)
    }

    private static func unlock(_ url: URL) {
        var st = stat()
        if lstat(url.path, &st) == 0, st.st_flags & UInt32(UF_IMMUTABLE) != 0 { chflags(url.path, st.st_flags & ~UInt32(UF_IMMUTABLE)) }
    }

    // MARK: Dateisystem

    /// Auch ein Symlink ins Leere zählt als vorhanden
    static func exists(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    private static func device(_ url: URL) -> dev_t? {
        var st = stat()
        return stat(url.path, &st) == 0 ? st.st_dev : nil
    }

    private static func existingAncestor(_ url: URL) -> URL {
        var u = url
        while !FileManager.default.fileExists(atPath: u.path), u.pathComponents.count > 1 { u.deleteLastPathComponent() }
        return u
    }

    /// Pfad mit aufgelösten Symlinks, auch wenn das Ende noch nicht existiert
    static func real(_ url: URL) -> URL {
        let base = existingAncestor(url)
        guard let p = realpath(base.path, nil) else { return url }
        defer { free(p) }
        return url.pathComponents.dropFirst(base.pathComponents.count)
            .reduce(URL(fileURLWithPath: String(cString: p))) { $0.appendingPathComponent($1) }
    }
}

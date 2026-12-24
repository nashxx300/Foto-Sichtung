import Foundation

public enum DeleteTarget: Sendable {
    /// macOS-Papierkorb (zurücklegbar, bis er geleert wird) - nie hartes Löschen
    case systemTrash
    /// Trash-Ordner der eigenen Session, wie move_one_star_to_session_trash.sh
    case sessionTrash
}

public struct DeletePlan: Identifiable, Sendable {
    public let id = UUID()
    public let target: DeleteTarget
    public var sets: [PhotoSet] = []
    /// Landscape-Post-Varianten, die nur auf Bilder dieses Plans verweisen (nur systemTrash)
    public var variants: [URL] = []
    /// Varianten, die zusätzlich auf andere Bilder verweisen - bleiben erhalten
    public var sharedVariants: [URL] = []
    /// sessionTrash: Sets ohne erkennbare Session oder schon in einem Trash-Ordner
    public var skipped: [PhotoSet] = []
    /// systemTrash auf Netzlaufwerken (SMB/NAS haben keinen macOS-Papierkorb): Set-id -> Ordner
    /// `<Freigabe>/_Papierkorb_Foto-Sichtung`, in den die Dateien mit ihrem Pfad verschoben werden
    public var networkTrash: [String: URL] = [:]

    /// systemTrash: Sets in einem Cloud-Ordner - Löschen wirkt auf allen Geräten
    public var cloudSets: [PhotoSet] = []
    /// Namen der betroffenen Cloud-Dienste, z.B. „iCloud Drive“
    public var cloudNames: [String] = []
    /// Sets, deren Hauptdatei nur in der Cloud liegt (belegt hier keinen Platz)
    public var cloudOnlyCount = 0
    /// Fotos, von denen nach dem Löschen kein Exemplar übrig bliebe (`LastCopy`): je Gruppe die Dateinamen
    public var lastCopies: [[String]] = []
    /// Set-id -> RAW, das dafür bleiben muss (`WorkFile`)
    public var sources: [String: URL] = [:]
    /// Ordner, der als Ganzes in den Papierkorb soll (`FolderRemoval`); `sets` sind dann alle Fotos darin
    public var folder: URL?
    /// Was sonst noch in `folder` liegt - dann werden nur die Fotos verschoben, und der Ordner bleibt
    public var folderLeftovers: [URL] = []
    /// Ersatz-Papierkorb für `folder` auf einem Netzlaufwerk, nil = macOS-Papierkorb
    public var folderTrash: URL?
    public var removesFolder: Bool { folder != nil && folderLeftovers.isEmpty }

    public var fileCount: Int { sets.reduce(0) { $0 + $1.allFiles.count } + variants.count }
    public var bytes: Int64 { sets.reduce(0) { $0 + $1.totalSize } }
}

public struct DeleteResult: Sendable {
    public var done: [PhotoSet] = []
    public var errors: [String] = []
    public var removedFolder: URL?
}

public enum Deleter {
    /// Ersatz-Papierkorb an der Wurzel einer Netzwerkfreigabe (wird beim Scannen übersprungen)
    public static let networkTrashName = "_Papierkorb_Foto-Sichtung"

    public static func plan(_ sets: [PhotoSet], target: DeleteTarget) -> DeletePlan {
        var plan = DeletePlan(target: target)
        switch target {
        case .systemTrash:
            plan.sets = sets
            (plan.variants, plan.sharedVariants) = landscapeVariants(for: sets)
            for s in sets {
                if let trash = networkTrashDir(for: s.primary) {
                    plan.networkTrash[s.id] = trash
                } else if let cloud = CloudStorage.of(s.primary) {
                    plan.cloudSets.append(s)
                    if !plan.cloudNames.contains(cloud.name) { plan.cloudNames.append(cloud.name) }
                    if CloudStorage.isPlaceholder(s.primary) { plan.cloudOnlyCount += 1 }
                }
            }
        case .sessionTrash:
            for s in sets {
                if sessionTrashDir(for: s.dir) != nil { plan.sets.append(s) } else { plan.skipped.append(s) }
            }
        }
        return plan
    }

    /// Plan für einen ganzen Ordner; `sets` = alle Fotos darin, geprüft mit `FolderComparison.removalBlockers`
    public static func plan(folder: URL, sets: [PhotoSet]) -> DeletePlan {
        var plan = plan(sets, target: .systemTrash)
        plan.folder = folder
        plan.folderLeftovers = FolderRemoval.leftovers(in: folder, besides: sets)
        plan.folderTrash = networkTrashDir(for: folder)
        return plan
    }

    public static func execute(_ plan: DeletePlan) -> DeleteResult {
        let fm = FileManager.default
        var result = DeleteResult()
        if plan.removesFolder, plan.target == .systemTrash, let folder = plan.folder {
            do {
                try moveFolder(folder, sets: plan.sets, trash: plan.folderTrash)
                result.done = plan.sets
                result.removedFolder = folder
            } catch {
                // Seit dem Dialog hat sich etwas geändert: lieber gar nichts verschieben
                result.errors.append(String(localized: "Ordner „\(folder.lastPathComponent)“: \(error.localizedDescription)"))
                return result
            }
        }
        for s in plan.sets where result.removedFolder == nil {
            // Fehlt eine Datei des Sets (z.B. inzwischen anderswo verschoben), gilt das Set nicht als
            // erledigt - sonst würde eine Landscape-Variante mitverschoben, deren Bild noch existiert
            let missing = s.allFiles.filter { !fm.fileExists(atPath: $0.path) }
            guard missing.isEmpty else {
                result.errors.append(String(localized: "\(s.displayName): nicht verschoben, Datei fehlt: \(missing.map(\.lastPathComponent).joined(separator: ", ")) - bitte neu einlesen"))
                continue
            }
            if let raw = plan.sources[s.id], !fm.fileExists(atPath: raw.path) {
                result.errors.append(String(localized: "\(s.displayName): nicht verschoben, das RAW \(raw.lastPathComponent) ist nicht mehr da"))
                continue
            }
            do {
                switch plan.target {
                case .systemTrash:
                    if let trash = plan.networkTrash[s.id] {
                        let moves = try s.allFiles.map { ($0, try mirroredDir(for: $0, in: trash)) }
                        try moveSet(moves, base: trash)
                    } else {
                        try trashSet(s.allFiles)
                    }
                case .sessionTrash:
                    guard let trash = sessionTrashDir(for: s.dir) else {
                        throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: String(localized: "kein gültiger Session-Trash")])
                    }
                    var moves = (s.images + s.sidecars).map { ($0, trash) }
                    // Dateien aus Begleitordnern behalten ihren Unterordner (<Begleitordner>/…)
                    let base = s.dir.standardizedFileURL.pathComponents
                    for f in s.subfolderFiles {
                        let comps = f.deletingLastPathComponent().standardizedFileURL.pathComponents
                        guard comps.starts(with: base) else { continue }
                        moves.append((f, comps.dropFirst(base.count).reduce(trash) { $0.appendingPathComponent($1) }))
                    }
                    try moveSet(moves, base: trash)
                }
                if fm.fileExists(atPath: s.primary.path) {
                    result.errors.append(String(localized: "\(s.displayName): Hauptbild liegt noch am Ursprung"))
                } else {
                    result.done.append(s)
                }
            } catch {
                result.errors.append("\(s.displayName): \(error.localizedDescription)")
            }
        }
        // Varianten nur, wenn alle ihre Quellbilder wirklich verschoben wurden. Keine lesbaren
        // Verweise (leere/kaputte project.json) = behalten.
        let doneImages = Set(result.done.flatMap { $0.images.map { $0.standardizedFileURL.path } })
        for v in plan.variants where fm.fileExists(atPath: v.path) {
            let refs = references(of: v, variantsDir: v.deletingLastPathComponent())
            guard !refs.isEmpty, refs.isSubset(of: doneImages) else {
                result.errors.append(String(localized: "\(v.lastPathComponent): behalten, Quellbild wurde nicht verschoben"))
                continue
            }
            // Variante liegt auf derselben Freigabe wie ihre Bilder -> derselbe Ersatz-Papierkorb
            let vComps = v.resolvingSymlinksInPath().pathComponents
            let trash = plan.networkTrash.values.first {
                vComps.starts(with: $0.deletingLastPathComponent().resolvingSymlinksInPath().pathComponents)
            }
            do {
                if let trash {
                    try moveSet([(v, try mirroredDir(for: v, in: trash))], base: trash)
                } else {
                    try fm.trashItem(at: v, resultingItemURL: nil)
                }
            } catch {
                result.errors.append("\(v.lastPathComponent): \(error.localizedDescription)")
            }
        }
        return result
    }

    /// Ganzen Ordner in den Papierkorb - nur, wenn darin genau die Dateien von `sets` liegen (und Systemdateien)
    private static func moveFolder(_ folder: URL, sets: [PhotoSet], trash: URL?) throws {
        let fm = FileManager.default
        let root = folder.resolvingSymlinksInPath().pathComponents
        let files = sets.flatMap(\.allFiles)
        guard !files.isEmpty, files.allSatisfy({ $0.deletingLastPathComponent().resolvingSymlinksInPath().pathComponents.starts(with: root) }) else {
            throw failure(String(localized: "nicht alle Fotos liegen in diesem Ordner"))
        }
        guard files.allSatisfy({ fm.fileExists(atPath: $0.path) }) else { throw failure(String(localized: "Dateien fehlen inzwischen - bitte neu vergleichen")) }
        if let extra = FolderRemoval.leftovers(in: folder, besides: sets).first {
            throw failure(String(localized: "inzwischen liegt dort noch etwas anderes (\(extra.lastPathComponent)) - nichts verschoben"))
        }
        if let trash {
            try moveSet([(folder, try mirroredDir(for: folder, in: trash))], base: trash)
        } else {
            try fm.trashItem(at: folder, resultingItemURL: nil)
        }
    }

    private static func failure(_ text: String) -> CocoaError {
        CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: text])
    }

    static func isSymlink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    }

    /// Verschiebt alle Dateien eines Sets (Datei -> Zielordner) mit EINEM gemeinsamen Namenspräfix:
    /// Kollidiert irgendeine Datei, bekommen alle `<ts>_` (bzw. `<ts>_2_`, …), damit Bild und Sidecar
    /// zusammenbleiben. Nie überschreiben. Zielordner müssen nach dem Anlegen (Symlinks aufgelöst)
    /// innerhalb von `base` liegen, und `base` selbst darf kein Symlink sein.
    static func moveSet(_ moves: [(file: URL, dir: URL)], base: URL) throws {
        let fm = FileManager.default
        if isSymlink(base) { throw failure(String(localized: "\(base.path) ist ein Symlink - abgelehnt")) }
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        if isSymlink(base) { throw failure(String(localized: "\(base.path) ist ein Symlink - abgelehnt")) }
        let baseComps = base.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        for dir in Set(moves.map { $0.dir.standardizedFileURL }) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            guard dir.resolvingSymlinksInPath().standardizedFileURL.pathComponents.starts(with: baseComps) else {
                throw failure(String(localized: "\(dir.path) liegt (über einen Symlink) außerhalb von \(base.path) - abgelehnt"))
            }
        }
        let prefix = collisionPrefix(for: moves.map { $0.dir.appendingPathComponent($0.file.lastPathComponent) },
                                     now: Int(Date().timeIntervalSince1970))
        try allOrNothing(moves.map(\.file)) { i in
            let to = moves[i].dir.appendingPathComponent(prefix + moves[i].file.lastPathComponent)
            try fm.moveItem(at: moves[i].file, to: to)
            return to
        }
    }

    /// Alle Dateien eines Fotos in den macOS-Papierkorb. `trash` liefert, wo die Datei dort liegt, und ist nur für Tests austauschbar.
    static func trashSet(_ files: [URL], trash: (URL) throws -> URL? = systemTrash) throws {
        try allOrNothing(files) { try trash(files[$0]) }
    }

    private static func systemTrash(_ file: URL) throws -> URL? {
        var there: NSURL?
        try FileManager.default.trashItem(at: file, resultingItemURL: &there)
        return there as URL?
    }

    /// Ein Foto gehört zusammen: Lässt sich eine seiner Dateien nicht verschieben (geschützt, Laufwerk weg), kommen die schon
    /// verschobenen zurück. `move` verschiebt die Datei mit dieser Nummer und liefert ihren neuen Ort.
    private static func allOrNothing(_ files: [URL], move: (Int) throws -> URL?) throws {
        var moved: [(from: URL, to: URL?)] = []
        for i in files.indices {
            do { moved.append((files[i], try move(i))) } catch {
                let why = isLocked(files[i]) ? String(localized: "„\(files[i].lastPathComponent)“ ist im Finder geschützt") : error.localizedDescription
                // `moveItem` überschreibt nie: Liegt am alten Platz inzwischen etwas, bleibt die Datei, wo sie ist
                let stuck = moved.reversed().filter { m in m.to.map { (try? FileManager.default.moveItem(at: $0, to: m.from)) == nil } ?? true }
                guard stuck.isEmpty else {
                    throw failure(String(localized: "\(why). Schon verschoben und nicht zurückgelegt: \(stuck.map { $0.to?.path ?? $0.from.lastPathComponent }.joined(separator: ", "))"))
                }
                throw failure(String(localized: "\(why). Das Foto bleibt vollständig an seinem Platz."))
            }
        }
    }

    private static func isLocked(_ file: URL) -> Bool {
        var st = stat()
        return lstat(file.path, &st) == 0 && st.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE) != 0
    }

    /// "" wenn keines der Ziele existiert, sonst das erste Präfix `<now>_`, `<now>_2_`, `<now>_3_` …,
    /// unter dem keines der Ziele existiert.
    static func collisionPrefix(for targets: [URL], now: Int) -> String {
        let fm = FileManager.default
        func free(_ prefix: String) -> Bool {
            !targets.contains { t in
                let u = t.deletingLastPathComponent().appendingPathComponent(prefix + t.lastPathComponent)
                return fm.fileExists(atPath: u.path) || isSymlink(u)
            }
        }
        if free("") { return "" }
        var n = 1
        while true {
            let prefix = n == 1 ? "\(now)_" : "\(now)_\(n)_"
            if free(prefix) { return prefix }
            n += 1
        }
    }

    /// `<Freigabe>/_Papierkorb_Foto-Sichtung`, wenn `file` auf einem Netzlaufwerk liegt (dort gibt es
    /// keinen macOS-Papierkorb, und der #recycle-Ordner mancher NAS ist nicht verlässlich aktiv), sonst nil.
    public static func networkTrashDir(for file: URL) -> URL? {
        guard let v = try? file.resourceValues(forKeys: [.volumeIsLocalKey, .volumeURLKey]),
              v.volumeIsLocal == false, let volume = v.volume else { return nil }
        return volume.appendingPathComponent(networkTrashName, isDirectory: true)
    }

    /// Zielordner `trash/<Pfad relativ zur Freigabe>` für `item` - auf dem NAS ist das Verschieben nur
    /// ein Umbenennen, nichts wird kopiert; zurücklegen = zurückziehen.
    static func mirroredDir(for item: URL, in trash: URL) throws -> URL {
        let volume = trash.deletingLastPathComponent().resolvingSymlinksInPath().pathComponents
        let parent = item.deletingLastPathComponent().resolvingSymlinksInPath().pathComponents
        guard parent.starts(with: volume) else {
            throw failure(String(localized: "liegt nicht auf der Freigabe von \(trash.path)"))
        }
        return parent.dropFirst(volume.count).reduce(trash) { $0.appendingPathComponent($1) }
    }

    /// Session-Trash für ein Bild in `<Session>/Capture|Selects|Output[/…]` oder lose im Session-Ordner.
    /// Nur wenn der Trash-Ordner schon existiert (Bildbearbeitungsprogramme und Landscape Post legen ihn
    /// an) - so entstehen nie neue Trash-Ordner in Nicht-Sessions.
    static func sessionTrashDir(for dir: URL) -> URL? {
        let comps = dir.standardizedFileURL.pathComponents
        if comps.contains("Trash") || comps.contains("_Trash_Sichtung") { return nil }
        var session = dir
        if let i = comps.lastIndex(where: { ["Capture", "Selects", "Output"].contains($0) }), i > 1 {
            session = URL(fileURLWithPath: NSString.path(withComponents: Array(comps[..<i])))
        }
        let trash = session.appendingPathComponent("Trash")
        // Ein Symlink als Trash würde Dateien außerhalb der Session ablegen
        return isDirectory(trash) && !isSymlink(trash) ? trash : nil
    }

    /// Landscape Post legt pro Bearbeitung `<Session>/Variants/<Name> N.landscape/project.json` an,
    /// das über `relativePaths` (relativ zu Variants/) auf die Quellbilder verweist.
    static func landscapeVariants(for sets: [PhotoSet]) -> (own: [URL], shared: [URL]) {
        let deleted = Set(sets.flatMap { $0.images.map { $0.standardizedFileURL.path } })
        let variantDirs = Set(sets.compactMap { variantsDir(for: $0.dir) })
        var own: [URL] = [], shared: [URL] = []
        for vdir in variantDirs.sorted(by: { $0.path < $1.path }) {
            let pkgs = (try? FileManager.default.contentsOfDirectory(at: vdir, includingPropertiesForKeys: nil)) ?? []
            for pkg in pkgs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
            where pkg.pathExtension == "landscape" {
                let refs = references(of: pkg, variantsDir: vdir)
                guard !refs.isDisjoint(with: deleted) else { continue }
                if refs.isSubset(of: deleted) { own.append(pkg) } else { shared.append(pkg) }
            }
        }
        return (own, shared)
    }

    /// Alle Bilder, auf die eine Landscape-Post-Variante der beteiligten Sessions verweist
    static func imagesInVariants(of sets: [PhotoSet]) -> Set<String> {
        var refs = Set<String>()
        for vdir in Set(Set(sets.map(\.dir)).compactMap { variantsDir(for: $0) }) {
            let pkgs = (try? FileManager.default.contentsOfDirectory(at: vdir, includingPropertiesForKeys: nil)) ?? []
            for pkg in pkgs where pkg.pathExtension == "landscape" { refs.formUnion(references(of: pkg, variantsDir: vdir)) }
        }
        return refs
    }

    /// Bilder, die je eine Landscape-Post-Bearbeitung gemeinsam verwendet (Fokus-Stapel, Panorama), nur ab zwei Bildern
    public static func stacks(near sets: [PhotoSet]) -> [Set<String>] {
        Set(Set(sets.map(\.dir)).compactMap { variantsDir(for: $0) }).flatMap { vdir in
            ((try? FileManager.default.contentsOfDirectory(at: vdir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "landscape" }
                .map { references(of: $0, variantsDir: vdir) }
                .filter { $0.count > 1 }
        }
    }

    static func references(of pkg: URL, variantsDir: URL) -> Set<String> {
        guard let data = try? Data(contentsOf: pkg.appendingPathComponent("project.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        // Beide Quellen vereinigen - ein Stapel kann Bilder nur in einer der beiden Listen nennen
        let rel = (json["relativePaths"] as? [String] ?? []).filter { !$0.isEmpty }
        var refs = Set(rel.map { URL(fileURLWithPath: $0, relativeTo: variantsDir).standardizedFileURL.path })
        let frames = json["frames"] as? [[String: Any]] ?? []
        for f in frames {
            if let u = ((f["info"] as? [String: Any])?["url"] as? String).flatMap(URL.init(string:)), u.isFileURL {
                refs.insert(u.standardizedFileURL.path)
            }
        }
        return refs
    }

    static func variantsDir(for dir: URL) -> URL? {
        var d = dir.standardizedFileURL
        // Nicht über die grüne Auswahl hinaus: darüber liegen die Varianten der ursprünglichen Session
        for _ in 0..<4 where d.lastPathComponent != FileKinds.greenSelectionName {
            let v = d.appendingPathComponent("Variants")
            if isDirectory(v) { return v }
            let parent = d.deletingLastPathComponent()
            if parent.path == d.path { break }
            d = parent
        }
        return nil
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
}

import Foundation

/// Bewertungsvorschlag des Qwen-Agenten aus `qwen-harness/vorschlaege.json`.
/// Format: `{"vorschlaege": [{"path", "stars", "reason", "original"?, ...}]}`, `path` = primäre Bilddatei
/// des Sets. `original` (optional, ältere Einträge haben es nicht) = Pfad des Originals, wenn der
/// Vorschlag eine Version oder ein Duplikat betrifft.
public struct Proposal: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let stars: Int
    public let reason: String
    public let original: String?
    public let source: Source

    /// Woher der Vorschlag stammt - steht in der Oberfläche, damit klar ist, wie alt der Stand ist
    public enum Source: Hashable, Sendable {
        /// Von der App beim Öffnen des Ordners erkannt (Zeitstempel-Duplikate)
        case app
        /// Aus vorschlaege.json, mit dem Zeitpunkt der Suche
        case saved(Date?)
    }

    public init(path: String, stars: Int, reason: String, original: String? = nil, source: Source = .app) {
        self.source = source
        self.path = path
        self.stars = stars
        self.reason = reason
        self.original = original.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static let roleRegex = try! NSRegularExpression(pattern: #"\(([^()]+)\)\s*$"#)

    /// Pfad des Originals - nur aus dem Feld `original`. Der Freitext `reason` (kann z.B. OCR-Text
    /// enthalten) wird bewusst nicht ausgewertet, damit er keinen beliebigen Pfad einschleusen kann.
    public var originalPath: String? { original }

    // `reason` ist Teil des Dateiformats (vorschlaege.json) und bleibt immer deutsch: `role`, `isVersion` und `kind`
    // lesen daraus. Nie übersetzen - für die Oberfläche gibt es `why`, `detail` und `versionRole`.

    /// Rolle der Kopie: Klammer am Ende des Grunds ("TIFF-Bearbeitung"), sonst "Duplikat"
    public var role: String? {
        let r = NSRange(reason.startIndex..., in: reason)
        if let m = Self.roleRegex.firstMatch(in: reason, range: r), let g = Range(m.range(at: 1), in: reason) {
            let text = String(reason[g])
            // „Zeitstempel-Kopie von X.JPG (3.2 MB)“: das ist eine Größe, keine Rolle
            if text.range(of: #"^[\d.,]+\s*(Bytes?|[KMGT]B)$"#, options: .regularExpression) == nil { return text }
        }
        return reason.hasPrefix("Duplikat") ? "Duplikat" : nil
    }

    /// Vorschlag verweist auf ein Original, ist aber keine genaue Kopie davon (RAW zu TIFF/JPG, ähnliche Fotos).
    /// Genaue Kopien nennen die KI-Suche „Duplikat von …“ und die App „Zeitstempel-Kopie“ bzw. „Exaktes Duplikat“.
    public var isVersion: Bool {
        original != nil && !["Duplikat", DuplicateDetector.timestampCopy, DuplicateDetector.exactCopy].contains { reason.hasPrefix($0) }
    }

    /// Warum das Foto vorgeschlagen wird, ohne Pfade und Fachbegriffe
    public var why: String {
        if let original {
            let name = URL(filePlain: original).lastPathComponent
            if reason.hasPrefix("Version") { 
                return role.map { String(localized: "Andere Version derselben Aufnahme wie \(name) (\($0))") } ?? String(localized: "Andere Version derselben Aufnahme wie \(name)")
            }
            return source == .app ? String(localized: "Kopie von \(name): Name, Größe und Inhalt passen zusammen") : String(localized: "Kopie von \(name)")
        }
        return kind == .screenshot ? String(localized: "Als Bildschirmfoto erkannt") : reason
    }

    /// Ausführlicher Grund für Tooltips. Der Grund der KI bleibt, wie er in der Datei steht.
    public var detail: String { source == .app ? why : reason }

    /// Rolle für die Oberfläche, nil bei einer einfachen Kopie
    public var versionRole: String? { role.flatMap { $0 == "Duplikat" ? nil : $0 } }

    /// Wer es gefunden hat und wann
    public var foundBy: String {
        switch source {
        case .app: String(localized: "von der App beim Öffnen des Ordners gefunden")
        case .saved(let date?): String(localized: "von der KI-Suche am \(Self.dayFormatter.string(from: date)) gefunden")
        case .saved(nil): String(localized: "von einer früheren KI-Suche gefunden")
        }
    }

    /// Kurzform für die schmale Seitenleiste
    public var foundByShort: String {
        switch source {
        case .app: String(localized: "von der App gefunden")
        case .saved(let date?): String(localized: "KI-Suche, \(Self.dayFormatter.string(from: date))")
        case .saved(nil): String(localized: "frühere KI-Suche")
        }
    }

    public static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = AppLanguage.locale
        f.dateStyle = .long
        return f
    }()

    public enum Kind: Sendable, Equatable {
        case duplicate
        case screenshot
        case aiSuggestion
    }

    public var kind: Kind {
        if original != nil || reason.contains("Kopie von") || reason.contains("Duplikat") {
            return .duplicate
        } else if reason.localizedCaseInsensitiveContains("screenshot") {
            return .screenshot
        } else {
            return .aiSuggestion
        }
    }
}

/// Vergleichsgruppe: ein Original und alle Vorschläge, die darauf verweisen
public struct ComparisonGroup: Identifiable, Hashable, Sendable {
    /// Pfad des Originals wie im ersten Vorschlag angegeben
    public let original: String
    /// `Proposals.key(original)` - eindeutig je Gruppe
    public let id: String
    /// Nach Pfad sortiert
    public var proposals: [Proposal]

    public init(original: String, id: String, proposals: [Proposal]) {
        self.original = original
        self.id = id
        self.proposals = proposals
    }
}

public enum Proposals {
    /// Liest die Vorschläge, Schlüssel = Pfad mit aufgelösten Symlinks. Fehlt die Datei: leer.
    public static func load(from file: URL) throws -> [String: Proposal] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        let data = try Data(contentsOf: file)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["vorschlaege"] as? [[String: Any]] else {
            throw ToolError(String(localized: "\(file.lastPathComponent) hat ein unbekanntes Format."))
        }
        var result: [String: Proposal] = [:]
        for e in list {
            guard let path = e["path"] as? String, let stars = e["stars"] as? Int else { continue }
            result[key(path)] = Proposal(path: path, stars: min(max(stars, 0), 5), reason: e["reason"] as? String ?? "",
                                         original: e["original"] as? String,
                                         source: .saved((e["created"] as? String).flatMap(date)))
        }
        return result
    }

    /// Zeitangabe aus Python (`isoformat`, mit oder ohne Mikrosekunden) oder der App (`…Z`)
    static func date(_ text: String) -> Date? {
        let plain = text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        return ISO8601DateFormatter().date(from: plain)
    }

    /// Wie `load`, lässt aber nur Vorschläge durch, deren `path` und (falls vorhanden) `original`
    /// absolut sind, kein `..` enthalten und nach Auflösen der Symlinks in einem der `roots` liegen
    /// (Ordner aus qwen-harness/foto_roots.json plus Archiv). Die Datei schreibt ein Sprachmodell -
    /// ihr wird nicht blind vertraut. `rejected` = Anzahl ignorierter Einträge.
    public static func loadChecked(from file: URL, roots: [URL]) throws -> (proposals: [String: Proposal], rejected: Int) {
        let all = try load(from: file)
        let rootComps = roots.map { key($0.path) }.filter { $0 != "/" }.map { URL(fileURLWithPath: $0).pathComponents }
        var ok: [String: Proposal] = [:]
        for (k, p) in all {
            if isAllowed(p.path, rootComps: rootComps) && (p.original.map { isAllowed($0, rootComps: rootComps) } ?? true) {
                ok[k] = p
            }
        }
        return (ok, all.count - ok.count)
    }

    /// Pfad absolut, ohne `.`/`..`, und (Symlinks aufgelöst) in einem der Root-Ordner
    public static func isAllowed(_ path: String, roots: [URL]) -> Bool {
        isAllowed(path, rootComps: roots.map { key($0.path) }.filter { $0 != "/" }.map { URL(fileURLWithPath: $0).pathComponents })
    }

    private static func isAllowed(_ path: String, rootComps: [[String]]) -> Bool {
        guard path.hasPrefix("/"), !path.contains("\0") else { return false }
        let comps = path.split(separator: "/", omittingEmptySubsequences: true)
        guard !comps.contains(where: { $0 == ".." || $0 == "." }) else { return false }
        let real = resolvedComponents(path)
        return rootComps.contains { real.starts(with: $0) }
    }

    /// Pfadteile mit aufgelösten Symlinks - auch wenn die Datei (noch) fehlt: der tiefste vorhandene
    /// Elternordner wird aufgelöst (`resolvingSymlinksInPath` lässt sonst den ganzen Pfad unverändert,
    /// und ein Symlink-Ordner würde nicht erkannt).
    private static func resolvedComponents(_ path: String) -> [String] {
        let fm = FileManager.default
        var existing = URL(fileURLWithPath: path).standardizedFileURL
        var rest: [String] = []
        while !fm.fileExists(atPath: existing.path), existing.path != "/" {
            rest.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        return URL(fileURLWithPath: key(existing.path)).pathComponents + rest
    }

    /// Erlaubte Ordner aus qwen-harness/foto_roots.json (`"ordner": {Name: Pfad | {"pfad": …}}`, `~`
    /// erlaubt), wie `_parse_ordner` in photo_tools.py. Nur lesend. Fehlt die Datei oder ist sie
    /// fehlerhaft, gilt nur der Ordner „Bilder“ (das Archiv ergänzt die App selbst).
    /// `localFile` = foto_roots.local.json (Ordner nur dieses Macs, nicht im Repo): ihre Einträge
    /// ergänzen die gemeinsamen bzw. ersetzen gleichnamige (Name ohne Groß-/Kleinschreibung). Fehlt sie,
    /// gelten nur die gemeinsamen; ist sie fehlerhaft (auch nur ein ungültiger Eintrag), wird sie ganz
    /// ignoriert - wie im Harness schaltet ein Fehler darin nie zusätzliche Ordner frei.
    public static func allowedRoots(configFile: URL, localFile: URL? = nil) -> [URL] {
        namedRoots(configFile: configFile, localFile: localFile).map(\.url)
    }

    /// `spiegel` aus beiden Dateien: Ordner, die nur die Sicherung eines anderen sind (Kopien dort sind gewollt).
    /// Angaben als „Name“ oder „Name/Unterordner“; `fallback` ergänzt Namen, die in keiner Datei stehen (Archiv).
    public static func mirrors(configFile: URL, localFile: URL? = nil, fallback: [String: URL] = [:]) -> [FolderComparison.Mirror] {
        var roots = Dictionary(uniqueKeysWithValues: fallback.map { ($0.key.lowercased(), $0.value) })
        for r in namedRoots(configFile: configFile, localFile: localFile) { roots[r.name.lowercased()] = r.url }
        func resolve(_ text: Any?) -> URL? {
            let parts = (text as? String ?? "").split(separator: "/").map(String.init)
            guard let first = parts.first, !parts.contains(".."), let root = roots[first.lowercased()] else { return nil }
            return parts.dropFirst().reduce(root) { $0.appendingPathComponent($1) }
        }
        return [configFile, localFile].compactMap { $0 }.flatMap { file -> [FolderComparison.Mirror] in
            guard let data = try? Data(contentsOf: file),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = json["spiegel"] as? [[String: Any]] else { return [] }
            return list.compactMap { e in
                guard let backup = resolve(e["ordner"]), let source = resolve(e["von"]) else { return nil }
                return FolderComparison.Mirror(backup: backup, source: source)
            }
        }
    }

    private static func namedRoots(configFile: URL, localFile: URL?) -> [(name: String, url: URL)] {
        let defaults = [("Bilder", "~/Pictures")]
        func url(_ raw: String) -> URL? {
            let path = (raw as NSString).expandingTildeInPath
            let comps = path.split(separator: "/")
            guard path.hasPrefix("/"), !comps.isEmpty, !comps.contains(where: { $0 == ".." }) else { return nil }
            return URL(fileURLWithPath: path).standardizedFileURL
        }
        /// (Name, Pfad) je Eintrag; nil = Datei fehlt/kaputt oder ein Eintrag ohne Pfad
        func parse(_ file: URL, allowEmpty: Bool) -> [(String, String)]? {
            guard let data = try? Data(contentsOf: file),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            if allowEmpty && json["ordner"] == nil { return [] }
            guard let ordner = json["ordner"] as? [String: Any], allowEmpty || !ordner.isEmpty else { return nil }
            var out: [(String, String)] = []
            for (name, entry) in ordner.sorted(by: { $0.key < $1.key }) {
                let raw = (entry as? String) ?? ((entry as? [String: Any])?["pfad"] as? String)
                guard let raw, !raw.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
                out.append((name.trimmingCharacters(in: .whitespaces), raw.trimmingCharacters(in: .whitespaces)))
            }
            return out
        }
        var entries = parse(configFile, allowEmpty: false) ?? defaults
        if let localFile, var local = parse(localFile, allowEmpty: true),
           local.allSatisfy({ url($0.1) != nil && !$0.0.isEmpty }) {
            let localNames = Set(local.map { $0.0.lowercased() })
            entries.removeAll { localNames.contains($0.0.lowercased()) }
            local.append(contentsOf: entries)
            entries = local
        }
        return entries.compactMap { e in url(e.1).map { (e.0, $0) } }
    }

    /// Regel 1b für Massenübernahme in der App: Grund, warum ein 1★-Vorschlag NICHT übernommen werden
    /// darf, sonst nil. Nie 1★ für ein Set mit Foto + Video (Live-Photo - das Foto ginge mit) und nie
    /// für ein Original-RAW einer Versionsgruppe (nur ein byte-gleiches Duplikat eines RAW darf weg).
    /// `isVersionOriginal`: das Set ist selbst Original einer Gruppe mit Versionen.
    public static func rule1bViolation(_ p: Proposal, set: PhotoSet, isVersionOriginal: Bool) -> String? {
        guard p.stars == 1 else { return nil }
        let hasVideo = set.images.contains { FileKinds.isVideo($0.pathExtension) }
        let hasPhoto = set.images.contains { FileKinds.isImage($0.pathExtension) }
        if hasVideo && hasPhoto { return String(localized: "Live-Photo (Foto + Video in einem Set)") }
        let raws = ([p.path] + set.images.map(\.path)).filter(isOriginalRaw)
        // Vorschlag in einer Gruppe (hat `original`), der kein byte-gleiches Duplikat ist = Version
        if !raws.isEmpty && (isVersionOriginal || p.isVersion) {
            return String(localized: "Original-RAW einer Versionsgruppe")
        }
        return nil
    }

    /// Entfernt übernommene Vorschläge; alle anderen Einträge bleiben unverändert erhalten.
    public static func remove(paths: Set<String>, from file: URL) throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let data = try Data(contentsOf: file)
        guard var json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["vorschlaege"] as? [[String: Any]] else {
            throw ToolError(String(localized: "\(file.lastPathComponent) hat ein unbekanntes Format."))
        }
        let keys = Set(paths.map(key))
        json["vorschlaege"] = list.filter { e in !((e["path"] as? String).map { keys.contains(key($0)) } ?? false) }
        let out = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try out.write(to: file, options: .atomic)
    }

    /// Rohe Einträge zu `paths` (alle Felder) - für „Rückgängig“ vor dem Entfernen merken
    public static func entries(paths: Set<String>, in file: URL) -> [[String: Any]] {
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["vorschlaege"] as? [[String: Any]] else { return [] }
        let keys = Set(paths.map(key))
        return list.filter { e in (e["path"] as? String).map { keys.contains(key($0)) } ?? false }
    }

    /// Fügt mit `entries` gemerkte Einträge wieder an. Gibt es inzwischen einen neuen Vorschlag für denselben
    /// Pfad, bleibt der neue.
    public static func restore(_ entries: [[String: Any]], to file: URL) throws {
        guard !entries.isEmpty else { return }
        let data = try Data(contentsOf: file)
        guard var json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["vorschlaege"] as? [[String: Any]] else {
            throw ToolError(String(localized: "\(file.lastPathComponent) hat ein unbekanntes Format."))
        }
        let present = Set(list.compactMap { ($0["path"] as? String).map(key) })
        json["vorschlaege"] = list + entries.filter { e in
            (e["path"] as? String).map { !present.contains(key($0)) } ?? false
        }
        let out = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try out.write(to: file, options: .atomic)
    }

    /// Tauscht das Original einer Gruppe gegen einen neuen Pfad aus.
    /// Alle Vorschläge, die auf das alte Original verwiesen, verweisen nun auf das neue.
    /// Der Vorschlag für das neue Original wird entfernt, und für das alte Original wird ein 1★-Vorschlag erzeugt -
    /// außer in einer Versionsgruppe, wenn das alte Original ein Original-RAW ist (Regel 1b: das RAW bleibt;
    /// ob es weg soll, entscheidet der Nutzer selbst mit 1★).
    public static func changeOriginal(to newOriginalPath: String, in originalPath: String, file: URL) throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let data = try Data(contentsOf: file)
        guard var json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["vorschlaege"] as? [[String: Any]] else {
            throw ToolError(String(localized: "\(file.lastPathComponent) hat ein unbekanntes Format."))
        }
        let oldKey = key(originalPath)
        let newKey = key(newOriginalPath)
        guard oldKey != newKey else { return }

        let now = ISO8601DateFormatter().string(from: Date())
        var updated: [[String: Any]] = []
        var isVersionGroup = false

        for var e in list {
            guard let p = e["path"] as? String else { continue }
            let pKey = key(p)
            let oKey = (e["original"] as? String).flatMap { $0.isEmpty ? nil : key($0) }

            if pKey == newKey {
                // Das neue Original war bisher ein Vorschlag -> fällt als Vorschlag weg
                continue
            }
            if oKey == oldKey {
                // Verweis auf das alte Original auf das neue Original umbiegen
                e["original"] = newOriginalPath
                let reason = e["reason"] as? String ?? ""
                if reason.hasPrefix("Version") { isVersionGroup = true }
                if reason.contains(originalPath) {
                    e["reason"] = reason.replacingOccurrences(of: originalPath, with: newOriginalPath)
                } else if reason.hasPrefix("Duplikat") {
                    e["reason"] = "Duplikat von \(newOriginalPath)"
                }
            }
            updated.append(e)
        }

        // Altes Original wird nun zum Vorschlag für das neue Original - nie ein Original-RAW einer
        // Versionsgruppe (ein byte-gleiches Duplikat eines RAW darf dagegen weg, es geht nichts verloren)
        if !(isVersionGroup && isOriginalRaw(originalPath)) {
            updated.append([
                "path": originalPath,
                "stars": 1,
                "reason": (isVersionGroup ? "Version von " : "Duplikat von ") + newOriginalPath,
                "created": now,
                "original": newOriginalPath,
            ])
        }

        json["vorschlaege"] = updated
        let out = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try out.write(to: file, options: .atomic)
    }

    /// RAW - kann ein Original sein (wie `_is_original_name` in qwen-harness/photo_tools.py). Ein DNG nur dann nicht,
    /// wenn sein Name eine `Erweiterungen.bearbeiteteDNGKennungen` enthält; im Zweifel geschützt.
    static func isOriginalRaw(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        let ext = url.pathExtension.lowercased()
        guard FileKinds.isRaw(ext) else { return false }
        let name = url.deletingPathExtension().lastPathComponent.lowercased()
        return ext != "dng" || !Erweiterungen.bearbeiteteDNGKennungen.contains { name.contains($0) }
    }

    /// Gruppiert Vorschläge nach ihrem (aufgelösten) Original; Vorschläge ohne Original oder mit
    /// sich selbst als Original fallen weg. Gruppen nach Original-Pfad sortiert.
    public static func groups(_ proposals: some Sequence<Proposal>) -> [ComparisonGroup] {
        var byKey: [String: (original: String, items: [Proposal])] = [:]
        for p in proposals {
            guard let o = p.originalPath else { continue }
            let k = key(o)
            guard k != key(p.path) else { continue }
            byKey[k, default: (o, [])].items.append(p)
        }
        return byKey.map { k, v in
            ComparisonGroup(original: v.original, id: k,
                            proposals: v.items.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending })
        }
        .sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    public static func key(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// `key` der Hauptdateien vieler Fotos, Schlüssel = `PhotoSet.id`. Löst nur jeden Ordner einmal auf: Der Scan nimmt keine
    /// Symlinks auf, die Dateien selbst können also keine sein. Greift auf die Platte zu - im Hintergrund aufrufen.
    /// `scanned`: Hauptordner, wenn die Fotos aus einem Einlesen samt Unterordnern stammen. Auch Ordner darunter sind dann keine
    /// Symlinks, und es genügt, den Hauptordner aufzulösen - tausende Ordner einzeln dauerten auf dem NAS bis zu einer Minute.
    public static func keys(of sets: [PhotoSet], scanned root: URL? = nil) -> [String: String] {
        var dirs: [URL: URL] = [:]
        let base = root.map { (plain: $0.plainPath, real: key($0.path)) }
        func resolve(_ dir: URL) -> String {
            if let base {
                let plain = dir.plainPath
                if plain == base.plain { return base.real }
                if base.plain != "/", plain.hasPrefix(base.plain + "/") { return base.real + plain.dropFirst(base.plain.count) }
            }
            return key(dir.path)
        }
        return Dictionary(sets.map { s in
            let dir = s.primary.deletingLastPathComponent()
            let real = dirs[dir] ?? URL(fileURLWithPath: resolve(dir), isDirectory: true)
            dirs[dir] = real
            return (s.id, real.appendingPathComponent(s.primary.lastPathComponent, isDirectory: false).path)
        }, uniquingKeysWith: { a, _ in a })
    }
}

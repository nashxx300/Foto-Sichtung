import Foundation

/// Erkennt und verknüpft Duplikate innerhalb einer Sammlung von PhotoSets.
/// Unterstützt insbesondere Zeitstempel-Präfix-Duplikate (z.B. durch Foto-Apps von
/// NAS und Handy oder automatisierte Backups: `20250503_232705_IMG_2014.MOV` vs `IMG_2014.MOV`).
public enum DuplicateDetector {

    /// Regulärer Ausdruck für Zeitstempel-Präfixe wie:
    /// - `20250503_232705_` (Backup-Apps, Handys)
    /// - `2025-05-03_23-27-05_`
    /// - `2025-05-03 23.27.05 `
    /// - `20250503_`
    /// - `2025-05-03_`
    private static let timestampPrefixRegex = try! NSRegularExpression(
        pattern: #"^(\d{8}_\d{6}|\d{4}-\d{2}-\d{2}[-_]\d{2}[-.]\d{2}[-.]\d{2}|\d{8}|\d{4}-\d{2}-\d{2})[-_ ](.+)$"#,
        options: .caseInsensitive
    )

    /// Extrahiert den Basis-Namen ohne Zeitstempel-Präfix.
    /// Z.B. `"20250503_232705_IMG_2014"` -> `"IMG_2014"`.
    /// Liefert nil zurück, wenn kein Zeitstempel-Präfix vorhanden ist.
    public static func stripTimestampPrefix(from nameOrStem: String) -> String? {
        let range = NSRange(nameOrStem.startIndex..., in: nameOrStem)
        guard let match = timestampPrefixRegex.firstMatch(in: nameOrStem, range: range),
              let baseRange = Range(match.range(at: 2), in: nameOrStem) else {
            return nil
        }
        return String(nameOrStem[baseRange])
    }

    /// Prüft, ob zwei Stammnamen über ein Zeitstempel-Präfix zueinander gehören.
    public static func isTimestampPair(stemA: String, stemB: String) -> Bool {
        if let baseA = stripTimestampPrefix(from: stemA), baseA.caseInsensitiveCompare(stemB) == .orderedSame {
            return true
        }
        if let baseB = stripTimestampPrefix(from: stemB), baseB.caseInsensitiveCompare(stemA) == .orderedSame {
            return true
        }
        return false
    }

    /// So beginnt der Grund einer hier erkannten Kopie (`Proposal.isVersion` verlässt sich darauf)
    static let timestampCopy = "Zeitstempel-Kopie"
    static let exactCopy = "Exaktes Duplikat"

    private static func reason(_ kind: String, of file: String, _ copy: PhotoSet) -> String {
        String(format: "%@ von %@ (%.1f MB)", kind, file, Double(copy.primarySize) / 1_000_000)
    }

    public struct DuplicateMatch: Sendable, Equatable {
        public let original: PhotoSet
        public let duplicate: PhotoSet
        public let reason: String

        public init(original: PhotoSet, duplicate: PhotoSet, reason: String) {
            self.original = original
            self.duplicate = duplicate
            self.reason = reason
        }
    }

    /// Von Finder, Browser oder Windows angehängte Zusätze: `IMG_1 2`, `IMG_1 (1)`, `IMG_1 Kopie 2`, `IMG_1 - Copy`
    private static let copySuffixRegex = try! NSRegularExpression(
        pattern: #"^(.+?)(?: ?\(\d{1,3}\)| \d{1,2}| (?:- )?(?:Kopie|copy)(?: ?\(?\d{1,3}\)?)?)$"#, options: .caseInsensitive)

    static func stripCopySuffix(from stem: String) -> String? {
        let range = NSRange(stem.startIndex..., in: stem)
        guard let m = copySuffixRegex.firstMatch(in: stem, range: range), let r = Range(m.range(at: 1), in: stem) else { return nil }
        return String(stem[r])
    }

    /// Name ohne Kopie-Zusatz und ohne Zeitstempel davor
    static func baseStem(_ stem: String) -> String {
        let s = stripCopySuffix(from: stem) ?? stem
        return stripTimestampPrefix(from: s) ?? s
    }

    /// Findet Kopien unter Sets mit demselben Grundnamen (`IMG_1`, `IMG_1 2`, `20250503_232705_IMG_1`, auch in
    /// verschiedenen Ordnern). Der Name macht sie nur zu Kandidaten: **jede** Bild-/Videodatei der Kopie muss nach
    /// Größe und Schnell-Hash im Original vorkommen - sonst ginge z.B. das RAW oder das Live-Video mit verloren.
    /// Ein Exemplar in einem Trash-Ordner ist nie das Original eines Fotos außerhalb. Nicht lesbare und nur in der
    /// Cloud liegende Dateien gelten nie als Kopie. Liest Dateien - im Hintergrund aufrufen.
    ///
    /// `anyName`: auch ganz anders benannte Kopien (`DSC_4576.NEF` und `Urlaub_0009.NEF`). Kandidaten sind dann auch
    /// gleich große Dateien mit gleichem Anfang. Weil der Name nichts bestätigt, müssen zusätzlich Stichproben aus der
    /// Mitte übereinstimmen. `progress` = geprüfte und alle gleich großen Dateien. Bei Abbruch der Task: [].
    public static func findCopies(in sets: [PhotoSet], anyName: Bool = false,
                                  progress: ((_ done: Int, _ total: Int) -> Void)? = nil) -> [DuplicateMatch] {
        var sizes: [URL: Int64?] = [:]
        func size(_ u: URL) -> Int64? {
            if let known = sizes[u] { return known }
            let v = CloudStorage.isPlaceholder(u) ? nil : FileIdentity.size(u)
            sizes[u] = .some(v)
            return v
        }
        var hashes: [URL: String?] = [:]
        func hash(_ u: URL) -> String? {
            if let known = hashes[u] { return known }
            let v = try? FileIdentity.quickHash(u)
            hashes[u] = .some(v)
            return v
        }
        func same(_ a: URL, _ b: URL) -> Bool {
            guard let sa = size(a), sa > 0, sa == size(b), let ha = hash(a) else { return false }
            return ha == hash(b)
        }
        var middles: [URL: String?] = [:]
        func middle(_ u: URL) -> String? {
            if let known = middles[u] { return known }
            let v = try? FileIdentity.middleHash(u)
            middles[u] = .some(v)
            return v
        }
        /// Jede Datei von `s` steckt in `o`, bei verschiedenem Grundnamen strenger geprüft
        func contains(_ o: PhotoSet, _ s: PhotoSet) -> Bool {
            let strict = baseStem(o.stem).lowercased() != baseStem(s.stem).lowercased()
            return s.images.allSatisfy { f in
                o.images.contains { g in same(f, g) && (!strict || middle(f).map { $0 == middle(g) } == true) }
            }
        }

        // In der grünen Auswahl liegen gewollte Kopien
        let usable = sets.filter { !FileKinds.isInGreenSelection($0.dir) }
        let groups = anyName ? linked(usable, size: size, progress: progress)
            : Array(Dictionary(grouping: usable) { baseStem($0.stem).lowercased() }.values)
        var matches: [DuplicateMatch] = []
        for candidates in groups where candidates.count > 1 {
            if Task.isCancelled { return [] }
            // Originale zuerst: nie ein Exemplar im Trash oder mit 1★/−1 vor einem guten; dann das mit mehr Sternen
            // und Bearbeitungen (sonst ginge diese Arbeit mit der Kopie verloren); dann nicht im Trash, in einer Session
            // vor lose herumliegend (Kopie der Speicherkarte), Name ohne Zusatz, kürzester Pfad
            let sorted = candidates.map { (set: $0, bad: FolderComparison.isInTrash($0.primary) || $0.rating == 1 || $0.rating == -1,
                                           stars: max($0.rating ?? 0, 0) >= 2 ? ($0.rating ?? 0) : 0,
                                           edits: FolderComparison.edits($0).count,
                                           trash: FolderComparison.isInTrash($0.primary), place: sessionRank($0.dir), derived: baseStem($0.stem) != $0.stem) }
                .sorted { a, b in
                    if a.bad != b.bad { return !a.bad }
                    if a.stars != b.stars { return a.stars > b.stars }
                    if a.edits != b.edits { return a.edits > b.edits }
                    if a.trash != b.trash { return !a.trash }
                    if a.place != b.place { return a.place < b.place }
                    if a.derived != b.derived { return !a.derived }
                    if a.set.id.count != b.set.id.count { return a.set.id.count < b.set.id.count }
                    return a.set.id < b.set.id
                }
                .map(\.set)
            var originals: [PhotoSet] = []
            for s in sorted {
                guard let o = originals.first(where: { contains($0, s) }),
                      let file = o.images.first(where: { same($0, s.primary) }) else {
                    originals.append(s)
                    continue
                }
                let kind = isTimestampPair(stemA: o.stem, stemB: s.stem) && stripTimestampPrefix(from: s.stem) != nil
                    ? timestampCopy : exactCopy
                matches.append(DuplicateMatch(original: o, duplicate: s, reason: reason(kind, of: file.lastPathComponent, s)))
            }
        }
        return matches
    }

    /// 0 = `Capture` einer Session, 1 = `Selects`/`Output`, 2 = irgendwo sonst
    static func sessionRank(_ dir: URL) -> Int {
        let comps = dir.pathComponents
        return comps.contains("Capture") ? 0 : comps.contains("Selects") || comps.contains("Output") ? 1 : 2
    }

    /// Gruppen von Sets, die Kopien voneinander sein könnten: gleicher Grundname, oder irgendeine Datei ist gleich groß
    /// und beginnt gleich. Die Größe des Hauptbilds kennt schon der Scan; geöffnet werden nur gleich große Dateien.
    private static func linked(_ sets: [PhotoSet], size: (URL) -> Int64?, progress: ((Int, Int) -> Void)?) -> [[PhotoSet]] {
        var parent = Array(sets.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        func join(_ a: Int, _ b: Int) { parent[root(a)] = root(b) }

        var byName: [String: Int] = [:]
        var bySize: [Int64: [(set: Int, file: URL)]] = [:]
        for (i, s) in sets.enumerated() {
            if Task.isCancelled { return [] }
            if let first = byName.updateValue(i, forKey: baseStem(s.stem).lowercased()) { join(i, first) }
            for f in s.images {
                let bytes = f == s.primary && s.primarySize > 0 ? s.primarySize : size(f) ?? 0
                if bytes > 0 { bySize[bytes, default: []].append((i, f)) }
            }
        }
        // Schon über den Namen verbundene Gruppen brauchen keine Vorprüfung
        let open = bySize.values.filter { files in files.contains { root($0.set) != root(files[0].set) } }
        let total = open.reduce(0) { $0 + $1.count }
        var done = 0
        progress?(0, total)
        for files in open {
            var byHead: [String: Int] = [:]
            for (i, f) in files {
                if Task.isCancelled { return [] }
                done += 1
                if done % 20 == 0 || done == total { progress?(done, total) }
                guard size(f) != nil, let head = try? FileIdentity.headHash(f) else { continue }
                if let first = byHead.updateValue(i, forKey: head) { join(i, first) }
            }
        }
        return Array(Dictionary(grouping: sets.indices, by: root).values).map { $0.map { sets[$0] } }
    }

    /// Wendet „Als Original“ an: In jeder Gruppe, in der eine der Kopien in `ids` steht, bleibt diese, und das bisherige
    /// Original wird zur Kopie. Nur wenn sie wirklich alles enthält, was das bisherige Original hat - sonst ginge z.B.
    /// dessen RAW verloren; dann bleibt die Gruppe, wie sie war. Liest Dateien - im Hintergrund aufrufen.
    public static func prefer(_ ids: Set<String>, in matches: [DuplicateMatch]) -> [DuplicateMatch] {
        guard !ids.isEmpty else { return matches }
        var out: [DuplicateMatch] = []
        let groups = Dictionary(grouping: matches, by: \.original.id)
        for (_, group) in groups.sorted(by: { $0.key < $1.key }) {
            let old = group[0].original
            guard let new = group.first(where: { ids.contains($0.duplicate.id) })?.duplicate, isContained(old, in: new) else {
                out += group
                continue
            }
            for copy in [old] + group.map(\.duplicate) where copy.id != new.id {
                out.append(DuplicateMatch(original: new, duplicate: copy, reason: reason(exactCopy, of: new.displayName, copy)))
            }
        }
        return out
    }

    /// Alle Bild-/Videodateien von `copy` kommen nach Größe und Schnell-Hash in `original` vor
    public static func isContained(_ copy: PhotoSet, in original: PhotoSet) -> Bool {
        func same(_ a: URL, _ b: URL) -> Bool {
            guard !CloudStorage.isPlaceholder(a), !CloudStorage.isPlaceholder(b),
                  let size = FileIdentity.size(a), size > 0, size == FileIdentity.size(b),
                  let hash = try? FileIdentity.quickHash(a) else { return false }
            return hash == (try? FileIdentity.quickHash(b))
        }
        return copy.id != original.id && copy.images.allSatisfy { f in original.images.contains { same(f, $0) } }
    }

    /// Alle Bild-/Videodateien von `copy` liegen Byte für Byte in `original` (liest die Dateien ganz)
    public static func isExactCopy(_ copy: PhotoSet, of original: PhotoSet) -> Bool {
        copy.id != original.id && copy.images.allSatisfy { f in
            !CloudStorage.isPlaceholder(f) && original.images.contains { g in
                !CloudStorage.isPlaceholder(g) && (try? FileIdentity.identical(f, g)) == true
            }
        }
    }
}

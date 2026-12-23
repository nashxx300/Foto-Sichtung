import Foundation

/// Stand der Suche nach Kopien: erst werden mögliche gesucht (gleich große Dateien), dann diese Fotos genau verglichen
public struct CopyProgress: Equatable, Sendable {
    public var isComparing: Bool
    public var done: Int
    /// 0 = noch unbekannt
    public var total: Int

    public init(isComparing: Bool = false, done: Int = 0, total: Int = 0) {
        self.isComparing = isComparing
        self.done = done
        self.total = total
    }
}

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
    /// Mitte übereinstimmen. Bei Abbruch der Task: [].
    /// `cache`: schon bekannte Prüfwerte - nur für die Suche, nie als letzter Nachweis vor dem Löschen.
    public static func findCopies(in sets: [PhotoSet], anyName: Bool = false, cache: HashCache? = nil,
                                  progress: ((CopyProgress) -> Void)? = nil) -> [DuplicateMatch] {
        // In der grünen Auswahl liegen gewollte Kopien
        let usable = sets.filter { !FileKinds.isInGreenSelection($0.dir) }
        if anyName {
            return compare(linked(usable, cache, progress: progress).filter { $0.count > 1 }, cache, progress: progress)
        }
        let groups = Dictionary(grouping: usable) { baseStem($0.stem).lowercased() }.filter { $0.value.count > 1 }
            .sorted { $0.key < $1.key }.map(\.value)
        return compare(groups, cache, progress: progress)
    }

    /// Der zweite Teil jeder Suche. Er liest je Foto bis zu 5 MB und dauert auf langsamen Platten am längsten
    private static func compare(_ groups: [[PhotoSet]], _ cache: HashCache?, progress: ((CopyProgress) -> Void)?) -> [DuplicateMatch] {
        inParallel(groups, weight: \.count, progress: progress.map { p in { p(.init(isComparing: true, done: $0, total: $1)) } }) { copies(in: $0, cache) }?
            .flatMap { $0 } ?? []
    }

    /// Fotos aus `sets`, die dem Namen nach zu denen in `few` gehören könnten (samt `few`)
    public static func relatives(of few: [PhotoSet], in sets: [PhotoSet]) -> [PhotoSet] {
        let names = Set(few.map { baseStem($0.stem).lowercased() })
        return sets.filter { names.contains(baseStem($0.stem).lowercased()) }
    }

    /// Mehrere zugleich, denn auf dem NAS besteht das Lesen vor allem aus Warten (gemessen: mehr als 8 bringt nichts).
    /// Ergebnis in der Reihenfolge von `items`; nil = Task abgebrochen. `progress` zählt `weight` zusammen und kommt am Anfang,
    /// am Ende und dazwischen höchstens zweimal pro Sekunde.
    private static func inParallel<T, R>(_ items: [T], weight: (T) -> Int = { _ in 1 }, progress: ((Int, Int) -> Void)? = nil,
                                         _ work: @escaping (T) -> R) -> [R]? {
        var out = [R?](repeating: nil, count: items.count)
        let weights = progress == nil ? [] : items.map(weight), total = weights.reduce(0, +)
        var done = 0, reported = Date()
        progress?(0, total)
        let lock = NSLock(), workers = 8, step = 64
        for start in stride(from: 0, to: items.count, by: step) {
            // Nur hier: In den Threads von `concurrentPerform` ist die Task nicht bekannt
            if Task.isCancelled { return nil }
            let end = min(start + step, items.count)
            var next = start
            DispatchQueue.concurrentPerform(iterations: min(workers, end - start)) { _ in
                while true {
                    lock.lock(); let i = next; next += 1; lock.unlock()
                    guard i < end else { return }
                    let r = autoreleasepool { work(items[i]) }
                    lock.lock()
                    out[i] = r
                    if let progress {
                        done += weights[i]
                        if done < total, Date().timeIntervalSince(reported) >= 0.5 {
                            reported = Date()
                            progress(done, total)
                        }
                    }
                    lock.unlock()
                }
            }
        }
        if total > 0, !Task.isCancelled { progress?(total, total) }
        return Task.isCancelled ? nil : out.compactMap { $0 }
    }

    /// Kopien innerhalb einer Gruppe von Kandidaten
    private static func copies(in candidates: [PhotoSet], _ cache: HashCache?) -> [DuplicateMatch] {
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
            let v = cache.map { $0.value(.quick, u, FileIdentity.quickHash) } ?? (try? FileIdentity.quickHash(u))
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
            let v = cache.map { $0.value(.middle, u, FileIdentity.middleHash) } ?? (try? FileIdentity.middleHash(u))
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

        var matches: [DuplicateMatch] = []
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
        return matches
    }

    /// 0 = `Capture` einer Session, 1 = `Selects`/`Output`, 2 = irgendwo sonst
    static func sessionRank(_ dir: URL) -> Int {
        let comps = dir.pathComponents
        return comps.contains("Capture") ? 0 : comps.contains("Selects") || comps.contains("Output") ? 1 : 2
    }

    /// Gruppen von Sets, die Kopien voneinander sein könnten: gleicher Grundname, oder irgendeine Datei ist gleich groß
    /// und beginnt gleich. Die Größe des Hauptbilds kennt schon der Scan; geöffnet werden nur gleich große Dateien.
    private static func linked(_ sets: [PhotoSet], _ cache: HashCache?, progress: ((CopyProgress) -> Void)?) -> [[PhotoSet]] {
        var parent = Array(sets.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        func join(_ a: Int, _ b: Int) { parent[root(a)] = root(b) }

        // Größen vorab: Die des Hauptbilds kennt der Scan
        guard let sizes = inParallel(sets, { s in s.images.map { f in
            f == s.primary && s.primarySize > 0 ? s.primarySize : CloudStorage.isPlaceholder(f) ? 0 : FileIdentity.size(f) ?? 0
        } }) else { return [] }
        var byName: [String: Int] = [:]
        var bySize: [Int64: [(set: Int, file: URL)]] = [:]
        for (i, s) in sets.enumerated() {
            if let first = byName.updateValue(i, forKey: baseStem(s.stem).lowercased()) { join(i, first) }
            for (f, bytes) in zip(s.images, sizes[i]) where bytes > 0 { bySize[bytes, default: []].append((i, f)) }
        }
        // Schon über den Namen verbundene Gruppen brauchen keine Vorprüfung
        let open = bySize.values.filter { files in files.contains { root($0.set) != root(files[0].set) } }
        let files = open.flatMap { $0 }
        guard let heads = inParallel(files, progress: progress.map { p in { p(.init(isComparing: false, done: $0, total: $1)) } }, { item -> String? in
            if CloudStorage.isPlaceholder(item.file) { return nil }
            return cache.map { $0.value(.head, item.file, FileIdentity.headHash) } ?? (try? FileIdentity.headHash(item.file))
        }) else { return [] }
        var rest = heads.makeIterator()
        for group in open {
            var byHead: [String: Int] = [:]
            for (i, _) in group {
                guard let next = rest.next(), let head = next else { continue }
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

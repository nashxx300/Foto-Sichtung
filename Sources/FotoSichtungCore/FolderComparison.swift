import Foundation

/// Vergleicht zwei Ordner (mit Unterordnern) nach Dateiinhalt: was ist in beiden, was nur in einem?
///
/// „In beiden“ heißt: **alle** Bild- und Videodateien eines Sets liegen Byte für Byte gleich auf der anderen
/// Seite. Fehlt dort z.B. nur das RAW, gilt das Set als „nur hier“. Was nicht gelesen werden konnte, wird nie
/// als vorhanden gezählt, sondern getrennt gemeldet.
public struct FolderComparison: Sendable {
    public enum Side: Sendable, CaseIterable, Hashable {
        case left, right
        public var other: Side { self == .left ? .right : .left }
    }

    /// Ein Foto, das es auf beiden Seiten gibt
    public struct Row: Identifiable, Hashable, Sendable {
        public let left: String
        public let right: String
        public var id: String { left + "\n" + right }
        public func set(_ side: Side) -> String { side == .left ? left : right }
    }

    public struct Progress: Sendable, Equatable {
        public var text: String
        public var fraction: Double?
        /// Woraus sich die Restzeit abschätzen lässt, nil = noch unbekannt
        public var step: Step?
        public init(text: String, fraction: Double? = nil, step: Step? = nil) {
            self.text = text
            self.fraction = fraction
            self.step = step
        }

        /// Teilschritt beim Vergleichen. Wie viel der letzte zu lesen hat, steht erst nach dem ersten fest - eine
        /// Restzeit gilt deshalb immer nur für den laufenden Schritt.
        public struct Step: Sendable, Equatable {
            public let number: Int
            public let isLast: Bool
            /// Im ersten Schritt Dateien, im zweiten Bytes
            public let done: Int
            public let total: Int
        }
    }

    /// Eine Sicherung und der Ordner, den sie sichert (`spiegel` in foto_roots.json)
    public struct Mirror: Sendable, Hashable {
        public let backup: URL
        public let source: URL
        public init(backup: URL, source: URL) {
            self.backup = backup
            self.source = source
        }
    }

    struct Stamp: Hashable, Sendable {
        let size: Int64
        let seconds: Int
        let nanos: Int

        init?(_ path: String) {
            var st = stat()
            guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return nil }
            size = st.st_size
            seconds = st.st_mtimespec.tv_sec
            nanos = st.st_mtimespec.tv_nsec
        }
    }

    struct File: Sendable {
        let stamp: Stamp
        /// Gleicher Schlüssel = Byte für Byte gleicher Inhalt; nil = kein Gegenstück möglich oder ungeprüft
        var key: String?
        var unchecked = false
    }

    public let leftRoot: URL
    public let rightRoot: URL
    let files: [String: File]
    let mirrors: [Mirror]
    /// Set-id -> warum dieses Exemplar mehr wert ist als sein Gegenstück (Sterne, Bearbeitungen)
    public private(set) var extraWork: [String: String] = [:]
    /// Set-id -> Begleitdateien, die mit diesem Exemplar verloren gingen, weil sie drüben fehlen oder älter sind. Nur, wenn sonst
    /// nichts für das Exemplar spricht (mehr Sterne, Landscape Post).
    public private(set) var lostEdits: [String: [URL]] = [:]
    private var inVariants: Set<String> = []
    /// Sets in Trash-Ordnern unterhalb der gewählten Ordner, die nicht mitverglichen werden
    public let ignoredInTrash: Int

    public private(set) var sets: [String: PhotoSet] = [:]
    /// Die beiden Ordner sind (zum Teil) Original und Sicherung - einmal bestimmt, weil dafür Pfade aufgelöst werden
    public let isBackupPair: Bool
    /// Seiten, deren Ordner selbst in einer grünen Auswahl liegt (auch über einen Symlink)
    private let greenSides: Set<Side>
    private var ids: [Side: [String]] = [:]
    private var holders: [Side: [String: [String]]] = [:]

    public private(set) var rows: [Row] = []
    /// Alle Sets, die in `rows` vorkommen
    private var paired: Set<String> = []
    private var only: [Side: [String]] = [:]
    private var open: [Side: [String]] = [:]
    private var covered: [Side: [String]] = [:]

    // MARK: Ergebnis

    public func root(_ side: Side) -> URL { side == .left ? leftRoot : rightRoot }
    public func all(_ side: Side) -> [PhotoSet] { (ids[side] ?? []).compactMap { sets[$0] } }
    /// Vollständig auf der anderen Seite vorhanden
    public func inBoth(_ side: Side) -> [PhotoSet] { (covered[side] ?? []).compactMap { sets[$0] } }
    /// Mindestens eine Bild-/Videodatei fehlt auf der anderen Seite
    public func only(_ side: Side) -> [PhotoSet] { (only[side] ?? []).compactMap { sets[$0] } }
    /// Steht unter „In beiden“ neben seinem Gegenstück, hat aber mehr Dateien, z.B. zusätzlich das RAW. Nur zum Anzeigen: Das
    /// Set gehört weiter zu `only` und bleibt damit gesperrt.
    public func more(_ side: Side) -> [PhotoSet] { only(side).filter { paired.contains($0.id) } }
    /// `only` ohne die Sets, die schon unter „In beiden“ stehen
    public func alone(_ side: Side) -> [PhotoSet] { only(side).filter { !paired.contains($0.id) } }
    /// Nicht prüfbar (nicht lesbar oder nur in der Cloud) - es ist offen, ob es drüben vorhanden ist
    public func unchecked(_ side: Side) -> [PhotoSet] { (open[side] ?? []).compactMap { sets[$0] } }
    /// Alles von dieser Seite liegt nachgewiesen auch auf der anderen
    public func isContained(_ side: Side) -> Bool {
        !(ids[side] ?? []).isEmpty && (only[side] ?? []).isEmpty && (open[side] ?? []).isEmpty
    }

    /// Dateien eines „nur hier“-Sets, die drüben fehlen - leer, wenn das Set dort gar nicht vorkommt
    public func partlyMissing(_ s: PhotoSet, _ side: Side) -> [URL] {
        let missing = s.images.filter { !exists($0, on: side.other) }
        return missing.count < s.images.count ? missing : []
    }

    /// Art der Dateien zum Anzeigen, jede nur einmal: „RAW“, „JPG“, „MOV“
    public static func kinds(_ files: [URL]) -> [String] {
        var out: [String] = []
        for f in files {
            let ext = f.pathExtension.uppercased()
            let kind = FileKinds.isRaw(ext) ? "RAW" : ext == "JPEG" ? "JPG" : ext
            if !out.contains(kind) { out.append(kind) }
        }
        return out
    }

    // MARK: Aussortieren

    /// Warum `id` nicht aussortiert werden darf, sonst nil. Jede Bild-/Videodatei braucht auf der anderen Seite
    /// ein Gegenstück, das sicher bleibt: nicht selbst aussortiert, nicht in einem Trash-Ordner und nicht die
    /// Sicherung bzw. das gesicherte Original. `onDisk` prüft zusätzlich, dass beide Dateien noch unverändert da sind.
    public func blocker(_ id: String, _ side: Side, onDisk: Bool = false) -> String? {
        guard let s = sets[id] else { return String(localized: "nicht mehr vorhanden") }
        var why: String?
        for f in s.images {
            guard let info = files[f.path], let key = info.key else { return String(localized: "drüben nicht vorhanden") }
            if onDisk, Stamp(f.path) != info.stamp { return String(localized: "seit dem Vergleich geändert") }
            let candidates = (holders[side.other]?[key] ?? []).compactMap { sets[$0] }
            guard !candidates.isEmpty else { return String(localized: "drüben nicht vorhanden") }
            let safe = candidates.contains { other in
                if other.rating == 1 || other.rating == -1 { why = String(localized: "drüben schon aussortiert"); return false }
                if Self.isInTrash(other.primary) { why = String(localized: "drüben nur in einem Trash-Ordner"); return false }
                // Die grüne Auswahl ist eine Arbeitskopie, auf die sich kein Original verlassen darf
                if inGreenSelection(other, side.other), !inGreenSelection(s, side) { why = String(localized: "drüben nur in einer grünen Auswahl"); return false }
                if isBackupPair, isBackup(f, of: other.primary) { why = String(localized: "drüben ist die Sicherung bzw. ihr Original"); return false }
                guard onDisk else { return true }
                let ok = other.images.contains { g in files[g.path].map { $0.key == key && Stamp(g.path) == $0.stamp } ?? false }
                if !ok { why = String(localized: "drüben inzwischen geändert oder weg") }
                return ok
            }
            if !safe { return why }
        }
        return nil
    }

    /// Für „alle auf einmal“: zusätzlich nie Live-Fotos (Regel 1b) und nie Exemplare mit mehr Sternen oder
    /// Bearbeitungen als ihr Gegenstück. `despiteEdits`: Der Nutzer hat gesehen, welche Bearbeitungen verloren gehen, und will das -
    /// alles andere bleibt gesperrt.
    public func bulkBlocker(_ id: String, _ side: Side, onDisk: Bool = false, despiteEdits: Bool = false) -> String? {
        if let why = blocker(id, side, onDisk: onDisk) { return why }
        guard let s = sets[id] else { return nil }
        // Diese Kopien sind gewollt - weg damit nur einzeln
        if inGreenSelection(s, side) { return String(localized: "gewollte Kopie (grüne Auswahl)") }
        if s.images.contains(where: { FileKinds.isVideo($0.pathExtension) }),
           s.images.contains(where: { FileKinds.isImage($0.pathExtension) }) { return String(localized: "Live-Foto") }
        return despiteEdits && lostEdits[id] != nil ? nil : extraWork[id]
    }

    /// Warum der ganze Ordner einer Seite nicht gelöscht werden darf (Grund -> Anzahl Fotos), leer = alles darin bleibt
    /// auf der anderen Seite sicher erhalten. Löschen im Ganzen ist eine Massenaktion, deshalb gelten deren Regeln.
    public func removalBlockers(_ side: Side, onDisk: Bool = false) -> [String: Int] {
        var why: [String: Int] = [:]
        for id in ids[side] ?? [] {
            if let reason = bulkBlocker(id, side, onDisk: onDisk) { why[reason, default: 0] += 1 }
        }
        return why
    }

    private func inGreenSelection(_ s: PhotoSet, _ side: Side) -> Bool { greenSides.contains(side) || FileKinds.isInGreenSelection(s.dir) }

    // MARK: Änderungen nachführen

    public mutating func update(_ s: PhotoSet) {
        if sets[s.id] != nil { sets[s.id] = s }
    }

    /// Liest die Bewertungen der gemeinsamen Fotos neu von der Platte (andere Programme, ⌘Z)
    public mutating func reloadRatings() {
        let old = Set(rows.flatMap { [$0.left, $0.right] }).compactMap { sets[$0] }
        let lock = NSLock()
        var fresh: [PhotoSet] = []
        // Auf langsamen Platten zählt die Wartezeit je Datei
        DispatchQueue.concurrentPerform(iterations: old.count) { i in
            let s = Self.withFreshRating(old[i])
            lock.withLock { fresh.append(s) }
        }
        for s in fresh { sets[s.id] = s }
    }

    /// Set mit der Bewertung, die jetzt in der Sidecar steht (auch in einer seit dem Einlesen neu angelegten)
    public static func withFreshRating(_ set: PhotoSet) -> PhotoSet {
        var s = set
        if s.xmpSidecar == nil {
            let own = [".xmp", ".XMP"].map { s.dir.appendingPathComponent(s.stem + $0) }
            if let created = own.first(where: { FileManager.default.fileExists(atPath: $0.path) }) { s.sidecars.append(created) }
        }
        guard let xmp = s.xmpSidecar, FileManager.default.fileExists(atPath: xmp.path) else { return s }
        let r = Metadata.rating(xmpFile: xmp)
        s.rating = r == 0 ? nil : r
        return s
    }

    public mutating func remove(_ gone: Set<String>) {
        guard sets.keys.contains(where: gone.contains) else { return }
        for id in gone { sets[id] = nil }
        for side in Side.allCases { ids[side]?.removeAll { gone.contains($0) } }
        classify()
    }

    // MARK: Vergleich

    /// Grund, warum sich zwei Ordner nicht vergleichen lassen, sonst nil
    public static func problem(left: URL, right: URL) -> String? {
        for u in [left, right] {
            if PhotosLibrary.contains(u) {
                return String(localized: "„\(u.lastPathComponent)“ gehört zur Fotos-App. Ihre Mediathek darf nur die Fotos-App selbst ändern.")
            }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue else {
                return String(localized: "„\(u.lastPathComponent)“ ist nicht erreichbar.")
            }
        }
        // Sonst wäre jedes Foto seine eigene „Kopie“
        if sameOrInside(left, right), sameOrInside(right, left) { return String(localized: "Das ist zweimal derselbe Ordner.") }
        if sameOrInside(left, right) { return String(localized: "Der linke Ordner liegt im rechten. Bitte zwei getrennte Ordner wählen.") }
        if sameOrInside(right, left) { return String(localized: "Der rechte Ordner liegt im linken. Bitte zwei getrennte Ordner wählen.") }
        return nil
    }

    public static func run(left: URL, right: URL, mirrors: [Mirror] = [],
                           progress: @escaping @Sendable (Progress) -> Void) async throws -> FolderComparison {
        if let p = problem(left: left, right: right) { throw ToolError(p) }
        progress(Progress(text: String(localized: "Lese „\(left.lastPathComponent)“ …")))
        let l = Scanner.scan(root: left, recursive: true)
        try Task.checkCancellation()
        progress(Progress(text: String(localized: "Lese „\(right.lastPathComponent)“ …")))
        let r = Scanner.scan(root: right, recursive: true)
        try Task.checkCancellation()

        // Fotos in Trash-Ordnern sind schon aussortiert: sie zählen nicht als vorhanden. Ist ein Trash-Ordner
        // selbst gewählt, wird er verglichen, gilt aber nie als sicheres Gegenstück (`blocker`).
        func keep(_ s: PhotoSet, _ root: URL) -> Bool { isInTrash(root.appendingPathComponent("x")) || !isInTrash(s.primary) }
        let lk = l.filter { keep($0, left) }, rk = r.filter { keep($0, right) }
        let files = try await identify(lk, rk, progress: progress)
        return FolderComparison(left: left, right: right, leftSets: lk, rightSets: rk, files: files, mirrors: mirrors,
                                ignored: l.count - lk.count + r.count - rk.count)
    }

    private init(left: URL, right: URL, leftSets: [PhotoSet], rightSets: [PhotoSet], files: [String: File],
                 mirrors: [Mirror], ignored: Int) {
        leftRoot = left
        rightRoot = right
        self.files = files
        self.mirrors = mirrors
        ignoredInTrash = ignored
        func overlap(_ a: URL, _ b: URL) -> Bool { Self.isInside(a.path, b) || Self.isInside(b.path, a) }
        isBackupPair = mirrors.contains { m in
            (overlap(left, m.backup) && overlap(right, m.source)) || (overlap(right, m.backup) && overlap(left, m.source))
        }
        greenSides = Set([(Side.left, left), (.right, right)].filter { FileKinds.isInGreenSelection(SessionCopy.real($0.1)) }.map(\.0))
        func sorted(_ s: [PhotoSet]) -> [PhotoSet] { s.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending } }
        ids = [.left: sorted(leftSets).map(\.id), .right: sorted(rightSets).map(\.id)]
        for s in leftSets + rightSets { sets[s.id] = s }
        classify()

        inVariants = Deleter.imagesInVariants(of: leftSets + rightSets)
        for side in Side.allCases { assess(side) }
    }

    /// Was spricht für die Exemplare dieser Seite? `only` = nur diese
    private mutating func assess(_ side: Side, only: Set<String>? = nil) {
        for id in only ?? [] { (extraWork[id], lostEdits[id]) = (nil, nil) }
        for row in rows where only?.contains(row.set(side)) != false {
            guard let s = sets[row.set(side)], let other = sets[row.set(side.other)] else { continue }
            // Mit mehreren gleichen Exemplaren drüben zählt der strengste Grund
            if extraWork[s.id] != nil, lostEdits[s.id] == nil { continue }
            if let why = Self.special(s, comparedTo: other, inVariants: inVariants) {
                extraWork[s.id] = why
                lostEdits[s.id] = nil
                continue
            }
            let lost = Self.lost(s, comparedTo: other)
            guard let why = Self.reason(lost) else { continue }
            extraWork[s.id] = extraWork[s.id] ?? why
            let known = lostEdits[s.id] ?? []
            lostEdits[s.id] = known + (lost.missing + lost.newer).filter { !known.contains($0) }
        }
    }

    /// Sieht direkt vor dem Aussortieren noch einmal auf der Platte nach, ob inzwischen etwas dazugekommen ist
    public mutating func reloadWork(_ ids: Set<String>, _ side: Side) { assess(side, only: ids) }

    /// Bestimmt je Datei einen Inhaltsschlüssel - ganz gelesen werden nur Dateien, für die es nach Größe und
    /// Schnell-Hash drüben ein Gegenstück geben kann
    private static func identify(_ left: [PhotoSet], _ right: [PhotoSet],
                                 progress: @escaping @Sendable (Progress) -> Void) async throws -> [String: File] {
        var files: [String: File] = [:]
        var paths: [Side: [String]] = [:]
        for (side, sets) in [(Side.left, left), (.right, right)] {
            for u in sets.flatMap(\.images) {
                // Nicht mehr lesbar: ohne Eintrag gilt die Datei nie als vorhanden
                guard let st = Stamp(u.path) else { continue }
                files[u.path] = File(stamp: st)
                paths[side, default: []].append(u.path)
            }
        }

        /// Dateien, deren Merkmal auf beiden Seiten vorkommt
        func onBothSides<K: Hashable>(_ key: (String) -> K?) -> [String] {
            let l = Set((paths[.left] ?? []).compactMap(key)), r = Set((paths[.right] ?? []).compactMap(key))
            let common = l.intersection(r)
            func matching(_ side: Side) -> [String] { (paths[side] ?? []).filter { p in key(p).map(common.contains) ?? false } }
            return mixed(matching(.left), matching(.right))
        }

        let sameSize = onBothSides { p in files[p].flatMap { $0.stamp.size > 0 ? $0.stamp.size : nil } }
        var quick: [String: String] = [:]
        var percent = -1, last = Date.distantPast
        func report(_ text: String, _ fraction: Double, _ step: Progress.Step) {
            // Auf dem Netzlaufwerk dauert ein Prozent oft Minuten: dann wenigstens jede Sekunde melden
            guard Int(fraction * 100) != percent || Date().timeIntervalSince(last) >= 1 else { return }
            percent = Int(fraction * 100)
            last = Date()
            progress(Progress(text: text, fraction: fraction, step: step))
        }
        try await each(sameSize, work: { p -> String? in
            // Nur in der Cloud: Lesen würde die Datei herunterladen
            CloudStorage.isPlaceholder(URL(fileURLWithPath: p)) ? nil : try? FileIdentity.quickHash(URL(fileURLWithPath: p))
        }) { p, hash, n in
            if let hash { quick[p] = hash } else { files[p]?.unchecked = true }
            report(String(localized: "Schritt 1 von 2: Kurzer Blick in \(n) von \(sameSize.count) Dateien"), 0.2 * Double(n) / Double(sameSize.count),
                   .init(number: 1, isLast: false, done: n, total: sameSize.count))
        }

        // Bis 2 MiB hat der Schnell-Hash schon die ganze Datei gelesen
        let candidates = onBothSides { quick[$0] }
        let small = Set(candidates.filter { (files[$0]?.stamp.size ?? 0) <= Int64(2 * FileIdentity.chunk) })
        for p in small { files[p]?.key = quick[p] }
        let large = candidates.filter { !small.contains($0) }
        let total = max(large.reduce(Int64(0)) { $0 + (files[$1]?.stamp.size ?? 0) }, 1)
        var done: Int64 = 0
        try await each(large, work: { p -> String? in
            do { return try FileIdentity.fullHash(URL(fileURLWithPath: p)) } catch is CancellationError {
                throw CancellationError()
            } catch { return nil }
        }) { p, hash, n in
            if let hash { files[p]?.key = hash } else { files[p]?.unchecked = true }
            done += files[p]?.stamp.size ?? 0
            report(String(localized: "Schritt 2 von 2: Vergleiche Inhalt … \(n) von \(large.count) Dateien"), 0.2 + 0.8 * Double(done) / Double(total),
                   .init(number: 2, isLast: true, done: Int(done), total: Int(total)))
        }
        return files
    }

    /// Beide Seiten gleichmäßig gemischt: Liegt eine auf dem Mac und eine auf dem NAS, wäre die Restzeit sonst zuerst
    /// viel zu kurz
    static func mixed(_ a: [String], _ b: [String]) -> [String] {
        var out: [String] = [], i = 0, j = 0
        out.reserveCapacity(a.count + b.count)
        while i < a.count || j < b.count {
            if j == b.count || (i < a.count && i * b.count <= j * a.count) { out.append(a[i]); i += 1 } else { out.append(b[j]); j += 1 }
        }
        return out
    }

    /// Höchstens vier Dateien gleichzeitig; `result` läuft nacheinander
    private static func each(_ paths: [String], work: @escaping @Sendable (String) throws -> String?,
                             result: (String, String?, Int) -> Void) async throws {
        try await withThrowingTaskGroup(of: (String, String?).self) { group in
            var next = paths.makeIterator()
            func add() { if let p = next.next() { group.addTask { try Task.checkCancellation(); return (p, try work(p)) } } }
            for _ in 0..<4 { add() }
            var n = 0
            while let (p, hash) = try await group.next() {
                n += 1
                result(p, hash, n)
                add()
            }
        }
        try Task.checkCancellation()
    }

    private func exists(_ f: URL, on side: Side) -> Bool {
        guard let key = files[f.path]?.key else { return false }
        return !(holders[side]?[key] ?? []).isEmpty
    }

    private mutating func classify() {
        var uncheckedSizes: [Side: Set<Int64>] = [:]
        for side in Side.allCases {
            var h: [String: [String]] = [:]
            for s in all(side) {
                for f in s.images {
                    guard let info = files[f.path] else { continue }
                    if let key = info.key { h[key, default: []].append(s.id) }
                    if info.unchecked { uncheckedSizes[side, default: []].insert(info.stamp.size) }
                }
            }
            holders[side] = h
        }
        for side in Side.allCases {
            var c: [String] = [], o: [String] = [], u: [String] = []
            for s in all(side) {
                let missing = s.images.filter { !exists($0, on: side.other) }
                if missing.isEmpty {
                    c.append(s.id)
                } else if missing.contains(where: { f in
                    guard let info = files[f.path] else { return true }
                    // Auch offen, wenn drüben eine gleich große Datei nicht lesbar war
                    return info.unchecked || uncheckedSizes[side.other]?.contains(info.stamp.size) == true
                }) {
                    u.append(s.id)
                } else {
                    o.append(s.id)
                }
            }
            covered[side] = c
            only[side] = o
            open[side] = u
        }

        var result: [Row] = []
        var shown = Set<String>()
        for side in Side.allCases {
            for id in covered[side] ?? [] where side == .left || !shown.contains(id) {
                guard let s = sets[id], let partner = partner(of: s, side) else { continue }
                result.append(side == .left ? Row(left: id, right: partner) : Row(left: partner, right: id))
                shown.insert(partner)
            }
        }
        rows = result
        paired = Set(result.flatMap { [$0.left, $0.right] })
    }

    /// Passendstes Gegenstück: gleiche Dateien, dann nicht aussortiert, dann gleicher Name
    private func partner(of s: PhotoSet, _ side: Side) -> String? {
        guard let key = files[s.primary.path]?.key else { return nil }
        let mine = Set(s.images.compactMap { files[$0.path]?.key })
        func score(_ o: PhotoSet) -> Int {
            let theirs = Set(o.images.compactMap { files[$0.path]?.key })
            var n = theirs == mine ? 4 : 0
            if o.rating != 1 && o.rating != -1 { n += 2 }
            if o.stem == s.stem { n += 1 }
            return n
        }
        let candidates = (holders[side.other]?[key] ?? []).compactMap { sets[$0] }
        let best = candidates.max { (a: PhotoSet, b: PhotoSet) -> Bool in
            let sa = score(a), sb = score(b)
            return sa == sb ? a.id > b.id : sa < sb
        }
        return best?.id
    }

    // MARK: Mehr wert als das Gegenstück?

    public static func extraWork(_ s: PhotoSet, comparedTo other: PhotoSet, inVariants: Set<String>,
                                 missingEdits: String = String(localized: "hat Bearbeitungen, die drüben fehlen")) -> String? {
        special(s, comparedTo: other, inVariants: inVariants) ?? reason(lost(s, comparedTo: other), missingEdits: missingEdits)
    }

    /// Mehr als nur Bearbeitungen
    private static func special(_ s: PhotoSet, comparedTo other: PhotoSet, inVariants: Set<String>) -> String? {
        if let r = s.rating, r >= 2, r > (other.rating ?? 0) { return String(localized: "hat mehr Sterne als das andere") }
        if s.images.contains(where: { inVariants.contains($0.plainPath) }) { return String(localized: "wird in Landscape Post verwendet") }
        return nil
    }

    private static func reason(_ lost: (missing: [URL], newer: [URL]),
                               missingEdits: String = String(localized: "hat Bearbeitungen, die drüben fehlen")) -> String? {
        !lost.missing.isEmpty ? missingEdits : lost.newer.isEmpty ? nil : String(localized: "hat neuere Bearbeitungen als das andere")
    }

    /// Begleitdateien mit Arbeit darin, die es bei `other` nicht gibt oder nur älter
    private static func lost(_ s: PhotoSet, comparedTo other: PhotoSet) -> (missing: [URL], newer: [URL]) {
        var missing: [URL] = [], newer: [URL] = []
        let theirs = Dictionary(edits(other).map { (suffix($0, other), $0) }, uniquingKeysWith: { a, _ in a })
        for f in edits(s) {
            guard let g = theirs[suffix(f, s)] else { missing.append(f); continue }
            if FileManager.default.contentsEqual(atPath: f.path, andPath: g.path) { continue }
            func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantFuture }
            if date(f) > date(g) || date(f) == .distantFuture { newer.append(f) }
        }
        return (missing, newer)
    }

    /// Begleitdateien mit möglicher Arbeit darin - ohne Vorschauen aus Begleitordnern und ohne die winzigen Sidecars,
    /// die nur die Bewertung enthalten
    static func edits(_ s: PhotoSet) -> [URL] {
        let previews = Erweiterungen.vorschauordner
        return (s.sidecars + s.subfolderFiles).filter { f in
            if f.pathComponents.contains(where: previews.contains) { return false }
            return !FileKinds.isXMP(f.pathExtension) || (FileIdentity.size(f) ?? .max) > 2048
        }
    }

    private static func suffix(_ f: URL, _ s: PhotoSet) -> String {
        let name = f.lastPathComponent
        return (name.hasPrefix(s.stem) ? String(name.dropFirst(s.stem.count)) : name).lowercased()
    }

    // MARK: Pfade

    static func isInTrash(_ file: URL) -> Bool {
        file.deletingLastPathComponent().pathComponents.contains {
            ["Trash", "_Trash_Sichtung", ".Trash", ".Trashes", Deleter.networkTrashName].contains($0)
        }
    }

    private func isBackup(_ a: URL, of b: URL) -> Bool {
        mirrors.contains { m in
            (Self.isInside(a.path, m.backup) && Self.isInside(b.path, m.source))
                || (Self.isInside(a.path, m.source) && Self.isInside(b.path, m.backup))
        }
    }

    private static func isInside(_ path: String, _ folder: URL) -> Bool {
        URL(fileURLWithPath: Proposals.key(path)).pathComponents
            .starts(with: URL(fileURLWithPath: Proposals.key(folder.path)).pathComponents)
    }

    /// Über Gerät und Inode statt über den Namen - erkennt auch Symlinks und andere Groß-/Kleinschreibung
    static func sameOrInside(_ a: URL, _ b: URL) -> Bool {
        func ident(_ u: URL) -> [UInt64]? {
            var st = stat()
            return stat(u.path, &st) == 0 ? [UInt64(bitPattern: Int64(st.st_dev)), UInt64(st.st_ino)] : nil
        }
        guard let target = ident(b) else { return false }
        var u = URL(fileURLWithPath: Proposals.key(a.path))
        while true {
            if ident(u) == target { return true }
            if u.path == "/" { return false }
            u = u.deletingLastPathComponent()
        }
    }
}

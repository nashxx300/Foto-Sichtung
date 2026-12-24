import Foundation

/// Findet Fotos, die es in verschiedener Qualität mehrfach gibt: verkleinert, stärker komprimiert oder in einem anderen
/// Format (HEIC/JPG). Verglichen wird das Bild selbst (`ImagePrint`), nicht der Name. „Sieht gleich aus“ ist kein Beweis
/// wie bei byte-gleichen Kopien - deshalb gibt es hier kein „alle auf einmal“: Jede Gruppe wird einzeln bestätigt oder
/// einzeln angehakt (`Choice`).
///
/// Nicht dabei: RAWs (samt ihren JPGs), Videos, Bildschirmfotos, Trash-Ordner, 1★-Fotos ohne Partner und die gewollten
/// Kopien in `_Gruen_Auswahl`.
public struct QualityGroups: Sendable {
    public struct Info: Sendable {
        public let width: Int
        public let height: Int
        public let bytes: Int64
        public let captureDate: String?
        /// Alle geprüften Bilddateien des Sets (Pfad -> Stand bei der Suche): Aussortieren trifft sie gemeinsam
        let files: [String: FolderComparison.Stamp]
        /// Warum eine weitere Datei des Sets nicht mit weg darf, sonst nil
        let otherFile: String?
        public var pixels: Int { Int.product(width, height) }
    }

    /// Fassungen eines Fotos, die beste zuerst
    public struct Group: Identifiable, Hashable, Sendable {
        public var members: [String]
        public var id: String { members[0] }
    }

    public struct Progress: Sendable, Equatable {
        public let done: Int
        public let total: Int
        public init(done: Int, total: Int) {
            self.done = done
            self.total = total
        }
    }

    public private(set) var groups: [Group] = []
    public private(set) var sets: [String: PhotoSet] = [:]
    public private(set) var info: [String: Info] = [:]
    /// Set-id -> was an der schlechteren Fassung trotzdem mehr wert ist (Sterne, Bearbeitungen, Aufnahmedatum)
    public private(set) var extra: [String: String] = [:]
    /// Nur in der Cloud - nicht geprüft, weil Lesen sie herunterladen würde
    public let cloudOnly: Int
    /// HEIC und JPG mit demselben Namen im selben Ordner gelten als ein Foto und lassen sich hier nicht trennen
    public let sameName: Int

    static let formats: Set<String> = ["jpg", "jpeg", "heic", "heif", "png", "webp", "avif", "jxl"]

    // MARK: Regeln

    /// Was bleibt: die beste Fassung, die nicht schon aussortiert ist. nil = alle sind aussortiert
    public func keeper(_ g: Group) -> PhotoSet? {
        g.members.lazy.compactMap { sets[$0] }.first { $0.rating != 1 && $0.rating != -1 }
    }

    public func group(of id: String) -> Group? { groups.first { $0.members.contains(id) } }

    /// Warum `id` nicht aussortiert werden darf, sonst nil. `onDisk` prüft zusätzlich, dass beide Dateien seit der Suche
    /// unverändert sind und die bleibende nicht inzwischen (z.B. in einem anderen Fotoprogramm) selbst aussortiert wurde.
    public func blocker(_ id: String, onDisk: Bool = false) -> String? {
        guard let s = sets[id], let g = group(of: id) else { return String(localized: "nicht mehr vorhanden") }
        guard let best = keeper(g) else { return String(localized: "alle Fassungen sind aussortiert") }
        if best.id == id { return String(localized: "bleibt als beste Fassung") }
        if s.images.contains(where: { FileKinds.isVideo($0.pathExtension) }) { return String(localized: "Live-Foto: Das Video ginge mit verloren") }
        if let why = info[id]?.otherFile { return why }
        // Seit der Suche ist eine Datei mit gleichem Namen dazugekommen
        if let new = s.images.first(where: { info[id]?.files[$0.path] == nil }) { return String(localized: "\(Self.ext(new))-Datei ist neu und nicht geprüft") }
        if let why = RejectGuard.blocker(copy: s, original: best) { return why }
        guard onDisk else { return nil }
        for f in s.images + [best.primary] {
            guard let stamp = info[f == best.primary ? best.id : id]?.files[f.path], FolderComparison.Stamp(f.path) == stamp else { return String(localized: "seit der Suche geändert") }
        }
        return RejectGuard.blocker(copy: s, original: FolderComparison.withFreshRating(best))
    }

    /// Schlechtere Fassungen, die der Knopf der Gruppe aussortiert: nichts mit Sternen oder Bearbeitungen, die sonst fehlen
    public func suggested(_ g: Group) -> [String] {
        g.members.filter { sets[$0]?.rating != 1 && extra[$0] == nil && blocker($0) == nil }
    }

    /// Was der Nutzer beim Anhaken einer Gruppe gesehen hat. Ändert sich daran etwas, gilt das Häkchen nicht mehr.
    public struct Choice: Hashable, Sendable {
        public let best: String
        public let reject: [String]
    }

    /// nil = in dieser Gruppe gibt es nichts auszusortieren
    public func choice(_ g: Group) -> Choice? {
        let ids = suggested(g)
        guard !ids.isEmpty, let best = keeper(g) else { return nil }
        return Choice(best: best.id, reject: ids)
    }

    /// Häkchen (Gruppen-id -> Stand beim Anhaken), die noch genau so gelten
    public func stillValid(_ marks: [String: Choice]) -> [String: Choice] {
        guard !marks.isEmpty else { return [:] }
        let now = Dictionary(groups.filter { marks[$0.id] != nil }.map { ($0.id, choice($0)) }, uniquingKeysWith: { a, _ in a })
        return marks.filter { id, mark in now[id] == .some(mark) }
    }

    /// Hier aussortiert, und die bessere Fassung bleibt
    public func rejected() -> [PhotoSet] {
        groups.flatMap(\.members).compactMap { id in sets[id].flatMap { $0.rating == 1 && blocker(id) == nil ? $0 : nil } }
    }

    /// Woran man die schlechtere Fassung erkennt
    public func difference(_ id: String, to best: String) -> String {
        guard let a = info[id], let b = info[best], let s = sets[id], let t = sets[best] else { return "" }
        let percent = Int((Double(a.pixels) / Double(max(b.pixels, 1)) * 100).rounded())
        if percent < 97 { return percent < 1 ? String(localized: "viel kleiner") : String(localized: "nur \(percent) % der Bildpunkte") }
        if percent > 103 { return String(localized: "mehr Bildpunkte") }
        if Self.format(s) != Self.format(t) { return String(localized: "anderes Format (\(Self.format(s)))") }
        if a.bytes == b.bytes { return String(localized: "gleiche Qualität") }
        return a.bytes < b.bytes ? String(localized: "stärker komprimiert") : String(localized: "weniger komprimiert")
    }

    /// „2 Dateien: .jpeg und .jpg“, wenn mehrere Dateien mit diesem Namen gemeinsam aussortiert würden, sonst nil
    public func fileList(_ id: String) -> String? {
        guard let s = sets[id], s.images.count > 1 else { return nil }
        let all = s.images.map { "." + $0.pathExtension }
        return String(localized: "\(all.count) Dateien: \(joinedWithAnd(all))")
    }

    private static func ext(_ u: URL) -> String { "." + u.pathExtension }

    public static func format(_ s: PhotoSet) -> String {
        let e = s.primary.pathExtension.uppercased()
        return ["JPEG": "JPG", "HEIF": "HEIC"][e] ?? e
    }

    // MARK: Nachführen

    /// Übernimmt Bewertungen aus dem geöffneten Ordner und entfernt, was dort nicht mehr liegt
    public mutating func sync(with current: [PhotoSet]) {
        guard !groups.isEmpty else { return }
        var now: [String: PhotoSet] = [:]
        for s in current where sets[s.id] != nil { now[s.id] = s }
        sets = now
        groups = groups.compactMap { g in
            let left = g.members.filter { now[$0] != nil }
            return left.count > 1 ? Group(members: left) : nil
        }
    }

    // MARK: Suchen

    /// `skip`: schon als byte-gleiche Kopie bekannt (Kachel „Doppelte Fotos“)
    public static func find(in all: [PhotoSet], skip: Set<String> = [], parallel: Int = 4,
                            progress: @escaping @Sendable (Progress) -> Void) async throws -> QualityGroups {
        let candidates = all.filter { s in
            !s.isVideo && !skip.contains(s.id) && formats.contains(s.primary.pathExtension.lowercased())
                && !FileKinds.isInGreenSelection(s.dir) && !FolderComparison.isInTrash(s.primary)
        }
        let cloud = candidates.filter { CloudStorage.isPlaceholder($0.primary) }.count
        let sameName = candidates.filter { s in s.images.filter { formats.contains($0.pathExtension.lowercased()) }.count > 1 }.count

        var found: [Item] = []
        try await withThrowingTaskGroup(of: Item?.self) { tasks in
            var next = candidates.makeIterator()
            func add() {
                guard let s = next.next() else { return }
                tasks.addTask(priority: .utility) {
                    try Task.checkCancellation()
                    return autoreleasepool {
                        guard let p = ImagePrint(s.primary), p.isDistinctive, !ScreenshotDetector.isScreenshot(s.primary) else { return nil }
                        // Weitere Dateien mit gleichem Namen (.jpeg und .jpg) gingen beim Aussortieren mit verloren
                        var others: [URL: ImagePrint] = [:]
                        for u in s.images.dropFirst() where formats.contains(u.pathExtension.lowercased()) { others[u] = ImagePrint(u) }
                        return Item(set: s, print: p, others: others)
                    }
                }
            }
            for _ in 0..<max(parallel, 1) { add() }
            var done = 0
            while let item = try await tasks.next() {
                done += 1
                if let item { found.append(item) }
                progress(Progress(done: done, total: candidates.count))
                add()
            }
        }
        try Task.checkCancellation()
        return try QualityGroups(found, cloudOnly: cloud, sameName: sameName)
    }

    struct Item: Sendable {
        let set: PhotoSet
        let print: ImagePrint
        /// Weitere Bilddateien des Sets, soweit lesbar
        var others: [URL: ImagePrint] = [:]
    }

    /// Jede weitere Datei des Sets muss selbst dasselbe Foto wie `best` zeigen und darf nicht besser sein
    private static func problem(otherFilesOf x: Item, best: ImagePrint) -> String? {
        for u in x.set.images.dropFirst() where !FileKinds.isVideo(u.pathExtension) {
            guard let p = x.others[u] else { return String(localized: "Die \(ext(u))-Datei gleichen Namens ließ sich nicht prüfen") }
            if p.isOtherShot(than: best) || !best.couldMatch(p) || !best.difference(to: p).isSamePhoto {
                return String(localized: "Die \(ext(u))-Datei gleichen Namens zeigt etwas anderes")
            }
            if Double(p.pixels) > Double(best.pixels) * 1.03 { return String(localized: "Die \(ext(u))-Datei gleichen Namens hat mehr Bildpunkte") }
        }
        return nil
    }

    init(_ found: [Item], cloudOnly: Int = 0, sameName: Int = 0) throws {
        self.cloudOnly = cloudOnly
        self.sameName = sameName
        // Beste Fassung zuerst; die Reihenfolge der parallelen Suche darf keine Rolle spielen
        let items = found.sorted { Self.isBetter($0, $1) }
        // Nur Bilder ähnlicher Helligkeit vergleichen
        let byMean = items.indices.sorted { items[$0].print.mean < items[$1].print.mean }
        var matches: [Int: [(other: Int, distance: Double)]] = [:]
        for (n, i) in byMean.enumerated() {
            if n % 64 == 0 { try Task.checkCancellation() }
            let a = items[i].print
            for j in byMean[(n + 1)...] {
                let b = items[j].print
                if b.mean - a.mean > 4 { break }
                guard a.couldMatch(b), !a.isOtherShot(than: b) else { continue }
                let d = a.difference(to: b)
                guard d.isSamePhoto else { continue }
                let distance = d.mean + d.block + (1 - d.structure) * 50
                matches[i, default: []].append((j, distance))
                matches[j, default: []].append((i, distance))
            }
        }
        // Jede Fassung kommt zu der ähnlichsten besten. Sie muss dieser selbst gleichen (keine Ketten über Zwischenstufen),
        // und kein Mitglied darf laut Aufnahmedaten ein anderes Foto sein.
        var members: [Int: [Int]] = [:]
        for i in items.indices {
            let leaders = (matches[i] ?? []).filter { members[$0.other] != nil }.sorted { $0.distance < $1.distance }
            if let l = leaders.first(where: { l in members[l.other]!.allSatisfy { !items[$0].print.isOtherShot(than: items[i].print) } }) {
                members[l.other]!.append(i)
            } else {
                members[i] = [i]
            }
        }
        let real = members.values.filter { $0.count > 1 }
        let inVariants = Deleter.imagesInVariants(of: real.flatMap { $0.map { items[$0].set } })
        for m in real {
            let best = items[m[0]]
            for i in m {
                let s = items[i].set, p = items[i].print
                var files = [s.primary.path: p.stamp]
                for (u, o) in items[i].others { files[u.path] = o.stamp }
                sets[s.id] = s
                info[s.id] = Info(width: p.width, height: p.height, bytes: p.stamp.size, captureDate: p.captureDate, files: files,
                                  otherFile: i == m[0] ? nil : Self.problem(otherFilesOf: items[i], best: best.print))
                guard i != m[0] else { continue }
                if let why = FolderComparison.extraWork(s, comparedTo: best.set, inVariants: inVariants,
                                                             missingEdits: String(localized: "hat Bearbeitungen, die dem besten Foto fehlen")) {
                    extra[s.id] = why
                } else if p.captureDate != nil || items[i].others.values.contains(where: { $0.captureDate != nil }), best.print.captureDate == nil {
                    extra[s.id] = String(localized: "nur hier steht das Aufnahmedatum")
                }
            }
            groups.append(Group(members: m.map { items[$0].set.id }))
        }
        // Wo am meisten Platz frei wird, zuerst
        func gain(_ g: Group) -> Int64 { g.members.dropFirst().reduce(0) { $0 + (sets[$1]?.totalSize ?? 0) } }
        groups.sort { (gain($0), $1.id) > (gain($1), $0.id) }
    }

    /// Mehr Bildpunkte, dann mit Aufnahmedaten (Original statt Weiterleitung), dann HEIC vor JPG (das iPhone-Original ist
    /// trotz gleicher Qualität kleiner), dann die größere Datei
    private static func isBetter(_ a: Item, _ b: Item) -> Bool {
        func key(_ x: Item) -> [Double] {
            // Stufen von 5 %, damit ein Pixel Rundung nicht entscheidet
            [(log(Double(max(x.print.pixels, 1))) / log(1.05)).rounded(),
             x.print.captureDate != nil && x.print.camera != nil ? 1 : 0,
             ["heic", "heif"].contains(x.set.primary.pathExtension.lowercased()) ? 1 : 0,
             Double(x.print.stamp.size)]
        }
        let ka = key(a), kb = key(b)
        if ka != kb { return kb.lexicographicallyPrecedes(ka) }
        return a.set.id.count == b.set.id.count ? a.set.id < b.set.id : a.set.id.count < b.set.id.count
    }
}

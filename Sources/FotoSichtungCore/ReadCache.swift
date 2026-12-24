import CryptoKit
import Foundation

/// Was beim Einlesen aus den Dateien eines Fotos kommt (im Unterschied zu Name, Größe und Datum, die der Ordner selbst nennt)
public struct Reading: Codable, Equatable, Sendable {
    public var rating: Int?
    public var color = ColorMarks()
    public var isLivePhoto = false
    public var videoDuration: Double?

    init(_ s: PhotoSet) {
        rating = s.rating
        color = s.color
        isLivePhoto = s.isLivePhoto
        videoDuration = s.videoDuration
    }

    public func apply(to s: inout PhotoSet) {
        s.rating = rating.map { max(-1, min(5, $0)) }
        s.color = color
        s.isLivePhoto = isLivePhoto
        s.videoDuration = videoDuration
        s.isRead = true
    }
}

/// Gedächtnis fürs Einlesen von Netzlaufwerken, je Fotoordner eine kleine Datei auf diesem Mac. Ein Eintrag gilt nur, solange
/// sich an keiner Datei des Fotos etwas geändert hat (`stamp`). Nur zum Anzeigen: Vor dem Löschen liest die App die Sterne
/// immer frisch. Unlesbar, veraltet oder gelöscht = es wird einfach neu gelesen.
public struct ReadCache: Sendable {
    struct Entry: Codable, Equatable { let stamp: String, reading: Reading }
    struct Folder: Codable {
        var version = ReadCache.version
        /// Andere Farbquellen (eigene und öffentliche Fassung) lesen anderes
        var sources = Erweiterungen.farbquellen.map(\.name)
        /// Schlüssel = Dateiname des Hauptbilds
        var entries: [String: Entry]
    }
    /// Erhöhen, wenn das Einlesen aus denselben Dateien etwas anderes macht
    static let version = 1

    let base: URL
    public init(_ base: URL) { self.base = base }

    private func file(_ dir: URL, _ volume: VolumeID) -> URL {
        let key = [volume.uuid ?? volume.server ?? volume.name, dir.path].joined(separator: "\0")
        return base.appendingPathComponent(SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined() + ".plist")
    }

    func load(_ dir: URL, _ volume: VolumeID) -> [String: Entry] {
        guard let data = try? Data(contentsOf: file(dir, volume)), let f = try? PropertyListDecoder().decode(Folder.self, from: data),
              f.version == Self.version, f.sources == Erweiterungen.farbquellen.map(\.name) else { return [:] }
        return f.entries
    }

    func save(_ entries: [String: Entry], _ dir: URL, _ volume: VolumeID) {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        try? encoder.encode(Folder(entries: entries)).write(to: file(dir, volume), options: .atomic)
    }
}

/// Liest nach `Scanner.list` die Inhalte der Fotos: mehrere zugleich, Fotos aus `prioritize` zuerst.
public final class ContentReader: @unchecked Sendable {
    public struct Result: Sendable {
        /// Begleitdateien, die sich nicht lesen ließen; ihre Fotos bleiben ungelesen
        public var unreadable: [URL] = []
        /// Laufwerk mittendrin verschwunden
        public var isLost = false
        public var isCancelled = false
    }

    private let root: URL, cache: ReadCache?
    private let sets: [String: PhotoSet], stamps: [String: String]
    /// Alle Hauptbilder je Ordner: Einträge zu anderen Namen sind überholt
    private let names: [URL: Set<String>]
    private let lock = NSCondition()
    private var order: [String], next = 0, urgent: [String] = []
    private var taken = Set<String>()
    private var fresh: [String: Reading] = [:]
    private var certain: [String: Reading] = [:]
    private var done = 0, running = 0, stopped = false
    private var result = Result()

    /// `list`: Ergebnis von `Scanner.list`; gelesen wird, was dort noch `isRead == false` ist, in dieser Reihenfolge
    public init(_ list: Scanner.Report, root: URL, cache: ReadCache?) {
        self.root = root
        self.cache = cache
        let todo = list.sets.filter { !$0.isRead }
        sets = Dictionary(todo.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        order = todo.map(\.id)
        stamps = list.stamps
        names = Dictionary(grouping: list.sets, by: \.dir).mapValues { Set($0.map(\.displayName)) }
    }

    public var total: Int { sets.count }

    /// Diese zuerst: was der Nutzer gerade ansieht
    public func prioritize(_ ids: [String]) {
        lock.lock(); defer { lock.unlock() }
        urgent = ids.filter { sets[$0] != nil && !taken.contains($0) }
    }

    public func cancel() {
        lock.lock(); stopped = true; result.isCancelled = true; lock.broadcast(); lock.unlock()
    }

    private func nextSet() -> PhotoSet? {
        lock.lock(); defer { lock.unlock() }
        guard !stopped else { return nil }
        while !urgent.isEmpty { let id = urgent.removeFirst(); if taken.insert(id).inserted { return sets[id] } }
        while next < order.count { let id = order[next]; next += 1; if taken.insert(id).inserted { return sets[id] } }
        return nil
    }

    /// Blockiert bis zum Ende oder Abbruch - im Hintergrund aufrufen. `batch` bekommt etwa alle `pause` Sekunden, was neu dazukam.
    public func run(parallel: Int = 16, pause: TimeInterval = 1, batch: ([String: Reading], _ done: Int) -> Void) -> Result {
        guard !order.isEmpty else { return result }
        let before = Scanner.identity(root), volume = VolumeID(of: root)
        running = max(min(parallel, order.count), 1)
        for _ in 0..<running {
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                while let s = nextSet() { autoreleasepool { read(s, before) } }
                lock.lock(); running -= 1; lock.broadcast(); lock.unlock()
            }
        }
        var saved = Date()
        lock.lock()
        while true {
            if running > 0 { lock.wait(until: Date().addingTimeInterval(pause)) }
            let isOver = running == 0
            if fresh.isEmpty && !isOver { continue }
            let (news, count) = (fresh, done)
            fresh = [:]
            lock.unlock()
            if !news.isEmpty { batch(news, count) }
            // Zwischendurch sichern: Wird die App beendet, geht beim nächsten Mal nicht alles von vorn los
            if let volume, isOver || Date().timeIntervalSince(saved) > 20 { save(volume); saved = Date() }
            // Nicht für jedes einzelne Foto die Ansicht neu aufbauen
            if !isOver { Thread.sleep(forTimeInterval: pause) }
            lock.lock()
            if isOver { break }
        }
        lock.unlock()
        if before == nil || Scanner.identity(root) != before { result.isLost = true }
        return result
    }

    private func read(_ original: PhotoSet, _ root: [UInt64]?) {
        var s = original
        var problem: URL?
        let isCertain = Scanner.readContent(&s, isLocal: false) { file, _ in problem = file }
        // Inzwischen gelöscht oder verschoben: kein Lesefehler
        let isGone = problem != nil && !FileManager.default.fileExists(atPath: s.primary.path)
        let isLost = problem != nil && Scanner.identity(self.root) != root
        lock.lock(); defer { lock.unlock() }
        done += 1
        if isLost { stopped = true; result.isLost = true; return }
        if let problem {
            if !isGone { result.unreadable.append(problem) }
            return
        }
        // Mittendrin abgebrochen: Was danach noch fertig wird, will niemand mehr haben
        let r = Reading(s)
        fresh[s.id] = r
        if isCertain { certain[s.id] = r }
    }

    private func save(_ volume: VolumeID) {
        guard let cache else { return }
        lock.lock()
        let new = certain
        certain = [:]
        lock.unlock()
        // Verschwindet das Laufwerk, liefern Dateien ohne Fehlermeldung einfach nichts: dann nichts merken
        guard !new.isEmpty, VolumeID(of: root) == volume else { return }
        for (dir, ids) in Dictionary(grouping: new.keys, by: { sets[$0]!.dir }) {
            let present = names[dir] ?? []
            var all = cache.load(dir, volume).filter { present.contains($0.key) }
            for id in ids { if let stamp = stamps[id] { all[sets[id]!.displayName] = .init(stamp: stamp, reading: new[id]!) } }
            cache.save(all, dir, volume)
        }
    }
}

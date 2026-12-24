import CryptoKit
import Foundation

/// Woran die App ein Laufwerk wiedererkennt - der Pfad allein reicht nicht, zwei Platten können gleich heißen
public struct VolumeID: Codable, Hashable, Sendable {
    public let uuid: String?
    /// Netzlaufwerk: Server und Freigabe, ohne Benutzername
    public let server: String?
    public let name: String

    public init(uuid: String?, server: String?, name: String) {
        self.uuid = uuid
        self.server = server
        self.name = name
    }

    /// nil = Ordner gerade nicht erreichbar
    public init?(of folder: URL) {
        let fresh = URL(fileURLWithPath: folder.path)
        guard let v = try? fresh.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeURLForRemountingKey, .volumeNameKey]) else { return nil }
        let share = v.volumeURLForRemounting.flatMap { u in u.host.map { $0.lowercased() + u.path } }
        self.init(uuid: v.volumeUUIDString, server: share, name: v.volumeName ?? "")
    }

    /// Entscheidend ist die Kennung; nur wenn es auf beiden Seiten keine gibt, zählt der Name
    public func isSame(as other: VolumeID) -> Bool {
        if uuid != nil || other.uuid != nil { return uuid == other.uuid }
        if server != nil || other.server != nil { return server == other.server }
        return name == other.name
    }
}

/// Gespeicherte Fassung eines Ordners: alles, was die App zum Ansehen braucht, wenn das Laufwerk fehlt. Pfade stehen
/// relativ zum Ordner. Nur zum Ansehen - vor jeder Änderung an Dateien muss frisch von der Platte gelesen werden.
public struct OfflineIndex: Codable, Equatable, Sendable {
    static let currentVersion = 1

    public struct Head: Codable, Equatable, Sendable {
        var version = OfflineIndex.currentVersion
        public let path: String
        public let volume: VolumeID
        public let recursive: Bool
        /// Wann der Ordner zuletzt vollständig eingelesen wurde
        public let scanned: Date
        public let count: Int
    }

    struct Photo: Codable, Equatable, Sendable {
        let dir: String, stem: String
        let images: [String], sidecars: [String], companions: [String]
        let rating: Int?, color: ColorMarks
        let primarySize: Int64, totalSize: Int64, modified: Date
        let isLivePhoto: Bool, videoDuration: Double?
    }

    struct Copy: Codable, Equatable, Sendable { let original: Int, duplicate: Int, reason: String }

    public let head: Head
    let photos: [Photo]
    let copies: [Copy]
    /// Aufnahmedaten und Bildschirmfotos nach Position in `photos`, soweit bekannt
    let shots: [Int: BurstSeries.Entry]
    let screenshots: [Int: Bool]

    /// nil, wenn ein Foto nicht unter `root` liegt - dann lieber gar nichts speichern als eine Liste mit Lücken
    public init?(root: URL, volume: VolumeID, recursive: Bool, scanned: Date, sets: [PhotoSet],
                 copies: [DuplicateDetector.DuplicateMatch] = [], shots: [String: BurstSeries.Entry] = [:],
                 screenshots: [String: Bool] = [:]) {
        let base = root.path
        func inside(_ url: URL, _ folder: String) -> String? { Self.relative(url.path, to: folder) }
        var photos: [Photo] = []
        photos.reserveCapacity(sets.count)
        for s in sets {
            let folder = s.dir.path
            guard let dir = Self.relative(folder, to: base) else { return nil }
            func names(_ urls: [URL]) -> [String]? {
                let n = urls.compactMap { inside($0, folder) }
                return n.count == urls.count ? n : nil
            }
            guard let images = names(s.images), let sidecars = names(s.sidecars), let companions = names(s.subfolderFiles) else { return nil }
            photos.append(Photo(dir: dir, stem: s.stem, images: images, sidecars: sidecars, companions: companions, rating: s.rating,
                                color: s.color, primarySize: s.primarySize, totalSize: s.totalSize, modified: s.modified,
                                isLivePhoto: s.isLivePhoto, videoDuration: s.videoDuration))
        }
        let position = Dictionary(sets.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        head = Head(path: base, volume: volume, recursive: recursive, scanned: scanned, count: photos.count)
        self.photos = photos
        self.copies = copies.compactMap { c in
            guard let o = position[c.original.id], let d = position[c.duplicate.id] else { return nil }
            return Copy(original: o, duplicate: d, reason: c.reason)
        }
        self.shots = Dictionary(shots.compactMap { id, e in position[id].map { ($0, e) } }, uniquingKeysWith: { a, _ in a })
        self.screenshots = Dictionary(screenshots.compactMap { id, on in position[id].map { ($0, on) } }, uniquingKeysWith: { a, _ in a })
    }

    public struct Content: Sendable {
        public var sets: [PhotoSet] = []
        public var copies: [DuplicateDetector.DuplicateMatch] = []
        public var shots: [String: BurstSeries.Entry] = [:]
        public var screenshots: [String: Bool] = [:]
    }

    /// Alles wieder mit vollen Pfaden, wie nach dem Einlesen
    public func content() -> Content {
        let root = URL(fileURLWithPath: head.path, isDirectory: true)
        var folders: [String: URL] = [:]
        var c = Content()
        c.sets = photos.map { p in
            let dir = folders[p.dir] ?? (p.dir.isEmpty ? root : root.appendingPathComponent(p.dir, isDirectory: true))
            folders[p.dir] = dir
            func urls(_ names: [String]) -> [URL] { names.map { dir.appendingPathComponent($0, isDirectory: false) } }
            var s = PhotoSet(dir: dir, stem: p.stem, images: urls(p.images), sidecars: urls(p.sidecars), subfolderFiles: urls(p.companions),
                             rating: p.rating.map { max(-1, min(5, $0)) }, primarySize: p.primarySize, totalSize: p.totalSize, modified: p.modified)
            s.color = p.color
            s.isLivePhoto = p.isLivePhoto
            s.videoDuration = p.videoDuration
            return s
        }
        c.copies = copies.map { .init(original: c.sets[$0.original], duplicate: c.sets[$0.duplicate], reason: $0.reason) }
        for (i, e) in shots { c.shots[c.sets[i].id] = e }
        for (i, on) in screenshots { c.screenshots[c.sets[i].id] = on }
        return c
    }

    /// Passt alles zusammen? Eine beschädigte Datei darf weder abstürzen noch aus dem Ordner hinausführen.
    var isValid: Bool {
        func ok(_ path: String) -> Bool { !path.hasPrefix("/") && !path.split(separator: "/").contains("..") }
        return head.version == Self.currentVersion && head.path.hasPrefix("/") && head.count == photos.count
            && photos.allSatisfy { p in !p.images.isEmpty && ok(p.dir) && (p.images + p.sidecars + p.companions).allSatisfy { !$0.isEmpty && ok($0) } }
            && copies.allSatisfy { photos.indices.contains($0.original) && photos.indices.contains($0.duplicate) }
            && shots.keys.allSatisfy(photos.indices.contains) && screenshots.keys.allSatisfy(photos.indices.contains)
    }

    /// Pfad innerhalb von `folder` ("" = der Ordner selbst), nil = liegt nicht darin
    public static func relative(_ path: String, to folder: String) -> String? {
        if path == folder { return "" }
        let prefix = folder.hasSuffix("/") ? folder : folder + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : nil
    }

    /// Darf ein neues Einlesen die gespeicherte Liste ersetzen? Nur, wenn nichts unlesbar war - sonst sähe ein
    /// unterbrochenes Laufwerk aus wie gelöschte Fotos. Gesperrte Ordner stören nur, wenn von dort schon Fotos bekannt sind.
    public func canBeReplaced(by report: Scanner.Report, recursive: Bool) -> Bool {
        guard report.unreadable.isEmpty, recursive == head.recursive else { return false }
        return report.denied.allSatisfy { url in
            guard let gone = Self.relative(url.path, to: head.path), !gone.isEmpty else { return false }
            return !photos.contains { p in
                Self.relative(p.dir, to: gone) != nil
                    || (p.images + p.sidecars + p.companions).contains { (p.dir.isEmpty ? $0 : p.dir + "/" + $0) == gone }
            }
        }
    }
}

/// Alle gespeicherten Ordner auf diesem Mac: je Ordner ein eigener Unterordner mit Liste und Vorschaubildern.
/// Schreibt und löscht ausschließlich unter `base`, nie in den Fotoordnern.
public struct OfflineStore: Sendable {
    public struct Entry: Sendable, Identifiable, Equatable {
        public let id: String
        public let head: OfflineIndex.Head
        public var options = Options()
    }

    /// Was der Nutzer für einen gespeicherten Ordner gewählt hat
    public struct Options: Codable, Sendable, Equatable {
        /// Längste Kante der großen Vorschaubilder (`PreviewStore.sizes`)
        public var edge = PreviewStore.large
        /// Angehalten: beim nächsten Öffnen nicht von selbst weitermachen
        public var paused = false
        public init(edge: Int = PreviewStore.large, paused: Bool = false) { self.edge = edge; self.paused = paused }
    }

    /// So heißt der Ordner, wenn die Daten an einem selbst gewählten Ort liegen. Beim Einlesen übersprungen.
    public static let folderName = "Foto-Sichtung Offline"

    public let base: URL
    private static let listName = "liste.plist", headName = "kopf.plist", previewName = "vorschau", optionsName = "wahl.plist", marksName = "markierungen.plist"

    public init(_ base: URL) { self.base = base }

    /// Gleicher Pfad auf einer anderen Platte = anderer Eintrag
    static func id(path: String, volume: VolumeID) -> String {
        let key = [volume.uuid ?? volume.server ?? volume.name, path].joined(separator: "\0")
        return SHA256.hash(data: Data(key.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    public static func id(for index: OfflineIndex) -> String { id(path: index.head.path, volume: index.head.volume) }

    private static func isID(_ s: String) -> Bool { s.count == 24 && s.allSatisfy { $0.isHexDigit && $0.isASCII } }

    private func folder(_ id: String) -> URL? { Self.isID(id) ? base.appendingPathComponent(id, isDirectory: true) : nil }

    public func previews(_ id: String) -> PreviewStore? {
        folder(id).map { PreviewStore($0.appendingPathComponent(Self.previewName, isDirectory: true), edge: options(id).edge) }
    }

    /// Noch nicht übertragene Markierungen; nil = beschädigt. Die Datei bleibt dann liegen, sie ist die einzige Fassung.
    public func marks(_ id: String) -> OfflineMarks? {
        guard let file = folder(id)?.appendingPathComponent(Self.marksName), FileManager.default.fileExists(atPath: file.path) else { return [:] }
        return read(OfflineMarks.self, id, Self.marksName)
    }

    public func setMarks(_ marks: OfflineMarks, for id: String) throws {
        guard let dir = folder(id) else { return }
        let file = dir.appendingPathComponent(Self.marksName)
        if marks.isEmpty {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        } else {
            // Nicht anlegen: Ist der Eintrag weg, gäbe es Markierungen ohne Liste
            try write(marks, file)
        }
    }

    public func options(_ id: String) -> Options { read(Options.self, id, Self.optionsName) ?? Options() }

    public func setOptions(_ options: Options, for id: String) throws {
        guard let dir = folder(id) else { return }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try write(options, dir.appendingPathComponent(Self.optionsName))
    }

    /// Alle gespeicherten Ordner; liest nur die kleinen Kopfdateien
    public func entries() -> [Entry] {
        ((try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []).filter(Self.isID).compactMap { id in
            guard let head = read(OfflineIndex.Head.self, id, Self.headName), head.version == OfflineIndex.currentVersion else { return nil }
            return Entry(id: id, head: head, options: options(id))
        }.sorted { $0.head.path.localizedStandardCompare($1.head.path) == .orderedAscending }
    }

    /// Eintrag zu einem Ordner. Ist er erreichbar, muss das Laufwerk stimmen; fehlt es, zählt der zuletzt eingelesene.
    public func entry(for root: URL) -> Entry? {
        let found = entries().filter { $0.head.path == root.path }
        if let volume = VolumeID(of: root) { return found.first { $0.head.volume.isSame(as: volume) } }
        return found.max { $0.head.scanned < $1.head.scanned }
    }

    public enum Connection: Sendable, Equatable {
        case connected
        /// Nicht da, oder unter dem Namen steckt gerade ein anderes Laufwerk
        case driveMissing
        /// Das Laufwerk ist da, der Ordner darauf nicht mehr
        case folderMissing
    }

    /// Auf einem anderen Laufwerk als der Benutzerordner. Nicht erreichbar = false.
    public static func isExternal(_ url: URL) -> Bool {
        guard let here = VolumeID(of: url), let mac = VolumeID(of: FileManager.default.homeDirectoryForCurrentUser) else { return false }
        return !here.isSame(as: mac)
    }

    /// Fragt das Dateisystem; bei einem hängenden Netzlaufwerk kann das dauern, also nie im Vordergrund aufrufen
    public static func connection(_ head: OfflineIndex.Head) -> Connection {
        var url = URL(fileURLWithPath: head.path, isDirectory: true)
        if let here = VolumeID(of: url) { return here.isSame(as: head.volume) ? .connected : .driveMissing }
        while url.path != "/" {
            url.deleteLastPathComponent()
            if let above = VolumeID(of: url) { return above.isSame(as: head.volume) ? .folderMissing : .driveMissing }
        }
        return .driveMissing
    }

    /// nil = fehlt, beschädigt oder von einer anderen Version: dann neu einlesen statt raten
    public func load(_ id: String) -> OfflineIndex? {
        guard let index = read(OfflineIndex.self, id, Self.listName), index.isValid else { return nil }
        return index
    }

    @discardableResult
    public func save(_ index: OfflineIndex) throws -> Entry {
        let id = Self.id(path: index.head.path, volume: index.head.volume)
        let dir = base.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Zuerst die Liste: Ein Kopf ohne passende Liste würde einen Ordner versprechen, den es nicht gibt
        try write(index, dir.appendingPathComponent(Self.listName))
        try write(index.head, dir.appendingPathComponent(Self.headName))
        return Entry(id: id, head: index.head, options: options(id))
    }

    /// Entfernt nur die eigenen Dateien der App, nie etwas auf dem Laufwerk
    public func remove(_ id: String) throws {
        guard let dir = folder(id), FileManager.default.fileExists(atPath: dir.path) else { return }
        try FileManager.default.removeItem(at: dir)
    }

    // MARK: Speicherort

    /// Der Ort, an dem die Daten liegen. Der Ordner selbst entsteht erst beim ersten Speichern, dann zählt der nächste darüber.
    public var place: URL {
        let fm = FileManager.default, name = base.lastPathComponent
        if fm.fileExists(atPath: base.path) || name == Self.folderName { return fm.fileExists(atPath: base.path) ? base : base.deletingLastPathComponent() }
        return fm.homeDirectoryForCurrentUser
    }

    public enum PlaceProblem: Sendable, Equatable { case cloud, network, notWritable, photosLibrary, tooSmall(needed: Int64) }

    /// Ordner für die Daten an einem gewählten Ort
    public static func at(_ place: URL) -> OfflineStore {
        OfflineStore(place.lastPathComponent == folderName ? place : place.appendingPathComponent(folderName, isDirectory: true))
    }

    /// Warum die Daten nicht an diesen Ort können, nil = geht. `free` für Tests austauschbar.
    public func problem(movingTo place: URL, free: (URL) -> Int64? = { DiskSpace(of: $0)?.free }) -> PlaceProblem? {
        if CloudStorage.of(place) != nil { return .cloud }
        if place.pathComponents.contains(where: { $0.lowercased().hasSuffix(".photoslibrary") }) { return .photosLibrary }
        if (try? place.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == false { return .network }
        guard FileManager.default.isWritableFile(atPath: place.path) else { return .notWritable }
        if let from = VolumeID(of: base), let to = VolumeID(of: place), from.isSame(as: to) { return nil }
        let needed = size() + PreviewStore.reserve
        if let left = free(place), left < needed { return .tooSmall(needed: needed) }
        return nil
    }

    /// Belegter Platz aller gespeicherten Ordner
    public func size() -> Int64 { entries().reduce(0) { $0 + (previews($1.id)?.size() ?? 0) } }

    /// Kopiert alles an einen anderen Ort. Am alten Ort bleibt alles liegen (`remove` erst, wenn der neue Ort gilt).
    /// Gibt es dort schon einen Stand desselben Ordners, bleibt der neuere. Bei Fehler oder Abbruch wird das Kopierte entfernt.
    public func copy(to other: OfflineStore, progress: (_ done: Int, _ total: Int) -> Void = { _, _ in }) throws {
        let fm = FileManager.default
        guard other.base.standardizedFileURL.path != base.standardizedFileURL.path else { return }
        try fm.createDirectory(at: other.base, withIntermediateDirectories: true)
        let there = Dictionary(uniqueKeysWithValues: other.entries().map { ($0.id, $0.head.scanned) })
        let mine = entries()
        let moving = mine.filter { e in there[e.id].map { $0 < e.head.scanned } ?? true }
        // Nicht übertragene Markierungen gibt es nur einmal: von beiden Orten behalten, je Foto die neuere
        var marks: [String: OfflineMarks] = [:]
        for e in mine {
            guard let a = self.marks(e.id), let b = there[e.id] == nil ? [:] : other.marks(e.id) else { throw CocoaError(.fileReadCorruptFile) }
            marks[e.id] = a.merging(b) { $0.at > $1.at ? $0 : $1 }
        }
        var temporary: [(tmp: URL, final: URL)] = []
        do {
            for (i, e) in moving.enumerated() {
                let from = base.appendingPathComponent(e.id, isDirectory: true)
                let tmp = other.base.appendingPathComponent(e.id + ".neu", isDirectory: true)
                try? fm.removeItem(at: tmp)
                temporary.append((tmp, other.base.appendingPathComponent(e.id, isDirectory: true)))
                try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
                for name in try fm.contentsOfDirectory(atPath: from.path) where name != Self.previewName {
                    try fm.copyItem(at: from.appendingPathComponent(name), to: tmp.appendingPathComponent(name))
                }
                // Die vielen kleinen Bilder in Portionen, damit Abbrechen und Fortschritt gehen
                let images = from.appendingPathComponent(Self.previewName), parts = (try? fm.contentsOfDirectory(atPath: images.path)) ?? []
                var values = URLResourceValues(), target = tmp.appendingPathComponent(Self.previewName, isDirectory: true)
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                values.isExcludedFromBackup = true
                try? target.setResourceValues(values)
                for (n, part) in parts.enumerated() {
                    try Task.checkCancellation()
                    try fm.copyItem(at: images.appendingPathComponent(part), to: target.appendingPathComponent(part))
                    progress(i * 100 + (n + 1) * 100 / parts.count, moving.count * 100)
                }
            }
            for t in temporary {
                if fm.fileExists(atPath: t.final.path) { _ = try fm.replaceItemAt(t.final, withItemAt: t.tmp) } else { try fm.moveItem(at: t.tmp, to: t.final) }
            }
            for (id, m) in marks where !m.isEmpty { try other.setMarks(m, for: id) }
        } catch {
            for t in temporary { try? fm.removeItem(at: t.tmp) }
            throw error
        }
    }

    private func read<T: Decodable>(_ type: T.Type, _ id: String, _ name: String) -> T? {
        guard let file = folder(id)?.appendingPathComponent(name), let data = try? Data(contentsOf: file) else { return nil }
        return try? PropertyListDecoder().decode(type, from: data)
    }

    private func write(_ value: some Encodable, _ file: URL) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(value).write(to: file, options: .atomic)
    }
}

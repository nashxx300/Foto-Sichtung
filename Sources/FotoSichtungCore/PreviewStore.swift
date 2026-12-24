import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Vorschaubilder eines Ordners auf diesem Mac, je Foto ein kleines (Raster) und ein großes (Großansicht) als HEIC, dazu die
/// Angaben für die Info-Spalte.
/// Der Dateiname entsteht aus Pfad, Größe und Datum des Fotos: Ändert es sich, passt das alte Bild nicht mehr.
public struct PreviewStore: Sendable {
    public static let small = 480
    public static let large = 1600
    /// Wählbare Größen des großen Bildes; 480 = nur das kleine
    public static let sizes = [1600, 1024, 480]
    /// Gemessen an NEF, ORF und JPG, eher hoch angesetzt: Bytes je Foto mit allem Drum und Dran
    public static func bytesPerPhoto(edge: Int) -> Int64 { edge >= 1600 ? 240_000 : edge >= 1024 ? 140_000 : 40_000 }
    /// So viel bleibt auf dem Mac mindestens frei
    public static let reserve: Int64 = 10_000_000_000

    public struct Key: Hashable, Sendable {
        let name: String

        /// `path` relativ zum gespeicherten Ordner
        public init(path: String, size: Int64, modified: Date) {
            let text = [path, String(size), String(modified.timeIntervalSinceReferenceDate.bitPattern)].joined(separator: "\0")
            name = SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        }

        /// nil = das Foto liegt nicht unter `root`
        public init?(_ s: PhotoSet, root: URL) {
            guard let path = OfflineIndex.relative(s.primary.path, to: root.path) else { return nil }
            self.init(path: path, size: s.primarySize, modified: s.modified)
        }
    }

    let dir: URL
    /// Längste Kante des großen Bildes in diesem Ordner
    public let edge: Int

    public init(_ dir: URL, edge: Int = Self.large) {
        self.dir = dir
        self.edge = Self.sizes.contains(edge) ? edge : Self.large
    }

    private func file(_ key: Key, _ suffix: String) -> URL {
        dir.appendingPathComponent(String(key.name.prefix(2)), isDirectory: true).appendingPathComponent(key.name + suffix)
    }
    private func file(_ key: Key, edge: Int) -> URL { file(key, "-\(edge).heic") }
    /// Merkt sich, dass es von diesem Foto keine Vorschau gibt - sonst würde es jedes Mal wieder geöffnet
    private func emptyMark(_ key: Key) -> URL { file(key, "-leer") }

    /// Gespeichertes Bild für `edge` Pixel, notfalls das größte, das da ist; nil = nicht gespeichert
    public func image(_ key: Key, edge: Int) -> CGImage? {
        guard edge > Self.small else { return read(file(key, edge: Self.small)) }
        return Self.sizes.lazy.compactMap { read(file(key, edge: $0)) }.first
    }

    private func read(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    private func infoFile(_ key: Key) -> URL { file(key, "-info.plist") }

    /// Gespeicherte Aufnahmedaten, wie sie beim Anlegen im Foto standen
    public func info(_ key: Key) -> MediaMetadata? {
        (try? Data(contentsOf: infoFile(key))).flatMap { try? PropertyListDecoder().decode(MediaMetadata.self, from: $0) }
    }

    /// Größer gespeichert als jetzt gewünscht
    private func tooLarge(_ key: Key) -> [URL] {
        Self.sizes.filter { $0 > edge }.map { file(key, edge: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Beide Größen da (und keine zu große), oder es gibt keine Vorschau
    private func hasImages(_ key: Key) -> Bool {
        let fm = FileManager.default
        return (fm.fileExists(atPath: file(key, edge: Self.small).path) && fm.fileExists(atPath: file(key, edge: edge).path) && tooLarge(key).isEmpty)
            || fm.fileExists(atPath: emptyMark(key).path)
    }

    /// Für Tests: Wurde das Bild noch einmal geschrieben?
    func imageDate(_ key: Key) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file(key, edge: Self.small).path))?[.modificationDate] as? Date
    }

    private func hasInfo(_ key: Key) -> Bool { FileManager.default.fileExists(atPath: infoFile(key).path) }

    // MARK: Anlegen

    public struct Result: Sendable, Equatable {
        public enum Stop: Sendable, Equatable { case cancelled, sourceGone, diskFull, cannotSave }
        public var made = 0
        /// Schon vorhanden
        public var known = 0
        /// Nur in der Cloud, nicht geöffnet
        public var cloudOnly = 0
        public var withoutPreview = 0
        /// nil = alles bearbeitet
        public var stop: Stop?

        public init(made: Int = 0, known: Int = 0, cloudOnly: Int = 0, withoutPreview: Int = 0, stop: Stop? = nil) {
            (self.made, self.known, self.cloudOnly, self.withoutPreview, self.stop) = (made, known, cloudOnly, withoutPreview, stop)
        }
    }

    /// Erst alle Bilder: Damit lässt sich schon offline sichten. Die Angaben zu Videos kommen danach.
    public enum Step: Sendable { case images, details }
    public struct Progress: Sendable, Equatable {
        public let step: Step, done: Int, total: Int
    }

    private enum Outcome: Sendable {
        /// `rest`: Bild ist da, Angaben fehlen noch (nil = noch gar nicht gelesen)
        case done(empty: Bool), rest(MediaMetadata?, empty: Bool), cloudOnly, unreadable, cannotSave
    }

    private struct Job: Sendable {
        let set: PhotoSet, key: Key
        var info: MediaMetadata?
        /// Es gibt keine Vorschau
        var empty = false
    }

    /// Legt fehlende Vorschaubilder an. Lässt sich abbrechen und später fortsetzen; die Fotos werden nur gelesen.
    /// `parallel`: wie viele Fotos zugleich gelesen werden. Gerechnet wird höchstens an sechs zugleich.
    /// `free`: freier Platz auf dem Mac, für Tests austauschbar
    public func fill(_ sets: [PhotoSet], root: URL, parallel: Int = 4, free: @escaping @Sendable () -> Int64? = Self.freeSpace,
                     progress: @escaping @Sendable (Progress) -> Void = { _ in }) async -> Result {
        var result = Result()
        var images: [Job] = [], details: [Job] = []
        for s in sets {
            guard let key = Key(s, root: root) else { continue }
            if !hasImages(key) { images.append(Job(set: s, key: key)) } else if hasInfo(key) { result.known += 1 } else {
                details.append(Job(set: s, key: key, empty: FileManager.default.fileExists(atPath: emptyMark(key).path)))
            }
        }
        guard !images.isEmpty || !details.isEmpty else { return result }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            // Lässt sich jederzeit neu anlegen, gehört also nicht ins Backup
            var folder = dir, values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
        } catch {
            result.stop = .cannotSave
            return result
        }
        let gate = Gate(min(max(ProcessInfo.processInfo.activeProcessorCount / 2, 2), 6))

        func run(_ step: Step, _ jobs: [Job], _ work: @escaping @Sendable (Job) async -> Outcome) async {
            guard !jobs.isEmpty, result.stop == nil else { return }
            let total = jobs.count
            var finished = 0, next = jobs.makeIterator(), started = 0
            progress(Progress(step: step, done: 0, total: total))
            await withTaskGroup(of: (Job, Outcome).self) { tasks in
                func add() {
                    guard result.stop == nil, let job = next.next() else { return }
                    if Task.isCancelled { result.stop = .cancelled; return }
                    if started % 50 == 0, let left = free(), left < Self.reserve { result.stop = .diskFull; return }
                    started += 1
                    tasks.addTask(priority: .utility) { (job, await work(job)) }
                }
                for _ in 0..<max(parallel, 1) { add() }
                while let (job, outcome) = await tasks.next() {
                    finished += 1
                    switch outcome {
                    case let .done(empty): if empty { result.withoutPreview += 1 } else { result.made += 1 }
                    case let .rest(info, empty): details.append(Job(set: job.set, key: job.key, info: info, empty: empty))
                    case .cloudOnly: result.cloudOnly += 1
                    case .cannotSave: result.stop = result.stop ?? .cannotSave
                    // Ein einzelnes Foto kann inzwischen gelöscht sein; ist der ganze Ordner weg, hat Weitermachen keinen Sinn
                    case .unreadable:
                        if Task.isCancelled { finished -= 1 } else if !Self.canList(root) { result.stop = result.stop ?? .sourceGone }
                    }
                    progress(Progress(step: step, done: finished, total: total))
                    add()
                }
            }
            if result.stop == nil, Task.isCancelled, finished < total { result.stop = .cancelled }
        }
        await run(.images, images) { await makeImages($0, gate) }
        // Genau dazwischen angehalten: Angaben fehlen noch
        if result.stop == nil, Task.isCancelled, !details.isEmpty { result.stop = .cancelled }
        await run(.details, details) { job in await Self.offload { makeInfo(job) } }
        return result
    }

    private static func canList(_ dir: URL) -> Bool { (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) != nil }

    public static let freeSpace: @Sendable () -> Int64? = { DiskSpace(of: FileManager.default.homeDirectoryForCurrentUser)?.free }

    /// Dateizugriffe blockieren, auf dem NAS lange. In einer Aufgabe hielten sie die wenigen Threads von Swift besetzt.
    private static func offload<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { c in
            DispatchQueue.global(qos: .utility).async { c.resume(returning: autoreleasepool(invoking: work)) }
        }
    }

    /// Höchstens so viele Fotos zugleich im Speicher auspacken, auch wenn mehr zugleich geladen werden
    private actor Gate {
        private var free: Int
        private var waiting: [CheckedContinuation<Void, Never>] = []
        init(_ count: Int) { free = count }
        func enter() async {
            if free > 0 { free -= 1 } else { await withCheckedContinuation { waiting.append($0) } }
        }
        func leave() { if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() } }
    }

    /// Bis zu dieser Größe wird ein Foto in einem Zug geladen. Jeder einzelne Zugriff kostet auf dem NAS Wartezeit.
    private static let wholeFile: Int64 = 64_000_000

    private func makeImages(_ job: Job, _ gate: Gate) async -> Outcome {
        let s = job.set, key = job.key, photo = s.primary
        // Nur kleiner gewünscht: aus dem gespeicherten Bild rechnen, das Foto wird dafür nicht gebraucht
        let big = tooLarge(key)
        if !big.isEmpty {
            await gate.enter()
            let saved = await Self.offload { big.lazy.compactMap(read).first.map { saveImages($0, key) } }
            await gate.leave()
            if let saved { return !saved ? .cannotSave : hasInfo(key) ? .done(empty: false) : .rest(nil, empty: false) }
        }
        if s.images.contains(where: CloudStorage.isPlaceholder) { return .cloudOnly }

        var image: CGImage?, info: MediaMetadata?
        if !s.isVideo {
            // Aus RAW wird nur die eingebettete Vorschau gebraucht, sehr große Dateien liest ImageIO besser stückweise
            let whole = !FileKinds.isRaw(photo.pathExtension) && s.primarySize <= Self.wholeFile
            let data = whole ? await Self.offload { try? Data(contentsOf: photo) } : nil
            if whole, data == nil { return .unreadable }
            await gate.enter()
            let first = await Self.offload { () -> (image: CGImage?, info: MediaMetadata?, isHuge: Bool) in
                let options = [kCGImageSourceShouldCache: false] as CFDictionary
                guard let src = data.map({ CGImageSourceCreateWithData($0 as CFData, options) }) ?? CGImageSourceCreateWithURL(photo as CFURL, options) else { return (nil, nil, false) }
                let info = MediaMetadataReader.read(for: s, source: src, withVideo: false)
                let (own, pixels) = Self.embedded(src, isRaw: FileKinds.isRaw(photo.pathExtension))
                if let own { return (own, info, false) }
                if pixels > 80_000_000 { return (nil, info, true) }
                return (pixels > 0 ? Self.thumbnail(src) : nil, info, false)
            }
            await gate.leave()
            (image, info) = (first.image, first.info)
            if first.isHuge, !Task.isCancelled { image = await OneByOne.shared.run { Self.source(photo).flatMap(Self.thumbnail) } }
        }
        if image == nil, !Task.isCancelled { image = await Self.quickLook(photo) }
        guard let image else {
            // Unterscheiden: Foto ohne Vorschau oder Laufwerk weg? Nur das Erste merken
            guard !Task.isCancelled, await Self.offload({ Self.isReadable(photo) }) else { return .unreadable }
            return save(Data(), emptyMark(key)) ? finish(job, info, empty: true) : .cannotSave
        }
        await gate.enter()
        let saved = await Self.offload { saveImages(image, key) }
        await gate.leave()
        return saved ? finish(job, info, empty: false) : .cannotSave
    }

    /// Ohne Video ist alles gelesen, sonst fehlen noch dessen Angaben
    private func finish(_ job: Job, _ info: MediaMetadata?, empty: Bool) -> Outcome {
        guard let info, job.set.companionVideo == nil else { return .rest(info, empty: empty) }
        return saveInfo(info, job.key) ? .done(empty: empty) : .cannotSave
    }

    private func makeInfo(_ job: Job) -> Outcome {
        let s = job.set
        if s.images.contains(where: CloudStorage.isPlaceholder) { return .cloudOnly }
        var info = job.info ?? MediaMetadataReader.read(for: s, withVideo: s.isVideo)
        if !s.isVideo, let clip = s.companionVideo { MediaMetadataReader.addVideo(clip, to: &info) }
        // Nichts Halbes speichern, wenn in diesem Moment das Laufwerk verschwindet
        guard Self.isReadable(s.primary) else { return .unreadable }
        return saveInfo(info, job.key) ? .done(empty: job.empty) : .cannotSave
    }

    private func saveImages(_ image: CGImage, _ key: Key) -> Bool {
        for size in Set([edge, Self.small]) {
            guard let data = Self.scaled(image, edge: size).flatMap(Self.heic), save(data, file(key, edge: size)) else { return false }
        }
        // Andere Größen erst entfernen, wenn die neuen sicher da sind
        for size in Self.sizes where size != edge && size != Self.small { try? FileManager.default.removeItem(at: file(key, edge: size)) }
        return true
    }

    private func saveInfo(_ info: MediaMetadata, _ key: Key) -> Bool {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(info) else { return false }
        return save(data, infoFile(key))
    }

    private static func isReadable(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        do { _ = try h.read(upToCount: 1) } catch { return false }
        return true
    }

    private func save(_ data: Data, _ url: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return true
        } catch { return false }
    }

    // MARK: Bild holen

    /// Sehr große Fotos nacheinander: Ein Panorama mit 1 GB braucht beim Verkleinern kurz bis zu 3 GB Speicher
    private actor OneByOne {
        static let shared = OneByOne()
        func run(_ work: @Sendable () -> CGImage?) -> CGImage? { autoreleasepool(invoking: work) }
    }

    private static func source(_ photo: URL) -> CGImageSource? {
        CGImageSourceCreateWithURL(photo as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    /// RAW: die eingebettete Vorschau, wenn sie groß genug ist und dasselbe Seitenverhältnis hat (gemessen zwei- bis dreimal
    /// so schnell wie QuickLook). Sonst wird das Foto selbst verkleinert - in JPGs steckt meist nur ein winziges Bild, und
    /// nach einer Bearbeitung vielleicht noch das alte.
    static func embedded(_ src: CGImageSource, isRaw: Bool, edge: Int = large) -> (CGImage?, pixels: Int) {
        guard let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return (nil, 0) }
        // Ohne „IfAbsent“/„Always“ liefert ImageIO nur, was wirklich in der Datei steckt
        guard isRaw, let image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: edge,
        ] as CFDictionary) else { return (nil, Int.product(w, h)) }
        let ratio = Double(max(w, h)) / Double(min(w, h))
        let own = Double(max(image.width, image.height)) / Double(max(min(image.width, image.height), 1))
        let isBigEnough = max(image.width, image.height) >= min(edge, max(w, h)) * 95 / 100
        return (isBigEnough && abs(own / ratio - 1) < 0.02 ? image : nil, Int.product(w, h))
    }

    private static func thumbnail(_ src: CGImageSource) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: large,
        ] as CFDictionary)
    }

    /// Videos und alles, was ImageIO nicht kann
    private static func quickLook(_ photo: URL) async -> CGImage? {
        let edge = CGFloat(large)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: .init(
            fileAt: photo, size: CGSize(width: edge, height: edge), scale: 1, representationTypes: .thumbnail)).cgImage
    }

    static func scaled(_ image: CGImage, edge: Int) -> CGImage? {
        let f = Double(edge) / Double(max(image.width, image.height))
        guard f < 1 else { return image }
        return redrawn(image, width: max(Int(Double(image.width) * f), 1), height: max(Int(Double(image.height) * f), 1))
    }

    private static func redrawn(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let space = image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: (opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue) else { return nil }
        c.interpolationQuality = .high
        c.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return c.makeImage()
    }

    private static func heic(_ image: CGImage) -> Data? {
        func encode(_ image: CGImage) -> Data? {
            let data = NSMutableData()
            guard let dst = CGImageDestinationCreateWithData(data, UTType.heic.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(dst, image, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
            return CGImageDestinationFinalize(dst) && data.length > 0 ? data as Data : nil
        }
        // Graustufen, CMYK oder 16 Bit kann HEIC nicht immer: dann als gewöhnliches Farbbild
        return encode(image) ?? redrawn(image, width: image.width, height: image.height).flatMap(encode)
    }

    // MARK: Aufräumen

    /// Entfernt Vorschaubilder von Fotos, die es nicht mehr oder nicht mehr so gibt. Nur nach vollständigem Einlesen aufrufen.
    @discardableResult
    public func prune(keeping keys: Set<Key>) -> Int {
        let names = Set(keys.map(\.name))
        var removed = 0
        for url in files() {
            // Eigene Dateien heißen „<32 Zeichen>-…“; alles andere bleibt liegen
            let parts = url.lastPathComponent.split(separator: "-", maxSplits: 1)
            guard parts.count == 2, parts[0].count == 32, !names.contains(String(parts[0])) else { continue }
            if (try? FileManager.default.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
    }

    /// Belegter Platz auf diesem Mac
    public func size() -> Int64 {
        files().reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0) }
    }

    private func files() -> [URL] {
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []).flatMap {
            (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: [.totalFileAllocatedSizeKey], options: .skipsHiddenFiles)) ?? []
        }
    }
}

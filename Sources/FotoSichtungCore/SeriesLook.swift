import CoreGraphics
import Foundation

/// Was sich erst beim genaueren Hinsehen zeigt: Notizen der Kamera (Fokus- und Belichtungsreihe) und ob die Fotos wie für ein
/// Panorama geschwenkt sind. Dauert länger als das Lesen der Aufnahmezeit, läuft deshalb danach im Hintergrund.
public struct SeriesLook: Codable, Hashable, Sendable {
    public var focus = false
    public var exposure = false
    public var panorama = false

    public init(focus: Bool = false, exposure: Bool = false, panorama: Bool = false) {
        self.focus = focus
        self.exposure = exposure
        self.panorama = panorama
    }

    public struct Job: Sendable {
        public let series: BurstSeries
        let camera: URL
        /// Anfang der Serie, leer = zu schnell für ein Panorama
        let pan: [URL]
        /// Ändert sich, wenn andere oder geänderte Fotos in der Serie sind
        public let key: String

        /// nil, wenn die Fotos nicht mehr da sind
        public init?(_ s: BurstSeries, sets: [String: PhotoSet]) {
            let photos = s.shots.compactMap { sets[$0.id] }
            guard photos.count == s.shots.count, photos.count >= BurstSeries.minShots else { return nil }
            series = s
            let middle = photos[photos.count / 2]
            camera = middle.primary
            let steps = zip(s.shots.dropFirst(), s.shots).map { $0.time - $1.time }.sorted()
            pan = steps[steps.count / 2] >= PanShots.minStep ? photos.prefix(PanShots.sample).map(\.primary) : []
            key = ([middle] + photos.prefix(PanShots.sample)).map { "\($0.id)|\($0.primarySize)|\(Int($0.modified.timeIntervalSince1970))" }.joined(separator: "\n")
        }
    }

    /// Liest `parallel` Pakete zugleich, `found` bekommt jedes fertige Paket (je `Job.key`). Nicht Lesbares fehlt darin.
    public static func read(_ jobs: [Job], parallel: Int, found: @escaping @Sendable ([String: SeriesLook]) async -> Void) async {
        await withTaskGroup(of: Void.self) { tasks in
            var parts = stride(from: 0, to: jobs.count, by: 24).map { Array(jobs[$0..<min($0 + 24, jobs.count)]) }.makeIterator()
            func add() {
                guard let part = parts.next(), !Task.isCancelled else { return }
                tasks.addTask(priority: .utility) {
                    let looks = await read(part)
                    if !Task.isCancelled { await found(looks) }
                }
            }
            for _ in 0..<max(parallel, 1) { add() }
            while await tasks.next() != nil { add() }
        }
    }

    /// Eine einzelne Serie, nil = nicht lesbar
    public static func read(_ job: Job) async -> SeriesLook? { await read([job])[job.key] }

    static func read(_ jobs: [Job]) async -> [String: SeriesLook] {
        let notes = await offload { cameraNotes(jobs.map(\.camera).filter { !CloudStorage.isPlaceholder($0) }) }
        var out: [String: SeriesLook] = [:]
        for j in jobs {
            guard !Task.isCancelled else { break }
            guard FileManager.default.isReadableFile(atPath: j.camera.path), !CloudStorage.isPlaceholder(j.camera) else { continue }
            // Von exiftool keine Antwort: nicht als „kein Stapel“ merken
            guard var look = notes[j.camera.path] ?? (Metadata.exiftoolPath == nil ? SeriesLook() : nil) else { continue }
            if !look.focus, !look.exposure, !j.pan.isEmpty {
                var images: [CGImage] = []
                for u in j.pan where QuickPreview.isPossible(u.pathExtension) {
                    if let i = await QuickPreview.image(u, edge: 160) { images.append(i) }
                    if images.count == 3, await offload({ [images] in PanShots.isRuledOut(images) }) { break }
                }
                look.panorama = await offload { [images] in PanShots.isPanorama(images) }
                // Laufwerk währenddessen weg: das Ergebnis sagt nichts
                guard FileManager.default.isReadableFile(atPath: j.camera.path) else { continue }
            }
            out[j.key] = look
        }
        return out
    }

    /// Nicht in den Threads der Tasks: Die sind knapp und sollen nicht auf die Platte warten
    private static func offload<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { c in DispatchQueue.global(qos: .utility).async { c.resume(returning: autoreleasepool(invoking: work)) } }
    }

    // MARK: Notizen der Kamera

    private static let tags = ["DriveMode", "FocusShiftShooting", "FocusBracketing", "BurstMode", "ReleaseMode", "ShootingMode"]

    static func cameraNotes(_ files: [URL]) -> [String: SeriesLook] {
        guard !files.isEmpty, let exiftool = Metadata.exiftoolPath else { return [:] }
        let text = Shell.run(exiftool, ["-j", "-q", "-q", "-m", "-fast"] + tags.map { "-" + $0 } + files.map(\.path)).output
        // Fehlt eine Datei, meldet exiftool das daneben, die anderen gelten trotzdem
        guard let start = text.range(of: "[{")?.lowerBound, let end = text.range(of: "}]", options: .backwards)?.upperBound, start < end,
              let rows = (try? JSONSerialization.jsonObject(with: Data(text[start..<end].utf8))) as? [[String: Any]] else { return [:] }
        return Dictionary(rows.compactMap { r in (r["SourceFile"] as? String).map { ($0, notes(r)) } }, uniquingKeysWith: { a, _ in a })
    }

    /// „Focus Bracketing, Shot 12“ · „On: Frame 46 of 90“ · „AE Auto Bracketing, Shot 2“ · „Continuous, Exposure Bracketing“
    static func notes(_ row: [String: Any]) -> SeriesLook {
        var look = SeriesLook()
        for tag in tags {
            guard let v = (row[tag] as? String)?.lowercased() else { continue }
            if v.contains("focus bracket") || v.contains("focus stack") || (tag.hasPrefix("Focus") && (v.hasPrefix("on") || v == "enable")) { look.focus = true }
            else if v.contains("bracketing"), v.contains("exposure") || v.hasPrefix("ae ") || v.contains(" ae ") || v.contains("(aeb)") { look.exposure = true }
        }
        return look
    }

    // MARK: Merken

    /// Auf der Platte, damit ein großes Archiv nur einmal durchgesehen wird. Unlesbar oder veraltet = von vorn.
    public struct Store: Sendable {
        let file: URL
        public init(_ file: URL) { self.file = file }

        public func load() -> [String: SeriesLook] {
            (try? PropertyListDecoder().decode([String: SeriesLook].self, from: Data(contentsOf: file))) ?? [:]
        }

        public func save(_ looks: [String: SeriesLook]) {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? encoder.encode(looks).write(to: file, options: .atomic)
        }
    }
}

import Foundation
import ImageIO

/// Aufnahmedaten, die eine Serie ausmachen (ImageIO, ohne das Bild zu dekodieren)
public struct ShotInfo: Hashable, Sendable, Codable {
    /// Sekunden seit 1970, als wäre die Kamerazeit UTC - nur für Abstände
    public var time: Double
    /// Kamera schreibt Bruchteile von Sekunden mit
    public var hasFraction = false
    public var camera: String
    /// Belichtungszeit in Sekunden
    public var exposure: Double?
    public var aperture: Double?
    /// Belichtungskorrektur, bei Belichtungsreihen von Foto zu Foto verschieden
    public var bias: Double?
    /// EXIF ExposureMode: 0 = Automatik, 1 = manuell, 2 = Belichtungsreihe
    public var exposureMode: Int?

    public init(time: Double, hasFraction: Bool = false, camera: String, exposure: Double? = nil, aperture: Double? = nil,
                bias: Double? = nil, exposureMode: Int? = nil) {
        self.time = time
        self.hasFraction = hasFraction
        self.camera = camera
        self.exposure = exposure
        self.aperture = aperture
        self.bias = bias
        self.exposureMode = exposureMode
    }

    /// nil ohne Aufnahmezeit oder Kamera (Bildschirmfotos, WhatsApp)
    public static func read(_ url: URL) -> ShotInfo? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let model = (p[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String,
              let text = exif[kCGImagePropertyExifDateTimeOriginal] as? String,
              let fraction = seconds(text, subsec: exif[kCGImagePropertyExifSubsecTimeOriginal] as? String) else { return nil }
        func number(_ key: CFString) -> Double? { (exif[key] as? NSNumber)?.doubleValue }
        let serial = exif[kCGImagePropertyExifBodySerialNumber] as? String ?? ""
        return ShotInfo(time: fraction.time, hasFraction: fraction.exact,
                        camera: model.trimmingCharacters(in: .whitespaces) + " " + serial,
                        exposure: number(kCGImagePropertyExifExposureTime), aperture: number(kCGImagePropertyExifFNumber),
                        bias: number(kCGImagePropertyExifExposureBiasValue),
                        exposureMode: number(kCGImagePropertyExifExposureMode).map { Int($0) })
    }

    /// "2026:10:18 14:19:12" und "84" -> …,84
    static func seconds(_ text: String, subsec: String?) -> (time: Double, exact: Bool)? {
        let n = text.split { !$0.isNumber }.compactMap { Int32($0) }
        guard n.count >= 6, n[0] > 1900, (1...12).contains(n[1]), (1...31).contains(n[2]) else { return nil }
        var t = tm()
        (t.tm_year, t.tm_mon, t.tm_mday, t.tm_hour, t.tm_min, t.tm_sec) = (n[0] - 1900, n[1] - 1, n[2], n[3], n[4], n[5])
        let digits = subsec?.trimmingCharacters(in: .whitespaces) ?? ""
        let part = digits.allSatisfy(\.isNumber) ? Double("0." + digits) : nil
        return (Double(timegm(&t)) + (part ?? 0), !digits.isEmpty && part != nil)
    }
}

/// Fotos, die kurz hintereinander mit derselben Kamera entstanden sind. Welche davon bleiben, entscheidet immer der
/// Nutzer: Die App schlägt hier nichts zum Aussortieren vor.
///
/// Nicht dabei: Videos, Exporte (`Output`), Trash-Ordner und die grüne Auswahl.
public struct BurstSeries: Identifiable, Hashable, Sendable {
    /// Eine Auslösung. Meist ein Set, aber auch mehrere (`foto.NEF` und das daraus entwickelte `foto-bearbeitet.dng`): die
    /// bleiben oder gehen gemeinsam, sonst wäre bei „DNG behalten“ das RAW weg.
    public struct Shot: Identifiable, Hashable, Sendable {
        public var ids: [String]
        public let time: Double
        public var id: String { ids[0] }
    }

    /// Wofür die Fotos wahrscheinlich gedacht sind. `time`: Zeitraffer und lange Belichtungen
    public enum Kind: String, Hashable, Sendable, CaseIterable { case burst, exposure, focus, panorama, time }

    public var shots: [Shot]
    /// Was sich allein aus den Aufnahmedaten ergibt; `kind(_:)` nimmt dazu, was `SeriesLook` gefunden hat
    public var kind = Kind.burst
    /// Warum die Fotos vielleicht zusammengehören (Fokus-Stapel, Belichtungsreihe, Zeitraffer), sonst nil
    public var stack: String?
    public var id: String { shots[0].id }
    public var ids: [String] { shots.flatMap(\.ids) }
    public var duration: Double { (shots.last?.time ?? 0) - (shots.first?.time ?? 0) }

    public init(shots: [Shot], kind: Kind = .burst, stack: String? = nil) {
        self.shots = shots
        self.kind = kind
        self.stack = stack
    }

    /// Die Notizen der Kamera sind am sichersten, dann ein erkannter Schwenk, dann die Aufnahmedaten
    public func kind(_ look: SeriesLook?) -> Kind {
        guard let look else { return kind }
        return look.focus ? .focus : look.exposure ? .exposure : look.panorama ? .panorama : kind
    }

    /// Woran `kind(_:)` das erkennt, nil = eine normale Serie
    public func why(_ look: SeriesLook?) -> String? {
        if look?.focus == true { return String(localized: "die Kamera hat den Fokus von Foto zu Foto verstellt") }
        if look?.exposure == true { return String(localized: "sie sind verschieden belichtet") }
        if look?.panorama == true, kind != .panorama { return String(localized: "die Kamera schwenkt von Foto zu Foto in eine Richtung") }
        return stack
    }

    private static let panoramaName = try! NSRegularExpression(pattern: #"[-_ ](HDR[-_ ]?)?pano(rama)?([-_ ]?\d+)?$"#, options: .caseInsensitive)

    /// „foto_0050_Panorama“ -> „foto_0050“: Bearbeitungsprogramme benennen ein fertiges Panorama nach einem seiner Einzelbilder
    static func panoramaSource(_ stem: String) -> String? {
        let all = NSRange(stem.startIndex..., in: stem)
        guard let m = panoramaName.firstMatch(in: stem, range: all), let r = Range(m.range, in: stem), r.lowerBound > stem.startIndex else { return nil }
        return String(stem[..<r.lowerBound])
    }

    /// Weniger Fotos sind keine Serie
    public static let minShots = 3
    /// Auswahl für „Abstand höchstens“ in Sekunden
    public static let gaps: [Double] = [0.5, 1, 2, 3, 5, 10]
    public static let defaultGap = 1.0

    public static func isCandidate(_ s: PhotoSet) -> Bool {
        !s.isVideo && !FileKinds.isInGreenSelection(s.dir) && !FolderComparison.isInTrash(s.primary)
            && !s.dir.pathComponents.contains("Output")
    }

    // MARK: Lesen

    /// Aufnahmedaten je Set-Id mit dem Stand der Datei - beim Neu-Einlesen wird nur Geändertes wieder geöffnet
    public struct Entry: Sendable, Codable, Equatable {
        let size: Int64
        let modified: Date
        /// nil = keine brauchbaren Aufnahmedaten
        public let info: ShotInfo?
    }

    public struct Reading: Sendable {
        public var entries: [String: Entry] = [:]
        /// Nur in der Cloud - nicht geöffnet, weil Lesen sie herunterladen würde
        public var cloudOnly = 0
        /// Neu von der Platte gelesen (der Rest war schon bekannt)
        public var fresh = 0
        public init() {}
    }

    public static func read(_ sets: [PhotoSet], known: [String: Entry] = [:], parallel: Int = 4,
                            progress: @escaping @Sendable (_ done: Int, _ total: Int) -> Void) async throws -> Reading {
        var result = Reading()
        var todo: [PhotoSet] = []
        for s in sets where isCandidate(s) {
            if let k = known[s.id], k.size == s.primarySize, k.modified == s.modified { result.entries[s.id] = k } else { todo.append(s) }
        }
        try await withThrowingTaskGroup(of: (PhotoSet, cloud: Bool, ShotInfo?).self) { tasks in
            var next = todo.makeIterator()
            func add() {
                guard let s = next.next() else { return }
                tasks.addTask(priority: .utility) {
                    try Task.checkCancellation()
                    if CloudStorage.isPlaceholder(s.primary) { return (s, true, nil) }
                    return (s, false, autoreleasepool { ShotInfo.read(s.primary) })
                }
            }
            for _ in 0..<max(parallel, 1) { add() }
            var done = 0
            while let (s, cloud, info) = try await tasks.next() {
                done += 1
                if cloud { result.cloudOnly += 1 } else { result.fresh += 1;  result.entries[s.id] = Entry(size: s.primarySize, modified: s.modified, info: info) }
                progress(done, todo.count)
                add()
            }
        }
        try Task.checkCancellation()
        return result
    }

    /// Aufnahmedaten auf der Platte, damit ein großes Archiv beim nächsten Öffnen nicht wieder gelesen wird. Ob ein Eintrag
    /// noch gilt, entscheiden Größe und Datum der Datei (`read(known:)`). Unlesbar oder veraltet = von vorn.
    public struct Store: Sendable {
        let file: URL
        static let limit = 300_000

        public init(_ file: URL) { self.file = file }

        public func load() -> [String: Entry] {
            (try? PropertyListDecoder().decode([String: Entry].self, from: Data(contentsOf: file))) ?? [:]
        }

        /// Ergänzt `entries`; Einträge anderer Ordner bleiben, solange es nicht zu viele werden
        public func save(_ entries: [String: Entry], known: [String: Entry]) {
            let all = known.count + entries.count > Self.limit ? entries : known.merging(entries) { _, new in new }
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? encoder.encode(all).write(to: file, options: .atomic)
        }
    }

    // MARK: Gruppieren

    /// `stacks`: Bilder, die Landscape Post gemeinsam verwendet (`Deleter.stacks`)
    public static func find(in sets: [PhotoSet], info: [String: ShotInfo], gap: Double, stacks: [Set<String>] = []) -> [BurstSeries] {
        struct Item { let set: PhotoSet, info: ShotInfo }
        // Ein fertiges Panorama gehört nicht zu den Einzelbildern, es verrät aber, wofür sie waren
        var panoramas = Set<String>(), finished = Set<String>()
        for s in sets {
            guard let source = panoramaSource(s.stem) else { continue }
            finished.insert(s.id)
            panoramas.insert(s.dir.path + "/" + source)
        }
        let items = sets.compactMap { s in info[s.id].map { Item(set: s, info: $0) } }.filter { isCandidate($0.set) && !finished.contains($0.set.id) }
        // Etwas Spielraum: „alle 2 Sekunden“ sind bei der Kamera auch einmal 2,03
        let limit = gap * 1.05 + 0.005
        var result: [BurstSeries] = []
        for (_, group) in Dictionary(grouping: items, by: { $0.set.dir.path + "\0" + $0.info.camera }) {
            let ordered = group.sorted {
                $0.info.time != $1.info.time ? $0.info.time < $1.info.time
                    : $0.set.displayName.localizedStandardCompare($1.set.displayName) == .orderedAscending
            }
            var shots: [(shot: Shot, items: [Item])] = []
            func close() {
                defer { shots = [] }
                guard shots.count >= minShots else { return }
                let paths = shots.map { $0.items.flatMap { $0.set.images.map(\.standardizedFileURL.path) } }
                let why = shots.contains { $0.items.contains { panoramas.contains($0.set.dir.path + "/" + $0.set.stem) } }
                    ? (.panorama, String(localized: "es gibt daraus schon ein fertiges Panorama"))
                    : reason(shots.map { $0.items[0].info }, paths: paths, stacks: stacks)
                result.append(BurstSeries(shots: shots.map(\.shot), kind: why?.0 ?? .burst, stack: why?.1))
            }
            for x in ordered {
                if let i = shots.lastIndex(where: { $0.shot.time == x.info.time && x.info.hasFraction && isVersion(x.set, of: $0.items[0].set) }) {
                    shots[i].shot.ids.append(x.set.id)
                    shots[i].items.append(x)
                    continue
                }
                if let last = shots.last, x.info.time - last.shot.time > limit { close() }
                shots.append((Shot(ids: [x.set.id], time: x.info.time), [x]))
            }
            close()
        }
        return result.sorted { ($0.shots[0].time, $0.id) < ($1.shots[0].time, $1.id) }
    }

    /// Gleiche Aufnahmezeit reicht nicht: Sehr schnelle Serien haben mehrere Fotos je Hundertstelsekunde. Eine zweite
    /// Fassung derselben Aufnahme hat ein anderes Format oder einen Namen mit Zusatz.
    private static func isVersion(_ a: PhotoSet, of b: PhotoSet) -> Bool {
        a.typeLabel != b.typeLabel || a.stem.hasPrefix(b.stem) || b.stem.hasPrefix(a.stem)
    }

    private static func reason(_ info: [ShotInfo], paths: [[String]], stacks: [Set<String>]) -> (Kind, String)? {
        for s in stacks {
            let used = paths.filter { $0.contains(where: s.contains) }.count
            if used >= minShots, used * 2 >= paths.count { return (.focus, String(localized: "Landscape Post verwendet sie gemeinsam")) }
        }
        if info.contains(where: { $0.exposureMode == 2 }) || Set(info.compactMap(\.bias).map { ($0 * 100).rounded() }).count > 1 {
            return (.exposure, String(localized: "sie sind verschieden belichtet"))
        }
        // Von Hand belichtet und trotzdem verschieden hell: eine Reihe, keine wechselnde Automatik
        if info.allSatisfy({ $0.exposureMode == 1 }) {
            let light = info.compactMap { i in i.exposure.flatMap { t in t > 0 ? log2(t) - 2 * log2(max(i.aperture ?? 1, 0.1)) : nil } }
            if let lo = light.min(), let hi = light.max(), hi - lo >= 0.9 { return (.exposure, String(localized: "sie sind verschieden belichtet")) }
        }
        if info.contains(where: { ($0.exposure ?? 0) >= 1 }) { return (.time, String(localized: "sie sind lange belichtet")) }
        let steps = zip(info.dropFirst(), info).map { $0.time - $1.time }.sorted()
        let middle = steps[steps.count / 2]
        if steps.count >= 7, middle >= 0.9, steps[0] > middle * 0.85, steps[steps.count - 1] < middle * 1.15 {
            return (.time, String(localized: "sie entstanden in gleichmäßigem Abstand, wie bei einem Zeitraffer"))
        }
        return nil
    }

    // MARK: Was von selbst bleibt

    /// Sterne heben ein Foto nur hervor, wenn andere der Serie weniger haben: Viele vergeben schon beim Import allen 3★.
    /// `ratings`: Sterne der noch nicht aussortierten Fotos
    public static func standsOut(_ rating: Int?, among ratings: [Int?]) -> Bool {
        standsOut(rating, lowest: ratings.map { $0 ?? 0 }.min() ?? 0)
    }

    /// Wie oben, `lowest` = wenigste Sterne der Serie (lange Serien fragen das für jedes Foto)
    public static func standsOut(_ rating: Int?, lowest: Int) -> Bool { (rating ?? 0) >= 2 && (rating ?? 0) > lowest }

    /// Hat jemand an dem Foto gearbeitet? Liest Begleitdateien - im Hintergrund aufrufen.
    /// `inVariants`: Bilder in Landscape-Post-Bearbeitungen
    public static func work(on s: PhotoSet, inVariants: Set<String>) -> String? {
        if s.images.contains(where: { inVariants.contains($0.plainPath) }) { return String(localized: "in Landscape Post bearbeitet") }
        let edited = FolderComparison.edits(s).contains { f in
            // Größe allein sagt bei XMP nichts: Landscape Post legt beim Import Voreinstellungen hinein
            guard FileKinds.isXMP(f.pathExtension) else { return true }
            return (try? Data(contentsOf: f))?.range(of: Data("/camera-raw-settings/".utf8)) != nil
        }
        return edited ? String(localized: "schon bearbeitet") : nil
    }

    /// Arbeit an allen Fotos der Serien (Set-Id -> Grund) und was Landscape Post gemeinsam verwendet
    public static func work(in series: [BurstSeries], sets: [String: PhotoSet]) -> [String: String] {
        let members = series.flatMap(\.ids).compactMap { sets[$0] }
        let used = Deleter.imagesInVariants(of: members)
        var out: [String: String] = [:]
        for s in members { out[s.id] = work(on: s, inVariants: used) }
        return out
    }
}

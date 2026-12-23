import CryptoKit
import Foundation

public enum Scanner {
    /// Ergebnis mit der Angabe, was sich nicht lesen ließ. Ein abgezogenes Laufwerk liefert sonst dasselbe wie ein leerer Ordner.
    public struct Report: Sendable {
        public var sets: [PhotoSet] = []
        /// Beim Lesen gescheitert (Laufwerk weg, Netz unterbrochen): Darin können Fotos fehlen
        public var unreadable: [URL] = []
        /// Kein Zugriffsrecht - das bleibt beim nächsten Mal so
        public var denied: [URL] = []
        /// Nur bei `list`: Kennung aus Name, Größe und Datum aller Dateien eines Fotos (Schlüssel = `PhotoSet.id`)
        public var stamps: [String: String] = [:]
        public init() {}

        mutating func note(_ error: Error?, at url: URL) {
            if let error, Scanner.isPermissionProblem(error) { denied.append(url) } else { unreadable.append(url) }
        }
    }

    static func isPermissionProblem(_ error: Error) -> Bool {
        let e = error as NSError
        if e.domain == NSPOSIXErrorDomain { return e.code == Int(EACCES) || e.code == Int(EPERM) }
        if e.domain == NSCocoaErrorDomain, e.code == NSFileReadNoPermissionError { return true }
        return (e.userInfo[NSUnderlyingErrorKey] as? Error).map(isPermissionProblem) ?? false
    }

    /// Durchsucht `root` (optional rekursiv) und gruppiert alle Bilddateien zu Sets.
    /// `progress` bekommt die Anzahl fertig gescannter Ordner.
    public static func scan(root: URL, recursive: Bool, progress: (@Sendable (Int) -> Void)? = nil) -> [PhotoSet] {
        report(root: root, recursive: recursive, progress: progress).sets
    }

    /// Wie `scan`, meldet aber auch, was sich nicht lesen ließ
    /// `found` bekommt vorher, wie viele Ordner bisher gefunden sind: Auf dem NAS dauert schon das Suchen Minuten
    public static func report(root: URL, recursive: Bool, found: (@Sendable (Int) -> Void)? = nil, progress: (@Sendable (Int) -> Void)? = nil) -> Report {
        run(root: root, recursive: recursive, found: found, progress: progress) { dir, part in
            part.sets = scanDirectory(dir) { part.note($1, at: $0) }
        }
    }

    /// Erster Schritt auf Netzlaufwerken: nur Namen, Größe und Datum. Dafür wird keine Datei geöffnet. Was `cache` schon kennt,
    /// ist gleich vollständig, der Rest hat `isRead == false` und kommt mit `ContentReader` nach.
    public static func list(root: URL, recursive: Bool, cache: ReadCache?, found: (@Sendable (Int) -> Void)? = nil, progress: (@Sendable (Int) -> Void)? = nil) -> Report {
        let volume = cache == nil ? nil : VolumeID(of: root)
        return run(root: root, recursive: recursive, found: found, progress: progress) { dir, part in
            var stamps: [String: String] = [:]
            part.sets = group(dir, stamps: &stamps) { part.note($1, at: $0) }
            let known = volume.flatMap { cache?.load(dir, $0) } ?? [:]
            for i in part.sets.indices {
                if let e = known[part.sets[i].displayName], e.stamp == stamps[part.sets[i].id] { e.reading.apply(to: &part.sets[i]) } else { part.sets[i].isRead = false }
            }
            part.stamps = stamps
        }
    }

    private static func run(root: URL, recursive: Bool, found: (@Sendable (Int) -> Void)?, progress: (@Sendable (Int) -> Void)?, _ read: (URL, inout Report) -> Void) -> Report {
        let before = identity(root)
        var result = Report()
        let dirs = directories(root: root, recursive: recursive, found: found) { result.note($1, at: $0) }
        found?(dirs.count)
        let lock = NSLock()
        var done = 0
        DispatchQueue.concurrentPerform(iterations: dirs.count) { i in
            var part = Report()
            read(dirs[i], &part)
            lock.lock()
            result.sets += part.sets
            result.unreadable += part.unreadable
            result.denied += part.denied
            result.stamps.merge(part.stamps) { a, _ in a }
            done += 1
            progress?(done)
            lock.unlock()
        }
        // Mittendrin getrennt: Einzelne Dateien liefern dann einfach keine Sterne, das fiele sonst nicht auf
        if before == nil || identity(root) != before { result.unreadable.append(root) }
        return result
    }

    /// Laufwerk und Ordner, wie sie gerade unter diesem Pfad liegen; nil = nicht da
    static func identity(_ url: URL) -> [UInt64]? {
        var st = stat()
        return stat(url.path, &st) == 0 ? [UInt64(bitPattern: Int64(st.st_dev)), UInt64(st.st_ino)] : nil
    }

    typealias Failure = (URL, Error?) -> Void

    static func directories(root: URL, recursive: Bool, found: (@Sendable (Int) -> Void)? = nil, failed: @escaping Failure = { _, _ in }) -> [URL] {
        guard recursive else {
            let fm = FileManager.default
            var dirs = [root]
            for sub in ["Capture", "Selects", "Output", "Trash"] {
                let u = root.appendingPathComponent(sub)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue {
                    dirs.append(u)
                }
            }
            return dirs
        }
        var dirs = [root]
        var told = Date()
        let insideReview = root.pathComponents.contains("_Trash_Sichtung")
        // Auch in _Trash_Sichtung lesen: Dorthin spiegelt collect_trash.sh den Trash einer Auswahl, und
        // delete_one_star.sh löscht daraus - was dort wegkommen kann, muss man auch sehen
        let insideGreen = insideReview || FileKinds.isInGreenSelection(root)
        let en = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { url, error in failed(url, error); return true })
        while let u = en?.nextObject() as? URL {
            guard (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            let name = u.lastPathComponent
            // _Trash_Sichtung enthält Kopien aus dem Archiv - nur scannen, wenn er selbst gewählt ist
            if FileKinds.skippedDirNames.contains(name)
                || FileKinds.skippedDirExts.contains(u.pathExtension.lowercased())
                || Erweiterungen.weiterePaketendungen.contains(u.pathExtension.lowercased())
                || Erweiterungen.istBegleitordner(u)
                || FileKinds.isCatalogPreviews(u)
                || (name == "_Trash_Sichtung" && !insideReview)
                || (name == FileKinds.greenSelectionName && !insideGreen) {
                en?.skipDescendants()
                continue
            }
            dirs.append(u)
            if let found, Date().timeIntervalSince(told) >= 0.2 { told = Date(); found(dirs.count) }
        }
        return dirs
    }

    public static func scanDirectory(_ dir: URL) -> [PhotoSet] { scanDirectory(dir) { _, _ in } }

    static func scanDirectory(_ dir: URL, failed: Failure) -> [PhotoSet] {
        var none: [String: String]?
        var sets = group(dir, stamps: &none, failed: failed)
        // Bewertung und Videomerkmale lesen je Set Dateiinhalte - parallel, denn auf dem NAS (SMB)
        // zählt die Wartezeit pro Zugriff, und Handy-Backups haben oft tausende Dateien in einem Ordner
        let isLocal = (try? dir.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal ?? true
        let lock = NSLock()
        var problems: [(URL, Error)] = []
        sets.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            DispatchQueue.concurrentPerform(iterations: buf.count) { i in
                readContent(&base[i], isLocal: isLocal) { file, error in
                    lock.lock(); problems.append((file, error)); lock.unlock()
                }
            }
        }
        for (file, error) in problems { failed(file, error) }
        return sets
    }

    private static func group(_ dir: URL, stamps: inout [String: String], failed: Failure) -> [PhotoSet] {
        var all: [String: String]? = [:]
        defer { stamps = all ?? [:] }
        return group(dir, stamps: &all, failed: failed)
    }

    /// Dateien eines Ordners zu Sets zusammenfassen, ohne eine davon zu öffnen. `stamps` nur füllen, wenn nicht nil
    private static func group(_ dir: URL, stamps: inout [String: String]?, failed: Failure) -> [PhotoSet] {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .attributeModificationDateKey]
        let items: [URL]
        do {
            items = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
        } catch {
            failed(dir, error)
            return []
        }

        /// `changed`: auch wenn ein Programm Inhalt ändert und das Datum zurückstellt, ändert sich dieses
        var info: [URL: (size: Int64, date: Date, changed: Date)] = [:]
        var imagesByStem: [String: [URL]] = [:]
        var others: [URL] = []
        for u in items {
            let v: URLResourceValues
            do { v = try u.resourceValues(forKeys: keys) } catch { failed(u, error); continue }
            guard v.isRegularFile == true else { continue }
            info[u] = (Int64(v.fileSize ?? 0), v.contentModificationDate ?? .distantPast, v.attributeModificationDate ?? .distantPast)
            if FileKinds.isMedia(u.pathExtension) {
                imagesByStem[u.deletingPathExtension().lastPathComponent, default: []].append(u)
            } else {
                others.append(u)
            }
        }
        guard !imagesByStem.isEmpty else { return [] }

        var stemByFileName: [String: String] = [:]
        for (stem, urls) in imagesByStem {
            for u in urls { stemByFileName[u.lastPathComponent] = stem }
        }

        // Zuerst nach vollem Bilddateinamen zuordnen (foo.NEF.dop gehört zu foo.NEF, nicht zu
        // foo.NEF.tif), erst dann nach Stem (foo.xmp, foo.ON1)
        var sidecars: [String: [URL]] = [:]
        for u in others {
            let name = u.lastPathComponent
            if let stem = matchingKey(for: name, in: stemByFileName).flatMap({ stemByFileName[$0] })
                ?? matchingKey(for: name, in: imagesByStem) {
                sidecars[stem, default: []].append(u)
            }
        }

        // Dateien in Begleitordnern heißen "<Bilddateiname>.<...>" und gehören zu diesem Bild
        var inFolders: [String: [URL]] = [:]
        for folder in Erweiterungen.begleitordner {
            let sub = dir.appendingPathComponent(folder.name)
            guard fm.fileExists(atPath: sub.path) else { continue }
            let en = fm.enumerator(at: sub, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
            while let u = en?.nextObject() as? URL {
                guard let v = try? u.resourceValues(forKeys: keys), v.isRegularFile == true,
                      let fileName = matchingKey(for: u.lastPathComponent, in: stemByFileName),
                      let stem = stemByFileName[fileName] else { continue }
                info[u] = (Int64(v.fileSize ?? 0), v.contentModificationDate ?? .distantPast, v.attributeModificationDate ?? .distantPast)
                inFolders[stem, default: []].append(u)
            }
        }

        let sets: [PhotoSet] = imagesByStem.map { stem, urls in
            let images = urls.sorted { a, b in
                let ra = FileKinds.isRaw(a.pathExtension), rb = FileKinds.isRaw(b.pathExtension)
                if ra != rb { return ra }
                let va = FileKinds.isVideo(a.pathExtension), vb = FileKinds.isVideo(b.pathExtension)
                if va != vb { return !va }
                return a.lastPathComponent < b.lastPathComponent
            }
            let side = (sidecars[stem] ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
            let sub = inFolders[stem] ?? []
            let all = images + side + sub
            return PhotoSet(
                dir: dir, stem: stem, images: images, sidecars: side, subfolderFiles: sub,
                rating: nil,
                primarySize: info[images[0]]?.size ?? 0,
                totalSize: all.reduce(0) { $0 + (info[$1]?.size ?? 0) },
                modified: info[images[0]]?.date ?? .distantPast)
        }

        if stamps != nil {
            for s in sets {
                let text = s.allFiles.map { u in
                    let i = info[u]
                    return [u.path, String(i?.size ?? 0), String((i?.date ?? .distantPast).timeIntervalSinceReferenceDate.bitPattern),
                            String((i?.changed ?? .distantPast).timeIntervalSinceReferenceDate.bitPattern)].joined(separator: "\0")
                }.joined(separator: "\n")
                stamps?[s.id] = SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
            }
        }
        return sets
    }

    /// Liest Bewertung, Farbe und Videomerkmale aus den Dateien eines Sets. `failed`: Begleitdatei nicht lesbar.
    /// Rückgabe: false = irgendetwas ließ sich nicht sicher lesen, also nicht für das nächste Mal merken.
    @discardableResult
    static func readContent(_ s: inout PhotoSet, isLocal: Bool, failed: (URL, Error) -> Void) -> Bool {
        // Gibt es eine Sidecar, gilt nur sie (wie für die meisten Fotoprogramme und die Skripte) -
        // die eingebettete Bewertung ist nur Rückfall für Bilder ohne Sidecar
        // Nur in der Cloud liegende Dateien nicht öffnen, sonst lädt macOS sie herunter
        let cloudOnly = s.images.contains(where: CloudStorage.isPlaceholder)
        let canOpen = !s.isVideo && !cloudOnly
        var isCertain = !cloudOnly
        let side: (rating: Int?, label: String?)? = s.xmpSidecar.map { file in
            guard !CloudStorage.isPlaceholder(file) else { return (nil, nil) }
            do { return try Metadata.readFields(xmpFile: file) } catch {
                failed(file, error)
                return (nil, nil)
            }
        }
        let embedded = side == nil && canOpen ? Metadata.embedded(image: s.primary) : nil
        if embedded == nil, side == nil, canOpen { isCertain = false }
        let raw = side.map(\.rating) ?? embedded?.rating
        s.rating = raw == 0 ? nil : raw
        var label = side?.label ?? embedded?.label
        // Eine Sidecar, die nur Sterne enthält (legt die App beim Bewerten an), darf die Farbe im JPG nicht verdecken
        if label == nil, side != nil, canOpen, !FileKinds.isRaw(s.primary.pathExtension) {
            let own = Metadata.embedded(image: s.primary)
            label = own?.label
            if own == nil { isCertain = false }
        }
        var color = ColorMarks(xmp: label.map(ColorMarks.isGreen(label:)))
        for q in Erweiterungen.farbquellen {
            // Auf dem Netzlaufwerk kostet jede Datei Wartezeit: teure Quellen nur, wenn die XMP nichts sagt
            if q.spaetAufNetzlaufwerken && !isLocal && label != nil {
                if q.hatDaten(s) { color.isComplete = false }
            } else {
                let green = q.gruen(s)
                color.set(q.name, green)
                if green == nil, q.hatDaten(s) { isCertain = false }
            }
        }
        s.color = color
        if !cloudOnly { s.loadVideoTraits() }
        if s.hasCompanionVideo, s.videoDuration == nil { isCertain = false }
        s.isRead = true
        return isCertain
    }

    /// Liest die Farben nach, die beim Einlesen von Netzlaufwerken ausgelassen wurden - vor dem Filter
    /// „Grün markiert“ im Hintergrund aufrufen. Auf dem Mac ist nichts zu tun (`isComplete`).
    /// Ergebnis: Set-id -> vollständige Farbangaben, nur für die nachgelesenen Sets
    public static func completeColors(_ sets: [PhotoSet]) -> [String: ColorMarks] {
        let todo = sets.filter { !$0.color.isComplete }
        let lock = NSLock()
        var out: [String: ColorMarks] = [:]
        DispatchQueue.concurrentPerform(iterations: todo.count) { i in
            var c = todo[i].color
            for q in Erweiterungen.farbquellen where q.spaetAufNetzlaufwerken { c.set(q.name, q.gruen(todo[i])) }
            c.isComplete = true
            lock.lock(); out[todo[i].id] = c; lock.unlock()
        }
        return out
    }

    /// Set zu einer beliebigen Datei des Sets (Bild, Sidecar oder Datei in einem Begleitordner) - unabhängig vom
    /// geöffneten Ordner. Liegt die Datei in einem Begleitordner, wird auch der Ordner darüber durchsucht
    /// (wie `_find_set` in qwen-harness/photo_tools.py). nil = Datei oder Set fehlt.
    public static func set(containing file: URL) -> PhotoSet? {
        let real = file.resolvingSymlinksInPath().standardizedFileURL
        guard FileManager.default.fileExists(atPath: real.path) else { return nil }
        var candidates = [real.deletingLastPathComponent()]
        let comps = real.pathComponents
        for folder in Erweiterungen.begleitordner {
            if let i = comps.lastIndex(of: folder.name), i > 0 {
                candidates.append(URL(fileURLWithPath: NSString.path(withComponents: Array(comps[..<i]))))
            }
        }
        for dir in candidates {
            for s in scanDirectory(dir)
            where s.allFiles.contains(where: { $0.resolvingSymlinksInPath().standardizedFileURL.path == real.path }) {
                return s
            }
        }
        return nil
    }

    /// Kürzt `name` von hinten Endung für Endung, bis ein Schlüssel aus `dict` passt:
    /// "foo.NEF.dop" -> "foo.NEF" -> "foo".
    static func matchingKey<V>(for name: String, in dict: [String: V]) -> String? {
        var candidate = name
        while let dot = candidate.lastIndex(of: ".") {
            candidate = String(candidate[..<dot])
            if dict[candidate] != nil { return candidate }
        }
        return nil
    }
}

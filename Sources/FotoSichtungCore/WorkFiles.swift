import Foundation

/// Große TIFF- und DNG-Dateien, die Bearbeitungsprogramme aus einem RAW erzeugt haben und zu denen dieses RAW noch da ist.
///
/// Zugeordnet wird über den Namen, und nur innerhalb derselben Session: `foto.tif`, `foto-Entrauscht.dng` und `foto 1.tif`
/// gehören zu `foto.NEF`. Heißt das TIFF genauso wie das RAW im selben Ordner, sind beide ein Set und nie dabei - gelöscht wird
/// immer ein ganzes Set, das RAW ginge also mit.
public struct WorkFile: Hashable, Sendable {
    /// Mögliche RAWs dazu (Set-Ids), meist eines
    public let raws: [String]
    /// Aus mehreren Fotos zusammengesetzt (Panorama, HDR, Stapel): Ein RAW allein ersetzt das nicht
    public let isComposite: Bool
    /// Laut Name fertig bearbeitet
    public let isFinished: Bool

    static let types: Set<String> = ["tif", "tiff", "dng"]
    private static let composite = try! NSRegularExpression(pattern: "pano|hdr|stack|stapel|merge|mean|median|horizon|lapl", options: .caseInsensitive)
    private static let finished = try! NSRegularExpression(pattern: "final|fertig|druck|print", options: .caseInsensitive)

    /// Set-Id -> Zuordnung
    public static func all(in sets: [PhotoSet]) -> [String: WorkFile] {
        // Je Ordner nur einmal nachsehen, es sind viel weniger Ordner als Fotos
        var places: [URL: String?] = [:]
        func session(_ dir: URL) -> String? {
            if let known = places[dir] { return known }
            let s = Self.session(dir)
            places[dir] = .some(s)
            return s
        }
        var raws: [String: [String]] = [:], candidates: [PhotoSet] = []
        for s in sets {
            let exts = s.images.map { $0.pathExtension.lowercased() }
            if exts.contains(where: { FileKinds.isRaw($0) && $0 != "dng" }) {
                if exts[0] != "dng", let place = session(s.dir) { raws[place + "/" + s.stem.lowercased(), default: []].append(s.id) }
            } else if exts.allSatisfy(types.contains) {
                candidates.append(s)
            }
        }
        guard !raws.isEmpty else { return [:] }
        var found: [String: WorkFile] = [:]
        for s in candidates {
            guard let place = session(s.dir) else { continue }
            let stem = s.stem.lowercased()
            for end in ends(of: stem) {
                guard let ids = raws[place + "/" + stem[..<end]] else { continue }
                let rest = String(stem[end...])
                func has(_ r: NSRegularExpression) -> Bool { r.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)) != nil }
                found[s.id] = WorkFile(raws: ids.sorted(), isComposite: has(composite), isFinished: has(finished))
                break
            }
        }
        return found
    }

    /// Wo der Name des RAWs aufhören kann, der längste zuerst. Nach „-“, „_“ und „.“ muss ein Buchstabe kommen: `Mond_0007.tif`
    /// ist ein anderes Foto als `Mond.NEF`. Zahlen nur als Zähler am Ende, wie in „foto 1“ und „foto (1)“.
    private static func ends(of stem: String) -> [String.Index] {
        var out = [stem.endIndex]
        var i = stem.endIndex
        while i > stem.startIndex {
            i = stem.index(before: i)
            guard i > stem.startIndex, "-_. (".contains(stem[i]) else { continue }
            let rest = stem[stem.index(after: i)...]
            guard let first = rest.first else { continue }
            if first.isLetter { out.append(i); continue }
            guard stem[i] == " " || stem[i] == "(" else { continue }
            if first == "(" { out.append(i); continue }
            // „ 1“, „ 12-Entrauscht“, aber nicht „ 2024“
            if rest.prefix(while: \.isNumber).count <= 2, first.isNumber { out.append(i) }
        }
        return out
    }

    /// Ordner über `Capture`, `Selects`, `Output`, sonst der Ordner selbst. nil = Papierkorb oder grüne Auswahl, dort gilt nichts davon.
    static func session(_ dir: URL) -> String? {
        let comps = dir.plainComponents
        guard !comps.contains(where: { ["Trash", "_Trash_Sichtung", ".Trash", ".Trashes", Deleter.networkTrashName, FileKinds.greenSelectionName].contains($0) }) else { return nil }
        let i = comps.lastIndex { ["capture", "selects", "output"].contains($0.lowercased()) }
        return NSString.path(withComponents: Array(comps[..<(i ?? comps.count)]))
    }

    /// Das RAW, das bleibt: nicht aussortiert. nil = keines, dann ist die Datei nicht entbehrlich
    public func source(_ loaded: (String) -> PhotoSet?) -> PhotoSet? {
        raws.lazy.compactMap(loaded).first { $0.isRead && $0.rating != 1 && $0.rating != -1 }
    }

    /// „Alle löschen“ lässt diese Datei liegen
    public func keeps(_ s: PhotoSet, source: PhotoSet) -> Bool {
        isComposite || isFinished || s.isGreen || ((s.rating ?? 0) >= 2 && (s.rating ?? 0) > (source.rating ?? 0))
    }

    // MARK: Vor dem Löschen

    /// Frisch von der Platte: Ist das RAW noch da, lesbar und nicht aussortiert, und ist es wirklich dieselbe Aufnahme?
    /// Liefert die Datei des RAWs je Set-Id. Was fehlt, darf nicht gelöscht werden.
    public static func verify(_ pairs: [(file: PhotoSet, raw: PhotoSet)]) -> [String: URL] {
        let ratings = Metadata.currentRatings(of: pairs.map(\.raw))
        let used = Deleter.imagesInVariants(of: pairs.map(\.file))
        let lock = NSLock()
        var ok: [String: URL] = [:]
        DispatchQueue.concurrentPerform(iterations: pairs.count) { i in
            let (file, raw) = pairs[i]
            let now = ratings[raw.id] ?? raw.rating
            guard now != 1, now != -1, !CloudStorage.isPlaceholder(raw.primary), !file.images.contains(where: { used.contains($0.plainPath) }),
                  raw.primarySize > 0, FileIdentity.size(raw.primary) == raw.primarySize,
                  let shot = autoreleasepool(invoking: { ShotInfo.read(raw.primary) }) else { return }
            // Manche Programme schreiben keine Aufnahmezeit ins TIFF, dann zählt der Name
            if let own = autoreleasepool(invoking: { ShotInfo.read(file.primary) }), abs(own.time - shot.time) > 2 { return }
            lock.withLock { ok[file.id] = raw.primary }
        }
        return ok
    }
}

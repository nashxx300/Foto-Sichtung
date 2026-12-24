import Foundation
import ImageIO

public struct ToolError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum Shell {
    public struct Result: Sendable {
        public let ok: Bool
        public let output: String
    }

    /// GUI-Apps erben kein Shell-PATH - exiftool/rsync liegen sonst nicht im Suchpfad
    static let path = "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    public static func run(_ executable: String, _ args: [String]) -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = path
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return Result(ok: false, output: error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return Result(ok: p.terminationStatus == 0, output: text)
    }
}

public enum Metadata {
    private static let ratingRegex = try! NSRegularExpression(
        pattern: #"(?:xmp|xap):Rating\s*(?:=\s*["']|>)\s*(-?\d[\d.]*(?:[eE][+-]?\d+)?)"#)

    /// Sterne aus einer fremden Datei: ganze Zahl von -1 (abgelehnt) bis 5. Zu große Werte gelten als 5 Sterne, denn ein Foto mit
    /// Sternen löscht die App nie von sich aus.
    static func stars(_ text: String) -> Int? {
        guard let value = Double(text), !value.isNaN else { return nil }
        return Int(max(-1, min(5, value)))
    }

    /// xmp:Rating aus einer XMP-Sidecar (Fotoprogramme / Landscape Post / exiftool).
    /// 0 = ausdrücklich unbewertet, nil = kein Rating-Feld.
    public static func rating(xmpFile: URL) -> Int? { fields(xmpFile: xmpFile).rating }

    private static let labelRegex = try! NSRegularExpression(
        pattern: #"(?:xmp|xap):Label\s*(?:=\s*"([^"]*)"|=\s*'([^']*)'|>([^<]*)<)"#)

    /// Bewertung und Farbmarkierung (`xmp:Label`) in einem Lesevorgang
    static func fields(xmpFile: URL) -> (rating: Int?, label: String?) {
        (try? readFields(xmpFile: xmpFile)) ?? (nil, nil)
    }

    /// Wie `fields`, unterscheidet aber „keine Sterne“ von „nicht lesbar“
    static func readFields(xmpFile: URL) throws -> (rating: Int?, label: String?) {
        let data = try Data(contentsOf: xmpFile)
        let s = String(decoding: data, as: UTF8.self)
        func first(_ regex: NSRegularExpression) -> String? {
            guard let m = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
            return (1..<m.numberOfRanges).lazy.compactMap { Range(m.range(at: $0), in: s) }.first.map { String(s[$0]) }
        }
        return (first(ratingRegex).flatMap(stars), first(labelRegex))
    }

    /// Im Bild eingebettete Bewertung (z.B. In-Kamera-Bewertung, JPGs aus Fotoprogrammen) und Farbe
    static func embeddedFields(image: URL) -> (rating: Int?, label: String?) { embedded(image: image) ?? (nil, nil) }

    /// Wie `embeddedFields`; nil = Datei nicht lesbar oder ohne Metadaten
    static func embedded(image: URL) -> (rating: Int?, label: String?)? {
        // Nicht nur den Anfang der Datei lesen: Bei abgeschnittenen JPGs liefert ImageIO manchmal ohne Fehler keine Sterne
        guard let src = CGImageSourceCreateWithURL(image as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let md = CGImageSourceCopyMetadataAtIndex(src, 0, nil) else { return nil }
        func value(_ path: String) -> String? { CGImageMetadataCopyStringValueWithPath(md, nil, path as CFString) as String? }
        let n = value("xmp:Rating").flatMap(stars)
        return (n == 0 ? nil : n, value("xmp:Label"))
    }

    public static var exiftoolPath: String? {
        // Zuerst das mitgelieferte (Fassung zum Weitergeben), sonst das installierte
        [Bundle.main.resourceURL?.appendingPathComponent("exiftool/exiftool").path ?? "", "/usr/local/bin/exiftool", "/opt/homebrew/bin/exiftool", "/usr/bin/exiftool"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Schreibt xmp:Rating in die XMP-Sidecar des Sets - dort lesen auch Fotoprogramme,
    /// Landscape Post und die Skripte in trash-review-tool/ die Bewertung.
    /// Fehlt die Sidecar, wird `<stem>.xmp` angelegt. `rating == 0` schreibt ausdrücklich 0, damit
    /// eine im Bild eingebettete Bewertung (z.B. In-Kamera 1★) nicht wieder durchschlägt.
    /// Rückgabe: URL einer neu angelegten Sidecar, sonst nil.
    public static func writeRating(_ rating: Int, for set: PhotoSet) throws -> URL? {
        let target = try ratingTarget(for: set)
        if !target.exists {
            try minimalXMP(rating: rating).write(to: target.file, atomically: true, encoding: .utf8)
            return target.file
        }
        try update([target.file], rating: rating)
        return nil
    }

    /// Wie `writeRating` für viele Sets mit derselben Bewertung: ein exiftool-Aufruf für alle vorhandenen Sidecars
    /// statt einer je Foto. Ergebnis je Set-id.
    public static func writeRatings(_ rating: Int, for sets: [PhotoSet]) -> [String: Result<URL?, Error>] {
        var out: [String: Result<URL?, Error>] = [:]
        var existing: [(set: PhotoSet, file: URL)] = []
        for s in sets {
            if let target = try? ratingTarget(for: s), target.exists {
                existing.append((s, target.file))
            } else {
                out[s.id] = Result { try writeRating(rating, for: s) }
            }
        }
        guard !existing.isEmpty else { return out }
        let together = existing.count > 1 && (try? update(existing.map(\.file), rating: rating)) != nil
        // Einzeln, wenn auch nur eine Datei nicht ging: dann weiß man, welche
        for e in existing { out[e.set.id] = together ? .success(nil) : Result { try writeRating(rating, for: e.set) } }
        return out
    }

    /// Bestehende Sidecars: exiftool ändert nur das eine Feld, alle anderen Metadaten bleiben
    private static func update(_ files: [URL], rating: Int) throws {
        guard let exiftool = exiftoolPath else {
            throw ToolError(String(localized: "exiftool fehlt, ohne es lassen sich Bewertungen in vorhandenen XMP-Dateien nicht ändern. Installieren mit „brew install exiftool“ oder von exiftool.org (gesucht unter /usr/local/bin und /opt/homebrew/bin)."))
        }
        let r = Shell.run(exiftool, ["-m", "-q", "-overwrite_original", "-P", "-XMP-xmp:Rating=\(rating)"] + files.map(\.path))
        guard r.ok else { throw ToolError(String(localized: "Bewertung konnte nicht gespeichert werden: \(r.output)")) }
    }

    /// Sidecar, in die die Bewertung des Sets gehört
    private static func ratingTarget(for set: PhotoSet) throws -> (file: URL, exists: Bool) {
        guard FileManager.default.fileExists(atPath: set.primary.path) else {
            throw ToolError(String(localized: "\(set.displayName) existiert nicht mehr."))
        }
        let file = set.xmpSidecar ?? set.dir.appendingPathComponent(set.stem + ".xmp")
        guard FileManager.default.fileExists(atPath: file.path) else { return (file, false) }
        guard !belongsToOtherCase(file) else {
            throw ToolError(String(localized: "„\(set.displayName)“ lässt sich nicht bewerten: Im selben Ordner liegt ein Foto, das bis auf Groß- und Kleinschreibung gleich heißt. Bitte eines davon im Finder umbenennen."))
        }
        return (file, true)
    }

    /// Das Mac-Dateisystem hält `foo.xmp` und `FOO.xmp` für dieselbe Datei. Heißt sie auf der Platte anders, gehört sie
    /// zu einem anderen Foto (`foo.NEF` neben `FOO.jpg`) - dessen Bewertung darf man nicht überschreiben.
    private static func belongsToOtherCase(_ file: URL) -> Bool {
        guard let path = (try? file.resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath else { return false }
        let real = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let wanted = file.deletingPathExtension().lastPathComponent
        return real != wanted && real.lowercased() == wanted.lowercased()
    }

    /// Bewertung, wie sie jetzt auf der Platte steht (0 = nil) - vor dem Löschen, denn andere Fotoprogramme können sie
    /// seit dem Einlesen geändert haben. Gleiche Regeln wie beim Einlesen; nur in der Cloud liegende Dateien werden
    /// nicht geöffnet, dann gilt der bekannte Stand.
    public static func currentRating(of set: PhotoSet) -> Int? {
        let fm = FileManager.default
        let own = set.dir.appendingPathComponent(set.stem + ".xmp")
        // Eine Sidecar kann auch erst nach dem Einlesen dazugekommen sein
        let side = fm.fileExists(atPath: own.path) && !belongsToOtherCase(own) ? own
            : set.xmpSidecar.flatMap { fm.fileExists(atPath: $0.path) ? $0 : nil }
        let raw: Int?
        if let side {
            if CloudStorage.isPlaceholder(side) { return set.rating }
            raw = rating(xmpFile: side)
        } else {
            if set.images.contains(where: CloudStorage.isPlaceholder) { return set.rating }
            raw = set.isVideo ? nil : embeddedFields(image: set.primary).rating
        }
        return raw == 0 ? nil : raw
    }

    /// `currentRating` für viele Sets, parallel (auf dem NAS zählt die Wartezeit je Datei). Liest Dateien - im Hintergrund aufrufen.
    public static func currentRatings(of sets: [PhotoSet]) -> [String: Int?] {
        let lock = NSLock()
        var out: [String: Int?] = [:]
        DispatchQueue.concurrentPerform(iterations: sets.count) { i in
            let r = currentRating(of: sets[i])
            lock.lock(); out[sets[i].id] = .some(r); lock.unlock()
        }
        return out
    }

    static func minimalXMP(rating: Int) -> String {
        """
        <?xpacket begin='\u{FEFF}' id='W5M0MpCehiHzreSzNTczkc9d'?>
        <x:xmpmeta xmlns:x='adobe:ns:meta/'>
         <rdf:RDF xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#'>
          <rdf:Description rdf:about='' xmlns:xmp='http://ns.adobe.com/xap/1.0/'>
           <xmp:Rating>\(rating)</xmp:Rating>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end='w'?>

        """
    }
}

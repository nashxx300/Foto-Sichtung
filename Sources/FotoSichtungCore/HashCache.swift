import Foundation

/// Gedächtnis für die Suche nach Kopien: Prüfwerte je Datei, damit beim nächsten Öffnen nur Neues und Geändertes gelesen wird.
/// Ein Eintrag gilt nur, solange Größe, Datum, Änderungszeit und Dateinummer gleich sind. Nur für `findCopies`: Vor jeder
/// Massenaktion vergleicht die App weiter die ganzen Dateien. Unlesbar oder gelöscht = es wird einfach neu gelesen.
public final class HashCache: @unchecked Sendable {
    enum Part: Int, CaseIterable { case head, quick, middle }

    /// Größe, Datum, Änderungszeit, Dateinummer (je 8 Bytes)
    private struct Entry { var stamp: Data, day: UInt32, hashes: [Data?] }

    /// Erhöhen, wenn die Prüfwerte in `FileIdentity` anders berechnet werden
    private static let version = 1
    /// So lange bleibt ein nicht mehr gebrauchter Eintrag liegen (Platte war nicht angesteckt)
    private static let keepDays: UInt32 = 180

    private let file: URL
    private let pause: TimeInterval
    private let lock = NSLock(), saving = NSLock()
    private var entries: [String: Entry]?
    private var isDirty = false, saved = Date()

    /// `pause`: So oft wird während der Suche gesichert. Bricht sie ab, geht es beim nächsten Mal dort weiter.
    public init(_ file: URL, pause: TimeInterval = 20) {
        self.file = file
        self.pause = pause
    }

    /// Prüfwert aus dem Gedächtnis, sonst mit `read` gelesen und gemerkt; nil = nicht lesbar
    func value(_ part: Part, _ url: URL, _ read: (URL) throws -> String) -> String? {
        let path = url.path, today = Self.today
        guard let stamp = Self.stamp(path) else { return nil }
        lock.lock()
        load()
        if var e = entries?[path], e.stamp == stamp, let known = e.hashes[part.rawValue] {
            if e.day != today { e.day = today; entries?[path] = e; isDirty = true }
            lock.unlock()
            return Self.text(known)
        }
        lock.unlock()
        guard let hash = try? read(url) else { return nil }
        let short = Self.bytes(hash)
        // Während des Lesens oder eben erst geändert: Der Wert stimmt vielleicht schon nicht mehr
        if Self.stamp(path) == stamp, !Self.isFresh(path) {
            lock.lock()
            var e = entries?[path] ?? Entry(stamp: stamp, day: today, hashes: [nil, nil, nil])
            if e.stamp != stamp { e = Entry(stamp: stamp, day: today, hashes: [nil, nil, nil]) }
            e.hashes[part.rawValue] = short
            e.day = today
            entries?[path] = e
            isDirty = true
            let isDue = Date().timeIntervalSince(saved) > pause
            if isDue { saved = Date() }
            lock.unlock()
            if isDue { save() }
        }
        return Self.text(short)
    }

    /// Schreibt nur, wenn etwas dazukam
    public func save() {
        saving.lock(); defer { saving.unlock() }
        lock.lock()
        guard isDirty, let all = entries else { lock.unlock(); return }
        isDirty = false
        saved = Date()
        lock.unlock()
        let today = Self.today
        var plist: [String: Any] = ["version": Self.version]
        plist["dateien"] = all.filter { Int(today) < Int($0.value.day) + Int(Self.keepDays) }.mapValues { e -> Data in
            var d = e.stamp
            withUnsafeBytes(of: e.day.littleEndian) { d.append(contentsOf: $0) }
            for h in e.hashes { d.append(h == nil ? 0 : 1); d.append(h ?? Data(count: 16)) }
            return d
        }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: file, options: .atomic)
    }

    /// Nur mit `lock` aufrufen
    private func load() {
        guard entries == nil else { return }
        var out: [String: Entry] = [:]
        if let data = try? Data(contentsOf: file),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           plist["version"] as? Int == Self.version, let files = plist["dateien"] as? [String: Data] {
            out.reserveCapacity(files.count)
            for (path, d) in files where d.count == 32 + 4 + 3 * 17 {
                let b = [UInt8](d)
                let day = (0..<4).reduce(UInt32(0)) { $0 | UInt32(b[32 + $1]) << (8 * $1) }
                let hashes = (0..<3).map { i -> Data? in b[36 + 17 * i] == 1 ? Data(b[(37 + 17 * i)..<(53 + 17 * i)]) : nil }
                out[path] = Entry(stamp: Data(b[0..<32]), day: day, hashes: hashes)
            }
        }
        entries = out
    }

    private static var today: UInt32 { UInt32(max(Date().timeIntervalSince1970, 0) / 86_400) }

    private static func stamp(_ path: String) -> Data? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        var d = Data(capacity: 32)
        let values = [Int64(st.st_size), nanos(st.st_mtimespec), nanos(st.st_ctimespec), Int64(bitPattern: UInt64(st.st_ino))]
        for v in values { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        return d
    }

    private static func nanos(_ t: timespec) -> Int64 { Int64(t.tv_sec) &* 1_000_000_000 &+ Int64(t.tv_nsec) }

    /// Manche Laufwerke kennen nur ganze (oder jede zweite) Sekunden: Eine zweite Änderung gleich danach fiele nicht auf
    private static func isFresh(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return true }
        return abs(Date().timeIntervalSince1970 - Double(max(st.st_mtimespec.tv_sec, st.st_ctimespec.tv_sec))) < 4
    }

    /// Von den 32 Bytes genügen 16; "" (kleine Dateien ohne Mitte) bleibt unterscheidbar
    private static func bytes(_ hash: String) -> Data {
        var out = Data(capacity: 16), rest = Substring(hash)
        while out.count < 16, rest.count >= 2 { out.append(UInt8(rest.prefix(2), radix: 16) ?? 0); rest = rest.dropFirst(2) }
        return out.count == 16 ? out : Data(count: 16)
    }

    private static func text(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }
}

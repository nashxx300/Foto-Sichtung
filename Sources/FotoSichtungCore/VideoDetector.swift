import AVFoundation
import Foundation

/// Apple empfiehlt für diese Angaben die asynchrone Fassung `load(…)`. Hier wird bewusst gewartet: Der Aufruf läuft immer schon im
/// Hintergrund, mitten im parallelen Einlesen, und nur für Videos, die `quickTimeInfo` nicht selbst lesen kann (AVI, MKV …).
protocol SynchronousAsset {
    var duration: CMTime { get }
    func tracks(withMediaType mediaType: AVMediaType) -> [AVAssetTrack]
}
protocol SynchronousTrack {
    var naturalSize: CGSize { get }
    var preferredTransform: CGAffineTransform { get }
    var nominalFrameRate: Float { get }
    var formatDescriptions: [Any] { get }
}
extension AVURLAsset: SynchronousAsset {}
extension AVAssetTrack: SynchronousTrack {}

/// Erkennt Videoformate, liest Videolaufzeiten und identifiziert iPhone-Live-Photo-Clips
/// (kurze Begleitvideos, die die Kamera im Fotomodus aufnimmt).
public enum VideoDetector {

    public static let videoExtensions: Set<String> = [
        "mov", "mp4", "m4v", "avi", "mkv", "mpg", "mpeg", "webm"
    ]

    /// Prüft anhand der Dateiendung, ob es sich um ein Video handelt.
    public static func isVideo(_ ext: String) -> Bool {
        videoExtensions.contains(ext.lowercased())
    }

    /// Prüft anhand der URL, ob es sich um eine Videodatei handelt.
    public static func isVideoFile(_ url: URL) -> Bool {
        isVideo(url.pathExtension)
    }

    /// Prüft, ob ein Video ein iPhone-Fotomodus-Clip (Live-Photo / QuickTake) ist.
    /// Kriterien: QuickTime-Metadaten ('live-photo-info' / 'content.identifier') oder kurze Spieldauer (<= 3.5s).
    /// `duration`: schon bekannte Spieldauer (spart das zweite Öffnen per AVAsset).
    public static func isLivePhotoClip(_ url: URL, duration known: Double?? = nil) -> Bool {
        guard isVideoFile(url) else { return false }

        // 1. Schnelle Prüfung auf QuickTime Live-Photo-Metadaten im Dateiende (Atom 'moov')
        if let fh = try? FileHandle(forReadingFrom: url) {
            defer { try? fh.close() }
            let fileSize = (try? fh.seekToEnd()) ?? 0
            let readLen = min(fileSize, 120_000)
            // read(upToCount:) statt readData(ofLength:): Die alte Form bricht bei einem Lesefehler (NAS getrennt) die App ab
            if fileSize > 0, (try? fh.seek(toOffset: fileSize - readLen)) != nil,
               let tailData = try? fh.read(upToCount: Int(readLen)) {
                if tailData.range(of: Data("live-photo".utf8)) != nil
                    || tailData.range(of: Data("content.identifier".utf8)) != nil {
                    return true
                }
            }
        }

        // 2. AVAsset-Prüfung: Fotomodus-Videos sind typischerweise sehr kurz (<= 3.5 Sekunden)
        let seconds = known ?? duration(url)
        if let seconds, seconds <= 3.5 {
            return true
        }

        return false
    }

    /// Spieldauer und Fotomodus-Clip-Erkennung für den Scan. Liest QuickTime/MP4 direkt
    /// (`quickTimeInfo`) und greift nur für andere Formate (AVI, MKV …) auf AVFoundation zurück.
    public static func traits(_ url: URL) -> (duration: Double?, livePhotoClip: Bool) {
        if let qt = quickTimeInfo(url) {
            return (qt.duration, qt.liveTagged || (qt.duration.map { $0 <= 3.5 } ?? false))
        }
        let seconds = duration(url)
        return (seconds, isLivePhotoClip(url, duration: .some(seconds)))
    }

    /// Liest Spieldauer (`moov/mvhd`) und Live-Photo-Kennung direkt aus den Atomen einer
    /// QuickTime/MP4-Datei - wenige kleine Lesezugriffe. AVFoundation serialisiert Dateizugriffe
    /// prozessweit und liest viel mehr; auf dem NAS (SMB) dauerte das pro Video Sekunden.
    /// nil = kein lesbares QuickTime/MP4 (dann AVFoundation verwenden).
    static func quickTimeInfo(_ url: URL) -> (duration: Double?, liveTagged: Bool)? {
        guard let data = movieAtom(url) else { return nil }
        let live = data.range(of: Data("live-photo".utf8)) != nil || data.range(of: Data("content.identifier".utf8)) != nil
        return (movieDuration([UInt8](data)), live)
    }

    /// Angaben für die Info-Spalte
    struct Details: Equatable {
        var duration: Double?
        /// Wie angezeigt, also nach dem Drehen
        var width: Int, height: Int
        var frameRate: Float
        var codec: UInt32
        var audioTracks: Int
    }

    /// Wie `quickTimeInfo` direkt aus den Atomen; nil = nicht eindeutig lesbar, dann AVFoundation verwenden
    static func details(_ url: URL) -> Details? {
        guard let data = movieAtom(url) else { return nil }
        let b = [UInt8](data)
        var video: Details?, audio = 0
        for trak in atoms(b, 0..<b.count) where trak.type == "trak" {
            let parts = atoms(b, trak.body)
            guard let mdia = parts.first(where: { $0.type == "mdia" })?.body else { continue }
            let media = atoms(b, mdia)
            guard let hdlr = media.first(where: { $0.type == "hdlr" })?.body, hdlr.count >= 12 else { continue }
            let kind = b[(hdlr.lowerBound + 8)..<(hdlr.lowerBound + 12)]
            if kind.elementsEqual("soun".utf8) { audio += 1 }
            guard kind.elementsEqual("vide".utf8), video == nil else { continue }
            // Leere Atome nicht anfassen: Am Ende der Daten zeigt ihr Anfang schon hinter das letzte Byte
            guard let tkhd = parts.first(where: { $0.type == "tkhd" })?.body, !tkhd.isEmpty,
                  let mdhd = media.first(where: { $0.type == "mdhd" })?.body, !mdhd.isEmpty,
                  let minf = media.first(where: { $0.type == "minf" })?.body, let stbl = atoms(b, minf).first(where: { $0.type == "stbl" })?.body else { return nil }
            let table = atoms(b, stbl)
            guard let stsd = table.first(where: { $0.type == "stsd" })?.body, stsd.count >= 16,
                  let stts = table.first(where: { $0.type == "stts" })?.body, stts.count >= 8 else { return nil }

            // Version 1 hat 64-Bit-Zeiten, alles dahinter liegt 12 Bytes weiter hinten
            let matrix = tkhd.lowerBound + (b[tkhd.lowerBound] == 1 ? 52 : 40)
            guard matrix + 44 <= tkhd.upperBound else { return nil }
            func fixed(_ at: Int) -> Double { Double(Int32(bitPattern: UInt32(be(b, at, 4)))) / 65536 }
            let w = fixed(matrix + 36), h = fixed(matrix + 40)
            let shownW = abs(fixed(matrix) * w + fixed(matrix + 12) * h), shownH = abs(fixed(matrix + 4) * w + fixed(matrix + 16) * h)

            let long = b[mdhd.lowerBound] == 1
            guard mdhd.count >= (long ? 32 : 20) else { return nil }
            let scale = be(b, mdhd.lowerBound + (long ? 20 : 12), 4)
            let length = long ? be(b, mdhd.lowerBound + 24, 8) : be(b, mdhd.lowerBound + 16, 4)
            let entries = Int(be(b, stts.lowerBound + 4, 4))
            guard entries <= (stts.count - 8) / 8, scale > 0, length > 0 else { return nil }
            let frames = (0..<entries).reduce(0.0) { $0 + Double(be(b, stts.lowerBound + 8 + $1 * 8, 4)) }
            guard frames > 0, shownW >= 1, shownH >= 1 else { return nil }
            video = Details(duration: nil, width: Int(shownW.rounded()), height: Int(shownH.rounded()),
                            frameRate: Float(frames * Double(scale) / Double(length)), codec: UInt32(be(b, stsd.lowerBound + 12, 4)), audioTracks: 0)
        }
        video?.duration = movieDuration(b)
        video?.audioTracks = audio
        return video
    }

    private static func atoms(_ b: [UInt8], _ range: Range<Int>) -> [(type: String, body: Range<Int>)] {
        var out: [(String, Range<Int>)] = [], i = range.lowerBound
        while i + 8 <= range.upperBound {
            let length = Int(be(b, i, 4))
            guard length >= 8, i + length <= range.upperBound else { break }
            out.append((String(decoding: b[(i + 4)..<(i + 8)], as: UTF8.self), (i + 8)..<(i + length)))
            i += length
        }
        return out
    }

    /// Inhalt des Atoms `moov`: Metadaten und Indizes, nicht der Film
    private static func movieAtom(_ url: URL) -> Data? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        guard let size = try? fh.seekToEnd() else { return nil }
        var offset: UInt64 = 0
        while offset + 8 <= size {
            guard (try? fh.seek(toOffset: offset)) != nil,
                  let h = try? fh.read(upToCount: 16), h.count >= 8 else { return nil }
            let head = [UInt8](h)
            var length = UInt64(be(head, 0, 4))
            var headerSize: UInt64 = 8
            if length == 1 {
                guard head.count == 16 else { return nil }
                length = be(head, 8, 8)
                headerSize = 16
            } else if length == 0 {
                length = size - offset
            }
            // Nicht `offset + length`: Eine präparierte 64-Bit-Länge liefe dabei über und bräche die App ab
            guard length >= headerSize, length <= size - offset else { return nil }
            if head[4..<8].elementsEqual("moov".utf8) {
                // moov enthält nur Metadaten und Indizes (bei iPhone-Videos meist < 1 MB)
                guard length - headerSize <= 32_000_000,
                      (try? fh.seek(toOffset: offset + headerSize)) != nil,
                      let data = try? fh.read(upToCount: Int(length - headerSize)) else { return nil }
                return data
            }
            offset += length
        }
        return nil
    }

    /// Dauer aus dem `mvhd`-Kind von `moov` (Version 0: 32-Bit-Felder, Version 1: 64-Bit-Felder)
    private static func movieDuration(_ moov: [UInt8]) -> Double? {
        var i = 0
        while i + 8 <= moov.count {
            let length = Int(be(moov, i, 4))
            guard length >= 8, i + length <= moov.count else { return nil }
            if moov[(i + 4)..<(i + 8)].elementsEqual("mvhd".utf8) {
                let body = i + 8
                guard body + 32 <= moov.count else { return nil }
                let (scale, dur) = moov[body] == 1
                    ? (be(moov, body + 20, 4), be(moov, body + 24, 8))
                    : (be(moov, body + 12, 4), be(moov, body + 16, 4))
                guard scale > 0 else { return nil }
                let seconds = Double(dur) / Double(scale)
                return plausible(seconds)
            }
            i += length
        }
        return nil
    }

    /// Big-Endian-Zahl aus `count` Bytes ab `at`
    private static func be(_ b: [UInt8], _ at: Int, _ count: Int) -> UInt64 {
        b[at..<(at + count)].reduce(0) { $0 << 8 | UInt64($1) }
    }

    /// Ermittelt die Dauer des Videos in Sekunden (falls abspielbar).
    public static func duration(_ url: URL) -> Double? {
        guard isVideoFile(url) else { return nil }
        let asset = AVURLAsset(url: url)
        let seconds = CMTimeGetSeconds((asset as SynchronousAsset).duration)
        return plausible(seconds)
    }

    /// Beschädigte Dateien nennen auch negative oder Milliarden Jahre lange Spieldauern
    private static func plausible(_ seconds: Double) -> Double? { seconds.isFinite && seconds > 0 && seconds < 1e8 ? seconds : nil }

    /// Formatiert eine Dauer in Sekunden als String, z.B. "0:02" oder "1:15".
    public static func formatDuration(_ seconds: Double) -> String {
        guard let total = Int(whole: seconds.rounded()) else { return "-" }
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }
}

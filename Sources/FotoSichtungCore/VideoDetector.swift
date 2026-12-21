import AVFoundation
import Foundation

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
            if fileSize > 0 {
                _ = try? fh.seek(toOffset: fileSize - readLen)
                let tailData = fh.readData(ofLength: Int(readLen))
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
            guard length >= headerSize, offset + length <= size else { return nil }
            if head[4..<8].elementsEqual("moov".utf8) {
                // moov enthält nur Metadaten und Indizes (bei iPhone-Videos meist < 1 MB)
                guard length - headerSize <= 32_000_000,
                      (try? fh.seek(toOffset: offset + headerSize)) != nil,
                      let data = try? fh.read(upToCount: Int(length - headerSize)) else { return nil }
                let moov = [UInt8](data)
                let live = data.range(of: Data("live-photo".utf8)) != nil
                    || data.range(of: Data("content.identifier".utf8)) != nil
                return (movieDuration(moov), live)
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
                return seconds.isFinite && seconds > 0 ? seconds : nil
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
        let seconds = CMTimeGetSeconds(asset.duration)
        return seconds.isFinite && seconds > 0 ? seconds : nil
    }

    /// Formatiert eine Dauer in Sekunden als String, z.B. "0:02" oder "1:15".
    public static func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }
}

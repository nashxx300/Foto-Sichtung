import AppKit
import Foundation
import ImageIO
import Vision

/// Erkennt Screenshots und Motive (wie Snoopy/Peanuts) zuverlässig anhand von
/// Dateinamen, Metadaten und macOS-Vision-Texterkennung (OCR).
public enum ScreenshotDetector {

    private static let rawExtensions: Set<String> = [
        "nef", "nrw", "orf", "dng", "cr2", "cr3", "crw", "arw", "srf", "sr2", "raf",
        "rw2", "rwl", "pef", "srw", "3fr", "iiq", "erf", "mos", "x3f",
    ]

    private static let snoopyKeywords: [String] = [
        "snoopy", "snuppi", "woodstock", "peanuts", "charlie brown",
    ]

    /// Schnelle Prüfung: Handelt es sich bei der Bilddatei um einen Screenshot?
    /// `source`: schon geöffnetes Bild, spart auf dem NAS das zweite Öffnen
    public static func isScreenshot(_ url: URL, source: CGImageSource? = nil) -> Bool {
        let ext = url.pathExtension.lowercased()
        if rawExtensions.contains(ext) {
            return false
        }

        // Weiche Trennstriche (\u{00AD}) und Sonderzeichen für Namensprüfung bereinigen
        var name = url.lastPathComponent.lowercased()
        name = name.replacingOccurrences(of: "\u{00AD}", with: "")

        if name.hasPrefix("bildschirmfoto")
            || name.hasPrefix("screenshot")
            || name.hasPrefix("screen shot")
            || name.hasPrefix("screen_shot")
            || name.hasPrefix("screencapture")
            || name.contains("screenshot")
            || name.contains("bildschirmfoto") {
            return true
        }

        // iOS Screenshots (z.B. IMG_1234.PNG)
        if ext == "png" && (name.hasPrefix("img_") || name.hasPrefix("image_")) {
            return true
        }

        // Kennung, die macOS an eigene Bildschirmfotos hängt (Spotlight liest kMDItemIsScreenCapture
        // aus diesem erweiterten Attribut) - direkt gelesen, denn MDItem kostet auf dem NAS je Datei viel Zeit
        if getxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0) > 0 {
            return true
        }

        // Nur in der Cloud: die Metadaten zu lesen, würde die ganze Datei herunterladen
        if CloudStorage.isPlaceholder(url) { return false }

        // Bild-Metadaten (EXIF UserComment oder fehlende Hardware-Kameradaten)
        guard let src = source ?? CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else {
            return false
        }

        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let comment = exif[kCGImagePropertyExifUserComment] as? String,
           comment.localizedCaseInsensitiveContains("screenshot") {
            return true
        }

        // Fehlendes Kamera-EXIF allein ist kein Screenshot: Bei echten Daten (Downloads, Dokumente,
        // Bilder) waren das meist KI-Bilder, Vorlagen, Rechnungen und sogar Familienfotos als PNG.
        return false
    }

    /// Prüft, ob der Dateiname oder der Bildinhalt (per Apple Vision OCR) zu Snoopy gehört.
    public static func isSnoopy(_ url: URL) -> Bool {
        // 1. Prüfung des Dateinamens
        let name = url.lastPathComponent.lowercased()
        for kw in snoopyKeywords {
            if name.contains(kw) {
                return true
            }
        }

        // 2. Prüfung des Bildinhalts via Apple Vision OCR (Texterkennung)
        guard let img = NSImage(contentsOf: url),
              let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return false
        }

        var foundSnoopy = false
        let request = VNRecognizeTextRequest { req, _ in
            guard let observations = req.results as? [VNRecognizedTextObservation] else { return }
            for obs in observations {
                if let top = obs.topCandidates(1).first {
                    let str = top.string.lowercased()
                    for kw in snoopyKeywords {
                        if str.contains(kw) {
                            foundSnoopy = true
                            return
                        }
                    }
                }
            }
        }
        request.recognitionLevel = .fast
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        try? handler.perform([request])

        if foundSnoopy {
            return true
        }

        // 3. Fallback: Visuelle Bildklassifikation (Illustration/Comic + Hund)
        let classReq = VNClassifyImageRequest()
        try? handler.perform([classReq])
        if let results = classReq.results {
            var isArt = false
            var isDog = false
            for obs in results.prefix(15) {
                let id = obs.identifier.lowercased()
                if id.contains("art") || id.contains("illustration") || id.contains("comic") || id.contains("cartoon") {
                    isArt = true
                }
                if id.contains("dog") || id.contains("canine") || id.contains("dalmatian") || id.contains("hound") {
                    isDog = true
                }
            }
            if isArt && isDog {
                return true
            }
        }

        return false
    }
}

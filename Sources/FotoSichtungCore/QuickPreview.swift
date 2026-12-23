import Foundation
import ImageIO

/// Kleine Bilder ohne den Vorschaudienst von macOS: Der bedient alle Programme gemeinsam und liefert gar nichts mehr, solange er
/// auf einer langsamen Platte an großen TIFs liest.
public enum QuickPreview {
    /// Aus RAWs nur die eingebettete Vorschau, JPG und HEIC ganz. Alles andere bleibt beim Vorschaudienst.
    public static func isPossible(_ ext: String) -> Bool {
        FileKinds.isRaw(ext) || ["jpg", "jpeg", "heic", "heif"].contains(ext.lowercased())
    }

    /// nil = nichts Passendes in der Datei (etwa Panorama-DNGs mit winziger Vorschau), nicht lesbar oder nur in der Cloud
    public static func image(_ url: URL, edge: Int) async -> CGImage? {
        await withCheckedContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async { c.resume(returning: autoreleasepool { read(url, edge: edge) }) }
        }
    }

    private static func read(_ url: URL, edge: Int) -> CGImage? {
        guard !CloudStorage.isPlaceholder(url),
              let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        if FileKinds.isRaw(url.pathExtension) { return PreviewStore.embedded(src, isRaw: true, edge: edge).0 }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: edge,
        ] as CFDictionary)
    }
}

import AppKit
import FotoSichtungCore
import ImageIO
import QuickLookThumbnailing
import SwiftUI

/// Vorschaubilder über QuickLook - nutzt bei RAWs die eingebettete Vorschau, deshalb schnell.
final class Thumbnails: @unchecked Sendable {
    static let shared = Thumbnails()
    static let gridSize: CGFloat = 400
    /// „Nebeneinander“: Bild so breit wie die halbe Ansicht, auf Retina also gut 1000 Pixel
    static let pairSize: CGFloat = 1100
    static let loupeSize: CGFloat = 2400
    /// Alle verwendeten Größen - `forget` muss jede kennen
    private static let sizes = [gridSize, pairSize, loupeSize]

    /// Längste Kante der hochaufgelösten Bilder für den Zoom in der Vergleichsansicht
    static let hiResSize = 6000

    private let cache = NSCache<NSString, NSImage>()
    /// Hochaufgelöste, voll dekodierte Bilder (bis ~100 MB je Bild) - Kosten = Bytes
    private let hiResCache = NSCache<NSString, NSImage>()

    /// Auf diesem Mac gespeicherte Vorschaubilder des geöffneten Ordners (`Library+Offline`): Dateipfad -> Schlüssel
    typealias Saved = (store: PreviewStore, keys: [String: PreviewStore.Key])
    private let savedLock = NSLock()
    private var saved: Saved?

    func useSaved(_ new: Saved?) { savedLock.withLock { saved = new } }

    /// Bis zu dieser Größe reicht das gespeicherte Bild
    private var savedEdge: Int { savedLock.withLock { saved?.store.edge } ?? PreviewStore.large }

    /// Gespeichertes Bild, ohne das Original zu öffnen. Für die Großansicht (`loupeSize`) etwas kleiner als verlangt.
    func savedImage(for url: URL, size: CGFloat) async -> NSImage? {
        guard let s = savedLock.withLock({ saved }), let key = s.keys[url.path] else { return nil }
        guard let cg = await Task.detached(priority: .userInitiated, operation: { s.store.image(key, edge: Int(size)) }).value else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// Gespeicherte Angaben für die Info-Spalte; die Sterne darin können überholt sein
    func savedInfo(for url: URL) async -> MediaMetadata? {
        guard let s = savedLock.withLock({ saved }), let key = s.keys[url.path] else { return nil }
        return await Task.detached(priority: .userInitiated) { s.store.info(key) }.value
    }

    init() {
        cache.countLimit = 4000
        // Große Vorschauen belegen je rund 15 MB - ohne Grenze füllt langes Blättern den Speicher
        cache.totalCostLimit = 900_000_000
        hiResCache.totalCostLimit = 1_200_000_000
    }

    func cachedHiRes(for url: URL) -> NSImage? { hiResCache.object(forKey: url.path as NSString) }

    /// Dekodiert das Bild selbst (bei RAWs die Rohdaten, nicht die eingebettete Vorschau) mit
    /// angewandter Ausrichtung, längste Kante höchstens `hiResSize`. Läuft im Hintergrund.
    func hiRes(for url: URL) async -> NSImage? {
        if let img = cachedHiRes(for: url) { return img }
        let cg = await Task.detached(priority: .utility) { () -> CGImage? in
            guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
            else { return nil }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: Thumbnails.hiResSize,
            ]
            return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
        }.value
        guard let cg else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        hiResCache.setObject(img, forKey: url.path as NSString, cost: cg.bytesPerRow * cg.height)
        return img
    }

    /// Datei wurde ersetzt: Vorschaubilder verwerfen, sichtbare Ansichten laden neu
    @MainActor func forget(_ url: URL) {
        for size in Self.sizes { cache.removeObject(forKey: "\(url.path)#\(Int(size))" as NSString) }
        hiResCache.removeObject(forKey: url.path as NSString)
        ImageChanges.shared.counts[url.path, default: 0] += 1
    }

    func cached(for url: URL, size: CGFloat) -> NSImage? {
        cache.object(forKey: "\(url.path)#\(Int(size))" as NSString)
    }

    func image(for url: URL, size: CGFloat) async -> NSImage? {
        let key = "\(url.path)#\(Int(size))" as NSString
        if let img = cache.object(forKey: key) { return img }
        if Int(size) <= savedEdge, let img = await savedImage(for: url, size: size) {
            cache.setObject(img, forKey: key, cost: Int(img.size.width * img.size.height * 4))
            return img
        }
        guard !Task.isCancelled else { return nil }
        // Kleine Bilder fürs Raster der Reihe nach und wo möglich selbst gelesen, damit große Dateien die anderen nicht aufhalten.
        // Größere will der Nutzer gerade genau ansehen: gleich los.
        let inGrid = size <= Self.gridSize
        if inGrid, QuickPreview.isPossible(url.pathExtension) {
            let cost = Self.cost(url, embedded: FileKinds.isRaw(url.pathExtension))
            guard await queue.enter(cost) else { return nil }
            let cg = await QuickPreview.image(url, edge: Int(size))
            await queue.leave(cost)
            if let cg {
                let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                cache.setObject(img, forKey: key, cost: cg.bytesPerRow * cg.height)
                return img
            }
        }
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: size, height: size), scale: 1, representationTypes: .thumbnail)
        let cost = inGrid ? Self.cost(url) : nil
        if let cost {
            guard await queue.enter(cost) else { return nil }
        }
        // QuickLook merkt von selbst nicht, dass weitergescrollt wurde: Ohne Abbruch wartet das sichtbare Bild hinter allen alten
        let rep = await withTaskCancellationHandler {
            try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
        } onCancel: {
            QLThumbnailGenerator.shared.cancel(request)
        }
        if let cost { await queue.leave(cost) }
        if let rep {
            let img = rep.nsImage
            cache.setObject(img, forKey: key, cost: Int(img.size.width * img.size.height * 4))
            return img
        }
        // macOS liefert für manche DNGs keine Vorschau (z.B. manche Panoramen): dann selbst dekodieren
        guard !Task.isCancelled, let cg = await fallback.decode(url, size: Int(size)) else {
            // Original nicht erreichbar: lieber die kleinere gespeicherte Fassung als nichts
            return Task.isCancelled ? nil : await savedImage(for: url, size: size)
        }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(img, forKey: key, cost: cg.bytesPerRow * cg.height)
        return img
    }

    private let queue = SmallFirst()

    private static func cost(_ url: URL, embedded: Bool = false) -> Int64 {
        var st = stat()
        return SmallFirst.cost(ext: url.pathExtension, size: stat(url.path, &st) == 0 ? Int64(st.st_size) : 0, embedded: embedded)
    }

    private let fallback = FallbackDecoder()

    /// Immer nur ein Foto zugleich: Ein Panorama mit 1 GB braucht dabei kurz bis zu 3 GB Speicher
    private actor FallbackDecoder {
        func decode(_ url: URL, size: Int) -> CGImage? {
            // Inzwischen weitergescrollt, oder nur in der Cloud (Lesen würde die Datei herunterladen)
            guard !Task.isCancelled, !CloudStorage.isPlaceholder(url) else { return nil }
            return autoreleasepool {
                guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(src, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: size,
                ] as CFDictionary)
            }
        }
    }
}

/// Wie oft eine Datei seit dem Start ersetzt wurde - damit schon sichtbare Vorschaubilder neu laden
@MainActor @Observable
final class ImageChanges {
    static let shared = ImageChanges()
    var counts: [String: Int] = [:]
}

struct ThumbnailView: View {
    let url: URL
    /// Zuerst die (meist schon gecachte) kleine Vorschau zeigen, dann die große nachladen
    var size: CGFloat = Thumbnails.gridSize
    @State private var image: NSImage?
    @State private var failed = false

    private struct Version: Equatable { let url: URL, count: Int }

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
            } else if failed {
                NoPreview()
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: Version(url: url, count: ImageChanges.shared.counts[url.path] ?? 0)) {
            failed = false
            image = Thumbnails.shared.cached(for: url, size: size) ?? Thumbnails.shared.cached(for: url, size: Thumbnails.gridSize)
            if size != Thumbnails.gridSize, image == nil {
                let small = await Thumbnails.shared.image(for: url, size: Thumbnails.gridSize)
                // Abgebrochen: Hier kann schon das nächste Foto stehen
                guard !Task.isCancelled else { return }
                image = small
            }
            if Int(size) > PreviewStore.large, Thumbnails.shared.cached(for: url, size: size) == nil,
               let good = await Thumbnails.shared.savedImage(for: url, size: size), !Task.isCancelled { image = good }
            let big = await Thumbnails.shared.image(for: url, size: size)
            guard !Task.isCancelled else { return }
            if let big { image = big }
            failed = image == nil
        }
    }
}

/// Statt eines endlosen Rädchens, wenn es kein Vorschaubild gibt
struct NoPreview: View {
    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: "photo").font(.title2)
            Text("Keine Vorschau").font(.caption)
        }
        .foregroundStyle(.secondary)
    }
}

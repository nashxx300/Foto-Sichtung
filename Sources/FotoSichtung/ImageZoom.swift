import AppKit
import FotoSichtungCore
import SwiftUI

/// Gemeinsamer Zoom für Großansicht, Kopienvergleich und Qualitätsvergleich
@MainActor @Observable
final class ImageZoom {
    private(set) var state = ZoomState()
    /// Bildgröße in Pixeln (für „100 %“), nil = noch unbekannt
    var pixelSize: CGSize?
    /// Fläche und eingepasstes Bild, gemeldet von der maßgeblichen `ZoomableImage`
    var areaSize = CGSize(width: 1, height: 1)
    var fittedSize = CGSize(width: 1, height: 1)
    /// Bild unter dem Mauszeiger (für Infos zum Foto)
    var hoveredImage: URL?
    /// Wo die Bilder im Fenster liegen. Das Mausrad zoomt nur dort - auch ohne dass die Maus vorher bewegt wurde,
    /// z.B. nach dem Weiterblättern
    @ObservationIgnored var frames: [URL: CGRect] = [:]
    @ObservationIgnored var gestureStartScale: CGFloat?
    @ObservationIgnored var gestureStartCenter: CGPoint?

    init(pixelSize: CGSize? = nil) { self.pixelSize = pixelSize }

    var scale: CGFloat { state.scale }
    var center: CGPoint { state.center }
    var isZoomed: Bool { scale > 1.001 }
    var maxScale: CGFloat { max(8, scaleFor100Percent * 2) }

    /// Maßstab, bei dem ein Bildpixel einem Bildschirmpixel entspricht
    var scaleFor100Percent: CGFloat {
        guard let p = pixelSize, p.width > 0, p.height > 0 else { return 4 }
        let fit = min(areaSize.width / p.width, areaSize.height / p.height)
        return max(1, 1 / (fit * (NSScreen.main?.backingScaleFactor ?? 2)))
    }

    /// „Eingepasst“ oder die Zoomstufe bezogen auf die Bildpixel
    var label: String {
        guard isZoomed else { return String(localized: "Eingepasst") }
        guard pixelSize != nil else { return String(localized: "\(Double(scale).formatted(.number.precision(.fractionLength(1))))-fach") }
        return "\(Int((scale / scaleFor100Percent * 100).rounded())) %"
    }

    func setScale(_ s: CGFloat, at anchor: CGSize = .zero) {
        state.setScale(s, max: maxScale, anchor: anchor, fitted: fittedSize, area: areaSize)
    }

    func zoom(by factor: CGFloat, at anchor: CGSize = .zero) { setScale(scale * factor, at: anchor) }
    func fit() { state = ZoomState() }

    /// Anderes Bild: wieder ganz zeigen
    func reset() {
        state = ZoomState()
        pixelSize = nil
        gestureStartScale = nil
        gestureStartCenter = nil
    }

    func pan(from start: CGPoint, by delta: CGSize) {
        state.pan(from: start, by: delta, fitted: fittedSize, area: areaSize)
    }

    /// Mausrad zoomt, Trackpad/Magic Mouse verschiebt (nur gezoomt, mit ⌘ zoomt es). false = Maus ist über keinem Bild
    func handleScroll(_ event: NSEvent) -> Bool {
        guard let content = event.window?.contentView else { return false }
        var p = content.convert(event.locationInWindow, from: nil)
        if !content.isFlipped { p.y = content.bounds.height - p.y }
        guard let frame = frames.values.first(where: { $0.contains(p) }) else { return false }
        if event.hasPreciseScrollingDeltas && !event.modifierFlags.contains(.command) {
            pan(from: center, by: CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY))
        } else {
            let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 50 : event.scrollingDeltaY
            zoom(by: pow(1.15, dy), at: CGSize(width: p.x - frame.midX, height: p.y - frame.midY))
        }
        return true
    }
}

extension View {
    /// Mausrad und Trackpad an den Zoom weitergeben, solange die Ansicht zu sehen ist
    func scrollZoom(_ zoom: ImageZoom?) -> some View { modifier(ScrollZoom(zoom: zoom)) }
}

private struct ScrollZoom: ViewModifier {
    let zoom: ImageZoom?
    @State private var monitor: Any?
    @State private var target = Target()

    /// Der Monitor lebt länger als ein Ansichtswert, deshalb über eine Referenz
    @MainActor private final class Target { weak var zoom: ImageZoom? }

    func body(content: Content) -> some View {
        content
            .onChange(of: zoom.map(ObjectIdentifier.init), initial: true) { target.zoom = zoom }
            .onAppear {
                guard monitor == nil else { return }
                let target = target
                monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                    // Liegt ein Dialog darüber (z.B. Info), gehört das Scrollen ihm
                    guard event.window?.isSheet != true, event.window?.attachedSheet == nil else { return event }
                    return target.zoom?.handleScroll(event) == true ? nil : event
                }
            }
            .onDisappear {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
            }
    }
}

/// Bild mit gemeinsamem Zoom. Zeigt zuerst die QuickLook-Vorschau, lädt dann das hochaufgelöste Bild für scharfes
/// Vergrößern nach.
struct ZoomableImage: View {
    let url: URL
    let zoom: ImageZoom
    /// Bei mehreren Bildern meldet nur eines die Größe der Bildfläche (für „100 %“ und Verschieben)
    var reportsArea = true
    /// Volle Auflösung erst beim Hineinzoomen laden - beim Durchblättern wäre das für jedes Foto zu viel
    var fullResolutionOnlyWhenZoomed = false
    /// Doppelklick; nil = zwischen eingepasst und 100 % wechseln
    var onDoubleClick: (() -> Void)?
    @Environment(Library.self) private var lib
    @State private var image: NSImage?
    @State private var loadingHiRes = false
    @State private var onlyInCloud = false
    @State private var failed = false

    private struct Source: Equatable { let url: URL, count: Int, full: Bool }
    private struct Layout: Equatable { let area: CGSize, fitted: CGSize }

    private var wantsFull: Bool { !fullResolutionOnlyWhenZoomed || zoom.isZoomed }

    var body: some View {
        GeometryReader { geo in
            let area = geo.size
            let fitted = fittedSize(in: area)
            ZStack {
                Color.black.opacity(0.85)
                if let image {
                    let shown = CGSize(width: fitted.width * zoom.scale, height: fitted.height * zoom.scale)
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: shown.width, height: shown.height)
                        .offset(x: (0.5 - zoom.center.x) * shown.width, y: (0.5 - zoom.center.y) * shown.height)
                        .frame(width: area.width, height: area.height)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture()
                                .onChanged { v in
                                    // Eingepasst gibt es nichts zu verschieben: das Foto in ein anderes Programm ziehen
                                    guard zoom.isZoomed || zoom.gestureStartCenter != nil else { return DragOut.shared.begin([url]) }
                                    if zoom.gestureStartCenter == nil { zoom.gestureStartCenter = zoom.center }
                                    zoom.pan(from: zoom.gestureStartCenter ?? zoom.center, by: v.translation)
                                }
                                .onEnded { _ in zoom.gestureStartCenter = nil })
                        .simultaneousGesture(
                            MagnifyGesture()
                                .onChanged { v in
                                    if zoom.gestureStartScale == nil { zoom.gestureStartScale = zoom.scale }
                                    zoom.setScale((zoom.gestureStartScale ?? 1) * v.magnification, at: offset(v.startLocation, in: area))
                                }
                                .onEnded { _ in zoom.gestureStartScale = nil })
                        .onTapGesture(count: 2) {
                            if let onDoubleClick { onDoubleClick() }
                            else if zoom.isZoomed { zoom.fit() } else { zoom.setScale(zoom.scaleFor100Percent) }
                        }
                } else if failed {
                    NoPreview().foregroundStyle(.white)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: area.width, height: area.height)
            .clipped()
            .overlay(alignment: .bottomTrailing) {
                if loadingHiRes {
                    ProgressView().controlSize(.mini).padding(6).help("Lade volle Auflösung …")
                } else if lib.isOffline && zoom.isZoomed {
                    TagCapsule(text: String(localized: "Vorschau – volle Schärfe nur mit Laufwerk"), systemImage: "externaldrive", tint: .orange, filled: true).padding(6)
                } else if onlyInCloud && zoom.isZoomed {
                    TagCapsule(text: String(localized: "Vorschau – Foto liegt nur in der Cloud"), systemImage: "icloud", tint: .orange, filled: true).padding(6)
                }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active:
                    if zoom.hoveredImage != url { zoom.hoveredImage = url }
                case .ended:
                    if zoom.hoveredImage == url { zoom.hoveredImage = nil }
                }
            }
            .onChange(of: Layout(area: area, fitted: fitted), initial: true) { _, l in
                guard reportsArea else { return }
                zoom.areaSize = l.area
                zoom.fittedSize = l.fitted
            }
            .onChange(of: geo.frame(in: .global), initial: true) { _, f in zoom.frames[url] = f }
            .onDisappear { zoom.frames[url] = nil }
        }
        .task(id: Source(url: url, count: ImageChanges.shared.counts[url.path] ?? 0, full: wantsFull)) { await load() }
    }

    private func load() async {
        let thumbs = Thumbnails.shared
        failed = false
        if let big = thumbs.cachedHiRes(for: url) { image = big; return }
        let preview = thumbs.cached(for: url, size: Thumbnails.loupeSize)
        image = preview ?? thumbs.cached(for: url, size: Thumbnails.gridSize)
        if fullResolutionOnlyWhenZoomed {
            if image == nil {
                let small = await thumbs.image(for: url, size: Thumbnails.gridSize)
                guard !Task.isCancelled else { return }
                image = small
            }
            if preview == nil, let good = await thumbs.savedImage(for: url, size: Thumbnails.loupeSize), !Task.isCancelled { image = good }
            if preview == nil, let better = await thumbs.image(for: url, size: Thumbnails.loupeSize), !Task.isCancelled { image = better }
        } else if image == nil {
            let good = await thumbs.image(for: url, size: Thumbnails.loupeSize)
            guard !Task.isCancelled else { return }
            image = good
        }
        if !Task.isCancelled { failed = image == nil }
        guard wantsFull, !lib.isOffline, !Task.isCancelled else { return }
        if fullResolutionOnlyWhenZoomed {
            // Nur in der Cloud: die Vorschau genügt, sonst lädt macOS das Foto herunter und belegt Platz
            let url = url
            onlyInCloud = await Task.detached { CloudStorage.isPlaceholder(url) }.value
            guard !onlyInCloud, !Task.isCancelled else { return }
        }
        loadingHiRes = true
        defer { loadingHiRes = false }
        if let big = await thumbs.hiRes(for: url), !Task.isCancelled { image = big }
    }

    private func fittedSize(in area: CGSize) -> CGSize {
        guard let image else { return area }
        let w = max(image.size.width, 1), h = max(image.size.height, 1)
        let fit = min(area.width / w, area.height / h)
        return CGSize(width: w * fit, height: h * fit)
    }

    private func offset(_ p: CGPoint, in area: CGSize) -> CGSize { CGSize(width: p.x - area.width / 2, height: p.y - area.height / 2) }
}

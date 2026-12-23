import FotoSichtungCore
import SwiftUI

/// Großansicht: ein Foto oder Video, Pfeile zum Blättern, Zoom und die Entscheidung darunter
struct LoupeView: View {
    @Environment(Library.self) private var lib

    var body: some View {
        ZStack {
            Color.black
            if let s = lib.cursorSet {
                VStack(spacing: Theme.s3) {
                    stage(s)
                        .id(s.id)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .overlay(alignment: .leading) { arrow(-1) }
                        .overlay(alignment: .trailing) { arrow(1) }
                    LoupeControls(set: s, showsZoom: video(s) == nil)
                }
                .padding(Theme.s4)
            }
        }
        .environment(\.colorScheme, .dark)
        .scrollZoom(lib.loupeZoom)
        .onChange(of: lib.cursor, initial: true) { lib.loupeZoom.reset() }
        .onDisappear {
            lib.loupeZoom.reset()
            lib.loupeZoom.hoveredImage = nil
        }
        .task(id: lib.cursor) { await readPixelSize() }
    }

    private func video(_ s: PhotoSet) -> URL? { s.isVideo ? s.primary : (lib.playing ? s.companionVideo : nil) }

    @ViewBuilder
    private func stage(_ s: PhotoSet) -> some View {
        @Bindable var lib = lib
        if let video = video(s) {
            VideoStage(url: video, poster: s.primary, playing: $lib.playing)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { lib.loupeOpen = false }
                .onAppear { lib.loupeZoom.fit(); lib.loupeZoom.hoveredImage = nil }
        } else {
            ZoomableImage(url: s.primary, zoom: lib.loupeZoom, fullResolutionOnlyWhenZoomed: true) {
                if lib.loupeZoom.isZoomed { lib.loupeZoom.fit() } else { lib.loupeOpen = false }
            }
        }
    }

    @ViewBuilder
    private func arrow(_ delta: Int) -> some View {
        if lib.canMove(delta) {
            Button { lib.move(delta) } label: {
                Image(systemName: delta < 0 ? "chevron.left" : "chevron.right")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(.black.opacity(0.5)))
                    .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 1))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, Theme.s2)
            .help(delta < 0 ? "Voriges Foto (←)" : "Nächstes Foto (→)")
            .accessibilityLabel(delta < 0 ? "Voriges Foto" : "Nächstes Foto")
        }
    }

    /// Bildgröße für „100 %“ - erst wenn man kurz stehen bleibt, und nie für Fotos, die nur in der Cloud liegen
    private func readPixelSize() async {
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled, let s = lib.cursorSet, !s.isVideo else { return }
        let url = s.primary
        if lib.isOffline {
            guard let saved = await Thumbnails.shared.savedInfo(for: url), !Task.isCancelled,
                  let w = saved.pixelWidth, let h = saved.pixelHeight else { return }
            lib.loupeZoom.pixelSize = CGSize(width: w, height: h)
            return
        }
        let info = await Task.detached(priority: .utility) { CloudStorage.isPlaceholder(url) ? ImageInfo() : ImageInfo.read(url) }.value
        guard !Task.isCancelled, let w = info.width, let h = info.height else { return }
        lib.loupeZoom.pixelSize = CGSize(width: w, height: h)
    }
}

private struct LoupeControls: View {
    @Environment(Library.self) private var lib
    @AppStorage(DisplayPrefs.pathBar) private var showPathBar = false
    @AppStorage(DisplayPrefs.fileTypes) private var showFileTypes = false
    let set: PhotoSet
    let showsZoom: Bool

    var body: some View {
        VStack(spacing: Theme.s2) {
            HStack(spacing: Theme.s3) {
                name
                Spacer(minLength: Theme.s2)
                if showsZoom { ZoomControls(zoom: lib.loupeZoom) }
                videoButton
                Button("Schließen") { lib.loupeOpen = false }
                    .help("Zurück zu den Fotos (Leertaste oder Esc)")
            }
            .controlSize(.small)
            HStack(spacing: Theme.s3) {
                StarsView(rating: set.rating) { n in lib.rate(n) }.font(.title3)
                if set.rating == 1 {
                    TagCapsule(text: String(localized: "Aussortiert"), systemImage: "trash", tint: Theme.reject, filled: true)
                }
                if let p = lib.proposals[set.id] {
                    ProposalBadge(proposal: p)
                    Text(p.original.map { String(localized: "Original: \(URL(filePlain: $0).lastPathComponent)") } ?? p.reason)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .help("\(p.why), \(p.foundBy)")
                    if p.stars != 1 {
                        Button(p.acceptTitle) { lib.acceptProposals() }.controlSize(.small)
                    }
                }
                Spacer(minLength: Theme.s2)
                HStack(spacing: Theme.s2) {
                    ShareButton(count: 1)
                    DecisionButtons(targets: lib.actionTargets, ownsShortcuts: false)
                }
                    .fixedSize()
            }
        }
        .padding(.horizontal, Theme.s4)
        .padding(.vertical, Theme.s3)
        .frame(maxWidth: 1100)
        .hudStyle()
    }

    private var name: some View {
        HStack(spacing: Theme.s2) {
            Text(set.displayName).font(.headline).lineLimit(1).truncationMode(.middle)
                .help(set.primary.path)
            if showFileTypes { TagCapsule(text: set.typeLabel, tint: Theme.typeColor(set.typeLabel), filled: true) }
            GreenMark(color: set.color)
            Text([lib.cursorPosition, formatBytes(set.totalSize)].compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).fixedSize()
                .help(sizeHelp(set))
            HStack(spacing: Theme.s2) {
                if showPathBar { icon("doc.on.doc", String(localized: "Pfad in die Zwischenablage kopieren")) { lib.copyPath(for: set) } }
                icon("folder", String(localized: "Im Finder zeigen")) { lib.withFiles { NSWorkspace.shared.activateFileViewerSelecting([set.primary]) } }
                icon("info.circle", String(localized: "Informationen zum Foto (\(Shortcuts.label(.infoMenu)))")) { lib.inspect(set) }
            }
            .fixedSize()
        }
    }

    private func icon(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 18, height: 18).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .help(help)
            .accessibilityLabel(help)
    }

    @ViewBuilder
    private var videoButton: some View {
        if let video = set.isVideo ? set.primary : set.companionVideo {
            if let d = set.videoDuration {
                Text(VideoDetector.formatDuration(d)).font(.caption.bold()).foregroundStyle(.secondary).monospacedDigit()
            }
            Button { lib.playing.toggle() } label: {
                Label(lib.playing ? "Anhalten" : set.isLivePhoto ? "Live-Clip" : "Abspielen",
                      systemImage: lib.playing ? "stop.fill" : set.isLivePhoto ? "livephoto.play" : "play.fill")
            }
            .help(lib.playing ? "Anhalten (\(Shortcuts.label(.play))): \(video.lastPathComponent)" : "Abspielen (\(Shortcuts.label(.play))): \(video.lastPathComponent)")
        }
    }
}

/// − Eingepasst + : Klick auf die Mitte zeigt wieder das ganze Bild
private struct ZoomControls: View {
    let zoom: ImageZoom

    var body: some View {
        HStack(spacing: Theme.s1) {
            Button { zoom.zoom(by: 1 / 1.25) } label: { Image(systemName: "minus.magnifyingglass") }
                .disabled(!zoom.isZoomed)
                .help("Verkleinern (−)")
                .accessibilityLabel("Verkleinern")
            Button { zoom.isZoomed ? zoom.fit() : zoom.setScale(zoom.scaleFor100Percent) } label: {
                Text(zoom.label).monospacedDigit().frame(width: 70)
            }
            .help(zoom.isZoomed ? "Wieder das ganze Bild zeigen" : "Auf 100 % vergrößern")
            Button { zoom.zoom(by: 1.25) } label: { Image(systemName: "plus.magnifyingglass") }
                .help("Vergrößern (+). Geht auch mit zwei Fingern oder dem Mausrad.")
                .accessibilityLabel("Vergrößern")
        }
        .fixedSize()
    }
}

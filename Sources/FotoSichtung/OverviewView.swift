import AppKit
import AVKit
import FotoSichtungCore
import SwiftUI

/// Startseite eines Ordners: was belegt den Platz, und wo fange ich an?
struct OverviewView: View {
    @Environment(Library.self) private var lib
    @State private var disk: DiskSpace?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.s5) {
                if lib.isScanning && lib.sets.isEmpty {
                    LoadProgressPage()
                } else {
                    content(lib.overview)
                }
            }
            .padding(Theme.s5)
            .frame(maxWidth: 1100)
            .frame(maxWidth: .infinity)
        }
        // Nach dem Löschen und bei jedem Ordnerwechsel neu messen; beim Zurückkommen (Papierkorb geleert) auch
        .task(id: "\(lib.root?.path ?? "")#\(lib.deleteCounter)") { await measure() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await measure() } }
    }

    private func measure() async {
        guard let root = lib.root else { return }
        disk = await Task.detached { DiskSpace(of: URL(fileURLWithPath: root.path)) }.value
    }

    @ViewBuilder private func content(_ o: SpaceOverview) -> some View {
        HStack(alignment: .top, spacing: Theme.s5) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Platz schaffen").font(.largeTitle.bold())
                Text("„\(lib.root?.lastPathComponent ?? "")“: \(lib.folderCountText) · \(formatBytes(o.total.bytes))")
                    .font(.title3).foregroundStyle(.secondary)
                if let text = lib.excludedText { Label(text, systemImage: "folder.badge.minus").font(.callout).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            if let disk, !lib.isOffline { DiskBar(disk: disk).frame(width: 300) }
        }

        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: Theme.s4)], spacing: Theme.s4) {
            SpaceTile(title: String(localized: "Große Videos"), systemImage: "video.fill", tint: Theme.video, total: o.largeVideos, unit: (String(localized: "1 Video"), { String(localized: "\($0) Videos") }),
                      detail: String(localized: "Ab \(Int(SpaceOverview.largeVideoMB)) MB. Meist bringt das Löschen hier am meisten."),
                      empty: String(localized: "Keine Videos ab \(Int(SpaceOverview.largeVideoMB)) MB."), button: String(localized: "Ansehen")) { lib.show(.largeVideos) }
            SpaceTile(title: String(localized: "Doppelte Fotos"), systemImage: "doc.on.doc.fill", tint: Theme.proposal, total: o.copies, unit: (String(localized: "1 Kopie"), { String(localized: "\($0) Kopien") }),
                      detail: String(localized: "Fotos und Videos, die es mehrfach gibt. Das Original bleibt."),
                      empty: lib.renamedSearch == .finished ? String(localized: "Keine Kopien gefunden.") : String(localized: "Keine Kopien mit ähnlichem Namen gefunden."),
                      button: String(localized: "Prüfen"), progress: renamedProgress) { lib.show(.copies) }
            if !lib.rootIsGreenSelection {
                seriesTile
                qualityTile
            }
            screenshotTile(o)
            workFileTile
            orphanTile
            SpaceTile(title: String(localized: "Aussortiert"), systemImage: "trash.fill", tint: Theme.reject, total: o.rejected, unit: (String(localized: "1 Foto oder Video"), { String(localized: "\($0) Fotos und Videos") }),
                      detail: String(localized: "Schon aussortiert, aber noch nicht gelöscht."),
                      empty: String(localized: "Noch nichts aussortiert."), button: lib.isOffline ? String(localized: "Ansehen") : String(localized: "Ansehen und löschen"), progress: lib.contentPending ? lib.loadText : nil) { lib.show(.rejected) }
        }

        VStack(alignment: .leading, spacing: Theme.s2) {
            if !lib.rootIsLocal, !lib.isScanning, !lib.contentPending, lib.copySearch == nil, lib.renamedSearch == .waiting {
                HStack {
                    HintRow(systemImage: "doc.on.doc", tint: Theme.proposal,
                            text: String(localized: "Kopien mit ganz anderem Namen sind hier noch nicht gesucht. Auf dem Netzlaufwerk dauert das länger."))
                    Button("Danach suchen") { lib.searchRenamedCopies() }.disabled(lib.isBusy)
                }
            }
            if lib.isOffline { HintRow(systemImage: lib.offlineSymbol, tint: .orange, text: lib.offlineHint) }
            if let cloud = lib.rootCloud {
                HintRow(systemImage: "icloud", tint: .orange,
                        text: String(localized: "Dieser Ordner liegt in \(cloud.name). Was du hier löschst, verschwindet auf allen deinen Geräten."))
            }
            if let library = lib.photosLibraries.first {
                HStack {
                    HintRow(systemImage: "photo.stack", tint: Theme.original,
                            text: String(localized: "Die Bilder aus der Fotos-App sind hier nicht mitgezählt. Räume sie direkt dort auf."))
                    Button("Fotos-App öffnen") { NSWorkspace.shared.open(library) }
                }
            }
        }

        HStack(spacing: Theme.s3) {
            Button { lib.show(.everything) } label: { Label("Alle Fotos ansehen", systemImage: "square.grid.3x3") }
            Button { lib.openFolderCompare() } label: { Label("Zwei Ordner vergleichen …", systemImage: "arrow.left.arrow.right.square") }
                .disabled(lib.isOffline)
            if lib.offersOffline {
                Button { lib.offlineSheet = true } label: { Label("Offline verfügbar machen …", systemImage: "arrow.down.circle") }
                    .help("Danach kannst du die Fotos auch ohne das Laufwerk ansehen.")
            }
        }
        .controlSize(.large)

        Text("Gelöscht wird nie etwas ohne Rückfrage. Platz wird erst frei, wenn du danach den Papierkorb leerst.")
            .font(.callout).foregroundStyle(.secondary)
    }

    private var renamedProgress: String? {
        // Auf dem Mac gibt es nur eine Suche für alle Kopien
        if let c = lib.rootIsLocal ? lib.copyProgress : lib.copySearch {
            if c.isComparing, c.total > 0 { return comparing(c) }
            return c.total == 0 ? String(localized: "Suche doppelte Fotos …") : String(localized: "Suche doppelte Fotos … \(c.done) von \(c.total)")
        }
        guard case let .running(c) = lib.renamedSearch else { return nil }
        if c.isComparing, c.total > 0 { return comparing(c) }
        return c.total == 0 ? String(localized: "Suche auch anders benannte …") : String(localized: "Suche auch anders benannte … \(c.done) von \(c.total)")
    }

    private func comparing(_ c: CopyProgress) -> String { String(localized: "Vergleiche Kopien … \(c.done) von \(c.total)") }

    private var needsDrive: String { String(localized: "Diese Suche braucht das Laufwerk.") }

    @ViewBuilder private var seriesTile: some View {
        let m = lib.series
        let open = lib.openSeries
        let waiting = !m.searched && m.progress == nil
        SpaceTile(title: String(localized: "Serienaufnahmen"), systemImage: "square.stack.3d.down.right.fill", tint: Theme.series,
                  total: StorageTotal(count: open.series, bytes: open.bytes), unit: (String(localized: "1 Serie · \(open.photos) Fotos"), { String(localized: "\($0) Serien · \(open.photos) Fotos") }),
                  detail: String(localized: "Viele ähnliche Fotos kurz hintereinander. Such dir die besten aus. Die Größe gilt für alle zusammen."),
                  empty: m.problem ?? (waiting && lib.isOffline ? needsDrive : waiting ? (lib.rootIsLocal ? String(localized: "Noch nicht gesucht.") : String(localized: "Auf dem Netzlaufwerk dauert die Suche länger."))
                                       : m.series.isEmpty ? String(localized: "Keine Serien gefunden.") : String(localized: "Alle Serien durchgesehen.")),
                  button: waiting ? String(localized: "Suchen") : String(localized: "Ansehen"),
                  enabledWhenEmpty: !lib.isScanning && !lib.isBusy && (waiting ? !lib.isOffline : m.searched),
                  progress: m.progress.map { $0.total == 0 ? String(localized: "Suche …") : String(localized: "Suche … \($0.done) von \($0.total)") }) {
            if waiting { lib.searchSeries() } else { lib.openSeriesView() }
        }
    }

    @ViewBuilder private var qualityTile: some View {
        let m = lib.quality
        let progress = m?.progress
        let hasGroups = m?.result.map { !$0.groups.isEmpty } ?? false
        SpaceTile(title: String(localized: "Gleiches Foto, andere Qualität"), systemImage: "photo.on.rectangle", tint: Theme.original,
                  total: m?.open ?? StorageTotal(), unit: (String(localized: "1 überzählige Fassung"), { String(localized: "\($0) überzählige Fassungen") }),
                  detail: String(localized: "Verkleinerte oder stärker komprimierte Fotos, zum Beispiel aus WhatsApp. Das beste bleibt."),
                  empty: m?.problem ?? (lib.isOffline ? needsDrive : m?.result == nil ? (lib.rootIsLocal ? String(localized: "Noch nicht gesucht.") : String(localized: "Noch nicht gesucht. Auf dem Netzlaufwerk dauert es lange."))
                                        : hasGroups ? String(localized: "Nichts mehr offen.") : String(localized: "Nichts gefunden.")),
                  button: progress != nil ? String(localized: "Abbrechen") : hasGroups ? String(localized: "Prüfen") : m?.result == nil ? String(localized: "Suchen") : String(localized: "Neu suchen"),
                  enabledWhenEmpty: !lib.isScanning && !lib.isBusy && !lib.isOffline,
                  progress: progress.map { String(localized: "Vergleiche … \($0.done) von \($0.total)") }) {
            if progress != nil { m?.cancel() } else if hasGroups { lib.openQuality() } else { lib.searchQuality() }
        }
    }

    @ViewBuilder private var workFileTile: some View {
        let c = lib.allTopicCounts
        let sum = StorageTotal(count: c.workSingle.count + c.workComposite.count, bytes: c.workSingle.bytes + c.workComposite.bytes)
        // Wer keine RAWs bearbeitet, braucht die Kachel nicht
        if sum.count > 0 {
            SpaceTile(title: String(localized: "Arbeitsdateien"), systemImage: "wand.and.rays", tint: .brown, total: sum,
                      unit: (String(localized: "1 TIFF oder DNG"), { String(localized: "\($0) TIFF und DNG") }),
                      detail: String(localized: "Beim Bearbeiten entstanden und oft sehr groß. Das RAW dazu ist noch da."), empty: "",
                      button: String(localized: "Ansehen")) { lib.showWorkFiles(.all) }
        }
    }

    @ViewBuilder private var orphanTile: some View {
        if let files = lib.orphans.result?.files, !files.isEmpty, !lib.isOffline {
            SpaceTile(title: String(localized: "Verwaiste Begleitdateien"), systemImage: "doc.badge.ellipsis", tint: .gray, total: OrphanFiles.total(files),
                      unit: (String(localized: "1 Datei"), { String(localized: "\($0) Dateien") }),
                      detail: String(localized: "Vorschauen und Bearbeitungen, deren Foto nicht mehr da ist."), empty: "",
                      button: String(localized: "Prüfen")) { lib.openOrphans() }
        }
    }

    @ViewBuilder private func screenshotTile(_ o: SpaceOverview) -> some View {
        let waiting = !lib.isOffline && !lib.rootIsLocal && !lib.screenshotsRequested && o.screenshots.count == 0
        SpaceTile(title: String(localized: "Bildschirmfotos"), systemImage: "camera.viewfinder", tint: .teal, total: o.screenshots,
                  unit: (String(localized: "1 Bildschirmfoto"), { String(localized: "\($0) Bildschirmfotos") }),
                  detail: String(localized: "Oft nur kurz gebraucht und dann vergessen."),
                  empty: waiting ? String(localized: "Auf dem Netzlaufwerk dauert die Suche länger.") : String(localized: "Keine Bildschirmfotos gefunden."),
                  button: waiting ? String(localized: "Suchen") : String(localized: "Ansehen"), enabledWhenEmpty: waiting,
                  progress: lib.isAnalyzingScreenshots ? String(localized: "Suche … \(lib.screenshotProgress.done) von \(lib.screenshotProgress.total)") : nil) {
            if waiting { lib.screenshotsRequested = true } else { lib.show(.screenshots) }
        }
    }
}

private struct SpaceTile: View {
    let title: String
    let systemImage: String
    let tint: Color
    let total: StorageTotal
    let unit: (one: String, many: (Int) -> String)
    let detail: String
    let empty: String
    let button: String
    var enabledWhenEmpty = false
    var progress: String?
    let action: () -> Void

    var body: some View {
        let isEmpty = total.count == 0
        VStack(alignment: .leading, spacing: Theme.s2) {
            HStack(spacing: Theme.s2) {
                Image(systemName: systemImage).foregroundStyle(tint).frame(width: 24)
                Text(title).font(.headline)
                Spacer(minLength: 0)
            }
            Text(isEmpty ? "–" : formatBytes(total.bytes))
                .font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(isEmpty ? Color.secondary : Color.primary)
            Text(progress ?? (isEmpty ? empty : total.count == 1 ? unit.one : unit.many(total.count)))
                .font(.callout).monospacedDigit()
            Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action: action) { Text(button).frame(maxWidth: .infinity) }
                .controlSize(.large)
                .disabled(isEmpty && !enabledWhenEmpty)
                .accessibilityLabel("\(title): \(button)")
        }
        .padding(Theme.s4)
        .frame(maxWidth: .infinity, minHeight: 190, alignment: .leading)
        .cardStyle(radius: Theme.radiusL, tint: isEmpty ? nil : tint)
    }
}

/// „12 GB von 500 GB frei“ mit Balken
struct DiskBar: View {
    let disk: DiskSpace

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(disk.name, systemImage: "internaldrive").lineLimit(1)
                Spacer()
                Text("\(formatBytes(disk.free)) frei").fontWeight(.semibold).foregroundStyle(disk.isTight ? Theme.reject : Color.primary)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1))
                    Capsule().fill(disk.isTight ? Theme.reject : Color.accentColor).frame(width: g.size.width * disk.usedFraction)
                }
            }
            .frame(height: 8)
            Text(disk.isTight ? "von \(formatBytes(disk.total)) · fast voll" : "von \(formatBytes(disk.total))").font(.caption).foregroundStyle(.secondary)
        }
        .font(.callout).monospacedDigit()
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Video in der Großansicht

/// Video direkt in der App. Geladen wird erst beim Abspielen - sonst würde schon das Durchblättern Cloud-Dateien
/// herunterladen und das NAS beschäftigen.
struct VideoStage: View {
    let url: URL
    /// Standbild, solange nicht abgespielt wird
    let poster: URL
    @Binding var playing: Bool
    @Environment(Library.self) private var lib
    @State private var player: AVPlayer?
    @State private var unsupported = false

    var body: some View {
        ZStack {
            if let player, playing {
                PlayerView(player: player)
            } else {
                ThumbnailView(url: poster, size: Thumbnails.loupeSize)
                if lib.isOffline {
                    Label("Zum Abspielen braucht es das Laufwerk.", systemImage: "externaldrive").padding(Theme.s3).hudStyle()
                } else if unsupported {
                    VStack(spacing: Theme.s2) {
                        Text("Dieses Videoformat kann die App nicht abspielen.")
                        Button("Mit anderem Programm öffnen") { NSWorkspace.shared.open(url) }
                    }
                    .padding(Theme.s4).hudStyle()
                } else {
                    Button { playing = true } label: {
                        Image(systemName: "play.circle.fill").font(.system(size: 72)).symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .black.opacity(0.5))
                    }
                    .buttonStyle(.plain)
                    .help("Abspielen (\(Shortcuts.label(.play)))")
                    .accessibilityLabel("Video abspielen")
                }
            }
        }
        .onChange(of: playing, initial: true) { _, on in on ? start() : stop() }
        .onDisappear { stop() }
    }

    private func start() {
        guard !lib.isOffline else { playing = false; return }
        guard player == nil else { return }
        Task {
            let asset = AVURLAsset(url: url)
            let ok = (try? await asset.load(.isPlayable)) ?? false
            // Inzwischen weitergeblättert oder angehalten
            guard playing else { return }
            guard ok else { unsupported = true; playing = false; return }
            let p = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            player = p
            p.play()
        }
    }

    private func stop() {
        player?.pause()
        player = nil
    }
}

/// AVPlayerView ohne Tastaturfokus: 1–5, X und Pfeiltasten gelten weiter dem Foto, nicht dem Player
private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    final class Quiet: AVPlayerView {
        override var acceptsFirstResponder: Bool { false }
    }

    func makeNSView(context: Context) -> Quiet {
        let v = Quiet()
        v.controlsStyle = .inline
        v.player = player
        return v
    }

    func updateNSView(_ v: Quiet, context: Context) { if v.player !== player { v.player = player } }

    static func dismantleNSView(_ v: Quiet, coordinator: ()) {
        v.player?.pause()
        v.player = nil
    }
}

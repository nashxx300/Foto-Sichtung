import FotoSichtungCore
import SwiftUI

struct FileInfoSheet: View {
    let set: PhotoSet
    /// Als Spalte rechts neben den Fotos (läuft beim Blättern mit) statt als eigenes Fenster
    var inPanel = false
    @Environment(Library.self) private var lib
    @Environment(\.dismiss) private var dismiss

    @State private var copiedPath = false
    @State private var metadata: MediaMetadata?
    /// Set-id, zu der `metadata` gehört (bei Bewertungsänderung bleibt die alte Anzeige bis zum Neuladen)
    @State private var metadataID: String?
    @FocusState private var focused: Bool

    var body: some View {
        if inPanel { panel } else { sheet }
    }

    /// Spalte rechts: Vorschau und Angaben untereinander, ohne eigene Tasten - geblättert wird in den Fotos
    private var panel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.s4) {
                panelHeader
                sections
            }
            .padding(Theme.s3)
        }
        // Beim schnellen Blättern nicht jedes Foto lesen (auf dem NAS langsam), erst wenn man kurz stehen bleibt
        .task(id: "\(set.id)|\(set.rating ?? 0)") {
            if metadataID != set.id { metadata = nil }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await loadMetadata()
        }
    }

    private var panelHeader: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            ThumbnailView(url: set.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 180)
                .background(Color.black.opacity(0.85))
                .clipShape(RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous))
            Text(set.displayName)
                .font(.title3.weight(.semibold))
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Text(set.dir.path)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.head)
                .textSelection(.enabled)
            typeBadges
            HStack(spacing: 6) {
                Text("Bewertung").font(.callout).foregroundStyle(.secondary)
                StarsView(rating: set.rating) { lib.rate($0, ids: [set.id]) }
            }
        }
    }

    @ViewBuilder private var sections: some View {
        if let meta = metadata {
            fileLocationSection(meta)
            setFilesSection(meta)
            if meta.hasExif { cameraExifSection(meta) }
            if meta.pixelWidth != nil || meta.colorProfile != nil { imageDimensionsSection(meta) }
            if meta.isVideo || meta.hasCompanionVideo { videoSection(meta) }
            if meta.hasGPS { gpsSection(meta) }
            classificationSection(meta)
        } else {
            HStack {
                Spacer()
                ProgressView("Angaben werden gelesen …")
                Spacer()
            }
            .padding(.vertical, 40)
        }
    }

    private var sheet: some View {
        VStack(spacing: 0) {
            // Kopfbereich: großes Vorschaubild, Kapseln, Bewertung, Navigation
            headerBar
                .padding(.horizontal, Theme.s5)
                .padding(.top, Theme.s4)
                .padding(.bottom, Theme.s4)
                .background(.bar)
                .overlay(Divider(), alignment: .bottom)

            ScrollView {
                VStack(alignment: .leading, spacing: Theme.s4) {
                    if let meta = metadata {
                        // 1. Datei & Speicherort
                        fileLocationSection(meta)

                        // 2. Alle Dateien im Set
                        setFilesSection(meta)

                        // 3. Kamera & Belichtung (EXIF)
                        if meta.hasExif {
                            cameraExifSection(meta)
                        }

                        // 4. Bild & Farbe
                        if meta.pixelWidth != nil || meta.colorProfile != nil {
                            imageDimensionsSection(meta)
                        }

                        // 5. Video-Informationen
                        if meta.isVideo || meta.hasCompanionVideo {
                            videoSection(meta)
                        }

                        // 6. Standort & GPS
                        if meta.hasGPS {
                            gpsSection(meta)
                        }

                        // 7. KI & Klassifizierung
                        classificationSection(meta)
                    } else {
                        HStack {
                            Spacer()
                            ProgressView("Metadaten werden gelesen …")
                            Spacer()
                        }
                        .padding(.vertical, 40)
                    }
                }
                .padding(Theme.s5)
            }
            .background(Color(nsColor: .windowBackgroundColor))

            // Fußzeile mit Tastaturhinweisen und Schließen-Button
            footerBar
                .padding(.horizontal, Theme.s5)
                .padding(.vertical, 10)
                .background(.bar)
                .overlay(Divider(), alignment: .top)
        }
        .frame(width: 660, height: 700)
        .focusable()
        .focused($focused)
        .onKeyPress(phases: [.down, .repeat]) { press in
            if press.key == .leftArrow {
                lib.inspectPrevious()
                return .handled
            } else if press.key == .rightArrow {
                lib.inspectNext()
                return .handled
            } else if press.key == .escape {
                dismiss()
                return .handled
            }
            if let c = press.characters.first, let n = c.wholeNumberValue, (0...5).contains(n) {
                lib.rate(n)
                return .handled
            }
            return .ignored
        }
        .onAppear { focused = true }
        // Metadaten (ImageIO, AVFoundation) und Snoopy-Texterkennung (Vision) lesen Dateien, auf dem
        // NAS langsam - im Hintergrund, damit das Fenster nicht einfriert; Neustart bei Wechsel/Bewertung
        .task(id: "\(set.id)|\(set.rating ?? 0)") {
            await loadMetadata()
        }
    }

    private func loadMetadata() async {
        if metadataID != set.id { metadata = nil }
        let current = set
        if lib.isOffline, let saved = await Thumbnails.shared.savedInfo(for: current.primary) {
            guard !Task.isCancelled, current.id == set.id else { return }
            metadata = saved
            metadataID = current.id
            return
        }
        let isSnoopy = await lib.snoopyStatus(for: current)
        let meta = await Task.detached(priority: .userInitiated) {
            MediaMetadataReader.read(for: current, snoopyDetected: isSnoopy)
        }.value
        guard !Task.isCancelled, current.id == set.id else { return }
        metadata = meta
        metadataID = current.id
    }

    // MARK: - Kopfbereich

    private var headerBar: some View {
        HStack(alignment: .top, spacing: Theme.s4) {
            ThumbnailView(url: set.primary)
                .frame(width: 168, height: 128)
                .background(Color.black.opacity(0.85))
                .clipShape(RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
                .shadow(color: .black.opacity(0.15), radius: 6, y: 2)

            VStack(alignment: .leading, spacing: Theme.s2) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(set.displayName)
                        .font(.title2.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Text(set.dir.path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .help(set.dir.path)
                }

                typeBadges

                Spacer(minLength: 0)

                HStack(spacing: Theme.s3) {
                    // Bewertungssterne
                    HStack(spacing: 6) {
                        Text("Bewertung")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        StarsView(rating: set.rating) { r in
                            lib.rate(r)
                        }
                    }

                    Spacer()

                    // Vorheriges / Nächstes
                    ControlGroup {
                        Button {
                            lib.inspectPrevious()
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .help("Vorheriges Foto (‹)")

                        Button {
                            lib.inspectNext()
                        } label: {
                            Image(systemName: "chevron.right")
                        }
                        .help("Nächstes Foto (›)")
                    }
                    .fixedSize()
                    .controlSize(.small)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(height: 128)
    }

    private var typeBadges: some View {
        HStack(spacing: Theme.s1) {
            TagCapsule(text: set.typeLabel, tint: Theme.typeColor(set.typeLabel))

            if set.isLivePhoto {
                TagCapsule(text: String(localized: "Live-Foto"), systemImage: "livephoto", tint: .orange)
                    .background(Capsule().fill(Theme.live.opacity(0.18)))
            } else if set.isVideo {
                TagCapsule(text: String(localized: "Video"), systemImage: "film", tint: Theme.video)
            }

            if let proposal = lib.proposals[set.id] {
                ProposalBadge(proposal: proposal)
            }
        }
    }

    // MARK: - 1. Datei & Speicherort

    private func fileLocationSection(_ meta: MediaMetadata) -> some View {
        InfoSection(title: "Speicherort & Dateisystem", systemImage: "folder.fill") {
            // Vollständiger Pfad mit Kopier-Button
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: Theme.s2) {
                    Text("Vollständiger Pfad")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if copiedPath {
                        TagCapsule(text: String(localized: "In Zwischenablage kopiert!"), systemImage: "checkmark", tint: .green)
                            .transition(.opacity)
                    }
                    Button {
                        lib.copyPath(for: set)
                        withAnimation { copiedPath = true }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            withAnimation { copiedPath = false }
                        }
                    } label: {
                        Label("Pfad kopieren", systemImage: "doc.on.doc")
                    }
                    .help("Pfad kopieren")

                    Button {
                        lib.withFiles { NSWorkspace.shared.activateFileViewerSelecting([meta.primaryURL]) }
                    } label: {
                        Label("Im Finder", systemImage: "folder")
                    }
                    .help("Im Finder zeigen")

                    Button {
                        NSWorkspace.shared.open(meta.primaryURL)
                    } label: {
                        Label("Öffnen", systemImage: "arrow.up.right.square")
                    }
                    .help("Mit der Standard-App öffnen")
                }
                // In der schmalen Spalte nur die Symbole, sonst brechen die Wörter um
                .labelStyle(CompactLabelStyle(iconOnly: inPanel))
                .buttonStyle(.borderless)
                .controlSize(.small)

                Text(meta.fullPath)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(Theme.s2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.05),
                                in: RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous))
            }
            .padding(.vertical, 6)

            RowDivider()

            InfoRow("Ordner") {
                Text(meta.directoryPath)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(meta.directoryPath)
            }
            RowDivider()
            InfoRow("Dateigröße", "\(formatBytes(meta.fileSize))  (\(String(localized: "\(meta.fileSize.formatted()) Bytes")))")
            RowDivider()
            InfoRow("Gesamtgröße", "\(formatBytes(meta.totalSetSize))  (\(meta.filesInSet.count == 1 ? String(localized: "1 Datei") : String(localized: "\(meta.filesInSet.count) zusammengehörige Dateien")))")
            if let mod = meta.modificationDate {
                RowDivider()
                InfoRow("Geändert", mod.formatted(date: .numeric, time: .standard))
            }
            if let cr = meta.creationDate {
                RowDivider()
                InfoRow("Erstellt", cr.formatted(date: .numeric, time: .standard))
            }
        }
    }

    // MARK: - 2. Zugehörige Dateien im Set

    private func setFilesSection(_ meta: MediaMetadata) -> some View {
        InfoSection(title: "Zusammengehörige Dateien (\(meta.filesInSet.count))", systemImage: "square.stack.3d.up.fill") {
            ForEach(Array(meta.filesInSet.enumerated()), id: \.element.id) { index, item in
                if index > 0 { RowDivider() }
                HStack(spacing: Theme.s2) {
                    Image(systemName: item.isVideo ? "film" : (item.isPrimary ? "photo.fill" : "doc.text"))
                        .foregroundStyle(item.isPrimary ? Theme.original : (item.isVideo ? Theme.video : .secondary))
                        .frame(width: 16)

                    Text(item.name)
                        .font(.system(size: 12, weight: item.isPrimary ? .semibold : .regular, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Text(item.kindDescription)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer(minLength: Theme.s2)

                    Text(formatBytes(item.size))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()

                    Button {
                        lib.withFiles { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)]) }
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(.borderless)
                    .help("Diese Datei im Finder zeigen")

                    if item.isVideo {
                        Button {
                            NSWorkspace.shared.open(URL(fileURLWithPath: item.path))
                        } label: {
                            Image(systemName: "play.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Video in QuickTime öffnen")
                    }
                }
                .padding(.vertical, 5)
                .padding(.horizontal, Theme.s1)
                .background(item.isPrimary ? Theme.original.opacity(0.08) : Color.clear,
                            in: RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous))
            }
        }
    }

    // MARK: - 3. Kamera & Belichtung (EXIF)

    private func cameraExifSection(_ meta: MediaMetadata) -> some View {
        InfoSection(title: "Kamera & EXIF-Aufnahmedaten", systemImage: "camera.fill") {
            // Kamera & Objektiv
            if meta.cameraModel != nil || meta.lensModel != nil {
                VStack(alignment: .leading, spacing: 3) {
                    if let model = meta.cameraModel {
                        Label {
                            Text("\(meta.cameraMake ?? "") \(model)".trimmingCharacters(in: .whitespaces))
                                .font(.headline)
                                .textSelection(.enabled)
                        } icon: {
                            Image(systemName: "camera.fill").foregroundStyle(Theme.original)
                        }
                    }
                    if let lens = meta.lensModel {
                        Label {
                            Text(lens)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        } icon: {
                            Image(systemName: "circle.circle").foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 6)
            }

            // Belichtungswerte als Kacheln
            if meta.exposureTimeString != nil || meta.fNumberString != nil
                || meta.isoString != nil || meta.focalLengthString != nil {
                HStack(spacing: Theme.s2) {
                    if let exp = meta.exposureTimeString {
                        exifTile(title: "Belichtung", value: exp, icon: "camera.metering.matrix")
                    }
                    if let f = meta.fNumberString {
                        exifTile(title: "Blende", value: f, icon: "camera.aperture")
                    }
                    if let iso = meta.isoString {
                        exifTile(title: "Empfindlichkeit", value: iso, icon: "speedometer")
                    }
                    if let fl = meta.focalLengthString {
                        exifTile(title: "Brennweite", value: fl, icon: "arrow.left.and.right")
                    }
                }
                .padding(.vertical, 6)
            }

            // Weitere Aufnahmedaten
            if let dt = meta.dateTimeOriginalString {
                RowDivider()
                InfoRow("Aufnahmezeitpunkt", dt)
            }
            if let bias = meta.exposureBiasString {
                RowDivider()
                InfoRow("Belichtungskorrektur", bias)
            }
            if let prog = meta.exposureProgram {
                RowDivider()
                InfoRow("Belichtungsprogramm", prog)
            }
            if let meter = meta.meteringMode {
                RowDivider()
                InfoRow("Messmethode", meter)
            }
            if let flsh = meta.flash {
                RowDivider()
                InfoRow("Blitz", flsh)
            }
            if let wb = meta.whiteBalance {
                RowDivider()
                InfoRow("Weißabgleich", wb)
            }
            if let soft = meta.software {
                RowDivider()
                InfoRow("Software", soft)
            }
        }
    }

    private func exifTile(title: LocalizedStringKey, value: String, icon: String) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .textSelection(.enabled)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Theme.s2)
        .background(Color.primary.opacity(0.05),
                    in: RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous))
    }

    // MARK: - 4. Bild & Farbe

    private func imageDimensionsSection(_ meta: MediaMetadata) -> some View {
        InfoSection(title: "Bildabmessungen & Farbe", systemImage: "paintpalette.fill") {
            InfoRows {
                if let w = meta.pixelWidth, let h = meta.pixelHeight {
                    InfoRow("Abmessungen") {
                        HStack(spacing: 4) {
                            if let mp = meta.megapixels {
                                Text("(\(String(format: "%.1f", mp)) Megapixel)")
                                    .foregroundStyle(.secondary)
                            }
                            Text("\(w) × \(h) Pixel")
                        }
                    }
                }
                if let dpi = meta.dpi.flatMap({ Int(whole: $0.rounded()) }) {
                    InfoRow("Auflösung", "\(String(dpi)) DPI")
                }
                if let prof = meta.colorProfile {
                    InfoRow("Farbprofil", prof)
                }
                if let model = meta.colorModel {
                    InfoRow("Farbmodell", model)
                }
            }
        }
    }

    // MARK: - 5. Video-Informationen

    private func videoSection(_ meta: MediaMetadata) -> some View {
        InfoSection(title: set.isLivePhoto ? "Live-Photo Videoanteil" : "Video-Informationen",
                    systemImage: "film.fill", tint: set.isLivePhoto ? .orange : Theme.video) {
            InfoRows {
                if let dur = meta.videoDurationString {
                    InfoRow("Videodauer") {
                        HStack(spacing: 6) {
                            if let sec = meta.videoDuration {
                                Text("(\(String(format: "%.2f", sec)) Sekunden)").foregroundStyle(.secondary)
                            }
                            Text(dur).bold()
                        }
                    }
                }
                if let dim = meta.videoDimensions {
                    InfoRow("Videoauflösung", dim)
                }
                if let fps = meta.videoFrameRateString {
                    InfoRow("Bildrate", fps)
                }
                if let codec = meta.videoCodec {
                    InfoRow("Videocodec", codec)
                }
                if let audio = meta.audioChannels {
                    InfoRow("Tonspuren", audio == 1 ? String(localized: "1 Kanal") : String(localized: "\(audio) Kanäle"))
                }
            }

            if let videoURL = (set.isVideo ? set.primary : set.companionVideo) {
                RowDivider()
                HStack {
                    Button {
                        NSWorkspace.shared.open(videoURL)
                    } label: {
                        Label("Video in QuickTime öffnen", systemImage: "play.circle.fill")
                    }
                    .controlSize(.small)
                    Spacer()
                }
                .padding(.vertical, 6)
            }
        }
    }

    // MARK: - 6. Standort & GPS

    private func gpsSection(_ meta: MediaMetadata) -> some View {
        InfoSection(title: "Standort & Geodaten (GPS)", systemImage: "location.fill") {
            InfoRows {
                if let gps = meta.gpsString {
                    InfoRow("Koordinaten", gps)
                }
                if let alt = meta.altitude {
                    InfoRow("Höhe über NN", String(format: "%.1f m", alt))
                }
            }

            if let mapsURL = meta.appleMapsURL {
                RowDivider()
                HStack {
                    Button {
                        NSWorkspace.shared.open(mapsURL)
                    } label: {
                        Label("In Apple Maps öffnen", systemImage: "map.fill")
                    }
                    .controlSize(.small)
                    Spacer()
                }
                .padding(.vertical, 6)
            }
        }
    }

    // MARK: - 7. KI & Klassifizierung

    private func classificationSection(_ meta: MediaMetadata) -> some View {
        InfoSection(title: "Klassifizierung & Erkennung", systemImage: "sparkles", tint: Theme.proposal) {
            InfoRow("Screenshot-Erkennung") {
                HStack(spacing: 4) {
                    Image(systemName: meta.isScreenshot ? "checkmark.circle.fill" : "xmark.circle")
                        .foregroundStyle(meta.isScreenshot ? Theme.original : .secondary)
                    Text(meta.isScreenshot ? "Ja (Screenshot / Bildschirmfoto)" : "Nein (Kameraaufnahme)")
                }
            }
            if Library.hasArchive {
                RowDivider()
                InfoRow("Snoopy-Erkennung") {
                    HStack(spacing: 4) {
                        if meta.isSnoopyDetected == true {
                            Image(systemName: "pawprint.fill")
                                .foregroundStyle(.orange)
                            Text("Snoopy / Peanuts Motiv erkannt 🐶").bold()
                        } else {
                            Text("Nicht erkannt").foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if let proposal = lib.proposals[set.id] {
                RowDivider()
                InfoRow("Vorschlag") {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(proposal.reason)
                        ProposalBadge(proposal: proposal)
                    }
                }
            }
        }
    }

    // MARK: - Fußzeile

    private var footerBar: some View {
        HStack(spacing: Theme.s3) {
            KeyCap(key: "‹ ›", label: "Navigieren")
            KeyCap(key: "1–5", label: "Bewerten")
            KeyCap(key: "Esc", label: "Schließen")
            Spacer()
            Button("Schließen") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            .controlSize(.regular)
        }
    }
}

// MARK: - Bausteine (nur für das Info-Fenster)

/// Abschnitt als gruppierte Karte mit Überschrift darüber (wie in den Systemeinstellungen)
private struct InfoSection<Content: View>: View {
    let title: LocalizedStringKey
    let systemImage: String
    var tint: Color = .accentColor
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(title).foregroundStyle(.primary)
            } icon: {
                Image(systemName: systemImage).foregroundStyle(tint)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.leading, Theme.s1)

            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .padding(.horizontal, Theme.s3)
            .padding(.vertical, Theme.s1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardStyle(radius: Theme.radiusL)
        }
    }
}

/// Bezeichnung links, Wert rechtsbündig und auswählbar (kopierbar)
private struct InfoRow<Value: View>: View {
    let label: LocalizedStringKey
    let value: Value

    init(_ label: LocalizedStringKey, @ViewBuilder value: () -> Value) {
        self.label = label
        self.value = value()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.s3) {
            Text(label)
                .foregroundStyle(.secondary)
                .layoutPriority(1)
            Spacer(minLength: Theme.s3)
            value
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.callout)
        .padding(.vertical, 6)
    }
}

extension InfoRow where Value == Text {
    init(_ label: LocalizedStringKey, _ value: String) {
        self.init(label) { Text(value) }
    }
}

/// Feine Trennlinie zwischen Zeilen einer Karte
private struct RowDivider: View {
    var body: some View {
        Divider().opacity(0.6)
    }
}

/// Zeilen untereinander, ohne Trennlinien-Logik pro Zeile (für Abschnitte mit vielen optionalen Zeilen)
private struct InfoRows<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
    }
}

/// Symbol mit Text, oder nur das Symbol (Info-Spalte)
private struct CompactLabelStyle: LabelStyle {
    let iconOnly: Bool
    func makeBody(configuration: Configuration) -> some View {
        if iconOnly {
            configuration.icon
        } else {
            Label(configuration)
        }
    }
}

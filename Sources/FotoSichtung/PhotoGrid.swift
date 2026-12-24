import FotoSichtungCore
import SwiftUI

struct PhotoGrid: View {
    @AppStorage(DisplayPrefs.pathBar) private var showPathBar = false
    @Environment(Library.self) private var lib
    @FocusState private var focused: Bool
    @State private var gridWidth: CGFloat = 700

    /// Hängt von Fensterbreite und Größenregler ab
    private var gridCols: Int { max(1, Int((gridWidth - 2 * Theme.s3) / (lib.thumbSize + Theme.s3))) }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                Group {
                    if lib.isScanning && lib.sets.isEmpty {
                        LoadProgressPage()
                    } else if lib.viewMode == .pairs && !lib.visibleComparisonGroups.isEmpty {
                        DuplicatePairsList { focused = true }
                    } else if lib.viewMode == .pairs && lib.copiesPending {
                        SearchingCopiesView()
                    } else if lib.viewMode == .pairs && lib.visibleComparisonGroups.isEmpty {
                        ContentUnavailableView {
                            Label("Keine doppelten Fotos", systemImage: "square.split.2x1")
                        } description: {
                            Text("In dieser Ansicht gibt es keine Kopien zum Vergleichen.")
                        } actions: {
                            Button("Alle Fotos zeigen (\(Shortcuts.label(.grid)))") {
                                lib.viewMode = .grid
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    } else {
                        gridScroll
                    }
                }
                .onChange(of: geo.size.width, initial: true) { _, w in
                    gridWidth = w
                }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(phases: [.down, .repeat]) { handleKey($0, cols: gridCols) }
        .onAppear { focused = true }
        .onChange(of: lib.loupeOpen) { focused = true }
        .onChange(of: lib.comparisonID) { _, id in if id == nil { focused = true } }
        .onChange(of: lib.toolOpen) { _, open in if !open { focused = true } }
        .safeAreaInset(edge: .bottom, spacing: 0) { footerBar }
    }

    private var gridScroll: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Theme.s3), count: gridCols),
                          spacing: Theme.s4) {
                    ForEach(lib.visible) { s in
                        PhotoCell(set: s, proposal: lib.proposals[s.id], selected: lib.selection.contains(s.id),
                                  isCursor: lib.cursor == s.id, height: lib.thumbSize * 0.75)
                            .id(s.id)
                            .onTapGesture(count: 2) {
                                lib.selection = [s.id]
                                lib.cursor = s.id
                                lib.loupeOpen = true
                                focused = true
                            }
                            .onTapGesture {
                                lib.click(s.id)
                                focused = true
                            }
                    }
                }
                .padding(Theme.s3)
            }
            .onChange(of: lib.cursor) { _, id in
                if let id { proxy.scrollTo(id) }
            }
            // Zurück von „Platz schaffen“ oder „Nebeneinander“: das gewählte Foto zeigen, denn ihm gelten die Knöpfe
            .task {
                if let id = lib.cursor { proxy.scrollTo(id) }
            }
        }
    }

    private func handleKey(_ press: KeyPress, cols: Int) -> KeyPress.Result {
        // Die Vergleichsansicht hat eigene Tasten
        guard lib.comparisonID == nil, !lib.toolOpen else { return .ignored }
        if press.modifiers.contains(.command) {
            switch Shortcuts.action(press) {
            case .grid: lib.page = .grid; return .handled
            case .pairs: lib.page = .pairs; return .handled
            case .deselect: lib.deselectAll(); return .handled
            default: break
            }
            if press.characters.lowercased() == "a" { lib.selectAll(); return .handled }
            if Self.isDelete(press.key), !lib.loupeOpen, !lib.isBusy, !lib.selection.isEmpty {
                lib.prepareDelete(.systemTrash, selectionOnly: true)
                return .handled
            }
            if lib.loupeOpen, zoomLoupe(press) { return .handled }
            // ⌘I kommt über das Menü „Foto“
        }
        // „Nebeneinander“ ohne Gruppen: kein Foto sichtbar, also auch keines bewerten
        let pairs = lib.viewMode == .pairs
        if pairs && !lib.loupeOpen {
            guard !lib.visibleComparisonGroups.isEmpty else { return .ignored }
            lib.ensurePairCursor()
        }
        let shift = press.modifiers.contains(.shift)
        switch press.key {
        case .leftArrow: lib.move(-1, extend: shift)
        case .rightArrow: lib.move(1, extend: shift)
        case .upArrow: if !lib.loupeOpen { pairs ? lib.movePairRow(-1) : lib.move(-cols, extend: shift) }
        case .downArrow: if !lib.loupeOpen { pairs ? lib.movePairRow(1) : lib.move(cols, extend: shift) }
        case .return: lib.loupeOpen.toggle()
        case let key where Self.isDelete(key):
            guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
            // Gedrückt gehalten soll nicht ein Foto nach dem anderen verschwinden
            if press.phase == .down { lib.reject() }
        case .escape:
            if lib.loupeOpen {
                lib.loupeOpen = false
                return .handled
            } else if lib.selection.count > 1 {
                lib.deselectAll()
                return .handled
            }
            return .ignored
        default:
            guard press.modifiers.isDisjoint(with: [.command, .control, .option]),
                  let c = press.characters.lowercased().first else { return .ignored }
            if lib.loupeOpen, zoomLoupe(press) { return .handled }
            if let n = c.wholeNumberValue, (0...5).contains(n) {
                lib.rate(n)
                return .handled
            }
            // Beides gibt es nur in „Nebeneinander“
            let showsGroups = pairs && !lib.loupeOpen
            switch Shortcuts.action(press, where: { showsGroups || ($0 != .rejectGroup && $0 != .makeOriginal) }) {
            case .rejectGroup: if press.phase == .down { lib.rejectSelectedGroup() }
            case .makeOriginal: if press.phase == .down { Task { await lib.makeSelectedOriginal() } }
            case .reject: lib.rate(1)
            case .acceptProposal: lib.acceptProposals()
            case .keep: lib.keepSelected()
            case .compare: lib.openComparison()
            case .info: lib.toggleInfo()
            case .loupe: lib.loupeOpen.toggle()
            case .play:
                guard let s = lib.cursorSet, s.isVideo || s.companionVideo != nil else { return .ignored }
                if lib.loupeOpen { lib.playing.toggle() } else { lib.loupeOpen = true; lib.playing = true }
            default: return .ignored
            }
        }
        return .handled
    }

    /// ⌫ oder Entf. Die Mac-Tastatur meldet für ⌫ U+007F, SwiftUIs `.delete` ist aber U+0008
    private static func isDelete(_ key: KeyEquivalent) -> Bool {
        [.delete, .deleteForward, KeyEquivalent("\u{7F}")].contains(key)
    }

    /// + und − (auch mit ⌘) in der Großansicht
    private func zoomLoupe(_ press: KeyPress) -> Bool {
        guard let s = lib.cursorSet, !s.isVideo, !lib.playing else { return false }
        switch press.characters {
        case "+", "=": lib.loupeZoom.zoom(by: 1.25)
        case "-": lib.loupeZoom.zoom(by: 1 / 1.25)
        default: return false
        }
        return true
    }

    // MARK: Fußleiste (Aktionen, Pfad, Status - immer gleich hoch)

    private var footerBar: some View {
        VStack(alignment: .leading, spacing: Theme.s1) {
            ActionBar()
            Divider()
            // Nur auf Wunsch (Menü „Darstellung“) - den Ordner nennt schon die Aktionsleiste
            if showPathBar {
                Group {
                    if let s = lib.cursorSet { pathRow(for: s) } else { Color.clear }
                }
                .frame(height: 20)
            }
            statusRow.frame(minHeight: 24)
        }
        .padding(.horizontal, Theme.s3)
        .padding(.vertical, 6)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func pathRow(for s: PhotoSet) -> some View {
        HStack(spacing: Theme.s2) {
            Image(systemName: s.isVideo ? "film" : (s.isLivePhoto ? "livephoto" : "photo"))
                .foregroundStyle(s.isVideo ? Theme.video : (s.isLivePhoto ? Theme.live : Theme.original))
                .font(.system(size: 11))
                .frame(width: 14)

            Text(s.primary.path)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(s.primary.path)

            Spacer(minLength: Theme.s2)

            HStack(spacing: 2) {
                Button {
                    lib.copyPath(for: s)
                } label: {
                    Label("Pfad kopieren", systemImage: "doc.on.doc")
                }
                .help("Vollständigen Dateipfad kopieren")

                Button {
                    lib.withFiles { NSWorkspace.shared.activateFileViewerSelecting([s.primary]) }
                } label: {
                    Label("Im Finder", systemImage: "folder")
                }
                .help("Datei im macOS Finder zeigen")

                Button {
                    lib.inspect(s)
                } label: {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(Theme.original)
                        .font(.system(size: 13))
                }
                .help("Datei-Informationen & EXIF anzeigen (\(Shortcuts.label(.infoMenu)))")
            }
            .buttonStyle(FooterButtonStyle())
            .controlSize(.mini)
        }
    }

    private var statusRow: some View {
        HStack(spacing: Theme.s3) {
            HStack(spacing: 6) {
                if lib.isScanning {
                    ProgressView().controlSize(.small)
                    Text(lib.loadText ?? "").monospacedDigit()
                } else if lib.viewMode == .pairs {
                    Text("\(lib.visibleComparisonGroups.count) doppelt")
                } else {
                    Text((lib.visible.count == lib.sets.count ? lib.folderCountText : String(localized: "\(lib.visible.count) von \(lib.folderCountText)")) + " · \(formatBytes(lib.viewTotal.bytes))")
                        .monospacedDigit()
                }
                if lib.onlyProposals || lib.onlyDuplicates {
                    Button("Alle Fotos zeigen") {
                        lib.onlyProposals = false
                        lib.onlyDuplicates = false
                        lib.viewMode = .grid
                    }
                    .controlSize(.small)
                    .help("Beendet den Filter und zeigt wieder alle Fotos")
                }
            }
            .foregroundStyle(.secondary)
            .layoutPriority(1)

            Spacer(minLength: Theme.s2)

            // Tastenhilfe: so viele Chips wie Platz ist
            ViewThatFits(in: .horizontal) {
                keyHints(full: true)
                keyHints(full: false)
                KeyCap(.loupe, label: "Großansicht")
                EmptyView()
            }
            .help("\(Shortcuts.label(.reject)) aussortieren · 1–5 Sterne (auch für die Auswahl) · ⌘Z rückgängig · ⌘A Alle · \(Shortcuts.label(.infoMenu)) Info · \(Shortcuts.label(.compare)) vergleichen · \(Shortcuts.label(.loupe)) Großansicht")

            let one = lib.oneStarInView
            if lib.trashOnly {
                let trash = lib.trashToDelete
                if !trash.isEmpty {
                    Button { lib.prepareDeleteSessionTrash() } label: {
                        Label("\(trash.count) aus dem Session-Papierkorb löschen … (\(formatBytes(StorageStats.total(trash).bytes)))", systemImage: "trash")
                            .monospacedDigit()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.reject)
                    .disabled(lib.isBusy || lib.isOffline)
                    .fixedSize()
                    .layoutPriority(2)
                    .help("Zeigt zuerst, was gelöscht wird. Fotos mit 2 oder mehr Sternen und grün markierte bleiben liegen.")
                }
            } else if lib.workFileFilter != nil, !lib.workFilesToDelete.isEmpty {
                let work = lib.workFilesToDelete
                Button { lib.prepareDeleteWorkFiles() } label: {
                    let size = formatBytes(StorageStats.total(work).bytes)
                    Label(work.count == 1 ? "1 Arbeitsdatei löschen … (\(size))" : "\(work.count) Arbeitsdateien löschen … (\(size))", systemImage: "trash").monospacedDigit()
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.reject)
                .disabled(lib.isBusy || lib.isOffline)
                .fixedSize()
                .layoutPriority(2)
                .help("Prüft zuerst jedes RAW und zeigt dann, was gelöscht wird. Liegen bleiben Panoramen, HDR und Stapel, grün markierte und solche mit mehr Sternen als das RAW.")
            } else if one.count > 0 {
                Button {
                    lib.prepareDelete(.systemTrash, selectionOnly: false)
                } label: {
                    Label("\(one.count) Aussortierte löschen … (\(formatBytes(one.bytes)))", systemImage: "trash")
                        .monospacedDigit()
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.reject)
                .controlSize(.regular)
                .disabled(lib.isBusy || lib.isOffline)
                .fixedSize()
                .layoutPriority(2)
                .help("Zeigt zuerst, was gelöscht wird. Gilt für alle aussortierten Fotos (1★) in dieser Ansicht.")
            }
        }
        .font(.subheadline)
        .lineLimit(1)
    }

    private func keyHints(full: Bool) -> some View {
        HStack(spacing: Theme.s3) {
            KeyCap(.reject, label: "aussortieren")
            if full { KeyCap(key: "1–5", label: "Sterne") }
            KeyCap(key: "⌘Z", label: "rückgängig")
            if full { KeyCap(.infoMenu, label: "Info") }
            KeyCap(.loupe, label: "Großansicht")
        }
        .fixedSize()
    }
}

/// Dezente Knöpfe in der Fußleiste: erst beim Überfahren hinterlegt
private struct FooterButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        FooterButton(configuration: configuration)
    }

    private struct FooterButton: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.caption)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: Theme.radiusS)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.14 : (hovering ? 0.08 : 0))))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

/// Tooltip zur Set-Größe: primäre Bilddatei und das ganze Set
func sizeHelp(_ set: PhotoSet) -> String {
    String(localized: "Bilddatei: \(formatBytes(set.primarySize)) · mit Begleitdateien: \(formatBytes(set.totalSize))")
}

extension Proposal {
    /// Knopf zum Übernehmen: sagt, was passiert, statt „Übernehmen“
    @MainActor var acceptTitle: String {
        if stars != 1 { return (stars == 0 ? String(localized: "Bewertung entfernen") : String(repeating: "★", count: stars)) + " (\(Shortcuts.label(.acceptProposal)))" }
        return kind == .duplicate ? String(localized: "Kopie aussortieren (\(Shortcuts.label(.acceptProposal)))") : String(localized: "Aussortieren (\(Shortcuts.label(.acceptProposal)))")
    }
}

struct ProposalBadge: View {
    let proposal: Proposal

    var body: some View {
        switch proposal.kind {
        case .duplicate:
            TagCapsule(text: String(localized: "Kopie"), systemImage: "doc.on.doc.fill",
                       tint: Theme.proposal, filled: true)
                .help(proposal.detail)
        case .screenshot:
            TagCapsule(text: String(localized: "Screenshot"), systemImage: "camera.viewfinder",
                       tint: .orange, filled: true)
                .help(proposal.detail)
        case .aiSuggestion:
            TagCapsule(text: proposal.stars == 1 ? String(localized: "KI: aussortieren") : String(localized: "KI: \(proposal.stars == 0 ? "0" : String(repeating: "★", count: proposal.stars))"),
                       systemImage: "sparkles", tint: Theme.proposal, filled: true)
                .help(proposal.detail)
        }
    }
}

/// Dunkle Kapsel für Kennzeichen auf dem Foto (Video-Dauer, LIVE) – auf hellen und dunklen Bildern lesbar
private struct MediaTag: View {
    let systemImage: String
    var text: String? = nil
    let tint: Color

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: systemImage).font(.system(size: 9, weight: .bold))
            if let text { Text(text).font(.system(size: 10, weight: .semibold)).monospacedDigit() }
        }
        .lineLimit(1)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .foregroundStyle(tint)
        .background(Capsule().fill(Color.black.opacity(0.6)))
    }
}

struct PhotoCell: View {
    @Environment(Library.self) private var lib
    let set: PhotoSet
    let proposal: Proposal?
    let selected: Bool
    let isCursor: Bool
    let height: CGFloat

    @State private var hovering = false
    @AppStorage(DisplayPrefs.fileTypes) private var showFileTypes = false

    private var isReject: Bool { self.set.rating == 1 }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous) }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            thumbnail.dragsOut { lib.dragOut(set.id) }
            infoLine
            if let group = lib.comparisonGroup(for: set) {
                let isOrig = (group.original == set.primary.path)
                HStack(spacing: 3) {
                    Image(systemName: isOrig ? "checkmark.shield.fill" : "arrow.triangle.swap")
                    Text(isOrig ? "Original" : "Kopie von \(URL(filePlain: group.original).lastPathComponent)")
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(isOrig ? Theme.original : Theme.proposal)
                .help(!isOrig ? "Kopie von \(group.original)"
                      : group.proposals.count == 1 ? "Davon gibt es 1 Kopie. Das Original bleibt, wenn du die Kopie aussortierst."
                      : "Davon gibt es \(group.proposals.count) Kopien. Das Original bleibt, wenn du die Kopien aussortierst.")
                .padding(.horizontal, 2)
            }
            StarsView(rating: set.rating) { n in lib.rate(n, ids: [set.id]) }
                .opacity(set.rating != nil || hovering || isCursor ? 1 : 0.22)
                .padding(.horizontal, 2)
        }
        .padding(Theme.s1)
        .background(RoundedRectangle(cornerRadius: Theme.radiusM + 2, style: .continuous)
            .fill(Color.primary.opacity(hovering && !selected ? 0.05 : 0)))
        .contentShape(Rectangle())
        .onHover { h in withAnimation(Theme.snappy) { hovering = h } }
        .contextMenu {
            Button("Informationen (\(Shortcuts.label(.infoMenu)))") {
                lib.inspect(set)
            }
            Button("Teilen …") { lib.share(lib.menuTargets(for: set.id)) }
            Button("Pfad in die Zwischenablage kopieren") {
                lib.copyPath(for: set)
            }
            Divider()
            Button("Im Finder zeigen") {
                lib.withFiles { NSWorkspace.shared.activateFileViewerSelecting([set.primary]) }
            }
            Button("Öffnen") {
                lib.withFiles { NSWorkspace.shared.open(set.primary) }
            }
            if let videoURL = (set.isVideo ? set.primary : set.companionVideo) {
                Button("Video abspielen (\(Shortcuts.label(.play)))") {
                    lib.selection = [set.id]
                    lib.cursor = set.id
                    lib.loupeOpen = true
                    lib.playing = true
                }
                Button("Video in QuickTime öffnen") {
                    lib.withFiles { NSWorkspace.shared.open(videoURL) }
                }
            }
            Divider()
            // Wirkt auf das angeklickte Foto bzw. auf die Auswahl, wenn es dazugehört
            let targets = lib.menuTargets(for: set.id)
            Section(targets.count > 1 ? "Auswahl: \(targets.count) Fotos bewerten" : "Dieses Foto bewerten") {
                Button("Aussortieren (\(Shortcuts.label(.reject)))") { lib.rate(1, ids: targets) }
                Button("3 Sterne ★★★") { lib.rate(3, ids: targets) }
                Button("5 Sterne ★★★★★") { lib.rate(5, ids: targets) }
                Button("Bewertung entfernen (0)") { lib.rate(0, ids: targets) }
            }
            Divider()
            Button(targets.count > 1 ? "\(targets.count) löschen …" : "Löschen …", role: .destructive) {
                lib.prepareDelete(ids: targets)
            }
            .disabled(lib.isBusy)
        }
    }

    // MARK: Vorschaubild mit Overlays

    private var thumbnail: some View {
        ThumbnailView(url: set.primary)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .saturation(isReject ? 0.35 : 1)
            .overlay { if isReject { Color.black.opacity(0.32) } }
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            // Statusinfos dauerhaft: grün, 1★ und auf Wunsch der Dateityp (nur Fotos, oder wenn Mehrfachdateien) oben links
            .overlay(alignment: .topLeading) {
                HStack(spacing: 4) {
                    GreenMark(color: set.color)
                    if !showFileTypes {
                        EmptyView()
                    } else if !set.isVideo {
                        TagCapsule(text: set.images.count > 1 ? "\(set.typeLabel) +\(set.images.count - 1)" : set.typeLabel,
                                   tint: Theme.typeColor(set.typeLabel), filled: true)
                    } else if set.images.count > 1 {
                        TagCapsule(text: "+\(set.images.count - 1)", tint: .secondary, filled: true)
                    }
                    if isReject {
                        TagCapsule(text: String(localized: "Aussortiert"), systemImage: "trash", tint: Theme.reject, filled: true)
                            .help("Aussortiert (1★) – wird beim nächsten „Aussortierte löschen …“ gelöscht")
                    }
                }
                .padding(6)
            }
            // Auswahl-Häkchen dauerhaft, Info-Knopf bei Hover oder Cursor
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 4) {
                    if hovering || isCursor {
                        Button {
                            lib.inspect(set)
                        } label: {
                            Image(systemName: "info.circle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(.white, Color.black.opacity(0.55))
                        }
                        .buttonStyle(.plain)
                        .help("Datei-Informationen & EXIF (\(Shortcuts.label(.infoMenu)))")
                        .transition(.opacity)
                    }
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 17))
                            .foregroundStyle(.white, Color.accentColor)
                            .background(Circle().fill(Color.white).padding(2))
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .padding(6)
            }
            .overlay(alignment: .bottomLeading) {
                // Schon erledigt: „Aussortiert“ steht oben, der Vorschlag wäre doppelt
                if let proposal, set.rating != proposal.stars { ProposalBadge(proposal: proposal).padding(6) }
            }
            .overlay(alignment: .bottomTrailing) {
                if set.isVideo {
                    let durStr = set.videoDuration.map { VideoDetector.formatDuration($0) }
                    let label = showFileTypes ? (durStr.map { "\(set.typeLabel) · \($0)" } ?? set.typeLabel) : (durStr ?? String(localized: "Video"))
                    MediaTag(systemImage: set.isLivePhoto ? "livephoto" : "play.fill",
                             text: label,
                             tint: set.isLivePhoto ? Theme.live : .white)
                        .padding(6)
                        .help(set.isLivePhoto ? "iPhone-Fotomodus / Live-Photo Clip" : "Video")
                } else if set.hasCompanionVideo {
                    MediaTag(systemImage: "livephoto", text: "LIVE", tint: Theme.live)
                        .padding(6)
                        .help("Foto mit Live-Photo-Begleitvideo (.MOV)")
                }
            }
            // Auswahl = Akzentring, Cursor = kräftiger Ring
            .overlay {
                if isCursor || selected {
                    shape.inset(by: -3)
                        .strokeBorder(Color.accentColor.opacity(isCursor ? 1 : 0.7), lineWidth: isCursor ? 3 : 2)
                }
            }
            .animation(Theme.snappy, value: selected)
            .animation(Theme.snappy, value: isReject)
    }

    // MARK: Ruhige Zeile unter dem Bild

    private var infoLine: some View {
        HStack(spacing: 4) {
            if set.isLivePhoto && !set.isVideo {
                Image(systemName: "livephoto")
                    .font(.caption2)
                    .foregroundStyle(Theme.live)
                    .help("Live-Photo")
            }
            Text(set.displayName)
                .font(.callout)
                .foregroundStyle(isReject ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Text(formatBytes(set.totalSize))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .help(sizeHelp(set))
        }
        .padding(.horizontal, 2)
        .padding(.top, 2)
    }
}

// MARK: - Duplikate Nebeneinander

struct DuplicatePairsList: View {
    @Environment(Library.self) private var lib
    /// Tastaturfokus zurück an die Ansicht (nach Klick auf eine Karte)
    let takeFocus: () -> Void

    var body: some View {
        let activeGroup = lib.comparisonGroup(for: lib.cursorSet)?.id
        VStack(spacing: 0) {
            HStack(spacing: Theme.s2) {
                Text("Mehrere wählen: ⌘-Klick oder ⇧-Klick, alle Kopien mit ⌘A.").foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: Theme.s2)
                Button { lib.withFiles { lib.copyCleanupOpen = true } } label: {
                    Label("Alle Kopien aussortieren …", systemImage: "square.stack.3d.up")
                }
                .disabled(lib.isBusy || lib.isOffline)
                .fixedSize()
                .help("Alle Kopien auf einmal oder nur die aus einem bestimmten Ordner. Von jedem Foto bleibt eines.")
            }
            .font(.callout)
            .padding(.horizontal, Theme.s4)
            .padding(.vertical, Theme.s2)
            Divider()
            list(activeGroup)
        }
        // Eine Auswahl aus dem Raster gilt hier nicht: Darin wären oft Original und Kopie zugleich
        .onAppear { if lib.selection.count > 1, let id = lib.pairNavigation.entry(lib.cursor) { lib.activate(id) } }
    }

    private func list(_ activeGroup: String?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: Theme.s3) {
                    ForEach(lib.visibleComparisonGroups) { group in
                        DuplicatePairRow(group: group, isActive: group.id == activeGroup, takeFocus: takeFocus)
                            .id(group.id)
                    }
                }
                .padding(Theme.s3)
            }
            .onChange(of: lib.pairNavigation, initial: true) { lib.ensurePairCursor() }
            .onChange(of: lib.cursor) { lib.ensurePairCursor() }
            .onChange(of: activeGroup, initial: true) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }
}

struct DuplicatePairRow: View {
    @Environment(Library.self) private var lib
    let group: ComparisonGroup
    /// Enthält die aktive Karte - nur hier wirkt die Taste C
    let isActive: Bool
    let takeFocus: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            // Kopf der Gruppe (knapp - der Platz gehört den Bildern)
            HStack(spacing: Theme.s2) {
                Image(systemName: "square.split.2x1")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.proposal)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Theme.proposal.opacity(0.14)))
                Text(URL(filePlain: group.original).lastPathComponent)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                TagCapsule(text: group.proposals.count == 1 ? String(localized: "1 Kopie") : String(localized: "\(group.proposals.count) Kopien"), systemImage: "doc.on.doc", tint: .secondary)
                Spacer()
                // Liegt ein Exemplar außerhalb des Ordners, geht es nur im großen Vergleich
                if lib.members(of: group) != nil, !lib.isOffline {
                    Button { lib.rejectGroup(group.id) } label: {
                        Label(group.proposals.count == 1 ? "Beide aussortieren" : "Alle \(group.proposals.count + 1) aussortieren", systemImage: "trash")
                    }
                    .controlSize(.small)
                    .disabled(lib.isBusy)
                    .help("Original und Kopien aussortieren, es bleibt kein Exemplar (\(Shortcuts.label(.rejectGroup))). Gelöscht wird erst später und nur mit Rückfrage.")
                }
            }
            // Groß vergleichen, Behalten und Aussortieren stehen in der Aktionsleiste (für die gewählte Karte)

            // Spalten nebeneinander
            HStack(alignment: .top, spacing: Theme.s2) {
                // Original
                DuplicateCard(path: group.original, isOriginal: true, proposal: nil, group: group, takeFocus: takeFocus)
                    .frame(maxWidth: .infinity)

                // Kopie(n)
                ForEach(group.proposals) { p in
                    DuplicateCard(path: p.path, isOriginal: false, proposal: p, group: group, takeFocus: takeFocus)
                        .frame(maxWidth: .infinity)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Theme.s3)
        .cardStyle(radius: Theme.radiusL)
    }
}

/// Ordnerzeile unter einem Foto: ein Klick zeigt genau diese Datei im Finder
struct FinderLink<Label: View>: View {
    @Environment(Library.self) private var lib
    let path: String
    @ViewBuilder let label: Label
    @State private var hovering = false

    var body: some View {
        Button { lib.showInFinder(path) } label: {
            HStack(spacing: 4) {
                label
                Image(systemName: "arrow.up.forward").font(.system(size: 9, weight: .semibold)).opacity(hovering ? 1 : 0)
            }
            .foregroundStyle(hovering ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Im Finder zeigen: \(path)")
        .accessibilityLabel("Im Finder zeigen")
    }
}

struct DuplicateCard: View {
    @Environment(Library.self) private var lib
    let path: String
    let isOriginal: Bool
    let proposal: Proposal?
    let group: ComparisonGroup
    let takeFocus: () -> Void

    /// Von der Platte gelesen - nur für Sets außerhalb des geöffneten Ordners nötig
    @State private var loaded: PhotoSet?
    /// Was dafür spricht, dieses Exemplar zu behalten
    @State private var hints: [OriginalHints.Hint] = []

    /// Sterne ändern sich beim Sichten, dann gelten die Hinweise nicht mehr
    private struct HintKey: Equatable { let group: ComparisonGroup, ratings: [Int?] }
    private var members: [PhotoSet] { ([group.original] + group.proposals.map(\.path)).compactMap { lib.librarySet(for: $0) } }

    var body: some View {
        // Stand der Mediathek zuerst, damit Bewertungen per Taste sofort auf der Karte erscheinen
        let set = lib.librarySet(for: path) ?? loaded
        let isActive = set != nil && lib.cursor == set?.id
        let isSelected = set.map { lib.selection.contains($0.id) } ?? false
        VStack(alignment: .leading, spacing: 6) {
            // Bild so breit wie die Karte (3:2 wie die meisten Kameras), Original/Kopie und Aussortiert liegen darauf
            let thumbShape = RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous)
            Color.black.opacity(0.25)
                .aspectRatio(3 / 2, contentMode: .fit)
                // Im sehr breiten Fenster nicht höher als der Bildschirm erlaubt - die nächste Gruppe bleibt in Sicht
                .frame(maxWidth: .infinity, maxHeight: 560)
                // Bei allen Exemplaren gleich hoch, auch wenn eine Karte darunter eine Zeile mehr hat
                .fixedSize(horizontal: false, vertical: true)
                .overlay {
                    ThumbnailView(url: URL(filePlain: path), size: Thumbnails.pairSize)
                        .saturation(set?.rating == 1 ? 0.35 : 1)
                }
                .overlay { if set?.rating == 1 { Color.black.opacity(0.32) } }
                .clipShape(thumbShape)
                .overlay(thumbShape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                .contentShape(Rectangle())
                .dragsOut { DragOut.shared.begin([URL(fileURLWithPath: path)]) }
                .overlay(alignment: .topLeading) {
                    HStack(spacing: 4) {
                        if isOriginal {
                            TagCapsule(text: String(localized: "Original"), systemImage: "checkmark.shield.fill", tint: Theme.original, filled: true)
                                .help("Bleibt, wenn du die Kopien aussortierst")
                        } else if let proposal, proposal.kind != .duplicate {
                            ProposalBadge(proposal: proposal)
                                .background(.regularMaterial, in: Capsule())
                        } else {
                            TagCapsule(text: String(localized: "Kopie"), systemImage: "doc.on.doc.fill", tint: Theme.proposal)
                                .background(.regularMaterial, in: Capsule())
                        }
                        if set?.rating == 1 {
                            TagCapsule(text: String(localized: "Aussortiert"), systemImage: "trash", tint: Theme.reject, filled: true)
                                .help("Aussortiert (1★) – wird beim nächsten „Aussortierte löschen …“ gelöscht")
                        }
                    }
                    .padding(6)
                }

            // Name, Größe und Info in einer Zeile, darunter Ordner und „Als Original“
            HStack(spacing: 6) {
                if let s = set { GreenMark(color: s.color, size: 12) }
                Text(URL(filePlain: path).lastPathComponent)
                    .font(.callout.bold())
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 2)
                if let s = set {
                    Text(formatBytes(s.primarySize))
                        .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                        .fixedSize()
                }
                Button {
                    lib.inspect(set ?? Scanner.set(containing: URL(fileURLWithPath: path)))
                } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.original)
                }
                .buttonStyle(.plain)
                .help("Datei-Informationen & EXIF (\(Shortcuts.label(.infoMenu)))")
            }
            HStack(spacing: 4) {
                FinderLink(path: path) {
                    Image(systemName: "folder").font(.system(size: 11))
                    Text(folderLabel).font(.subheadline).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 4)
                // Nur, was es bei genau dieser Karte gibt - Aussortieren, Behalten und Vergleichen in der Aktionsleiste
                if !isOriginal {
                    Button {
                        Task { await lib.changeOriginal(in: group.id, to: path) }
                    } label: {
                        Label("Als Original", systemImage: "checkmark.shield")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(lib.isOffline)
                    .tint(Theme.original)
                    .help("Dieses Foto zum Original machen (\(Shortcuts.label(.makeOriginal))). Das bisherige Original gilt dann als Kopie.")
                }
            }
            // Gleich hoch, ob mit oder ohne Knopf
            .frame(minHeight: 22)
            if !hints.isEmpty {
                Label("Dafür spricht: \(hints.map(\.text).joined(separator: ", "))", systemImage: "hand.thumbsup")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        // Original und Kopien gleich hoch, auch wenn nur die Kopie „Als Original“ hat
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(Theme.s2)
        .cardStyle(tint: isOriginal ? Theme.original : nil)
        // Aktive Karte: darauf wirken 1–5, X, A, V und C. Weitere ausgewählte mit dünnerem Rahmen
        .overlay {
            if isActive || isSelected {
                RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous)
                    .inset(by: -3)
                    .strokeBorder(Color.accentColor.opacity(isActive ? 1 : 0.7), lineWidth: isActive ? 3 : 2)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { lib.comparisonID = group.id }
        .onTapGesture {
            if let id = lib.visibleID(for: path) {
                lib.clickPair(id)
            } else {
                lib.notice = String(localized: "Dieses Foto liegt außerhalb der aktuellen Ansicht. Mit Doppelklick siehst du es im großen Vergleich und kannst es dort bearbeiten.")
            }
            takeFocus()
        }
        .contextMenu {
            Button("Informationen (\(Shortcuts.label(.infoMenu)))") {
                lib.inspect(set ?? Scanner.set(containing: URL(fileURLWithPath: path)))
            }
            if let s = set { Button("Pfad in die Zwischenablage kopieren") { lib.copyPath(for: s) } }
            Divider()
            Button("Im Finder zeigen") { lib.showInFinder(path) }
            Button("Öffnen") { lib.withFiles { NSWorkspace.shared.open(URL(fileURLWithPath: path)) } }
        }
        .accessibilityAddTraits(isActive || isSelected ? .isSelected : [])
        .task {
            if lib.librarySet(for: path) == nil { loaded = Scanner.set(containing: URL(fileURLWithPath: path)) }
        }
        .task(id: HintKey(group: group, ratings: members.map(\.rating))) {
            // Nur, wenn alle Exemplare bekannt sind - sonst spräche vielleicht mehr für das fehlende
            guard let all = lib.members(of: group), let own = lib.librarySet(for: path), !lib.isOffline else { hints = []; return }
            let found = await Task.detached(priority: .utility) { OriginalHints.hints(for: own, comparedTo: all.filter { $0.id != own.id }) }.value
            if !Task.isCancelled { hints = found }
        }
    }

    /// Mit so viel vom Pfad, dass sich die Karten der Gruppe unterscheiden
    private var folderLabel: String {
        let dir = { (p: String) in URL(filePlain: p).deletingLastPathComponent().plainPath }
        return FolderLabel.texts(for: ([group.original] + group.proposals.map(\.path)).map(dir))[dir(path)] ?? dir(path)
    }
}

// MARK: - Lösch-Dialog

/// Kennzahl-Kachel in Dialogen
struct MetricTile: View {
    let value: String
    let label: String
    var tint: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.title2.weight(.semibold))
                .foregroundStyle(tint)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.s3)
        .padding(.vertical, Theme.s2)
        .background(RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

/// Farbige Hinweiszeile mit Symbol
struct HintRow: View {
    let systemImage: String
    let tint: Color
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.s2) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
                .frame(width: 16)
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Theme.s3)
        .padding(.vertical, Theme.s2)
        .background(RoundedRectangle(cornerRadius: Theme.radiusS + 2, style: .continuous).fill(tint.opacity(0.1)))
    }
}

/// Vorschaubild im Lösch-Dialog - man soll sehen, was weg kommt, nicht nur Dateinamen
private struct DeletePreview: View {
    let set: PhotoSet

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ThumbnailView(url: set.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 80)
                .clipShape(RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous))
                .overlay(alignment: .bottomTrailing) {
                    if set.isVideo {
                        MediaTag(systemImage: "play.fill",
                                 text: set.videoDuration.map { VideoDetector.formatDuration($0) }, tint: .white)
                            .padding(4)
                    }
                }
            Text(set.displayName).font(.caption2).lineLimit(1).truncationMode(.middle)
            HStack(spacing: 4) {
                Text(formatBytes(set.totalSize)).foregroundStyle(.secondary)
                if let r = set.rating, r >= 2 {
                    Text(String(repeating: "★", count: r)).foregroundStyle(Color.yellow)
                }
            }
            .font(.caption2)
        }
        .help(set.allFiles.map(\.lastPathComponent).joined(separator: "\n"))
    }
}

struct DeleteSheet: View {
    let plan: DeletePlan
    @Environment(Library.self) private var lib
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let toSystem = plan.target == .systemTrash
        VStack(alignment: .leading, spacing: Theme.s3) {
            // Kopf
            HStack(spacing: Theme.s3) {
                Image(systemName: toSystem ? "trash.fill" : "tray.and.arrow.down.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Theme.reject)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Theme.reject.opacity(0.14)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(plan.removesFolder ? "Ordner „\(plan.folder?.lastPathComponent ?? "")“ mit \(MediaCount.text(plan.sets)) löschen?"
                         : toSystem ? "\(MediaCount.text(plan.sets)) löschen?" : "\(MediaCount.text(plan.sets)) in den Session-Trash verschieben?")
                        .font(.title2.bold())
                    Text("Bitte kurz prüfen: Ist etwas dabei, das du behalten willst?")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            // Kennzahlen
            HStack(spacing: Theme.s2) {
                MetricTile(value: "\(plan.sets.count)", label: String(localized: "Fotos und Videos"), tint: Theme.reject)
                MetricTile(value: "\(plan.fileCount)", label: String(localized: "Dateien insgesamt"))
                MetricTile(value: formatBytes(plan.bytes), label: String(localized: "Größe"))
            }

            // Hinweise
            if let folder = plan.folder {
                if plan.removesFolder {
                    HintRow(systemImage: "checkmark.seal.fill", tint: .green,
                            text: String(localized: "Alles darin liegt genau gleich auch im verglichenen Ordner und bleibt dort. Der Ordner kommt als Ganzes in den Papierkorb."))
                } else {
                    HintRow(systemImage: "folder", tint: .orange,
                            text: String(localized: "Nur die Fotos werden gelöscht, der Ordner „\(folder.lastPathComponent)“ bleibt. Darin liegt noch:") + " "
                                + plan.folderLeftovers.prefix(4).map(\.lastPathComponent).joined(separator: ", ")
                                + (plan.folderLeftovers.count > 4 ? " " + String(localized: "und \(plan.folderLeftovers.count - 4) weitere.") : "."))
                }
            }
            if !plan.sources.isEmpty {
                HintRow(systemImage: "checkmark.seal.fill", tint: .green,
                        text: String(localized: "Zu jeder dieser Dateien ist das RAW noch da und bleibt. Was du in den Dateien selbst weiterbearbeitet hast, ist danach weg."))
            }
            if !plan.cloudSets.isEmpty {
                HintRow(systemImage: "icloud", tint: Theme.reject,
                        text: String(localized: "\(MediaCount.text(plan.cloudSets)) in \(joinedWithAnd(plan.cloudNames)): Beim Löschen verschwinden sie auch auf deinen anderen Geräten. Nur hier Platz schaffen? Dann abbrechen und im Finder Rechtsklick → „Download entfernen“.")
                            + (plan.cloudOnlyCount > 0 ? " " + String(localized: "\(plan.cloudOnlyCount) davon belegen auf diesem Mac gar keinen Platz.") : ""))
            }
            if !plan.lastCopies.isEmpty {
                let names = plan.lastCopies.prefix(3).map { $0.joined(separator: " + ") }.joined(separator: ", ")
                HintRow(systemImage: "exclamationmark.triangle.fill", tint: Theme.reject,
                        text: (plan.lastCopies.count == 1 ? String(localized: "Achtung: Ein Foto wäre danach ganz weg.") : String(localized: "Achtung: \(plan.lastCopies.count) Fotos wären danach ganz weg."))
                            + " " + String(localized: "Original und Kopien werden zusammen gelöscht: \(names + (plan.lastCopies.count > 3 ? " …" : "")). Willst du eines behalten, brich ab und klicke dort auf „Behalten“."))
            }
            let good = plan.sets.filter { ($0.rating ?? 0) >= 3 }
            if !good.isEmpty {
                HintRow(systemImage: "star.fill", tint: .orange,
                        text: String(localized: "Achtung: \(MediaCount.text(good)) mit 3 oder mehr Sternen dabei."))
            }
            if !plan.variants.isEmpty {
                HintRow(systemImage: "square.stack.3d.up", tint: Theme.original,
                        text: plan.variants.count == 1 ? String(localized: "Inklusive 1 Landscape-Post-Variante, die nur auf diese Bilder verweist.")
                            : String(localized: "Inklusive \(plan.variants.count) Landscape-Post-Varianten, die nur auf diese Bilder verweisen."))
            }
            if !plan.sharedVariants.isEmpty {
                HintRow(systemImage: "link", tint: .orange,
                        text: (plan.sharedVariants.count == 1 ? String(localized: "1 Variante verweist auch auf andere Bilder und bleibt erhalten:")
                               : String(localized: "\(plan.sharedVariants.count) Varianten verweisen auch auf andere Bilder und bleiben erhalten:")) + " "
                            + plan.sharedVariants.map(\.lastPathComponent).joined(separator: ", "))
            }
            if !plan.networkTrash.isEmpty {
                let ziele = Set(plan.networkTrash.values.map(\.path)).sorted().joined(separator: ", ")
                HintRow(systemImage: "externaldrive.connected.to.line.below", tint: .orange,
                        text: String(localized: "\(MediaCount.text(plan.sets.filter { plan.networkTrash[$0.id] != nil })) auf einem Netzlaufwerk ohne Papierkorb. Sie werden mit ihrer Ordnerstruktur nach \(ziele) verschoben (nur umbenannt, nichts kopiert). Endgültig löschen: diesen Ordner später im Finder löschen."))
            }
            if !plan.skipped.isEmpty {
                HintRow(systemImage: "exclamationmark.triangle.fill", tint: .orange,
                        text: String(localized: "\(MediaCount.text(plan.skipped)) übersprungen (schon in einem Trash-Ordner oder in keiner Session)."))
            }

            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: Theme.s2)], spacing: Theme.s2) {
                    ForEach(plan.sets) { DeletePreview(set: $0) }
                }
                .padding(Theme.s2)
                if !plan.variants.isEmpty {
                    Text("Dazu: \(plan.variants.map(\.lastPathComponent).joined(separator: ", "))")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding([.horizontal, .bottom], Theme.s2)
                }
            }
            .frame(height: 260)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: toSystem ? "arrow.uturn.backward.circle" : "info.circle")
                Text(toSystem
                     ? String(localized: "Du kannst alles aus dem Papierkorb zurücklegen, bis du ihn leerst. Erst dann wird auch Platz frei.")
                     : ([String(localized: "Die Dateien werden in den Trash-Ordner der jeweiligen Session verschoben.")]
                        + Erweiterungen.begleitordner.map { String(localized: "Dateien aus „\($0.name)“ kommen nach Trash/\($0.name).") })
                        .joined(separator: " "))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.caption).foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(toSystem ? "In den Papierkorb" : "Verschieben", role: .destructive) {
                    lib.execute(plan)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.reject)
                .disabled(plan.sets.isEmpty)
            }
            .controlSize(.large)
        }
        .padding(Theme.s5)
        .frame(width: 640)
    }
}

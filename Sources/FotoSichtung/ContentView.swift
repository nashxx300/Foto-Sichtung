import FotoSichtungCore
import SwiftUI

func formatBytes(_ bytes: Int64) -> String {
    // Der Formatter schreibt sonst „Zero KB“
    bytes <= 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

struct ContentView: View {
    @Environment(Library.self) private var lib
    @Environment(\.openWindow) private var openWindow
    /// Ein Ordner wird gerade aus dem Finder über das Fenster gezogen
    @State private var dropTargeted = false

    var body: some View {
        @Bindable var lib = lib
        NavigationSplitView {
            Sidebar().navigationSplitViewColumnWidth(min: 260, ideal: 290)
        } detail: {
            ZStack {
                if lib.root == nil {
                    ContentUnavailableView {
                        Label("Womit möchtest du anfangen?", systemImage: "photo.on.rectangle.angled")
                    } description: {
                        Text("Wähle einen Ordner. Danach siehst du, was dort am meisten Platz belegt. Gelöscht wird nie etwas ohne Rückfrage.")
                    } actions: {
                        VStack(spacing: Theme.s3) {
                            if let disk = DiskSpace(of: FileManager.default.homeDirectoryForCurrentUser) { DiskBar(disk: disk).frame(width: 330) }
                            HStack(spacing: Theme.s3) {
                                Button("Bilder") { lib.open(Library.pictures) }
                                    .buttonStyle(.borderedProminent)
                                Button("Downloads") { lib.open(Library.downloads) }
                                Button { lib.chooseFolder() } label: { Text("Anderer Ordner …").fixedSize() }
                            }
                            .controlSize(.large)
                            Button("Zwei Ordner vergleichen …") { lib.openFolderCompare() }
                                .controlSize(.large)
                            Button("Kurzanleitung lesen") { openWindow(id: HelpView.windowID) }
                                .buttonStyle(.link)
                        }
                        .fixedSize()
                    }
                } else if !lib.isOffline && !lib.isScanning && !lib.isCurrentRootReachable {
                    ContentUnavailableView {
                        Label("Laufwerk nicht verbunden", systemImage: "externaldrive.badge.xmark")
                    } description: {
                        Text(lib.unreachableDescription)
                    } actions: {
                        if let drive = lib.connectableDrive {
                            Button("Im Finder verbinden (\(drive.name))") { lib.connectCurrentRoot() }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.large)
                            Button("Bilder auf diesem Mac öffnen") { lib.open(Library.pictures) }
                        } else {
                            Button("Bilder auf diesem Mac öffnen") { lib.open(Library.pictures) }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.large)
                        }
                        Button("Anderen Ordner wählen …") { lib.chooseFolder() }
                    }
                } else if lib.showOverview && (lib.isScanning || !lib.sets.isEmpty) {
                    OverviewView()
                } else if lib.visible.isEmpty && !lib.isScanning {
                    EmptyFolderView()
                } else {
                    PhotoGrid()
                }
                if lib.loupeOpen { LoupeView() }
            }
            // Über der Aktionsleiste bzw. der Bedienleiste der Großansicht
            .overlay(alignment: .bottom) { NoticeOverlay().padding(.horizontal, Theme.s4).padding(.bottom, 124) }
            .safeAreaInset(edge: .top, spacing: 0) {
                if let summary = lib.deleteSummary, !lib.loupeOpen { DeleteSummaryBanner(summary: summary) }
            }
            // Die Spalte wird auch mit Breite 0 vermessen. Umbrechender Text im Banner meldet dann eine riesige Mindesthöhe,
            // und der Fensterinhalt ragt oben und unten aus dem Fenster (Fußleiste und letzte Zeile unerreichbar).
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .searchable(text: $lib.nameFilter, placement: .toolbar, prompt: "Name suchen …")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    // „Platz schaffen“ steht in der Seitenleiste; auf der Startseite ist hier nichts gewählt
                    Picker("Darstellung", selection: Binding<Library.Page?>(
                        get: { lib.showOverview ? nil : lib.page },
                        set: { if let p = $0 { lib.page = p } })) {
                        Label("Raster", systemImage: "square.grid.3x3").tag(Library.Page?.some(.grid))
                        Label("Nebeneinander", systemImage: "square.split.2x1").tag(Library.Page?.some(.pairs))
                    }
                    .pickerStyle(.segmented)
                    .help("Darstellung: Raster (\(Shortcuts.label(.grid))) oder Kopien nebeneinander (\(Shortcuts.label(.pairs)))")
                    .disabled(lib.root == nil)
                }

                ToolbarItem(placement: .primaryAction) {
                    FilterButton().disabled(lib.root == nil || lib.showOverview)
                }

                ToolbarItem(placement: .primaryAction) {
                    SortMenu().disabled(lib.showOverview)
                }

                ToolbarItem(placement: .primaryAction) {
                    HStack(spacing: Theme.s1) {
                        Image(systemName: "photo").font(.system(size: 9)).foregroundStyle(.secondary)
                        Slider(value: $lib.thumbSize, in: 120...380)
                            .controlSize(.small)
                            .frame(width: 110)
                        Image(systemName: "photo").font(.system(size: 14)).foregroundStyle(.secondary)
                    }
                    .help("Größe der Vorschaubilder")
                    .disabled(lib.showOverview)
                }

                ToolbarItem(placement: .primaryAction) {
                    Button {
                        openWindow(id: HelpView.windowID)
                    } label: {
                        Label("Hilfe", systemImage: "questionmark.circle")
                    }
                    .help("Kurzanleitung und Tastenkürzel (\(Shortcuts.label(.help)))")
                }

                // Wie in Finder und Fotos ganz rechts: blendet die Info-Spalte ein und aus
                ToolbarItem(placement: .primaryAction) {
                    Toggle(isOn: Binding(get: { lib.infoPanelOpen }, set: { _ in lib.toggleInfo() })) {
                        Label("Informationen", systemImage: "info.circle")
                    }
                    .help("Informationen zum gewählten Foto ein- und ausblenden (\(Shortcuts.label(.infoMenu)))")
                    .disabled(lib.root == nil || lib.showOverview)
                }
            }
            .inspector(isPresented: Binding(get: { lib.infoPanelOpen && !lib.showOverview && lib.root != nil },
                                            set: { lib.infoPanelOpen = $0 })) {
                InfoPanel().inspectorColumnWidth(min: 280, ideal: 320, max: 460)
            }
            // Ordner aus dem Finder ins Fenster ziehen = öffnen
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first, !lib.toolOpen, lib.sessionCopy == nil, lib.comparisonID == nil,
                      (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return false }
                lib.open(url)
                return true
            } isTargeted: { dropTargeted = $0 }
            .overlay {
                if dropTargeted, !lib.toolOpen, lib.comparisonID == nil, lib.sessionCopy == nil {
                    RoundedRectangle(cornerRadius: Theme.radiusL, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 3)
                        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.radiusL, style: .continuous))
                        .overlay { Label("Ordner öffnen", systemImage: "folder.badge.plus").font(.title2.weight(.semibold)) }
                        .padding(Theme.s2)
                        .allowsHitTesting(false)
                }
            }
        }
        // Sonst lösten A, V, C … der verdeckten Ansicht weiter aus
        .disabled(lib.toolOpen || lib.sessionCopy != nil)
        .overlay {
            if let m = lib.folderCompare { FolderCompareView(model: m) }
            if lib.qualityOpen, let m = lib.quality { QualityView(model: m) }
            if lib.seriesOpen { SeriesView(model: lib.series) }
        }
        .overlay {
            // Über dem ganzen Fenster (auch der Seitenleiste), damit vier Spalten Platz haben
            if lib.comparisonID != nil { ComparisonView() }
        }
        .sheet(item: $lib.deletePlan) { DeleteSheet(plan: $0) }
        .sheet(item: $lib.sessionCopy) { SessionCopySheet(model: $0) }
        .sheet(item: $lib.pipelineStep) { PipelineSheet(step: $0) }
        .sheet(isPresented: $lib.copyCleanupOpen) { CopyCleanupSheet() }
        .sheet(isPresented: $lib.orphanSheet) { OrphanSheet() }
        .sheet(isPresented: $lib.offlineSheet) { OfflineSheet() }
        .sheet(item: $lib.marksReview, onDismiss: nil) { MarksSheet(check: $0) }
        .sheet(isPresented: $lib.offlineManager) { OfflineManager() }
        // Kommt man aus einem anderen Programm zurück, kann ein Laufwerk da oder weg sein
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in lib.refreshOfflineFolders() }
        .sheet(item: $lib.inspectingSet) { FileInfoSheet(set: $0) }
        .confirmationDialog("\(lib.proposalsInViewCount) Vorschläge auf einmal übernehmen?",
                            isPresented: $lib.confirmAcceptAll, titleVisibility: .visible) {
            Button("Alle übernehmen", role: .destructive) { Task { await lib.acceptAllProposalsInView() } }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Kopien und andere Vorschläge werden nur aussortiert, noch nicht gelöscht. Original-RAWs und Live-Fotos werden zur Sicherheit übersprungen. Rückgängig geht mit ⌘Z.")
        }
        .confirmationDialog("Auch das letzte Exemplar aussortieren?",
                            isPresented: Binding(get: { lib.lastCopyQuestion != nil }, set: { if !$0 { lib.lastCopyQuestion = nil } }),
                            titleVisibility: .visible, presenting: lib.lastCopyQuestion) { q in
            Button("Aussortieren", role: .destructive) { q.reject() }
            Button("Abbrechen", role: .cancel) {}
        } message: { q in
            Text("Das Original ist schon aussortiert. Kommt „\(q.name)“ auch weg, bleibt von diesem Foto keines. Gelöscht wird erst später und nur mit Rückfrage.")
        }
        .alert("Fehler", isPresented: Binding(get: { lib.errorMessage != nil }, set: { if !$0 { lib.errorMessage = nil } })) {
            Button("OK") { lib.errorMessage = nil }
        } message: {
            Text(lib.errorMessage ?? "")
        }
    }
}

/// Info-Spalte rechts: Angaben zum gewählten Foto, läuft beim Blättern mit
private struct InfoPanel: View {
    @Environment(Library.self) private var lib

    var body: some View {
        if let s = lib.cursorSet {
            FileInfoSheet(set: s, inPanel: true)
        } else {
            ContentUnavailableView("Kein Foto gewählt", systemImage: "info.circle",
                                   description: Text("Klicke ein Foto an, um hier mehr darüber zu sehen."))
        }
    }
}

/// Leere Ansicht: erklärt, warum nichts zu sehen ist, und bietet den passenden Ausweg an
private struct EmptyFolderView: View {
    @Environment(Library.self) private var lib

    var body: some View {
        if lib.sets.isEmpty, !lib.excludedSets.isEmpty {
            ContentUnavailableView {
                Label("Alle Ordner sind abgewählt", systemImage: "checklist.unchecked")
            } description: {
                Text("Setz links bei „Unterordner“ ein Häkchen bei den Ordnern, die du durchsehen willst.")
            } actions: {
                Button("Alle mitnehmen") { lib.includeAll(true) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
        } else if lib.onlyDuplicates, lib.copiesPending {
            SearchingCopiesView()
        } else if !lib.sets.isEmpty {
            ContentUnavailableView {
                Label("Alles ausgeblendet", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("In diesem Ordner sind \(lib.folderCountText), aber keines passt zu den gewählten Filtern.")
            } actions: {
                Button("Zurück zu „Platz schaffen“") { lib.page = .overview }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                Button("Alle Fotos zeigen") { lib.resetFilters() }
            }
        } else if let library = lib.photosLibraries.first {
            ContentUnavailableView {
                Label("Deine Fotos liegen in der Fotos-App", systemImage: "photo.stack")
            } description: {
                Text("In diesem Ordner ist nur „\(library.deletingPathExtension().lastPathComponent)“, die Mediathek von Apple Fotos. Aufräumen geht dort am sichersten: In der Seitenleiste der Fotos-App gibt es „Duplikate“ und „Videos“. Gelöschtes bleibt dort noch 30 Tage unter „Zuletzt gelöscht“ und belegt so lange Platz.")
            } actions: {
                Button("Fotos-App öffnen") { NSWorkspace.shared.open(library) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                Button("Downloads aufräumen") { lib.open(Library.downloads) }
                Button("Anderer Ordner …") { lib.chooseFolder() }
            }
        } else {
            ContentUnavailableView {
                Label("Keine Fotos gefunden", systemImage: "photo.on.rectangle.angled")
            } description: {
                Text("In diesem Ordner sind keine Fotos oder Videos.")
            } actions: {
                Button("Anderer Ordner …") { lib.chooseFolder() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
        }
    }
}

/// Doppelte Fotos werden erst gesucht, wenn die Fotos schon zu sehen sind
struct SearchingCopiesView: View {
    @Environment(Library.self) private var lib

    var body: some View {
        ContentUnavailableView {
            Label("Suche doppelte Fotos …", systemImage: "doc.on.doc")
        } description: {
            Text(lib.rootIsLocal ? "Das kann etwas dauern. Du kannst inzwischen schon alle Fotos durchsehen."
                 : "Auf dem Netzlaufwerk dauert das etwas. Du kannst inzwischen schon alle Fotos durchsehen.")
        } actions: {
            if let c = lib.copyProgress, c.total > 0 {
                VStack(spacing: Theme.s2) {
                    ProgressView(value: Double(c.done), total: Double(c.total)).frame(width: 220)
                    Text(lib.loadText ?? "")
                    if let time = lib.loadTime { Text(time) }
                }
                .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            } else {
                ProgressView().controlSize(.small)
            }
            Button("Alle Fotos zeigen") { lib.resetFilters() }
        }
    }
}

/// Nach dem Löschen: sagt, dass erst das Leeren des Papierkorbs Platz schafft
struct DeleteSummaryBanner: View {
    @Environment(Library.self) private var lib
    let summary: DeleteSummary

    var body: some View {
        HStack(spacing: Theme.s3) {
            Image(systemName: "trash.circle.fill").font(.title).foregroundStyle(Color.green)
            VStack(alignment: .leading, spacing: 2) {
                Text(summary.title).font(.headline)
                Text(summary.detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Theme.s2)
            if let folder = summary.folder {
                Button(summary.button) { NSWorkspace.shared.open(folder) }
                    .buttonStyle(.borderedProminent)
            }
            Button { lib.deleteSummary = nil } label: {
                Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Hinweis schließen")
            .accessibilityLabel("Hinweis schließen")
        }
        .padding(Theme.s3)
        .cardStyle(tint: .green)
        .padding(.horizontal, Theme.s3)
        .padding(.top, Theme.s2)
    }
}

/// Sortierung als ein Menü: Feld + Richtung
private struct SortMenu: View {
    @Environment(Library.self) private var lib

    private static let fieldHelp = String(localized: "Sortieren nach Name, belegtem Speicher oder Änderungsdatum")
    private static let descendingHelp = String(localized: "Absteigend: Z→A, größte bzw. neueste zuerst")
    private static let ascendingHelp = String(localized: "Aufsteigend: A→Z, kleinste bzw. älteste zuerst")

    var body: some View {
        @Bindable var lib = lib
        Menu {
            Picker("Sortieren nach", selection: $lib.sortField) {
                ForEach(SortField.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline)
            .help(Self.fieldHelp)

            Picker("Richtung", selection: $lib.sortDescending) {
                Label("Aufsteigend", systemImage: "arrow.up").tag(false)
                    .help(Self.ascendingHelp)
                Label("Absteigend", systemImage: "arrow.down").tag(true)
                    .help(Self.descendingHelp)
            }
            .pickerStyle(.inline)
        } label: {
            // Kurz, damit es auch im schmalen Fenster nicht abgeschnitten wird
            Label(lib.sortField.shortLabel, systemImage: lib.sortDescending ? "arrow.down" : "arrow.up")
                .labelStyle(.titleAndIcon)
                .accessibilityLabel(lib.sortDescending ? "Sortierung: \(lib.sortField.shortLabel), absteigend" : "Sortierung: \(lib.sortField.shortLabel), aufsteigend")
        }
        // Sonst kürzt die Werkzeugleiste den Titel auf „Grö…“
        .fixedSize()
        .help("\(Self.fieldHelp)\n\(lib.sortDescending ? Self.descendingHelp : Self.ascendingHelp)")
    }
}

// MARK: - Sterne

struct StarsView: View {
    let rating: Int?
    var onSet: ((Int) -> Void)?

    @State private var hovered: Int?

    var body: some View {
        if let r = rating, r < 0 {
            TagCapsule(text: String(localized: "Abgelehnt"), systemImage: "xmark.circle", tint: Theme.reject)
        } else {
            let current = rating ?? 0
            // Beim Überfahren (nur wenn bewertbar) die künftige Bewertung andeuten
            let shown = hovered ?? current
            HStack(spacing: 2) {
                ForEach(1...5, id: \.self) { n in
                    let filled = n <= shown
                    Image(systemName: filled ? "star.fill" : "star")
                        .foregroundStyle(color(filled: filled, shown: shown))
                        .scaleEffect(hovered == n ? 1.15 : 1)
                        .contentTransition(.symbolEffect(.replace))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            hovered = nil  // sofort die echte Bewertung zeigen
                            onSet?(n == rating ? 0 : n)
                        }
                        .onHover { inside in
                            guard onSet != nil else { return }
                            withAnimation(Theme.snappy) {
                                if inside { hovered = n } else if hovered == n { hovered = nil }
                            }
                        }
                }
            }
            .font(.caption)
            .animation(Theme.snappy, value: rating)
            // VoiceOver: „Bewertung, 3 Sterne“, mit Auf/Ab (bzw. VO+Pfeil) änderbar
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Bewertung")
            .accessibilityValue(current == 0 ? "keine Sterne" : current == 1 ? "1 Stern, aussortiert" : "\(current) Sterne")
            .accessibilityAdjustableAction { direction in
                guard let onSet else { return }
                switch direction {
                case .increment: onSet(min(current + 1, 5))
                case .decrement: onSet(max(current - 1, 0))
                @unknown default: break
                }
            }
        }
    }

    private func color(filled: Bool, shown: Int) -> Color {
        guard filled else { return Color.secondary.opacity(0.45) }
        return shown == 1 ? Theme.reject : Color.yellow
    }
}

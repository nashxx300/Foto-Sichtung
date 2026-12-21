import FotoSichtungCore
import SwiftUI

// MARK: - Seitenleiste

/// Links nur, was man anschauen will: die Aufräum-Themen des Ordners, seine Unterordner und andere Orte.
/// Feinere Filter (Aufnahmeart, Bewertung, Größe, Dateitypen) stehen im Filter-Knopf der Werkzeugleiste.
struct Sidebar: View {
    @Environment(Library.self) private var lib
    // Zugeklappte Abschnitte bleiben zugeklappt, auch nach einem Neustart
    @AppStorage("sidebarTopicsOpen") private var topicsOpen = true
    @AppStorage("sidebarSubfoldersOpen") private var subfoldersOpen = true
    @AppStorage("sidebarPlacesOpen") private var placesOpen = true

    var body: some View {
        List {
            if let root = lib.root {
                Section {
                    if topicsOpen {
                        FolderTitle(root: root)
                        FolderHints()
                        TopicRows()
                    }
                } header: {
                    SectionToggle(title: "Aufräumen", open: $topicsOpen)
                }
                if lib.scannedFolders.count > 1 || !lib.excludedSets.isEmpty {
                    Section {
                        if subfoldersOpen { SubfolderRows() }
                    } header: {
                        SectionToggle(title: "Unterordner", open: $subfoldersOpen)
                    }
                }
            }
            Section {
                if placesOpen { PlaceRows() }
            } header: {
                SectionToggle(title: "Orte", open: $placesOpen)
            }
        }
        .listStyle(.sidebar)
    }
}

/// Abschnittsüberschrift zum Auf- und Zuklappen. Der Pfeil ist immer zu sehen (der von macOS erst beim Überfahren),
/// und die ganze Überschrift lässt sich anklicken.
private struct SectionToggle: View {
    let title: LocalizedStringKey
    @Binding var open: Bool

    var body: some View {
        Button {
            withAnimation(Theme.snappy) { open.toggle() }
        } label: {
            HStack {
                Text(title)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .rotationEffect(.degrees(open ? 90 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(open ? "Abschnitt zuklappen" : "Abschnitt aufklappen")
        .accessibilityLabel(title)
        .accessibilityValue(open ? "aufgeklappt" : "zugeklappt")
    }
}

/// Eine Zeile der Seitenleiste: Symbol, Name, Zahl; gewählt wie in Finder und Fotos
private struct SidebarRow<Accessory: View>: View {
    let title: String
    /// nil = ohne Symbol
    let systemImage: String?
    var tint: Color = .accentColor
    var count: Int?
    var selected = false
    var busy = false
    var help: String?
    let action: () -> Void
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.s2) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .foregroundStyle(selected ? Color.white : tint)
                        .frame(width: 20)
                }
                Text(title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: Theme.s1)
                accessory()
                if busy { ProgressView().controlSize(.mini) }
                if let count {
                    Text(count.formatted())
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(selected ? Color.white.opacity(0.85) : Color.secondary)
                }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(selected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help ?? title)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(count.map { "\(title), \($0)" } ?? title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private extension SidebarRow where Accessory == EmptyView {
    init(_ title: String, systemImage: String, tint: Color = .accentColor, count: Int? = nil, selected: Bool = false,
         busy: Bool = false, help: String? = nil, action: @escaping () -> Void) {
        self.init(title: title, systemImage: systemImage, tint: tint, count: count, selected: selected, busy: busy,
                  help: help, action: action, accessory: { EmptyView() })
    }
}

/// Name des geöffneten Ordners, darunter wie viel darin liegt. Der volle Pfad steht im Hilfetext. „Wechseln“ steht hier
/// oben, weil „Orte“ bei vielen Unterordnern weit unten liegt.
private struct FolderTitle: View {
    @Environment(Library.self) private var lib
    let root: URL

    var body: some View {
        HStack(spacing: Theme.s2) {
            Image(systemName: "folder.fill")
                .font(.title2)
                .foregroundStyle(Color.accentColor.gradient)
            VStack(alignment: .leading, spacing: 1) {
                Text(Library.folderName(root))
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(lib.isScanning ? "Wird eingelesen …" : "\(lib.folderCountText) · \(formatBytes(lib.folderTotal.bytes))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .help(root.path)
            .accessibilityElement(children: .combine)
            Spacer(minLength: Theme.s1)
            Button("Wechseln …") { lib.chooseFolder() }
                .controlSize(.small)
                .fixedSize()
                .help("Einen anderen Ordner öffnen (⌘O)")
                .accessibilityLabel("Anderen Ordner öffnen")
        }
        .padding(.vertical, Theme.s1)
    }
}

/// Hinweise zum geöffneten Ordner: Cloud (Löschen wirkt überall), Fotos-Mediathek, Kopie einer grünen Auswahl
private struct FolderHints: View {
    @Environment(Library.self) private var lib

    var body: some View {
        if let cloud = lib.rootCloud {
            hint("icloud", .orange, String(localized: "Liegt in \(cloud.name). Was du hier löschst, verschwindet auf allen deinen Geräten."))
        }
        if let library = lib.photosLibraries.first, !lib.sets.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                hint("photo.stack", .secondary, String(localized: "Die Mediathek der Fotos-App wird hier nicht mit durchsucht."))
                Button("Fotos-App öffnen") { NSWorkspace.shared.open(library) }.buttonStyle(.link).font(.caption)
            }
        }
        if let text = lib.excludedText {
            VStack(alignment: .leading, spacing: 2) {
                // Eigene Zeilen statt Umbruch: Die Liste passt die Höhe einer dazugekommenen Zeile nicht an und kürzt sonst
                ForEach(text.components(separatedBy: " · "), id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                Button("Alle mitnehmen") { lib.includeAll(true) }.buttonStyle(.link).font(.caption).disabled(!lib.canChooseFolders)
            }
        }
        if lib.rootIsGreenSelection {
            VStack(alignment: .leading, spacing: 2) {
                hint("flag.fill", Theme.green, String(localized: "Das ist eine Kopie. Was du hier änderst, ändert das Original nicht."))
                if let source = lib.greenSourceSession {
                    Button("Ursprüngliche Session öffnen") { lib.open(source) }.buttonStyle(.link).font(.caption)
                }
            }
        }
    }

    private func hint(_ symbol: String, _ tint: Color, _ text: String) -> some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol).foregroundStyle(tint)
        }
        .font(.caption)
    }
}

/// Aufräum-Themen - dieselben wie die Kacheln von „Platz schaffen“. Leere Themen bleiben weg.
private struct TopicRows: View {
    @Environment(Library.self) private var lib
    @State private var explainProposals = false

    var body: some View {
        let active = lib.activeTopic
        let counts = lib.topicCounts
        SidebarRow(String(localized: "Platz schaffen"), systemImage: "house", count: nil, selected: lib.showOverview,
                   help: String(localized: "Was im Ordner wie viel Platz belegt (⌘0)")) { lib.page = .overview }
        SidebarRow(String(localized: "Alle Fotos und Videos"), systemImage: "square.grid.3x3", count: lib.sets.count,
                   selected: active == .everything) { lib.show(.everything) }

        if lib.duplicateSetsCount > 0 || active == .copies {
            SidebarRow(String(localized: "Doppelte Fotos"), systemImage: "doc.on.doc", tint: Theme.proposal, count: lib.duplicateProposalsCount,
                       selected: active == .copies,
                       help: String(localized: "Kopien und ihre Originale nebeneinander. Die Zahl zählt die Kopien.")) { lib.show(.copies) }
        }
        // Sind alle Vorschläge Kopien, wäre das zweimal dasselbe
        if lib.proposals.count > lib.duplicateProposalsCount || active == .proposals {
            SidebarRow(String(localized: "Alle Vorschläge"), systemImage: "sparkles", tint: Theme.proposal, count: lib.proposals.count,
                       selected: active == .proposals,
                       help: String(localized: "Kopien und andere Vorschläge zum Aussortieren")) { lib.show(.proposals) }
        }
        if active == .copies || active == .proposals { proposalDetails }

        if counts.videos > 0 || active == .videos || active == .largeVideos {
            SidebarRow(String(localized: "Videos"), systemImage: "video", tint: Theme.video, count: counts.videos,
                       selected: active == .videos || active == .largeVideos,
                       help: String(localized: "Alle Videos, die größten zuerst")) { lib.show(.videos) }
        }
        if counts.screenshots > 0 || lib.isAnalyzingScreenshots || active == .screenshots {
            SidebarRow(String(localized: "Bildschirmfotos"), systemImage: "camera.viewfinder", tint: .teal,
                       count: lib.isAnalyzingScreenshots ? nil : counts.screenshots,
                       selected: active == .screenshots, busy: lib.isAnalyzingScreenshots) { lib.show(.screenshots) }
        }
        if !lib.rootIsGreenSelection {
            if !lib.series.series.isEmpty {
                SidebarRow(String(localized: "Serienaufnahmen"), systemImage: "square.stack.3d.down.right", tint: Theme.series, count: lib.openSeries.series,
                           selected: lib.seriesOpen, busy: lib.series.progress != nil,
                           help: String(localized: "Fotos, die kurz hintereinander entstanden sind. Die Zahl zeigt offene Serien.")) { lib.openSeriesView() }
                    .disabled(lib.isScanning || lib.isBusy)
            }
            qualityRow
        }
        if lib.greenCount > 0 || active == .green {
            SidebarRow(String(localized: "Grün markiert"), systemImage: "flag", tint: Theme.green, count: lib.greenCount,
                       selected: active == .green, busy: lib.isCompletingColors,
                       help: String(localized: "Fotos, die in \(Erweiterungen.fotoprogramme) grün markiert sind")) { lib.show(.green) }
            if active == .green, lib.greenSession != nil {
                Button { lib.openSessionCopy() } label: {
                    Label("Grüne als Session kopieren …", systemImage: "square.on.square")
                }
                .controlSize(.small)
                .disabled(!lib.canCopyGreenSelection)
                .help("Kopiert die grünen Fotos mit Bearbeitungen und Exporten in eine eigene Session. Hier ändert sich nichts.")
            }
        }
        if counts.rejected > 0 || active == .rejected {
            SidebarRow(String(localized: "Aussortiert"), systemImage: "trash", tint: Theme.reject, count: counts.rejected,
                       selected: active == .rejected,
                       help: String(localized: "Schon aussortiert, aber noch nicht gelöscht")) { lib.show(.rejected) }
        }
    }

    /// Woher die Vorschläge kommen und alle auf einmal erledigen - nur, solange man sie ansieht
    @ViewBuilder private var proposalDetails: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(lib.proposalOrigins, id: \.self) { Text($0).foregroundStyle(.secondary) }
            Button("Wie kommt das zustande?") { explainProposals = true }
                .buttonStyle(.link)
                .popover(isPresented: $explainProposals, arrowEdge: .trailing) { ProposalExplanation() }
        }
        .font(.caption)
        .padding(.leading, 34)

        if lib.proposalsInViewCount > 1 {
            Menu {
                Button("Alle \(lib.proposalsInViewCount) Vorschläge übernehmen …") { lib.confirmAcceptAll = true }
                Button("Alle \(lib.proposalsInViewCount) behalten") { lib.discardAllProposalsInView() }
            } label: {
                Label("Alle \(lib.proposalsInViewCount) auf einmal", systemImage: "square.stack.3d.up")
            }
            .controlSize(.small)
            .padding(.leading, 34)
        }
    }

    /// Wie die Kachel auf „Platz schaffen“: suchen, Fortschritt, Ergebnis öffnen
    @ViewBuilder private var qualityRow: some View {
        let m = lib.quality
        let searching = m?.progress != nil
        let hasGroups = m?.result.map { !$0.groups.isEmpty } ?? false
        if !(m?.result != nil && !hasGroups) {
            SidebarRow(String(localized: "Gleiches Foto, andere Qualität"), systemImage: "photo.on.rectangle", tint: Theme.original,
                       count: hasGroups ? m?.open.count : nil, selected: lib.qualityOpen, busy: searching,
                       help: hasGroups ? String(localized: "Verkleinerte oder stärker komprimierte Fassungen prüfen. Das beste Foto bleibt.")
                           : String(localized: "Sucht verkleinerte oder stärker komprimierte Fassungen, zum Beispiel aus WhatsApp")) {
                if searching { return }
                if hasGroups { lib.openQuality() }
                // Auf dem Netzlaufwerk dauert die Suche lange - das erklärt die Kachel auf „Platz schaffen“
                else if !lib.rootIsLocal { lib.page = .overview }
                else { lib.searchQuality() }
            }
            .disabled(lib.isScanning || lib.isBusy)
        }
    }
}

/// Häkchen „mitnehmen“ vor einem Ordner, ein Strich heißt: nur ein Teil davon
private struct FolderCheckbox: View {
    @Environment(Library.self) private var lib
    let name: String
    let share: Library.Share
    let action: (Bool) -> Void

    var body: some View {
        Button { action(share != .all) } label: {
            Image(systemName: share == .all ? "checkmark.square.fill" : share == .some ? "minus.square.fill" : "square")
                .foregroundStyle(share == .none ? Color.secondary : Color.accentColor)
                .frame(width: 22, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!lib.canChooseFolders)
        .help(share == .all ? "Abwählen: Fotos darin nicht mitnehmen" : "Mitnehmen")
        .accessibilityLabel("\(name) mitnehmen")
        .accessibilityValue(share == .all ? "ja" : share == .some ? "teilweise" : "nein")
    }
}

/// Unterordner des geöffneten Ordners als Baum, mit Kopien je Ordner. Ein Klick zeigt alles darin samt Unterordnern.
private struct SubfolderRows: View {
    @Environment(Library.self) private var lib

    var body: some View {
        // „Platz schaffen“ zählt immer den ganzen Ordner - dort ist kein Unterordner gewählt
        let current: String?? = lib.showOverview ? .none : .some(lib.selectedFolderURL?.standardizedFileURL.path)
        let list = lib.folderList
        let nested = list.tree.nodes.contains { !$0.children.isEmpty }
        HStack(spacing: 0) {
            FolderCheckbox(name: String(localized: "Alle Ordner"), share: lib.excludedSets.isEmpty ? .all : lib.sets.isEmpty ? .none : .some) { lib.includeAll($0) }
            SidebarRow(title: String(localized: "Alle Ordner"), systemImage: nil, count: lib.sets.count, selected: current == .some(nil),
                       help: String(localized: "Alle Ordner mit Häkchen zeigen"), action: { lib.showFolder(nil) }) {}
        }
        if let root = lib.root, let own = list.byPath[root.standardizedFileURL.path] {
            row(own.id, top: own.id, name: own.displayName, folder: own, copies: own.duplicateCount, count: own.count, selected: current == .some(own.id))
                .padding(.leading, nested ? 16 : 0)
        }
        ForEach(list.tree.rows { list.startsOpen != lib.toggledFolders.contains($0.id) }) { r in
            let open = list.startsOpen != lib.toggledFolders.contains(r.id)
            HStack(spacing: 0) {
                if nested {
                    Button { if lib.toggledFolders.remove(r.id) == nil { lib.toggledFolders.insert(r.id) } } label: {
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(open ? 90 : 0))
                            .frame(width: 16, height: 22).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .opacity(r.node.children.isEmpty ? 0 : 1)
                    .disabled(r.node.children.isEmpty)
                    .accessibilityHidden(r.node.children.isEmpty)
                    .accessibilityLabel(open ? "Zuklappen" : "Aufklappen")
                }
                row(r.id, top: r.node.top, name: r.node.parts.map { Library.folderName($0) }.joined(separator: "/"),
                    folder: r.node.children.isEmpty ? list.byPath[r.id] : nil, copies: list.copies[r.id] ?? 0,
                    count: list.included[r.id] ?? r.node.count, selected: current == .some(r.id))
            }
            .padding(.leading, CGFloat(r.depth) * 14)
        }
    }

    /// `folder`: nur wenn genau dieser Ordner gemeint ist, ohne Unterordner (nur dann lässt er sich als Ganzes löschen)
    /// `top`: Ordner, für den das Häkchen gilt (bei „Session/Capture“ die ganze Session)
    private func row(_ path: String, top: String, name: String, folder: Library.ScannedFolder?, copies: Int, count: Int, selected: Bool) -> some View {
        let share = lib.share(of: path)
        return HStack(spacing: 0) {
            FolderCheckbox(name: name, share: share) { lib.include($0, folder: top) }
            title(path, top: top, name: name, folder: folder, copies: copies, count: count, selected: selected, off: share == .none)
        }
    }

    private func title(_ path: String, top: String, name: String, folder: Library.ScannedFolder?, copies: Int, count: Int, selected: Bool,
                       off: Bool) -> some View {
        let url = folder?.url ?? URL(fileURLWithPath: path, isDirectory: true)
        let onlyCopies = folder?.onlyCopies == true
        return SidebarRow(title: name, systemImage: nil, count: count, selected: selected, help: off ? String(localized: "\(name) (abgewählt)") : name,
                          action: {
            if off { lib.notice = String(localized: "„\(name)“ ist abgewählt. Setz das Häkchen davor, um den Ordner wieder mitzunehmen.") } else { lib.showFolder(url) }
        }) {
            if copies > 0 {
                Button {
                    lib.selectedFolderURL = url
                    lib.show(.copies)
                } label: {
                    TagCapsule(text: onlyCopies ? String(localized: "nur Kopien") : copies == 1 ? String(localized: "1 Kopie") : String(localized: "\(copies) Kopien"), tint: Theme.proposal, filled: selected)
                }
                .buttonStyle(.plain)
                .help(onlyCopies ? "Jedes Foto in diesem Ordner gibt es auch woanders. Klick zeigt sie nebeneinander, Rechtsklick auf den Ordner kann ihn ganz löschen."
                      : "Nur die Kopien dieses Ordners und ihre Originale nebeneinander zeigen")
            }
        }
        .opacity(off ? 0.45 : 1)
        .contextMenu {
            Button("Nur diesen Ordner mitnehmen") { lib.includeOnly(folder: top) }
                .disabled(!lib.canChooseFolders)
            Button("Alle Ordner mitnehmen") { lib.includeAll(true) }
                .disabled(!lib.canChooseFolders || lib.excludedSets.isEmpty)
            Divider()
            if let folder, onlyCopies {
                Button("Ganzen Ordner löschen …") { lib.openFolderCompare(removing: folder) }
                    .disabled(lib.isBusy || lib.sessionCopy != nil)
                Divider()
            }
            Button("Mit anderem Ordner vergleichen …") { lib.openFolderCompare(left: url) }
                .disabled(lib.isBusy || lib.sessionCopy != nil)
            Button("Im Finder zeigen") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }
}

/// Andere Ordner öffnen - wie die Seitenleiste im Finder
private struct PlaceRows: View {
    @Environment(Library.self) private var lib

    var body: some View {
        place(String(localized: "Bilder"), "photo", Library.pictures)
        let sessions = lib.pictureSessions
        if !sessions.isEmpty {
            Menu {
                ForEach(sessions, id: \.self) { session in
                    Button(Library.folderName(session)) { lib.open(session) }
                }
            } label: {
                Label("Ordner in Bilder", systemImage: "folder")
            }
            .menuStyle(.borderlessButton)
            .padding(.leading, 6)
        }
        place("Downloads", "arrow.down.circle", Library.downloads)
        place(String(localized: "Dokumente"), "doc", Library.documents)
        if Library.hasArchive {
            place(String(localized: "Archiv"), "archivebox", Library.archive)
            place("_Trash_Sichtung", "trash.square", Library.review)
        }
        greenSelections
        SidebarRow(String(localized: "Anderer Ordner …"), systemImage: "folder.badge.plus", help: String(localized: "Einen beliebigen Ordner öffnen (⌘O)")) {
            lib.chooseFolder()
        }
        SidebarRow(String(localized: "Zwei Ordner vergleichen …"), systemImage: "arrow.left.arrow.right.square",
                   help: String(localized: "Zeigt, welche Fotos in beiden Ordnern sind und welche nur in einem (⌘3)")) { lib.openFolderCompare() }
            .disabled(lib.isBusy)
    }

    private func place(_ title: String, _ symbol: String, _ url: URL) -> some View {
        SidebarRow(title, systemImage: symbol, selected: lib.root?.standardizedFileURL == url.standardizedFileURL,
                   help: url.path) { lib.open(url) }
    }

    /// Schon kopierte grüne Auswahlen der geöffneten Session
    @ViewBuilder private var greenSelections: some View {
        if !lib.rootIsGreenSelection {
            if lib.greenSelections.count == 1 {
                SidebarRow(String(localized: "Grüne Auswahl"), systemImage: "flag", tint: Theme.green,
                           help: String(localized: "Öffnet die Kopie „\(lib.greenSelections[0].lastPathComponent)“")) { lib.open(lib.greenSelections[0]) }
            } else if !lib.greenSelections.isEmpty {
                Menu {
                    ForEach(lib.greenSelections, id: \.self) { u in Button(u.lastPathComponent) { lib.open(u) } }
                } label: {
                    Label("Grüne Auswahl", systemImage: "flag")
                }
                .menuStyle(.borderlessButton)
                .padding(.leading, 6)
            }
        }
    }
}

/// Erklärt, wer die Vorschläge macht, worauf sie beruhen und wie aktuell sie sind
struct ProposalExplanation: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s3) {
            Text("Woher kommen die Vorschläge?").font(.headline)
            Text("**Von der App:** Beim Öffnen eines Ordners sucht sie Dateien mit gleichem Inhalt, auch wenn sie ganz anders heißen. Auf Netzlaufwerken sucht sie zuerst nur nach ähnlichen Namen wie „IMG_1“ und „IMG_1 2“. Nach anderen Namen sucht sie dort erst, wenn du auf „Platz schaffen“ auf „Danach suchen“ klickst.")
            Text("**Von der KI-Suche:** Die KI (Qwen, läuft nur auf diesem Mac) hat an dem genannten Tag Ordner nach Kopien und Bildschirmfotos durchsucht, weil sie jemand im Chat darum gebeten hat. Das Ergebnis ist gespeichert und wird nicht von selbst neuer. Fotos, die später dazukamen, fehlen darin.")
            Text("**Keine Bewertung der Bildqualität:** Bei Kopien geht es nur darum, ob es ein Foto mehrfach gibt, nicht ob es schön ist.")
            Text("Im großen Vergleich prüft die App noch einmal selbst: Das grüne Schild „identisch mit Original“ heißt, dass beide Bilddateien genau gleich sind.")
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 380, alignment: .leading)
        .padding(Theme.s4)
    }
}

// MARK: - Filter-Knopf

/// Feinere Filter in der Werkzeugleiste. Gefüllt, solange einer wirkt.
struct FilterButton: View {
    @Environment(Library.self) private var lib
    @State private var open = false

    var body: some View {
        let active = lib.activeFilterCount
        Button { open.toggle() } label: {
            Label(active > 0 ? "Filter (\(active))" : "Filter",
                  systemImage: active > 0 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .help(active > 0 ? "Filter: \(active) aktiv – Aufnahmeart, Bewertung, Größe und Dateitypen" : "Nach Aufnahmeart, Bewertung, Größe oder Dateityp filtern")
        .popover(isPresented: $open, arrowEdge: .bottom) { FilterPanel() }
    }
}

private struct FilterPanel: View {
    @Environment(Library.self) private var lib

    var body: some View {
        @Bindable var lib = lib
        VStack(alignment: .leading, spacing: Theme.s3) {
            HStack {
                Text("Filter").font(.headline)
                Spacer()
                if lib.activeFilterCount > 0 {
                    Button("Alle aufheben") { lib.resetFilters(keepFolder: true) }.buttonStyle(.link)
                }
            }

            Grid(alignment: .leading, horizontalSpacing: Theme.s2, verticalSpacing: Theme.s2) {
                GridRow {
                    Text("Aufnahmeart").gridColumnAlignment(.trailing)
                    Picker("Aufnahmeart", selection: $lib.mediaKindFilter) {
                        ForEach(MediaKindFilter.allCases.filter { $0 != .snoopyOnly || Library.hasArchive }) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                }
                GridRow {
                    Text("Bewertung")
                    Picker("Bewertung", selection: $lib.ratingFilter) {
                        ForEach(RatingFilter.options, id: \.self) { Text(Self.label($0)).tag($0) }
                    }
                    .labelsHidden()
                }
                GridRow {
                    Text("Dateigröße")
                    HStack(spacing: Theme.s1) {
                        TextField("von", value: $lib.minMB, format: .number).frame(width: 60)
                        Text("bis")
                        TextField("bis", value: $lib.maxMB, format: .number).frame(width: 60)
                        Text("MB")
                    }
                    .textFieldStyle(.roundedBorder)
                }
            }

            if lib.isAnalyzingScreenshots {
                progress(String(localized: "Bildschirmfotos erkennen … \(lib.screenshotProgress.done) von \(lib.screenshotProgress.total)"))
            }
            if lib.isScanningSnoopy { progress(String(localized: "Snoopy-Suche läuft …")) }

            Divider()
            HStack {
                Text("Dateitypen").font(.subheadline.weight(.semibold))
                Spacer()
                Button("Alle") { lib.enabledTypes = Set(lib.availableTypes.map(\.ext)) }
                Button("Nur RAW") { lib.showOnlyRaw() }
                Button("Keine") { lib.enabledTypes = [] }
            }
            .buttonStyle(.link)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(lib.availableTypes) { t in
                        let stat = lib.typeStats[t.ext]
                        Toggle(isOn: lib.typeBinding(t.ext)) {
                            HStack {
                                Text(t.ext)
                                Spacer(minLength: Theme.s2)
                                Text("\(stat?.count ?? 0) · \(formatBytes(stat?.bytes ?? 0))")
                                    .foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 180)
            .fixedSize(horizontal: false, vertical: true)

            Divider()
            Toggle("Unterordner einbeziehen", isOn: $lib.recursive)
                .help("Auch Fotos in Ordnern innerhalb des geöffneten Ordners zeigen")
        }
        .padding(Theme.s4)
        .frame(width: 320)
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: Theme.s1) {
            ProgressView().controlSize(.small)
            Text(text).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    /// In der Oberfläche heißt 1★ „aussortiert“
    static func label(_ r: RatingFilter) -> String {
        switch r {
        case .all: String(localized: "Alle")
        case .unrated: String(localized: "Ohne Sterne")
        case .stars(1): String(localized: "Aussortiert (1 ★)")
        default: r.label
        }
    }
}

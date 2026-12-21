import FotoSichtungCore
import SwiftUI

/// „Offline verfügbar machen …“: was gespeichert wird und wie viel Platz es braucht; danach der Stand und das Entfernen
struct OfflineSheet: View {
    @Environment(Library.self) private var lib
    @Environment(\.dismiss) private var dismiss
    @State private var free: Int64?
    @State private var used: Int64?
    @State private var working = false
    @State private var confirmRemove = false
    /// Die Offline-Daten lägen auf demselben Laufwerk wie die Fotos - dann sind sie unterwegs auch nicht da
    @State private var sameDrive = false
    @AppStorage("offlineBildgroesse") private var edge = PreviewStore.large

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s4) {
            Label(title, systemImage: "arrow.down.circle").font(.title2.weight(.semibold)).lineLimit(2)
            if let entry = lib.offlineEntry { saved(entry) } else if let problem = lib.offlineProblem {
                Text(problem).fixedSize(horizontal: false, vertical: true)
            } else { offer }
            HStack {
                if let entry = lib.offlineEntry {
                    Button("Offline-Daten entfernen …", role: .destructive) { confirmRemove = true }
                        .confirmationDialog("Offline-Daten von „\(name)“ entfernen?", isPresented: $confirmRemove, titleVisibility: .visible) {
                            Button("Entfernen", role: .destructive) { run { await lib.removeOffline(entry); dismiss() } }
                            Button("Abbrechen", role: .cancel) {}
                        } message: {
                            Text(Self.removeText(marks: lib.offlineMarks.count))
                        }
                }
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button(lib.offlineEntry == nil && lib.offlineProblem == nil ? "Abbrechen" : "Fertig") { dismiss() }.keyboardShortcut(.cancelAction)
                if lib.offlineEntry == nil, lib.offlineProblem == nil {
                    Button("Speichern") { run { await lib.makeAvailableOffline(edge: edge); dismiss() } }
                        .keyboardShortcut(.defaultAction).disabled(sameDrive)
                }
            }
            .disabled(working)
        }
        .padding(Theme.s5)
        .frame(width: 520)
        .task(id: lib.offlineProgress == nil) { await measure() }
    }

    static func removeText(marks: Int) -> String {
        let base = String(localized: "Gelöscht werden nur die Liste und die Vorschaubilder. Deine Fotos auf dem Laufwerk bleiben, wie sie sind.")
        guard marks > 0 else { return base }
        return (marks == 1 ? String(localized: "Achtung: 1 Markierung von unterwegs ist noch nicht übertragen und geht dabei verloren.")
            : String(localized: "Achtung: \(marks) Markierungen von unterwegs sind noch nicht übertragen und gehen dabei verloren.")) + "\n\n" + base
    }

    private var name: String { lib.root.map { Library.folderName($0) } ?? "" }
    private var title: String {
        lib.offlineEntry == nil ? String(localized: "„\(name)“ offline verfügbar machen") : String(localized: "„\(name)“ ist offline verfügbar")
    }

    private var offer: some View {
        VStack(alignment: .leading, spacing: Theme.s3) {
            Text("Danach kannst du die Fotos auch ansehen, wenn das Laufwerk nicht verbunden ist: blättern, filtern, bewerten und aussortieren. Die Markierungen kommen später auf das Laufwerk. Gelöscht wird nur mit Laufwerk.")
            Grid(alignment: .leading, horizontalSpacing: Theme.s3, verticalSpacing: 4) {
                line("Im Ordner", MediaCount.text(lib.sets))
                line("Wird gebraucht", String(localized: "ungefähr \(formatBytes(estimate))"))
                if let free { line("Frei am Speicherort", formatBytes(free)) }
            }
            PreviewSizePicker(edge: $edge)
            placeLine
            if sameDrive {
                Label("Der Speicherort liegt auf demselben Laufwerk wie die Fotos. Ohne Laufwerk wäre also beides weg. Bitte zuerst einen anderen Speicherort wählen.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else if let free, free - estimate < PreviewStore.reserve {
                Label("Das wird knapp. Die App lässt immer \(formatBytes(PreviewStore.reserve)) frei und hört vorher auf.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            Text("Gespeichert werden verkleinerte Bilder, nicht die Fotos selbst. Sie bleiben am Speicherort, auch wenn das Laufwerk weggesperrt ist. Du kannst das Speichern jederzeit abbrechen und alles wieder entfernen.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func saved(_ entry: OfflineStore.Entry) -> some View {
        VStack(alignment: .leading, spacing: Theme.s3) {
            Grid(alignment: .leading, horizontalSpacing: Theme.s3, verticalSpacing: 4) {
                line("Laufwerk", entry.head.volume.name)
                line("Stand", (lib.offline?.scanned ?? entry.head.scanned).formatted(date: .numeric, time: .shortened))
                if let used { line("Belegter Platz", formatBytes(used)) }
            }
            PreviewSizePicker(edge: Binding(get: { entry.options.edge }, set: { lib.setOfflineEdge($0) })).disabled(lib.isOffline || lib.offline?.canReplace != true)
            placeLine
            OfflineProgress()
            Text("Jedes Mal, wenn du den Ordner mit Laufwerk öffnest, bringt die App Liste und Vorschaubilder auf den neuesten Stand.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var placeLine: some View {
        HStack(spacing: Theme.s2) {
            Text(Library.usesStandardOfflinePlace ? String(localized: "Speicherort: auf diesem Mac") : String(localized: "Speicherort: \(Library.offlineStore.base.path)"))
                .lineLimit(1).truncationMode(.middle)
            Button("Ändern …") {
                dismiss()
                Task { try? await Task.sleep(for: .milliseconds(400)); lib.offlineManager = true }
            }
            .buttonStyle(.link)
        }
        .font(.callout)
    }

    private func line(_ label: LocalizedStringKey, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
    }

    private var estimate: Int64 { Int64(lib.sets.count) * PreviewStore.bytesPerPhoto(edge: edge) }

    private func run(_ action: @escaping () async -> Void) {
        working = true
        Task { await action(); working = false }
    }

    private func measure() async {
        let id = lib.offlineEntry?.id
        let root = lib.root
        (free, used, sameDrive) = await Task.detached {
            let store = Library.offlineStore
            let same = root.flatMap { VolumeID(of: $0) }.flatMap { a in VolumeID(of: store.place).map { a.isSame(as: $0) } } ?? false
            return (DiskSpace(of: store.place)?.free, id.flatMap(store.previews)?.size(), same)
        }.value
    }
}

/// Wie weit die Vorschaubilder sind: läuft, angehalten oder fertig
struct OfflineProgress: View {
    @Environment(Library.self) private var lib
    @State private var confirmCancel = false

    var body: some View {
        Group {
            if let p = lib.offlineProgress {
                VStack(alignment: .leading, spacing: 2) {
                    Group {
                        if p.step == .images { Text("Vorschaubilder speichern … \(p.done) von \(p.total)") }
                        else { Text("Bilder sind da. Noch Angaben zu Videos … \(p.done) von \(p.total)") }
                    }
                    .monospacedDigit().lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    ProgressView(value: Double(p.done), total: Double(max(p.total, 1))).controlSize(.small)
                    if let seconds = lib.offlineRemaining { Text(Self.time(seconds)).foregroundStyle(.secondary) }
                    HStack(spacing: Theme.s3) {
                        Button("Anhalten") { lib.pausePreviews() }.buttonStyle(.link).help("Später weitermachen. Fertige Vorschaubilder bleiben.")
                        cancel
                    }
                }
            } else if let stop = lib.offlineResult?.stop {
                VStack(alignment: .leading, spacing: 2) {
                    Text(text(stop)).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: Theme.s3) {
                        Button("Fortsetzen") { lib.resumePreviews() }.buttonStyle(.link)
                        cancel
                    }
                }
            }
        }
        .font(.caption)
        .confirmationDialog("Speichern abbrechen?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Abbrechen und entfernen", role: .destructive) { if let e = lib.offlineEntry { Task { await lib.removeOffline(e) } } }
            Button("Nur anhalten") { lib.pausePreviews() }
            Button("Weiter speichern", role: .cancel) {}
        } message: {
            Text(OfflineSheet.removeText(marks: lib.offlineMarks.count))
        }
    }

    static func time(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded(.up))
        // Ab eineinhalb Stunden sind Minuten nur scheinbar genau
        let hours = Int((seconds / 3600).rounded())
        return minutes <= 1 ? String(localized: "Noch etwa 1 Minute") : minutes < 90 ? String(localized: "Noch etwa \(minutes) Minuten")
            : String(localized: "Noch etwa \(hours) Stunden")
    }

    private var cancel: some View {
        Button("Abbrechen …") { confirmCancel = true }.buttonStyle(.link).help("Speichern beenden und die Offline-Daten wieder entfernen")
    }

    private func text(_ stop: PreviewStore.Result.Stop) -> String {
        switch stop {
        case .cancelled: String(localized: "Vorschaubilder angehalten. Ein Teil fehlt noch.")
        case .sourceGone: String(localized: "Vorschaubilder angehalten: Das Laufwerk ist nicht mehr da.")
        case .diskFull: String(localized: "Vorschaubilder angehalten: Am Speicherort ist zu wenig Platz frei.")
        case .cannotSave: String(localized: "Vorschaubilder angehalten: Sie ließen sich nicht speichern.")
        }
    }
}

/// „Groß, Mittel, Klein“ - für den Nutzer in Worten, nicht in Pixeln
struct PreviewSizePicker: View {
    @Binding var edge: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("Bildgröße", selection: $edge) {
                Text("Groß").tag(1600)
                Text("Mittel").tag(1024)
                Text("Klein").tag(480)
            }
            .pickerStyle(.segmented)
            Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var hint: LocalizedStringKey {
        switch edge {
        case 480: "Reicht für die Übersicht. In der Großansicht unscharf, für sehr große Sammlungen."
        case 1024: "In der Großansicht gut zu erkennen, die Schärfe lässt sich nur grob beurteilen."
        default: "Scharf genug, um Fotos in der Großansicht zu beurteilen."
        }
    }
}

/// Alle gespeicherten Ordner mit Platz und Stand, dazu der Speicherort
struct OfflineManager: View {
    @Environment(Library.self) private var lib
    @Environment(\.dismiss) private var dismiss
    @State private var sizes: [String: Int64] = [:]
    @State private var free: Int64?
    @State private var placeMissing = false
    @State private var removing: Library.OfflineFolder?
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s4) {
            Label("Offline-Daten", systemImage: "arrow.down.circle").font(.title2.weight(.semibold))
            Text("Je Ordner gibt es genau einen Stand. Öffnest du ihn mit Laufwerk, wird er aufgefrischt, Bilder gelöschter Fotos verschwinden dabei. Ordner, die du nicht mehr brauchst, entfernst du hier.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if lib.offlineFolders.isEmpty {
                Text("Noch kein Ordner gespeichert.").foregroundStyle(.secondary)
            } else {
                ScrollView { VStack(spacing: Theme.s2) { ForEach(lib.offlineFolders) { row($0) } } }
                    .frame(maxHeight: 280).fixedSize(horizontal: false, vertical: lib.offlineFolders.count < 4)
            }
            Divider()
            place
            HStack {
                if !sizes.isEmpty { Text("Zusammen \(formatBytes(sizes.values.reduce(0, +)))").monospacedDigit().foregroundStyle(.secondary) }
                Spacer()
                Button("Fertig") { dismiss() }.keyboardShortcut(.cancelAction).disabled(lib.offlineMoving != nil)
            }
        }
        .padding(Theme.s5)
        .frame(width: 600)
        .interactiveDismissDisabled(lib.offlineMoving != nil)
        .task(id: lib.offlineFolders) { await measure() }
        .confirmationDialog("Offline-Daten von „\(removing.map { Library.folderName($0.url) } ?? "")“ entfernen?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Entfernen", role: .destructive) {
                if let f = removing { working = true; Task { await lib.removeOffline(f.entry); working = false } }
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text(OfflineSheet.removeText(marks: removing?.marks ?? 0))
        }
    }

    private func row(_ f: Library.OfflineFolder) -> some View {
        HStack(spacing: Theme.s3) {
            Image(systemName: f.connection == .connected ? "externaldrive.badge.checkmark" : "externaldrive.badge.xmark")
                .foregroundStyle(f.connection == .connected ? .green : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(Library.folderName(f.url)).font(.headline).lineLimit(1).truncationMode(.middle)
                Text("\(f.entry.head.count) Fotos · \(f.entry.head.volume.name) · Stand \(f.entry.head.scanned.formatted(date: .numeric, time: .shortened))")
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                if f.marks > 0 { Text(f.marks == 1 ? "1 Markierung noch nicht übertragen" : "\(f.marks) Markierungen noch nicht übertragen").font(.callout).foregroundStyle(Color.accentColor) }
                if f.entry.options.paused { Text("Angehalten, ein Teil der Vorschaubilder fehlt.").font(.callout).foregroundStyle(.orange) }
                if f.connection == .folderMissing { Text("Diesen Ordner gibt es auf dem Laufwerk nicht mehr.").font(.callout).foregroundStyle(.orange) }
                if let outer = container(of: f) { Text("Steckt auch in „\(outer)“, ist also doppelt gespeichert.").font(.callout).foregroundStyle(.secondary) }
            }
            .help(f.entry.head.path)
            Spacer()
            if let n = sizes[f.id] { Text(formatBytes(n)).monospacedDigit() }
            Button("Entfernen …") { removing = f }.disabled(working || lib.offlineMoving != nil)
        }
        .padding(Theme.s3)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    /// Gespeicherter Ordner, der diesen schon enthält
    private func container(of f: Library.OfflineFolder) -> String? {
        lib.offlineFolders.first { o in
            o.id != f.id && o.entry.head.recursive && o.entry.head.volume.isSame(as: f.entry.head.volume) && f.entry.head.path.hasPrefix(o.entry.head.path + "/")
        }.map { Library.folderName($0.url) }
    }

    private var place: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            HStack {
                Text("Speicherort").font(.headline)
                Spacer()
                if let free { Text("\(formatBytes(free)) frei").foregroundStyle(.secondary).monospacedDigit() }
            }
            Text(Library.usesStandardOfflinePlace ? String(localized: "Auf diesem Mac (Standard)") : Library.offlineStore.base.path)
                .lineLimit(2).truncationMode(.middle).textSelection(.enabled).help(Library.offlineStore.base.path)
            if placeMissing {
                Label("Dieser Ort ist gerade nicht erreichbar. Schließe das Laufwerk an, sonst sind die gespeicherten Ordner nicht zu sehen.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let p = lib.offlineMoving {
                ProgressView(value: Double(p), total: 100) { Text("Offline-Daten ziehen um … \(p) %").monospacedDigit() }
            } else {
                HStack {
                    Button("Anderen Ort wählen …") { choose() }
                    if !Library.usesStandardOfflinePlace { Button("Zurück auf diesen Mac") { Task { await lib.moveOffline(to: nil) } } }
                    Button("Im Finder zeigen") { NSWorkspace.shared.activateFileViewerSelecting([Library.offlineStore.base]) }.disabled(placeMissing || lib.offlineFolders.isEmpty)
                }
                .disabled(working || lib.isScanning || lib.isBusy)
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Hier speichern")
        panel.message = String(localized: "Die App legt dort den Ordner „\(OfflineStore.folderName)“ an und zieht mit den vorhandenen Daten um.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await lib.moveOffline(to: url) }
    }

    private func measure() async {
        let ids = lib.offlineFolders.map(\.id)
        (sizes, free, placeMissing) = await Task.detached {
            let store = Library.offlineStore
            return (Dictionary(uniqueKeysWithValues: ids.map { ($0, store.previews($0)?.size() ?? 0) }), DiskSpace(of: store.place)?.free,
                    !Library.usesStandardOfflinePlace && !FileManager.default.fileExists(atPath: store.place.path))
        }.value
    }
}

import AppKit
import FotoSichtungCore
import SwiftUI

/// „Verwaiste Begleitdateien“: was übrig blieb, als Fotos anderswo gelöscht oder verschoben wurden
struct OrphanSheet: View {
    @Environment(Library.self) private var lib
    @Environment(\.dismiss) private var dismiss
    /// Nur die Vorschauen sind ohne Nachdenken entbehrlich
    @State private var chosen: Set<OrphanFiles.Kind> = [.previews]
    @State private var open: Set<OrphanFiles.Kind> = []
    @State private var confirm = false

    var body: some View {
        let m = lib.orphans
        VStack(alignment: .leading, spacing: Theme.s4) {
            VStack(alignment: .leading, spacing: 4) {
                Label("Verwaiste Begleitdateien", systemImage: "doc.badge.ellipsis").font(.title2.weight(.semibold))
                Text("Neben Fotos liegen oft Dateien mit Bearbeitungen und Vorschauen. Wurde ein Foto im Finder oder in einem anderen Programm gelöscht oder verschoben, bleiben sie liegen.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let r = m.result {
                if r.files.isEmpty {
                    ContentUnavailableView("Keine verwaisten Begleitdateien", systemImage: "checkmark.circle").frame(height: 160)
                } else {
                    if r.isIncomplete {
                        HintRow(systemImage: "exclamationmark.triangle", tint: .orange,
                                text: String(localized: "Nicht alle Ordner wurden gelesen. Bearbeitungen lassen sich deshalb hier nicht löschen, ihr Foto könnte noch da sein."))
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: Theme.s3) {
                            ForEach(OrphanFiles.Kind.allCases, id: \.self) { kind in
                                let files = r.of(kind)
                                if !files.isEmpty { group(kind, files) }
                            }
                        }
                    }
                    .frame(height: 380)
                }
            } else {
                HStack { ProgressView().controlSize(.small); Text("Suche …") }.frame(maxWidth: .infinity, minHeight: 160)
            }
            if let working = m.working {
                HStack { ProgressView().controlSize(.small); Text(working).monospacedDigit() }
            } else if let notice = m.notice {
                Label(notice, systemImage: "info.circle").fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Schließen") { dismiss() }.keyboardShortcut(.cancelAction).disabled(m.working != nil)
                let files = selected
                Button { confirm = true } label: {
                    let size = formatBytes(OrphanFiles.total(files).bytes)
                    Label(files.count == 1 ? "1 Datei löschen … (\(size))" : "\(files.count) Dateien löschen … (\(size))", systemImage: "trash").monospacedDigit()
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.reject)
                .disabled(files.isEmpty || m.working != nil || lib.isBusy)
            }
        }
        .padding(Theme.s5)
        .frame(width: 640)
        .interactiveDismissDisabled(m.working != nil)
        .confirmationDialog(selected.count == 1 ? "1 Begleitdatei löschen?" : "\(selected.count) Begleitdateien löschen?", isPresented: $confirm, titleVisibility: .visible) {
            Button("In den Papierkorb", role: .destructive) { Task { await lib.deleteOrphans(chosen) } }
            Button("Abbrechen", role: .cancel) {}
        } message: { Text(warning) }
    }

    private var selected: [OrphanFiles.File] {
        (lib.orphans.result?.files ?? []).filter { $0.kind != .moved && chosen.contains($0.kind) }
    }

    private var warning: String {
        var out = [String(localized: "Fotos werden dabei nicht gelöscht. Platz wird erst frei, wenn du den Papierkorb leerst.")]
        if selected.contains(where: { $0.kind == .edits }) {
            out.append(String(localized: "Bearbeitungen sind dabei. Hast du diese Fotos in einen anderen Ordner verschoben, der hier nicht geöffnet ist, gehen sie verloren."))
        }
        if let root = lib.root, Deleter.networkTrashDir(for: root) != nil {
            out.append(String(localized: "Auf dem Netzlaufwerk gibt es keinen Papierkorb. Die Dateien kommen dort in den Ordner „\(Deleter.networkTrashName)“."))
        }
        if let cloud = lib.rootCloud {
            out.append(String(localized: "Dieser Ordner liegt in \(cloud.name). Was du hier löschst, verschwindet auf allen deinen Geräten."))
        }
        return out.joined(separator: "\n\n")
    }

    private func text(_ kind: OrphanFiles.Kind) -> (title: String, detail: String, symbol: String) {
        switch kind {
        case .previews: (String(localized: "Vorschauen"), String(localized: "Kleine Bilder, die ein Fotoprogramm für sich angelegt hat. Bearbeitungen stehen nicht darin."), "photo")
        case .conflicts: (String(localized: "Doppelt vom Abgleich"), String(localized: "Zweitfassungen mit „Conflict“ im Namen. Das Foto und die eigentliche Datei daneben sind da und bleiben."), "arrow.triangle.2.circlepath")
        case .edits: (String(localized: "Bearbeitungen ohne Foto"), String(localized: "Das Foto gibt es im ganzen geöffneten Ordner nicht mehr. In anderen Ordnern hat die App nicht gesucht."), "slider.horizontal.3")
        case .moved: (String(localized: "Foto liegt vielleicht woanders"), String(localized: "Ein Foto mit diesem Namen gibt es in einem anderen Ordner. Schau selbst nach, die App löscht diese Dateien nicht."), "questionmark.folder")
        }
    }

    @ViewBuilder private func group(_ kind: OrphanFiles.Kind, _ files: [OrphanFiles.File]) -> some View {
        let t = text(kind), sum = OrphanFiles.total(files), isOpen = open.contains(kind)
        VStack(alignment: .leading, spacing: Theme.s2) {
            HStack(alignment: .top, spacing: Theme.s3) {
                if kind == .moved {
                    Image(systemName: t.symbol).frame(width: 18).foregroundStyle(.secondary)
                } else {
                    Toggle(t.title, isOn: Binding(get: { chosen.contains(kind) }, set: { if $0 { chosen.insert(kind) } else { chosen.remove(kind) } }))
                        .labelsHidden().frame(width: 18).disabled(lib.orphans.working != nil)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.title).font(.headline)
                    Text(t.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button(isOpen ? "Ordner ausblenden" : "Ordner zeigen") { if isOpen { open.remove(kind) } else { open.insert(kind) } }.buttonStyle(.link)
                }
                Spacer(minLength: Theme.s2)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(formatBytes(sum.bytes)).font(.headline)
                    Text(sum.count == 1 ? "1 Datei" : "\(sum.count) Dateien").font(.caption).foregroundStyle(.secondary)
                }
                .monospacedDigit().fixedSize()
            }
            if isOpen { folders(files) }
        }
        .padding(Theme.s3)
        .cardStyle()
    }

    private func folders(_ files: [OrphanFiles.File]) -> some View {
        let groups = Dictionary(grouping: files, by: \.folder).sorted { OrphanFiles.total($0.value).bytes > OrphanFiles.total($1.value).bytes }
        return LazyVStack(alignment: .leading, spacing: 3) {
            ForEach(groups, id: \.key) { folder, list in
                Button { NSWorkspace.shared.activateFileViewerSelecting(list.prefix(100).map(\.url)) } label: {
                    HStack(spacing: Theme.s2) {
                        Image(systemName: "folder").foregroundStyle(.secondary)
                        Text(lib.root.flatMap { OfflineIndex.relative(folder.plainPath, to: $0.plainPath) }.flatMap { $0.isEmpty ? nil : $0 } ?? folder.lastPathComponent)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: Theme.s2)
                        Text("\(list.count.formatted()) · \(formatBytes(OrphanFiles.total(list).bytes))").foregroundStyle(.secondary).monospacedDigit().fixedSize()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Self.hint(list))
            }
        }
        .font(.callout)
        .padding(.leading, 30)
    }

    /// Namen der ersten Dateien und, wenn bekannt, wo ein Foto dieses Namens liegt
    private static func hint(_ files: [OrphanFiles.File]) -> String {
        String(localized: "Klicken zeigt die Dateien im Finder.") + "\n"
            + files.prefix(12).map { f in f.url.lastPathComponent + (f.photo.map { "  →  " + $0.path } ?? "") }.joined(separator: "\n") + (files.count > 12 ? "\n…" : "")
    }
}

import FotoSichtungCore
import SwiftUI

/// „Markierungen von unterwegs übernehmen?“ - erscheint nach dem Einlesen mit Laufwerk
struct MarksSheet: View {
    @Environment(Library.self) private var lib
    let check: OfflineMarksCheck
    /// Bei diesen anders bewerteten Fotos gilt die Markierung von unterwegs
    @State private var mine: Set<String> = []
    @State private var confirmDiscard = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s4) {
            Label("Markierungen von unterwegs übernehmen?", systemImage: "airplane").font(.title2.weight(.semibold))
            if !check.ready.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: Theme.s3, verticalSpacing: 4) {
                    count("Aussortieren", check.ready.filter { $0.mark.rating == 1 }.count, "trash", Theme.reject)
                    count("Mit Sternen", check.ready.filter { $0.mark.rating > 1 }.count, "star.fill", .yellow)
                    count("Behalten", check.ready.filter { $0.mark.rating < 1 }.count, "checkmark.circle", .green)
                }
            }
            if !check.conflicts.isEmpty { conflicts }
            if !check.blocked.isEmpty {
                note(check.blocked.count == 1 ? String(localized: "1 Kopie bleibt: Ihr Original fehlt, wurde geändert oder soll selbst weg.")
                    : String(localized: "\(check.blocked.count) Kopien bleiben: Ihr Original fehlt, wurde geändert oder soll selbst weg."), check.blocked.map(\.path))
            }
            if !check.lost.isEmpty {
                note(check.lost.count == 1 ? String(localized: "1 Foto gibt es so nicht mehr. Seine Markierung fällt weg.")
                    : String(localized: "\(check.lost.count) Fotos gibt es so nicht mehr. Ihre Markierungen fallen weg."), check.lost)
            }
            Text("Gelöscht wird dabei nichts. Aussortierte Fotos löschst du danach wie gewohnt mit Rückfrage.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Verwerfen …", role: .destructive) { confirmDiscard = true }
                    .confirmationDialog("Markierungen verwerfen?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                        Button("Verwerfen", role: .destructive) { lib.discardMarks() }
                        Button("Abbrechen", role: .cancel) {}
                    } message: {
                        Text("Alles, was du unterwegs markiert hast, geht verloren. Die Fotos bleiben, wie sie sind.")
                    }
                Spacer()
                Button("Später") { lib.postponeMarks() }.keyboardShortcut(.cancelAction)
                Button("Übernehmen") { Task { await lib.applyMarks(check, mine: mine) } }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(Theme.s5)
        .frame(width: 560)
    }

    @ViewBuilder private func count(_ label: LocalizedStringKey, _ n: Int, _ symbol: String, _ tint: Color) -> some View {
        if n > 0 {
            GridRow {
                Label { Text(label) } icon: { Image(systemName: symbol).foregroundStyle(tint) }
                Text(n.formatted()).monospacedDigit().gridColumnAlignment(.trailing)
            }
        }
    }

    private var conflicts: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            HStack {
                Text("Auf dem Laufwerk inzwischen anders bewertet").font(.headline)
                Spacer()
                if check.conflicts.count > 1 {
                    Button(mine.count == check.conflicts.count ? "Alle vom Laufwerk" : "Alle von unterwegs") {
                        mine = mine.count == check.conflicts.count ? [] : Set(check.conflicts.map(\.path))
                    }
                    .buttonStyle(.link)
                }
            }
            Text("Was soll gelten? Ohne deine Wahl bleibt der Stand auf dem Laufwerk.").font(.callout).foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(spacing: Theme.s2) {
                    ForEach(check.conflicts) { c in
                        HStack(spacing: Theme.s3) {
                            ThumbnailView(url: c.set.primary).frame(width: 64, height: 48)
                            Text(c.set.displayName).lineLimit(1).truncationMode(.middle).help(c.path)
                            Spacer(minLength: Theme.s2)
                            Picker("Was soll gelten?", selection: Binding(get: { mine.contains(c.path) }, set: { if $0 { mine.insert(c.path) } else { mine.remove(c.path) } })) {
                                Text("Laufwerk: \(Self.text(c.set.rating ?? 0))").tag(false)
                                Text("Unterwegs: \(Self.text(c.mark.rating))").tag(true)
                            }
                            .labelsHidden().fixedSize()
                        }
                    }
                }
            }
            .frame(height: min(CGFloat(check.conflicts.count) * 58, 240))
        }
    }

    private static func text(_ rating: Int) -> String {
        switch rating {
        case 0: String(localized: "keine Sterne")
        case 1, -1: String(localized: "aussortiert")
        default: String(localized: "\(rating) Sterne")
        }
    }

    private func note(_ text: String, _ paths: [String]) -> some View {
        Label(text, systemImage: "info.circle").fixedSize(horizontal: false, vertical: true)
            .help(paths.prefix(20).joined(separator: "\n"))
    }
}

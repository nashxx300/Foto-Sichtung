import FotoSichtungCore
import SwiftUI

/// Worauf Knöpfe und Tasten gerade wirken: die Auswahl, in der Großansicht nur das gezeigte Foto
struct ActionTargets {
    var count = 0
    var bytes: Int64 = 0
    /// Alle schon aussortiert
    var allRejected = true
    /// Für alle gibt es den Vorschlag, sie auszusortieren (Kopien, Bildschirmfotos)
    var rejectProposals = true
}

/// Feste Leiste unter den Fotos: worum es gerade geht (links) und was man damit tun kann (rechts). Immer gleich hoch -
/// sonst rückt das Raster beim Auswählen unter dem Mauszeiger weg.
struct ActionBar: View {
    @Environment(Library.self) private var lib

    private static let height: CGFloat = 40

    var body: some View {
        let t = lib.actionTargets
        let proposal = t.count == 1 ? lib.cursorSet.flatMap { lib.proposals[$0.id] } : nil
        // Schmales Fenster: „Nebeneinander“ weglassen (steht auch oben), damit links lesbar bleibt, worum es geht
        ViewThatFits(in: .horizontal) {
            content(t, proposal, showPairs: true)
            content(t, proposal, showPairs: false)
        }
        .frame(height: Self.height)
    }

    /// Aussortieren und Behalten stehen immer an derselben Stelle, Zusätzliches links davon
    private func content(_ t: ActionTargets, _ proposal: Proposal?, showPairs: Bool) -> some View {
        HStack(spacing: Theme.s3) {
            info(t, proposal)
                .frame(minWidth: 0, idealWidth: 330, maxWidth: .infinity, alignment: .leading)
            HStack(spacing: Theme.s2) {
                extras(proposal, showPairs: showPairs)
                ShareButton(count: t.count)
                DecisionButtons(targets: t)
            }
            .fixedSize()
        }
    }

    // MARK: Links

    @ViewBuilder
    private func info(_ t: ActionTargets, _ proposal: Proposal?) -> some View {
        if t.count > 1 {
            row(icon: "checkmark.circle.fill", tint: .accentColor, title: String(localized: "\(t.count) ausgewählt"),
                detail: String(localized: "\(formatBytes(t.bytes)) · Die Knöpfe gelten für alle ausgewählten."))
        } else if t.count == 1, let s = lib.cursorSet {
            if let p = proposal {
                row(icon: p.kind == .duplicate ? "doc.on.doc.fill" : "sparkles", tint: Theme.proposal,
                    title: title(p), extra: lib.openProposalsCount > 0 ? String(localized: "noch \(lib.openProposalsCount) zu prüfen") : nil,
                    detail: detail(p, s))
                    .help("\(p.why), \(p.foundBy)")
            } else if let g = lib.comparisonGroup(for: s), g.original == s.primary.path {
                row(icon: "checkmark.shield.fill", tint: Theme.original, title: String(localized: "Original"),
                    detail: g.proposals.count == 1 ? String(localized: "Davon gibt es 1 Kopie.") : String(localized: "Davon gibt es \(g.proposals.count) Kopien."))
            } else {
                row(icon: s.isVideo ? "film" : s.isLivePhoto ? "livephoto" : "photo", tint: .secondary, title: s.displayName,
                    detail: String(localized: "\(formatBytes(s.totalSize)) · im Ordner „\(s.dir.lastPathComponent)“"))
            }
        } else {
            row(icon: "hand.point.up.left", tint: .secondary, title: String(localized: "Nichts ausgewählt"), detail: String(localized: "Klicke auf ein Foto."))
        }
    }

    private func title(_ p: Proposal) -> String {
        switch p.kind {
        case .duplicate: String(localized: "Dieses Foto gibt es doppelt")
        case .screenshot: String(localized: "Das ist wohl ein Bildschirmfoto")
        case .aiSuggestion: String(localized: "Vorschlag der KI")
        }
    }

    private func detail(_ p: Proposal, _ s: PhotoSet) -> String {
        guard let o = p.original, !o.isEmpty else { return "\(p.reason) · \(p.foundByShort)" }
        let url = URL(filePlain: o), dir = url.deletingLastPathComponent().plainPath
        // Liegt die Kopie in einem gleichnamigen Ordner, steht hier mehr vom Pfad
        let folder = FolderLabel.texts(for: [dir, s.dir.plainPath])[dir] ?? dir
        return String(localized: "Original: \(url.lastPathComponent) im Ordner „\(folder)“ · \(p.foundByShort)")
    }

    private func row(icon: String, tint: Color, title: String, extra: String? = nil, detail: String) -> some View {
        HStack(spacing: Theme.s2) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .background(Circle().fill(tint.opacity(0.15)))
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(title).font(.callout.weight(.semibold)).truncationMode(.middle).layoutPriority(1)
                    if let extra { Text(extra).font(.subheadline).foregroundStyle(.secondary).monospacedDigit() }
                }
                Text(detail).font(.subheadline).foregroundStyle(.secondary).truncationMode(.tail)
            }
            .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Rechts

    @ViewBuilder
    private func extras(_ proposal: Proposal?, showPairs: Bool) -> some View {
        if let p = proposal, p.stars != 1, !lib.isOffline || lib.canMark {
            Button(p.acceptTitle) { lib.acceptProposals() }
                .keyboardShortcut(Shortcuts.key(.acceptProposal))
        }
        if proposal != nil, lib.canOpenComparison, !lib.isOffline {
            if showPairs, lib.viewMode == .grid {
                Button { lib.viewMode = .pairs } label: { Label("Nebeneinander", systemImage: "square.split.2x1") }
                    .help("Zeigt Originale und Kopien nebeneinander (\(Shortcuts.label(.pairs)))")
            }
            Button { lib.openComparison() } label: { Label("Vergleichen", systemImage: "rectangle.split.3x1") }
                .keyboardShortcut(Shortcuts.key(.compare))
                .help("Kopie und Original groß nebeneinander (\(Shortcuts.label(.compare)))")
        }
    }
}

/// „Behalten“ und „Aussortieren“ - dieselben Knöpfe unter dem Raster und in der Großansicht
struct DecisionButtons: View {
    @Environment(Library.self) private var lib
    let targets: ActionTargets
    /// Tasten A und V auch ohne Tastaturfokus im Raster - nur an einer Stelle, sonst doppelt vergeben
    var ownsShortcuts = true

    var body: some View {
        let many = targets.count > 1
        Button { lib.keepSelected() } label: { Label("Behalten", systemImage: "checkmark.circle") }
            .keyboardShortcut(ownsShortcuts ? Shortcuts.key(.keep) : nil)
            .disabled(targets.count == 0 || (lib.isOffline && !lib.canMark))
            .help(many ? "Keines der ausgewählten Fotos wird aussortiert (\(Shortcuts.label(.keep)))" : "Das Foto bleibt, weiter zum nächsten (\(Shortcuts.label(.keep)))")
        Button { lib.reject() } label: { Label("Aussortieren", systemImage: "trash") }
            .buttonStyle(.borderedProminent)
            .tint(Theme.reject)
            .keyboardShortcut(ownsShortcuts && targets.count > 0 && targets.rejectProposals ? Shortcuts.key(.acceptProposal) : nil)
            .disabled((lib.isOffline && !lib.canMark) || targets.count == 0 || (targets.allRejected && !targets.rejectProposals))
            .help("Kann weg (\(Shortcuts.label(.reject)) oder ⌫). Gelöscht wird erst später und nur mit Rückfrage.")
    }
}

/// Kurz eingeblendeter Hinweis (aus `lib.notice`) über Raster und Großansicht
struct NoticeOverlay: View {
    @Environment(Library.self) private var lib
    @State private var toast: String?

    var body: some View {
        ZStack {
            if let toast, !lib.showOverview || lib.loupeOpen {
                Label(toast, systemImage: "checkmark.circle.fill")
                    .font(.callout.weight(.medium))
                    .symbolRenderingMode(.multicolor)
                    .lineLimit(3)
                    .padding(.horizontal, Theme.s4)
                    .padding(.vertical, Theme.s2)
                    .hudStyle(radius: 20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .allowsHitTesting(false)
        .task(id: lib.notice) {
            // lib.notice selbst bleibt unverändert
            guard let n = lib.notice else {
                withAnimation(Theme.snappy) { toast = nil }
                return
            }
            withAnimation(Theme.snappy) { toast = n }
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { toast = nil }
        }
    }
}

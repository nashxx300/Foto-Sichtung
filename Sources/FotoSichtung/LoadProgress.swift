import FotoSichtungCore
import SwiftUI

/// Fortschritt beim Öffnen eines Ordners: ein Platz für alle Schritte, links unter dem Ordnernamen. Solange noch kein Foto
/// da ist, steht dasselbe auch groß in der Mitte.
extension Library {
    var loadPhase: LoadPhase? {
        .current(isScanning: isScanning, found: foundDirs, scanned: scannedDirs, stars: contentProgress, copies: copyProgress)
    }

    /// Nach jeder Änderung am Stand: Restzeit des laufenden Schritts neu schätzen
    func trackLoad() {
        let phase = loadPhase
        if phase?.kind != loadKind {
            loadKind = phase?.kind
            loadPace = Pace()
            if loadRemaining != nil { loadRemaining = nil }
        }
        if let phase, phase.total > 0 {
            loadRemaining = loadPace.remaining(done: phase.done, total: phase.total)
        } else if phase == nil, isOpening {
            // Zwischen zwei Suchen ist kurz nichts eingetragen - erst danach ist der Ordner wirklich fertig
            Task { if loadPhase == nil { isOpening = false } }
        }
    }

    var loadText: String? {
        guard let p = loadPhase else { return nil }
        switch p.kind {
        case .search: return String(localized: "Suche Ordner … \(p.done) gefunden")
        case .read: return String(localized: "Lese Ordner … \(p.done) von \(p.total)")
        case .stars: return String(localized: "Lese Sterne … \(p.done) von \(p.total)")
        case .compareCopies where p.total > 0: return String(localized: "Vergleiche Kopien … \(p.done) von \(p.total)")
        case .findCopies, .compareCopies: return p.total > 0 ? String(localized: "Suche Kopien … \(p.done) von \(p.total)") : String(localized: "Suche Kopien …")
        }
    }

    /// Eine später gestartete Suche nach Kopien zählt keine Schritte
    var loadStep: String? { isOpening ? loadPhase.map { String(localized: "Schritt \($0.number) von \($0.steps)") } : nil }

    var loadTime: String? {
        guard let p = loadPhase, let seconds = loadRemaining else { return nil }
        return p.isLast ? OfflineProgress.time(seconds) : FolderCompareView.stepTime(seconds)
    }
}

/// Balken, darunter Schritt und Restzeit
private struct LoadBar: View {
    @Environment(Library.self) private var lib

    var body: some View {
        if let f = lib.loadPhase?.fraction { ProgressView(value: f) } else { ProgressView().progressViewStyle(.linear) }
    }
}

/// Links unter dem Ordnernamen
struct LoadProgressRow: View {
    @Environment(Library.self) private var lib
    /// Kleine Ordner sind sofort fertig: dann nichts aufblitzen lassen
    @State private var isShown = false

    var body: some View {
        let isLoading = lib.loadPhase != nil
        Group {
            if isShown, let text = lib.loadText {
                VStack(alignment: .leading, spacing: 3) {
                    Text(text).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                    LoadBar().controlSize(.small)
                    if let step = lib.loadStep { Text(step) }
                    if let time = lib.loadTime { Text(time).fixedSize(horizontal: false, vertical: true) }
                }
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, Theme.s1)
                .accessibilityElement(children: .combine)
            } else {
                Color.clear.frame(height: 0)
            }
        }
        .task(id: isLoading) {
            guard isLoading else { isShown = false; return }
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { isShown = true }
        }
    }
}

/// Groß in der Mitte, solange noch kein Foto zu sehen ist
struct LoadProgressPage: View {
    @Environment(Library.self) private var lib

    var body: some View {
        VStack(spacing: Theme.s3) {
            LoadBar().frame(width: 320)
            Text(lib.loadText ?? "")
            if let step = lib.loadStep { Text(step).font(.callout).foregroundStyle(.secondary) }
            if let time = lib.loadTime { Text(time).font(.callout).foregroundStyle(.secondary) }
            if !lib.rootIsLocal {
                Text("Auf Netzlaufwerken dauert das etwas länger.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .monospacedDigit()
        .frame(maxWidth: .infinity, minHeight: 320, maxHeight: .infinity)
    }
}

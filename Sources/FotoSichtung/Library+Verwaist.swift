import FotoSichtungCore
import SwiftUI

/// Begleitdateien ohne Foto (`OrphanFiles`) im geöffneten Ordner
@MainActor @Observable
final class OrphanModel {
    /// nil = noch nicht gesucht
    var result: OrphanFiles?
    var searching = false
    var working: String?
    var notice: String?
    @ObservationIgnored var generation = 0

    func reset() {
        generation += 1
        result = nil
        searching = false
        notice = nil
    }
}

extension Library {
    /// Sucht im Hintergrund; auf Netzlaufwerken nur auf Wunsch. `then` läuft nur, wenn das Ergebnis noch gilt.
    func searchOrphans(then: @escaping () -> Void = {}) {
        guard let root, !isOffline, orphans.working == nil else { return }
        orphans.generation += 1
        let mine = orphans.generation
        orphans.searching = true
        let recursive = recursive, choice = folderChoice
        Task {
            let found = await Task.detached(priority: .utility) {
                OrphanFiles.find(root: root, recursive: recursive) { choice.includes($0.plainPath) }
            }.value
            guard orphans.generation == mine else { return }
            orphans.searching = false
            orphans.result = found
            then()
        }
    }

    func openOrphans() {
        guard !toolOpen, sessionCopy == nil, !isBusy, !refusesOffline() else { return }
        orphans.notice = nil
        if orphans.result == nil {
            // Schon unterwegs: Das Fenster zeigt den Fortschritt
            if !orphans.searching { searchOrphans() }
        }
        orphanSheet = true
    }

    /// Direkt davor wird frisch gesucht: Gelöscht wird nur, was immer noch zu derselben Gruppe gehört
    func deleteOrphans(_ kinds: Set<OrphanFiles.Kind>) async {
        let m = orphans
        guard let root, let shown = m.result, m.working == nil, !isBusy, !refusesOffline() else { return }
        let wanted = Set(shown.files.filter { kinds.contains($0.kind) && $0.kind != .moved })
        guard !wanted.isEmpty else { return }
        m.generation += 1
        m.searching = false
        m.notice = nil
        m.working = String(localized: "Prüfe noch einmal …")
        isBusy = true
        isDeleting = true
        let recursive = recursive, choice = folderChoice
        let fresh = await Task.detached(priority: .userInitiated) {
            OrphanFiles.find(root: root, recursive: recursive) { choice.includes($0.plainPath) }
        }.value
        let files = fresh.files.filter(wanted.contains)
        let done = await Task.detached(priority: .userInitiated) {
            OrphanFiles.remove(files) { n in
                Task { @MainActor in if m.working != nil { m.working = String(localized: "Verschiebe in den Papierkorb … \(n) von \(files.count)") } }
            }
        }.value
        isBusy = false
        isDeleting = false
        m.working = nil
        m.result = await Task.detached { OrphanFiles.find(root: root, recursive: recursive) { choice.includes($0.plainPath) } }.value
        let kept = wanted.count - done.done.count
        m.notice = (done.done.count == 1 ? String(localized: "1 Datei liegt jetzt im Papierkorb.") : String(localized: "\(done.done.count) Dateien liegen jetzt im Papierkorb."))
            + (kept > 0 ? " " + String(localized: "\(kept) blieben, weil sich etwas geändert hat oder sie sich nicht verschieben ließen.") : "")
        if !done.errors.isEmpty {
            errorMessage = String(localized: "Nicht alles konnte verschoben werden:") + "\n" + done.errors.prefix(10).joined(separator: "\n")
        }
        catchUpRescan()
    }
}

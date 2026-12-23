import FotoSichtungCore
import SwiftUI

/// Vergleichsansichten: Kopien groß vergleichen und Ordnervergleich öffnen
extension Library {
    func openFolderCompare() {
        guard !toolOpen, sessionCopy == nil, !isBusy, !refusesOffline() else { return }
        loupeOpen = false
        comparisonID = nil
        deleteSummary = nil
        folderCompare = FolderCompareModel(left: selectedFolderURL ?? root)
    }

    /// „Ganzen Ordner löschen …“ in der Seitenleiste: vergleicht ihn mit dem Ordner seiner Originale und öffnet den
    /// Löschdialog nur, wenn der Inhalt dort nachweislich vollständig und sicher liegt. Sonst zeigt der Vergleich, was fehlt.
    func openFolderCompare(removing folder: ScannedFolder) {
        guard let right = FolderRemoval.counterpart(of: folder.url, originals: folder.originals) else {
            notice = String(localized: "Zu diesem Ordner wurden keine Originale gefunden.")
            return
        }
        openFolderCompare(left: folder.url, right: right, removing: true)
    }

    func openFolderCompare(left: URL, right: URL? = nil, removing: Bool = false) {
        openFolderCompare()
        guard folderCompare != nil else { return }
        folderCompare = FolderCompareModel(left: left, right: right, removeLeft: removing)
    }

    /// Orte, die nie als Ganzes gelöscht werden
    static func protectedFolders() -> [URL] {
        let fm = FileManager.default
        let own = [.downloadsDirectory, .documentDirectory, .desktopDirectory, .moviesDirectory, .picturesDirectory]
            .flatMap { fm.urls(for: $0, in: .userDomainMask) }
        return own + [fm.homeDirectoryForCurrentUser, pictures, archive, review] + proposalRoots()
    }

    /// Originale von Versionsgruppen (RAW zu TIFF/JPG) aus allen gespeicherten Vorschlägen
    var versionOriginals: Set<String> {
        Set(proposalsByPath.values.filter { $0.reason.hasPrefix("Version") }.compactMap(\.original).flatMap { [$0, Proposals.key($0)] })
    }

    static func mirrors() -> [FolderComparison.Mirror] {
        Proposals.mirrors(configFile: rootsFile, localFile: localRootsFile, fallback: ["Archiv": archive])
    }

    /// Nächstes (+1) oder voriges (-1) noch offenes Paar der Ansicht
    func comparisonNeighbour(_ delta: Int) -> ComparisonGroup? {
        guard let id = comparisonID, let i = comparisonQueue.firstIndex(of: id) else { return nil }
        let rest = delta > 0 ? Array(comparisonQueue[(i + 1)...]) : comparisonQueue[..<i].reversed()
        for next in rest {
            if let g = groupsByID[next] { return g }
        }
        return nil
    }

    // MARK: - Vergleichsansicht

    /// Vergleichsgruppe, zu der das Set gehört - als Vorschlag mit Original oder als Original selbst
    func comparisonGroup(for set: PhotoSet?) -> ComparisonGroup? {
        guard let set else { return nil }
        let k = keyByID[set.id] ?? resolvedKey(set.primary.path)
        if let gid = groupIDByKey[k], let g = groupsByID[gid] {
            return g
        }
        // Fallback: Prüfen ob das Set ein Vorschlag mit bekanntem Original ist
        if let p = proposals[set.id], let orig = p.original, !orig.isEmpty {
            let origKey = resolvedKey(orig)
            if let g = groupsByID[origKey] {
                return g
            }
            // Ad-hoc-Vergleichsgruppe erstellen, damit der Vergleich sofort geöffnet werden kann
            let adHoc = ComparisonGroup(original: orig, id: origKey, proposals: [p])
            comparisonGroups.append(adHoc)
            return adHoc
        }
        return nil
    }

    var canOpenComparison: Bool {
        if let s = cursorSet {
            return comparisonGroup(for: s) != nil || (proposals[s.id]?.original != nil)
        }
        return !visibleComparisonGroups.isEmpty
    }

    /// Öffnet die Vergleichsansicht zielgenau für das gewählte Set.
    /// Falls kein Original für die Auswahl existiert, wird ein erklärender Hinweis angezeigt,
    /// statt stumm zu einem fremden Bild aus der Mediathek zu springen.
    func openComparison() {
        // Er liest beide Fotos frisch von der Platte; „Nebeneinander“ geht auch ohne Laufwerk
        guard !isOffline else {
            notice = String(localized: "Den großen Vergleich gibt es nur mit Laufwerk. „Nebeneinander“ (\(Shortcuts.label(.pairs))) geht auch so.")
            return
        }
        if let g = comparisonGroup(for: cursorSet) {
            comparisonID = g.id
        } else if let s = cursorSet, let p = proposals[s.id], let orig = p.original, !orig.isEmpty {
            let origKey = resolvedKey(orig)
            if groupsByID[origKey] == nil {
                comparisonGroups.append(ComparisonGroup(original: orig, id: origKey, proposals: [p]))
            }
            comparisonID = origKey
        } else if let s = cursorSet {
            // Ausgewähltes Set hat kein verknüpftes Original
            notice = String(localized: "Zu „\(s.displayName)“ ist keine Kopie bekannt, es gibt also nichts zu vergleichen.")
        } else if let firstVisibleWithGroup = visible.first(where: { comparisonGroup(for: $0) != nil }),
                  let g = comparisonGroup(for: firstVisibleWithGroup) {
            // Nur aus den in der aktuellen Ansicht sichtbaren Fotos nehmen
            cursor = firstVisibleWithGroup.id
            comparisonID = g.id
        } else {
            notice = String(localized: "In dieser Ansicht gibt es keine doppelten Fotos zum Vergleichen.")
        }
    }

    /// Alle Vergleichsgruppen, die mindestens ein sichtbares Set der aktuellen Ansicht enthalten
    var visibleComparisonGroups: [ComparisonGroup] { cached("groups", contentVersion) { findVisibleGroups() } }

    func findVisibleGroups() -> [ComparisonGroup] {
        var seenIDs = Set<String>()
        var groups: [ComparisonGroup] = []
        for s in visible {
            guard let g = comparisonGroup(for: s) else { continue }
            if seenIDs.insert(g.id).inserted {
                groups.append(g)
            }
        }
        return groups
    }

    /// Set im geöffneten Ordner zu einem beliebigen Pfad (aktueller Stand inkl. offener Bewertungen)
}

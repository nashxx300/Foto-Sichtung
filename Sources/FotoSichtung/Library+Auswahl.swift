import FotoSichtungCore
import SwiftUI

/// Auswahl, Navigation und Informationen
extension Library {
    // MARK: - Auswahl & Navigation

    func click(_ id: String) {
        let mods = NSEvent.modifierFlags
        if mods.contains(.command) {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else if mods.contains(.shift), let c = cursor,
                  let a = visibleIndex.position(of: c, in: visible),
                  let b = visibleIndex.position(of: id, in: visible) {
            selection.formUnion(visible[min(a, b)...max(a, b)].map(\.id))
        } else {
            selection = [id]
        }
        cursor = id
    }

    /// Klick auf eine Karte in „Nebeneinander“, mit ⌘ und ⇧ mehrere
    func clickPair(_ id: String) {
        let mods = NSEvent.modifierFlags
        if mods.contains(.command) { togglePair(id) } else if mods.contains(.shift) { extendPairs(to: id) } else { activate(id) }
    }

    func togglePair(_ id: String) {
        guard selection.contains(id) else {
            selection.insert(id)
            cursor = id
            return
        }
        // Eine Karte bleibt immer gewählt; die aktive muss dazugehören, sonst wirkten die Tasten auf sie allein
        guard selection.count > 1 else { return }
        selection.remove(id)
        if cursor == id { cursor = pairNavigation.ids.first { selection.contains($0) } }
    }

    func extendPairs(to id: String) {
        selection.formUnion(pairNavigation.range(from: cursor ?? id, to: id))
        cursor = id
    }

    /// Genau dieses Set aktiv machen (Cursor und Auswahl)
    func activate(_ id: String) {
        cursor = id
        selection = [id]
    }

    /// Zeilen der Ansicht „Nebeneinander“, jedes Set höchstens einmal
    var pairNavigation: PairNavigation { cached("pairs", contentVersion) { buildPairNavigation() } }

    func buildPairNavigation() -> PairNavigation {
        var seen = Set<String>()
        let rows = visibleComparisonGroups.map { g in
            let original = idByKey[g.id].flatMap { seen.insert($0).inserted ? $0 : nil }
            let copies = g.proposals.compactMap { idByKey[resolvedKey($0.path)] }.filter { seen.insert($0).inserted }
            return PairNavigation.Row(original: original, copies: copies)
        }
        return PairNavigation(rows: rows, guests: seen.filter { shown($0) == nil })
    }

    /// Nur in „Nebeneinander“: Fotos des geöffneten Ordners, die als Karte zu sehen sind, weil ein anderes Exemplar in der
    /// Ansicht liegt. Sie stehen nicht in `visible` - Massenaktionen über die Ansicht lassen sie aus.
    var pairGuests: Set<String> { viewMode == .pairs ? pairNavigation.guests : [] }

    /// Foto, das man gerade anklicken kann: in der Ansicht oder als Karte in „Nebeneinander“
    func selectable(_ id: String) -> PhotoSet? { shown(id) ?? (pairGuests.contains(id) ? loaded(id) : nil) }

    /// Zurück im Raster: Dort sind die Gäste nicht zu sehen, also darf auch keine Taste auf sie wirken
    func dropPairGuests() {
        selection = selection.filter { shown($0) != nil }
        if let c = cursor, shown(c) == nil { cursor = visible.first?.id }
        if selection.isEmpty, let c = cursor { selection = [c] }
    }

    /// In „Nebeneinander“ müssen das aktive Set und die Auswahl als Karten zu sehen sein, sonst wirken
    /// 1–5/X/A/V auf Fotos, die man gar nicht sieht
    func ensurePairCursor() {
        guard viewMode == .pairs, let id = pairNavigation.entry(cursor) else { return }
        if cursor == id, selection.count > 1, selection.contains(id) {
            let shown = selection.intersection(pairNavigation.ids)
            if shown != selection { selection = shown }
            return
        }
        if cursor != id || selection != [id] { activate(id) }
    }

    /// ↑/↓ in „Nebeneinander“: gleiche Spalte der vorigen/nächsten Gruppe
    func movePairRow(_ delta: Int) {
        if let id = pairNavigation.stepRow(from: cursor, by: delta) { activate(id) }
    }

    /// Id des Sets zu einem Pfad, falls man es gerade anklicken kann
    func visibleID(for path: String) -> String? {
        guard let id = idByKey[resolvedKey(path)], selectable(id) != nil else { return nil }
        return id
    }

    func selectAll() {
        if viewMode == .pairs {
            // Nur die Kopien: Mit den Originalen zusammen bliebe von keinem Foto etwas übrig
            let copies = pairNavigation.copies
            guard let first = copies.first else { return }
            selection = Set(copies)
            if cursor.map(selection.contains) != true { cursor = first }
            return
        }
        selection = Set(visible.map(\.id))
        if cursor == nil, let first = visible.first?.id {
            cursor = first
        }
    }

    func deselectAll() {
        if let c = cursor {
            selection = [c]
        } else {
            selection.removeAll()
        }
    }

    func move(_ delta: Int, extend: Bool = false) {
        guard !visible.isEmpty else { return }
        if viewMode == .pairs {
            if let id = pairNavigation.step(from: cursor, by: delta) { activate(id) }
            return
        }
        let current = cursor.flatMap { visibleIndex.position(of: $0, in: visible) } ?? 0
        let next = min(max(current + delta, 0), visible.count - 1)
        let id = visible[next].id
        cursor = id
        if extend { selection.insert(id) } else { selection = [id] }
        preloadLoupe()
    }

    /// Lädt in der Großansicht die nächsten zwei Bilder vor und bricht ab, was beim schnellen Blättern liegen blieb. Im Raster
    /// nichts vorladen: Die großen Bilder verdrängten dort die kleinen aus dem Speicher.
    func preloadLoupe() {
        var wanted: [URL] = []
        if loupeOpen, viewMode == .grid, let c = cursor, let i = visibleIndex.position(of: c, in: visible) {
            wanted = visible[i..<min(i + 3, visible.count)].map(\.primary)
        }
        for (url, task) in loupePreloads where !wanted.contains(url) {
            task.cancel()
            loupePreloads[url] = nil
        }
        // Das gezeigte Bild lädt die Ansicht selbst
        for url in wanted.dropFirst() where loupePreloads[url] == nil {
            loupePreloads[url] = Task { _ = await Thumbnails.shared.image(for: url, size: Thumbnails.loupeSize) }
        }
    }

    /// Info zu einem Foto: in der Spalte rechts, wenn es in der Ansicht liegt; über Werkzeugen (die die Spalte
    /// verdecken) und für Fotos außerhalb der Ansicht als Fenster
    func inspect(_ set: PhotoSet? = nil) {
        if comparisonID != nil || toolOpen {
            inspectingSet = set ?? cursorSet
            return
        }
        if let set, set.id != cursor {
            guard selectable(set.id) != nil else { inspectingSet = set; return }
            activate(set.id)
        }
        infoPanelOpen = true
    }

    /// ⌘I, Taste I und Knopf in der Werkzeugleiste
    func toggleInfo() {
        if infoPanelOpen, comparisonID == nil, !toolOpen { infoPanelOpen = false } else { inspect() }
    }

    func inspectNext() {
        guard let current = inspectingSet,
              let idx = visibleIndex.position(of: current.id, in: visible),
              idx + 1 < visible.count else { return }
        let next = visible[idx + 1]
        cursor = next.id
        selection = [next.id]
        inspectingSet = next
    }

    func inspectPrevious() {
        guard let current = inspectingSet,
              let idx = visibleIndex.position(of: current.id, in: visible),
              idx > 0 else { return }
        let prev = visible[idx - 1]
        cursor = prev.id
        selection = [prev.id]
        inspectingSet = prev
    }

    func copyPath(for set: PhotoSet) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(set.primary.path, forType: .string)
        notice = String(localized: "Pfad kopiert: \(set.primary.lastPathComponent)")
    }

    /// Snoopy-Erkennung für ein Set (Info-Fenster) - Screenshot-Prüfung und Vision-Texterkennung laufen
    /// im Hintergrund, das Ergebnis landet in den Zwischenspeichern der Filter
    func snoopyStatus(for set: PhotoSet) async -> Bool {
        guard Self.hasArchive else { return false }
        if let cached = snoopyCache[set.id] { return cached }
        if isOffline { return false }
        let knownShot = screenshotCache[set.id]
        let url = set.primary
        let (shot, snoopy) = await Task.detached(priority: .userInitiated) { () -> (Bool, Bool) in
            let shot = knownShot ?? ScreenshotDetector.isScreenshot(url)
            return (shot, shot && ScreenshotDetector.isSnoopy(url))
        }.value
        screenshotCache[set.id] = shot
        snoopyCache[set.id] = snoopy
        return snoopy
    }
}

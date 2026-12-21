import Foundation

/// Entscheidet, ob eine Kopie aussortiert (1★) werden darf, wenn ihr Original bekannt ist. Reine Funktion ohne
/// Dateizugriff (Ausnahme: `FolderComparison.extraWork` liest Sidecars für „mehr Bearbeitungen“) - die Oberfläche
/// lädt das Original vorher frisch von der Platte und legt noch nicht geschriebene Bewertungen darüber.
public enum RejectGuard {

    /// Warum `copy` nicht aussortiert werden darf, sonst nil.
    /// - original: Original in aktuellem Stand (frisch gelesen); nil = nicht (mehr) auffindbar
    /// - rejectedNow: Sets, die im selben Durchgang schon 1★ bekommen haben
    /// - reliedOn: Originale, auf die sich schon aussortierte Kopien im selben Durchgang verlassen
    /// - bulk: „Alle übernehmen“ - zusätzlich nie Sets in `Selects`/`Output` und nie Exemplare mit mehr Sternen
    ///   oder Bearbeitungen als das Original
    public static func blocker(copy: PhotoSet, original: PhotoSet?, rejectedNow: Set<String> = [],
                               reliedOn: Set<String> = [], bulk: Bool = false) -> String? {
        guard let original else { return String(localized: "Original nicht gefunden") }
        if original.id == copy.id { return String(localized: "Original ist dieselbe Datei") }
        if original.rating == 1 || original.rating == -1 || rejectedNow.contains(original.id) {
            return String(localized: "Original ist selbst aussortiert")
        }
        if reliedOn.contains(copy.id) { return String(localized: "ist selbst das Original einer anderen aussortierten Kopie") }
        if FolderComparison.isInTrash(original.primary) { return String(localized: "Original liegt nur in einem Trash-Ordner") }
        if FileKinds.isInGreenSelection(original.dir), !FileKinds.isInGreenSelection(copy.dir) {
            return String(localized: "Original liegt nur in einer grünen Auswahl")
        }
        guard bulk else { return nil }
        if copy.dir.pathComponents.contains(where: { $0 == "Selects" || $0 == "Output" }) {
            return String(localized: "liegt in Selects/Output")
        }
        return FolderComparison.extraWork(copy, comparedTo: original, inVariants: [])
    }
}

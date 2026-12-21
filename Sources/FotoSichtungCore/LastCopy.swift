import Foundation

/// Warnt, bevor mit einer Kopie auch ihr Original gelöscht wird und damit kein Exemplar übrig bleibt.
public enum LastCopy {
    /// - deleting: Dateien (`Proposals.key`), die gelöscht werden sollen
    /// - links: bekannte Paare „gleiches Foto“ (Original und Kopie, Reihenfolge egal)
    /// - exists: liegt die Datei noch auf der Platte? Wird nur für betroffene Gruppen gefragt
    /// Ergebnis: je Gruppe, von der nichts übrig bliebe, die zu löschenden Dateien (mindestens zwei), sortiert
    public static func lost(deleting: Set<String>, links: some Sequence<(String, String)>,
                            exists: (String) -> Bool) -> [[String]] {
        var neighbours: [String: Set<String>] = [:]
        for (a, b) in links where a != b {
            neighbours[a, default: []].insert(b)
            neighbours[b, default: []].insert(a)
        }
        var seen = Set<String>()
        var out: [[String]] = []
        for start in deleting.sorted() where neighbours[start] != nil && !seen.contains(start) {
            var group: Set<String> = [start]
            var todo = [start]
            while let k = todo.popLast() {
                for n in neighbours[k] ?? [] where group.insert(n).inserted { todo.append(n) }
            }
            seen.formUnion(group)
            let gone = group.intersection(deleting)
            guard gone.count > 1, !group.subtracting(deleting).contains(where: exists) else { continue }
            out.append(gone.sorted())
        }
        return out
    }
}

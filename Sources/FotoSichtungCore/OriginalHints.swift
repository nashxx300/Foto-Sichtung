import Foundation

/// Was bei mehreren Exemplaren desselben Fotos dafür spricht, gerade dieses zu behalten. Nur eine Entscheidungshilfe zum
/// Anzeigen - die App leitet daraus nichts ab.
public enum OriginalHints {
    public enum Hint: CaseIterable, Sendable {
        case stars, edits, files, session, name, older

        public var text: String {
            switch self {
            case .stars: String(localized: "mehr Sterne")
            case .edits: String(localized: "bearbeitet")
            case .files: String(localized: "mehr zugehörige Bilddateien")
            case .session: String(localized: "liegt in einer Session")
            case .name: String(localized: "ursprünglicher Dateiname")
            case .older: String(localized: "ältere Datei")
            }
        }
    }

    /// Nur, worin `s` alle `others` übertrifft. Fragt die Größe von Sidecars ab - im Hintergrund aufrufen.
    public static func hints(for s: PhotoSet, comparedTo others: [PhotoSet]) -> [Hint] {
        guard !others.isEmpty else { return [] }
        func beats(_ value: (PhotoSet) -> Int) -> Bool {
            let mine = value(s)
            return others.allSatisfy { mine > value($0) }
        }
        return Hint.allCases.filter { hint in
            switch hint {
            // Ein Stern heißt „aussortiert“, spricht also nie für ein Foto
            case .stars: beats { max($0.rating ?? 0, 1) }
            case .edits: beats { FolderComparison.edits($0).count }
            case .files: beats { $0.images.count }
            case .session: beats { -DuplicateDetector.sessionRank($0.dir) } && DuplicateDetector.sessionRank(s.dir) < 2
            case .name: beats { DuplicateDetector.baseStem($0.stem) == $0.stem ? 1 : 0 }
            // Dateisysteme runden Zeiten verschieden, deshalb erst ab zwei Sekunden
            case .older: others.allSatisfy { $0.modified.timeIntervalSince(s.modified) > 2 }
            }
        }
    }
}

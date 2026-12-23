import Foundation

/// Kurze Ordnernamen für Exemplare desselben Fotos. Zwei Ordner reichen meist („Session / Capture“). Gibt es die Session zweimal,
/// steht davor so viel mehr, dass man die Exemplare unterscheiden kann („2025 / Session / Capture“).
public enum FolderLabel {
    /// Name je Ordner (Pfad), für verschiedene Ordner immer verschieden
    public static func texts(for dirs: [String]) -> [String: String] {
        let dirs = Array(Set(dirs))
        let full = dirs.map { ($0 as NSString).pathComponents.filter { $0 != "/" } }
        for parts in [full.map(withoutStart), full] {
            for n in 2...max(2, parts.map(\.count).max() ?? 2) {
                let names = parts.map { $0.suffix(n).joined(separator: " / ") }
                guard Set(names).count == dirs.count else { continue }
                // Lange Wege kürzen, solange sie dabei verschieden bleiben
                let short = parts.map { p in p.count >= n && n > 3 ? ([p[p.count - n], "…"] + p.suffix(2)).joined(separator: " / ") : p.suffix(n).joined(separator: " / ") }
                return Dictionary(uniqueKeysWithValues: zip(dirs, Set(short).count == dirs.count ? short : names))
            }
        }
        return Dictionary(uniqueKeysWithValues: dirs.map { ($0, $0) })
    }

    /// „/Users/…“ und „/Volumes“ sagen nichts über das Foto
    private static func withoutStart(_ parts: [String]) -> [String] {
        let skip: Set<String> = ["Users", NSUserName(), "Pictures", "Volumes"]
        return Array(parts.drop { skip.contains($0) })
    }
}

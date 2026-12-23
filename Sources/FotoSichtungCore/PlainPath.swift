import Foundation

/// Pfade vergleichen, ohne das Laufwerk zu fragen. `standardizedFileURL` sieht bei URLs, die vom Dateisystem kommen
/// (Einlesen, Ordnerauswahl), jedes Mal nach, ob es die Datei gibt; `URL(fileURLWithPath:)` ohne `isDirectory` immer.
/// Auf dem NAS wartet dabei die ganze App: Beim Sortieren von tausenden Ordnern hing sie so minutenlang.
/// Für alles in der Oberfläche deshalb diese hier. Symlinks lösen beide nicht auf.
extension URL {
    /// Wie `standardizedFileURL.path`, nur aus dem Text
    public var plainPath: String {
        let p = path
        // Der Normalfall: nichts zu tun
        if !p.hasPrefix("/private/"), !p.contains("/."), !p.contains("//") { return p.count > 1 && p.hasSuffix("/") ? String(p.dropLast()) : p }
        var parts: [Substring] = []
        for c in p.split(separator: "/") where c != "." {
            if c == ".." { _ = parts.popLast() } else { parts.append(c) }
        }
        // macOS zeigt /private/var, /private/tmp und /private/etc auch ohne /private
        if parts.count > 1, parts[0] == "private", ["var", "tmp", "etc"].contains(parts[1]) { parts.removeFirst() }
        return "/" + parts.joined(separator: "/")
    }

    /// Wie `standardizedFileURL.pathComponents`
    public var plainComponents: [String] { (plainPath as NSString).pathComponents }

    /// Für Pfade von Fotos
    public init(filePlain path: String) { self.init(fileURLWithPath: path, isDirectory: false) }
}

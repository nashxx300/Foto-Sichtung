import Foundation

/// Sprache der Oberfläche. Der deutsche Text im Code ist zugleich der Schlüssel, die Übersetzungen stehen in
/// `Sprachen/<kürzel>.lproj/Localizable.strings`. Ohne diese Dateien (Tests, `swift run`) bleibt alles deutsch.
public enum AppLanguage {
    /// Für ausgeschriebene Datumsangaben: passt zur Sprache der Texte, nicht zur Region des Mac
    public static let locale: Locale = {
        let current = Bundle.main.preferredLocalizations.first ?? "de"
        let isTranslated = Bundle.main.url(forResource: "Localizable", withExtension: "strings",
                                           subdirectory: nil, localization: current) != nil
        return current == "de" || !isTranslated ? Locale(identifier: "de_DE") : .current
    }()
}

/// „a, b und c“ - für Aufzählungen mitten im Satz
public func joinedWithAnd(_ parts: [String]) -> String {
    guard parts.count > 1, let last = parts.last else { return parts.first ?? "" }
    return String(localized: "\(parts.dropLast().joined(separator: ", ")) und \(last)")
}

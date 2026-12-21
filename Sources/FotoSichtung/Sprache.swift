import AppKit
import SwiftUI

/// Sprache der App, unabhängig vom Mac (Menü Foto-Sichtung → Sprache). Gespeichert wird sie wie in den
/// Systemeinstellungen („Sprache & Region → Apps“) als `AppleLanguages` der App. macOS liest das nur beim Start,
/// deshalb gilt die neue Sprache erst nach einem Neustart.
enum AppSprache: String, CaseIterable, Identifiable {
    case system = "", deutsch = "de", english = "en"

    var id: String { rawValue }

    static var gewaehlt: AppSprache {
        get {
            // Nur die Einstellung der App selbst, nicht die Sprachliste des Mac
            let eigene = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?["AppleLanguages"] as? [String]
            return eigene?.first.flatMap { code in allCases.first { !$0.rawValue.isEmpty && code.hasPrefix($0.rawValue) } } ?? .system
        }
        set {
            if newValue == .system {
                UserDefaults.standard.removeObject(forKey: "AppleLanguages")
            } else {
                UserDefaults.standard.set([newValue.rawValue], forKey: "AppleLanguages")
            }
        }
    }

    /// Sprache, in der die App gerade läuft
    static var aktiv: String { Bundle.main.preferredLocalizations.first ?? "de" }

    /// Die Sprachen heißen in jeder Sprache gleich, damit man die eigene immer findet
    @ViewBuilder var titel: some View {
        switch self {
        case .system: Text("Wie der Mac")
        case .deutsch: Text(verbatim: "Deutsch")
        case .english: Text(verbatim: "English")
        }
    }
}

/// Untermenü „Sprache“ im Menü der App
struct SprachMenue: View {
    @State private var auswahl = AppSprache.gewaehlt

    var body: some View {
        Picker("Sprache", selection: $auswahl) {
            ForEach(AppSprache.allCases) { s in s.titel.tag(s) }
        }
        .onChange(of: auswahl) { _, neu in
            AppSprache.gewaehlt = neu
            neuStartenFragen()
        }
    }

    private func neuStartenFragen() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Die neue Sprache gilt nach einem Neustart der App.")
        alert.informativeText = String(localized: "Bewertungen und Einstellungen bleiben erhalten.")
        alert.addButton(withTitle: String(localized: "Jetzt neu starten"))
        alert.addButton(withTitle: String(localized: "Später"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        neuStarten()
    }

    /// Startet die App neu, sobald sie beendet ist. Beenden läuft wie gewohnt über ⌘Q: Laufendes Speichern und
    /// Löschen wird erst fertig, eine laufende Session-Kopie fragt nach.
    private func neuStarten() {
        let pfad = Bundle.main.bundlePath
        guard pfad.hasSuffix(".app") else { return }   // swift run: kein App-Paket zum Neustarten
        let warten = Process()
        warten.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Wartet, bis dieser Prozess weg ist, dann öffnen. Wird das Beenden abgebrochen (laufende Session-Kopie),
        // gibt es nach 10 Minuten auf, statt die App irgendwann später unerwartet zu öffnen.
        let pid = ProcessInfo.processInfo.processIdentifier
        warten.arguments = ["-c", "for i in $(seq 3000); do kill -0 \(pid) 2>/dev/null || exec /usr/bin/open \"$0\"; sleep 0.2; done", pfad]
        try? warten.run()
        NSApp.terminate(nil)
    }
}

import Foundation

/// Einstellungen nur für die eigenen Macs (`privat.json` neben dem Paket, nicht in der veröffentlichten Fassung).
/// Ohne die Datei fehlen Archiv-Funktionen und der Knopf zum Verbinden des Netzlaufwerks, alles andere geht genauso.
struct Einrichtung: Decodable {
    struct Netzlaufwerk: Decodable { let name: String, pfad: String, adresse: String }
    /// Ordner mit allen Sessions
    var archiv: String?
    var netzlaufwerk: Netzlaufwerk?

    static let aktuell: Einrichtung = {
        let file = repoDirectory.appendingPathComponent("foto-sichtung-app/privat.json")
        return (try? JSONDecoder().decode(Einrichtung.self, from: Data(contentsOf: file))) ?? Einrichtung()
    }()
}

/// Projektordner mit `privat.json` und den KI-Vorschlägen: trägt build_app.sh als `FotoToolsRepo` in die Info.plist ein.
/// Die veröffentlichte Fassung hat keinen und sieht nur im eigenen Ordner unter „Application Support“ nach.
let repoDirectory: URL = {
    if let path = Bundle.main.object(forInfoDictionaryKey: "FotoToolsRepo") as? String {
        return URL(fileURLWithPath: path)
    }
    #if DEBUG
    // Tests sehen weder `privat.json` noch die echten Vorschläge
    if let test = AppFolders.testFolder { return test }
    // Nur bei `swift run`: im fertigen Programm stünde sonst der Ordner, in dem es gebaut wurde
    return URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    #else
    return AppFolders.support
    #endif
}()

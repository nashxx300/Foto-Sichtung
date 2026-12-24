// swift-tools-version:5.10
import Foundation
import PackageDescription

// Anbindungen an weitere Programme gibt es nur in der eigenen Fassung: gebaut wird sie nur, wenn ihr Ordner da ist
let erweitert = FileManager.default.fileExists(atPath: Context.packageDirectory + "/Sources/FotoSichtungErweiterungen")

var targets: [Target] = [
    // Dateilogik ohne UI (Scannen, Bewertung lesen/schreiben, Löschen) - getestet
    .target(name: "FotoSichtungCore"),
    // SwiftUI-Oberfläche
    .executableTarget(name: "FotoSichtung",
                      dependencies: ["FotoSichtungCore"] + (erweitert ? ["FotoSichtungErweiterungen"] : [])),
    .testTarget(name: "FotoSichtungCoreTests", dependencies: ["FotoSichtungCore"]),
    // Die App ohne sichtbares Fenster: `Library` und die Ansichten mit Dummy-Fotos
    .testTarget(name: "FotoSichtungTests", dependencies: ["FotoSichtung", "FotoSichtungCore"]),
]
if erweitert {
    targets += [
        .target(name: "FotoSichtungErweiterungen", dependencies: ["FotoSichtungCore"]),
        .testTarget(name: "FotoSichtungErweiterungenTests", dependencies: ["FotoSichtungErweiterungen", "FotoSichtungCore"]),
    ]
}

let package = Package(
    name: "FotoSichtung",
    platforms: [.macOS(.v14)],
    targets: targets
)

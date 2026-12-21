import FotoSichtungCore
import SwiftUI

/// Gemeinsame Gestaltungswerte – Farben nach Bedeutung, Radien, Abstände
enum Theme {
    // Farben nach Bedeutung
    static let proposal = Color.indigo
    static let reject = Color.red
    static let original = Color.blue
    static let live = Color.yellow
    static let video = Color.pink
    static let raw = Color.teal
    static let green = Color.green
    static let series = Color.mint

    // Radien
    static let radiusS: CGFloat = 6
    static let radiusM: CGFloat = 10
    static let radiusL: CGFloat = 14

    // Abstände
    static let s1: CGFloat = 4
    static let s2: CGFloat = 8
    static let s3: CGFloat = 12
    static let s4: CGFloat = 16
    static let s5: CGFloat = 24

    /// Kurze Feder für Auswahl, Hover und Bewertung
    static let snappy = Animation.spring(response: 0.25, dampingFraction: 0.85)

    /// Farbe der Dateityp-Kapsel
    static func typeColor(_ typeLabel: String) -> Color {
        if FileKinds.isRaw(typeLabel) { return raw }
        if FileKinds.isVideo(typeLabel) { return video }
        return .gray
    }
}

/// Technische Angaben, die man im Menü „Darstellung“ einschaltet (für die Familie aus, für Profis an)
enum DisplayPrefs {
    /// Pfadleiste unter den Fotos (wie im Finder, ⌥⌘P)
    static let pathBar = "showPathBar"
    /// Dateityp („HEIC“, „NEF“) auf den Vorschaubildern und in der Großansicht
    static let fileTypes = "showFileTypes"
}

/// Kleine Kapsel mit optionalem Symbol (Dateityp, LIVE, Vorschlag, 1★ …)
struct TagCapsule: View {
    let text: String
    var systemImage: String? = nil
    var tint: Color = .gray
    /// true = kräftig gefüllt (auf Fotos lesbar), false = zart getönt (auf Flächen)
    var filled = false

    var body: some View {
        HStack(spacing: 3) {
            if let systemImage { Image(systemName: systemImage).imageScale(.small) }
            Text(text)
        }
        .font(.system(size: 11, weight: .semibold))
        .lineLimit(1)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .foregroundStyle(filled ? Color.white : tint)
        .background(Capsule().fill(filled ? AnyShapeStyle(tint.opacity(0.9)) : AnyShapeStyle(tint.opacity(0.16))))
    }
}

/// Grün markiertes Foto. Mit Fähnchen, damit es nicht nur an der Farbe zu erkennen ist.
struct GreenMark: View {
    let color: ColorMarks
    var size: CGFloat = 16

    private var text: String { color.conflict.map { String(localized: "Grün markiert. Nicht einheitlich: \($0)") } ?? String(localized: "Grün markiert") }

    var body: some View {
        if color.isGreen {
            Image(systemName: "flag.fill")
                .font(.system(size: size * 0.5, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(Circle().fill(Color(red: 0.13, green: 0.55, blue: 0.24)))
                .overlay(Circle().strokeBorder(.white.opacity(0.85), lineWidth: 1))
                .help(text)
                .accessibilityElement()
                .accessibilityLabel(text)
        }
    }
}

/// Tastenkürzel als kleine Taste gezeichnet
struct KeyCap: View {
    let key: LocalizedStringKey
    var label: LocalizedStringKey? = nil

    var body: some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.08)))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.primary.opacity(0.15), lineWidth: 0.5))
            if let label { Text(label).foregroundStyle(.secondary) }
        }
        .font(.subheadline)
    }
}

extension View {
    /// Karte: Material, feine Kontur, weicher Schatten
    func cardStyle(radius: CGFloat = Theme.radiusM, tint: Color? = nil) -> some View {
        self
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(tint.map { AnyShapeStyle($0.opacity(0.08)) } ?? AnyShapeStyle(.background.secondary)))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(tint.map { $0.opacity(0.45) } ?? Color.primary.opacity(0.08), lineWidth: 1))
            .shadow(color: .black.opacity(0.06), radius: 6, y: 2)
    }

    /// Schwebende Leiste (Banner, Loupe-Bedienleiste)
    func hudStyle(radius: CGFloat = Theme.radiusL) -> some View {
        self
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }
}

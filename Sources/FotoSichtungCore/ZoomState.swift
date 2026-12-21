import CoreGraphics

/// Zoom und Ausschnitt eines Bildes: `scale` 1 = eingepasst, `center` = Bildpunkt in der Mitte der Fläche in relativen
/// Koordinaten (0…1) - so bleiben auch Bilder verschiedener Auflösung deckungsgleich.
public struct ZoomState: Equatable, Sendable {
    public private(set) var scale: CGFloat = 1
    public private(set) var center = CGPoint(x: 0.5, y: 0.5)

    public init() {}

    /// Neuer Maßstab. `anchor` (Abstand von der Mitte der Fläche in Punkten) bleibt stehen, damit man dorthin zoomt,
    /// wo der Mauszeiger ist. `fitted` = Größe des eingepassten Bildes, `area` = Größe der Fläche.
    public mutating func setScale(_ new: CGFloat, max limit: CGFloat, anchor: CGSize = .zero, fitted: CGSize, area: CGSize) {
        let old = scale
        scale = min(Swift.max(new, 1), Swift.max(limit, 1))
        if fitted.width > 0, fitted.height > 0 {
            center.x += anchor.width / fitted.width * (1 / old - 1 / scale)
            center.y += anchor.height / fitted.height * (1 / old - 1 / scale)
        }
        clamp(fitted: fitted, area: area)
    }

    /// Verschiebt das Bild um `delta` Punkte, ausgehend vom Ausschnitt `start`
    public mutating func pan(from start: CGPoint, by delta: CGSize, fitted: CGSize, area: CGSize) {
        guard scale > 1, fitted.width > 0, fitted.height > 0 else { return }
        center = CGPoint(x: start.x - delta.width / (fitted.width * scale), y: start.y - delta.height / (fitted.height * scale))
        clamp(fitted: fitted, area: area)
    }

    /// Das Bild füllt die Fläche, soweit es groß genug ist - man kann es nicht aus dem Blick schieben
    private mutating func clamp(fitted: CGSize, area: CGSize) {
        func limit(_ value: CGFloat, _ shown: CGFloat, _ area: CGFloat) -> CGFloat {
            guard shown > area, shown > 0 else { return 0.5 }
            let half = area / shown / 2
            return min(Swift.max(value, half), 1 - half)
        }
        center = CGPoint(x: limit(center.x, fitted.width * scale, area.width), y: limit(center.y, fitted.height * scale, area.height))
    }
}

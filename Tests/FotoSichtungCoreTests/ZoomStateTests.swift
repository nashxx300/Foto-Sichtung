import CoreGraphics
import Testing
@testable import FotoSichtungCore

// Fläche 800×600, eingepasstes Bild 800×600
private let area = CGSize(width: 800, height: 600)

@Test func zoomKeepsPointUnderMouse() {
    var z = ZoomState()
    // Zeiger 200 pt rechts, 100 pt über der Mitte: darunter liegt der Bildpunkt (0,75 | 0,333)
    let anchor = CGSize(width: 200, height: -100)
    for s in [2.0, 3.5, 6.0] {
        z.setScale(s, max: 8, anchor: anchor, fitted: area, area: area)
        let x = z.center.x + anchor.width / (area.width * z.scale), y = z.center.y + anchor.height / (area.height * z.scale)
        #expect(abs(x - 0.75) < 0.0001)
        #expect(abs(y - 1.0 / 3) < 0.0001)
    }
}

@Test func zoomStaysWithinLimitsAndFitsAgain() {
    var z = ZoomState()
    z.setScale(100, max: 8, fitted: area, area: area)
    #expect(z.scale == 8)
    z.pan(from: z.center, by: CGSize(width: -900, height: 400), fitted: area, area: area)
    #expect(z.center != CGPoint(x: 0.5, y: 0.5))
    z.setScale(0.2, max: 8, fitted: area, area: area)
    #expect(z == ZoomState())
}

@Test func panCannotPushImageOutOfView() {
    var z = ZoomState()
    z.pan(from: z.center, by: CGSize(width: 500, height: 500), fitted: area, area: area)
    #expect(z == ZoomState())
    z.setScale(2, max: 8, fitted: area, area: area)
    z.pan(from: z.center, by: CGSize(width: 5000, height: -5000), fitted: area, area: area)
    #expect(z.center == CGPoint(x: 0.25, y: 0.75))
}

@Test func narrowImageStaysCentredUntilItFillsTheArea() {
    // Hochformat 300×600 in 800×600: bei 2-fach noch schmaler als die Fläche
    let fitted = CGSize(width: 300, height: 600)
    var z = ZoomState()
    z.setScale(2, max: 8, anchor: CGSize(width: 100, height: 200), fitted: fitted, area: area)
    #expect(z.center.x == 0.5)
    #expect(z.center.y > 0.5)
}

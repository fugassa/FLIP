import CoreGraphics
import Foundation

/// Misure della ruota di Windows (Wheel.cs, WheelLayout.cs), nelle stesse unità: la ruota è disegnata in un
/// quadrato di 420 unità e mostrata a 320 punti. Qui il quadrato è più grande (600) per l'anello esterno.
enum WheelGeometry {
    static let canvas: CGFloat = 600
    static let center = CGPoint(x: canvas / 2, y: canvas / 2)
    /// 420 unità diventano 320 punti sullo schermo, come PrimaryDipSize su Windows.
    static let scale: CGFloat = 320.0 / 420.0
    static var panelSide: CGFloat { canvas * scale }

    static let diskRadius: CGFloat = 207
    static let sectorInner: CGFloat = 98
    static let sectorOuter: CGFloat = 185
    static let labelRadius: CGFloat = 141.5
    static let fanInner: CGFloat = 217
    static let fanOuter: CGFloat = 282
    static let fanLabelRadius: CGFloat = (fanInner + fanOuter) / 2
    static let hoverShift: CGFloat = 3.5
    static let progressRadius: CGFloat = 91
    /// Spicchi diretti al massimo; i formati in più vanno in gruppi con l'anello esterno.
    static let primaryCapacity = 8

    /// Punto a distanza `radius` dal centro, con 0° in alto e angoli in senso orario (WheelLayout.At).
    static func point(_ radius: CGFloat, _ degrees: Double) -> CGPoint {
        let radians = degrees * .pi / 180
        return CGPoint(x: center.x + radius * CGFloat(sin(radians)), y: center.y - radius * CGFloat(cos(radians)))
    }

    /// Direzione dalla bisettrice dello spicchio verso l'esterno, per lo scivolamento al passaggio del mouse.
    static func outward(_ degrees: Double) -> CGVector {
        let radians = degrees * .pi / 180
        return CGVector(dx: sin(radians), dy: -cos(radians))
    }

    static func span(_ count: Int) -> Double { 360.0 / Double(max(count, 1)) }

    /// Angolo (0° in alto, orario) e distanza dal centro di un punto nel quadrato della ruota.
    static func polar(_ point: CGPoint) -> (radius: CGFloat, degrees: Double) {
        let dx = point.x - center.x, dy = point.y - center.y
        var degrees = atan2(Double(dx), Double(-dy)) * 180 / .pi
        if degrees < 0 { degrees += 360 }
        return (hypot(dx, dy), degrees)
    }
}

/// Anello esterno di un gruppo "+ EXTRA": stesso calcolo di WheelLayout.Fan.
struct Fan: Equatable {
    let count: Int
    let start: Double
    let sweep: Double

    init(parentIndex: Int, primaryCount: Int, childCount: Int) {
        let parentAngle = Double(parentIndex) * WheelGeometry.span(primaryCount)
        count = childCount
        sweep = min(156, Double(childCount) * 24)
        start = parentAngle - sweep / 2
    }

    var step: Double { sweep / Double(max(count, 1)) }
    var gap: Double { min(1.1, step * 0.09) }
    func angle(_ index: Int) -> Double { start + (Double(index) + 0.5) * step }

    func hit(radius: CGFloat, degrees: Double) -> Int? {
        guard radius >= WheelGeometry.fanInner, radius <= WheelGeometry.fanOuter else { return nil }
        let offset = ((degrees - start).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        guard offset < sweep else { return nil }
        let index = Int(offset / step)
        let within = offset - Double(index) * step
        return within >= gap && within <= step - gap ? index : nil
    }
}

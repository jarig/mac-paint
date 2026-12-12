import CoreGraphics
import CoreText
import Foundation

public func + (p: CGPoint, v: CGVector) -> CGPoint { CGPoint(x: p.x + v.dx, y: p.y + v.dy) }
public func - (a: CGPoint, b: CGPoint) -> CGVector { CGVector(dx: a.x - b.x, dy: a.y - b.y) }

public enum Geometry {
    public static func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let lenSq = dx * dx + dy * dy
        guard lenSq > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    /// Square anchored at `start` that grows toward `current` in whichever direction the drag goes.
    public static func squareRect(from start: CGPoint, to current: CGPoint) -> CGRect {
        let dx = current.x - start.x, dy = current.y - start.y
        let side = max(abs(dx), abs(dy))
        let x = dx < 0 ? start.x - side : start.x
        let y = dy < 0 ? start.y - side : start.y
        return CGRect(x: x, y: y, width: side, height: side)
    }

    /// Snaps the segment direction to the nearest 45-degree increment, preserving its length.
    public static func constrain45(from start: CGPoint, to end: CGPoint) -> CGPoint {
        let dx = end.x - start.x, dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 0 else { return end }
        let step = Double.pi / 4
        let angle = (atan2(dy, dx) / step).rounded() * step
        let rawX = start.x + cos(angle) * length
        let rawY = start.y + sin(angle) * length
        // Axis-aligned snaps land on whole pixels exactly; avoid tiny trig residue.
        let ax = abs(cos(angle)) < 1e-9 ? start.x : rawX
        let ay = abs(sin(angle)) < 1e-9 ? start.y : rawY
        return CGPoint(x: ax, y: ay)
    }
}

public enum Measurement {
    public static func length(from a: CGPoint, to b: CGPoint) -> Double { hypot(b.x - a.x, b.y - a.y) }

    /// "50 px" for whole values, "42.4 px" otherwise.
    public static func label(_ length: Double) -> String {
        let rounded = (length * 10).rounded() / 10
        if rounded == rounded.rounded() { return "\(Int(rounded)) px" }
        return String(format: "%.1f px", rounded)
    }
}

public enum TextMetrics {
    public static let fontName = "Helvetica"

    public static func font(size: Double) -> CTFont {
        CTFontCreateWithName(fontName as CFString, size, nil)
    }

    public static func lineHeight(fontSize: Double) -> Double {
        let f = font(size: fontSize)
        return CTFontGetAscent(f) + CTFontGetDescent(f) + CTFontGetLeading(f)
    }

    public static func lines(_ string: String) -> [String] {
        string.components(separatedBy: "\n")
    }

    public static func size(of string: String, fontSize: Double) -> CGSize {
        let f = font(size: fontSize)
        var width = 0.0
        let lines = lines(string)
        for line in lines {
            let ctLine = CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: [kCTFontAttributeName as NSAttributedString.Key: f]))
            width = max(width, CTLineGetTypographicBounds(ctLine, nil, nil, nil))
        }
        return CGSize(width: max(ceil(width), 4), height: ceil(Double(lines.count) * lineHeight(fontSize: fontSize)))
    }
}

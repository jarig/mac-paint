import CoreGraphics
import CoreText
import Foundation

// MARK: Units

/// Display unit for lengths. mm/cm are label units scaled by the document's `measureScale`
/// (millimetres per pixel, default 1 px = 1 mm), not tied to DPI. px always shows raw pixels.
public enum MeasureUnit: String, Codable, CaseIterable, Hashable, Sendable {
    case px, mm, cm

    /// Value in this unit for a length in document pixels.
    public func value(fromPixels px: Double, mmPerPixel: Double = 1) -> Double {
        switch self {
        case .px: return px
        case .mm: return px * mmPerPixel
        case .cm: return px * mmPerPixel / 10
        }
    }

    /// Millimetres per unit (nil for px, which is not a physical unit).
    public var millimetres: Double? {
        switch self {
        case .px: return nil
        case .mm: return 1
        case .cm: return 10
        }
    }

    /// "50 px", "42.4 mm", "4.24 cm".
    public func format(_ pixels: Double, mmPerPixel: Double = 1) -> String {
        "\(formatValue(pixels, mmPerPixel: mmPerPixel)) \(rawValue)"
    }

    /// Number only, e.g. "4.24" (trailing zeros trimmed).
    public func formatValue(_ pixels: Double, mmPerPixel: Double = 1) -> String {
        Self.formatNumber(value(fromPixels: pixels, mmPerPixel: mmPerPixel), decimals: self == .cm ? 2 : 1)
    }

    /// Rounds to `decimals` places and trims trailing zeros, e.g. 4.20 -> "4.2".
    public static func formatNumber(_ value: Double, decimals: Int) -> String {
        let scale = pow(10.0, Double(decimals))
        let v = (value * scale).rounded() / scale
        var text = String(format: "%.\(decimals)f", v)
        while text.contains(".") && (text.hasSuffix("0") || text.hasSuffix(".")) { text.removeLast() }
        return text == "-0" ? "0" : text
    }
}

/// Layout shared by dimension rendering, bounds and hit testing.
public enum DimensionStyle {
    public static let tick = 6.0
    public static let fontSize = 13.0
    static let labelPadding = CGSize(width: 4, height: 2)
    static let labelOffset = 4.0
    /// Corner tab marking a manually entered label.
    public static let customMarkerSize = 6.0
    public static let customMarkerColor = RGBAColor(red: 1, green: 0.5, blue: 0)

    /// The custom label when one is set, otherwise the measured length in `unit` at `mmPerPixel`.
    public static func label(start: CGPoint, end: CGPoint, unit: MeasureUnit, custom: String? = nil, mmPerPixel: Double = 1) -> String {
        if let custom = normalizedCustomLabel(custom) { return custom }
        return unit.format(Measurement.length(from: start, to: end), mmPerPixel: mmPerPixel)
    }

    /// Trimmed custom label, or nil when it is blank (meaning "automatic").
    public static func normalizedCustomLabel(_ text: String?) -> String? {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Label box centred beside the segment midpoint, on the upper/left side.
    public static func labelRect(start: CGPoint, end: CGPoint, unit: MeasureUnit, custom: String? = nil, mmPerPixel: Double = 1) -> CGRect {
        let text = TextMetrics.size(of: label(start: start, end: end, unit: unit, custom: custom, mmPerPixel: mmPerPixel), fontSize: fontSize)
        let marker = normalizedCustomLabel(custom) == nil ? 0 : customMarkerSize
        let size = CGSize(width: text.width + labelPadding.width * 2 + marker, height: text.height + labelPadding.height * 2)
        let mid = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        let n = normal(start, end)
        // Push the box out along the normal until it clears the line.
        let reach = abs(n.dx) * size.width / 2 + abs(n.dy) * size.height / 2 + labelOffset
        let c = CGPoint(x: mid.x + n.dx * reach, y: mid.y + n.dy * reach)
        return CGRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height)
    }

    /// Unit normal pointing up (negative y) or, for vertical lines, left.
    static func normal(_ a: CGPoint, _ b: CGPoint) -> CGVector {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = hypot(dx, dy)
        guard len > 0 else { return CGVector(dx: 0, dy: -1) }
        var n = CGVector(dx: dy / len, dy: -dx / len)
        if n.dy > 1e-9 || (abs(n.dy) <= 1e-9 && n.dx > 0) { n = CGVector(dx: -n.dx, dy: -n.dy) }
        return n
    }
}

// MARK: Brushes

public enum BrushKind: String, Codable, CaseIterable, Hashable, Sendable {
    /// Hard, aliased, thin.
    case pencil
    /// Soft round brush (кисточка).
    case brush
    /// Calligraphy nib (перо): width depends on stroke direction.
    case pen

    public var title: String {
        switch self {
        case .pencil: return "Pencil"
        case .brush: return "Brush"
        case .pen: return "Pen"
        }
    }

    /// Painted width for the toolbar "Width" value.
    public func width(for size: Double) -> Double {
        switch self {
        case .pencil: return max(1, size)
        case .brush: return max(2, size * 3)
        case .pen: return max(3, size * 4)
        }
    }
}

public struct BrushStroke: Hashable, Sendable {
    public var kind: BrushKind
    public var color: RGBAColor
    /// Toolbar width value; the painted width depends on `kind`.
    public var size: Double
    /// Document pixels.
    public var points: [CGPoint]

    public init(kind: BrushKind, color: RGBAColor, size: Double, points: [CGPoint]) {
        self.kind = kind
        self.color = color
        self.size = size
        self.points = points
    }

    public var bounds: CGRect {
        guard let first = points.first else { return .null }
        let r = points.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
        let w = kind.width(for: size)
        return r.insetBy(dx: -w * 1.5, dy: -w * 1.5)
    }

    /// Draws the stroke into a context whose user space is document pixels (y down).
    public func draw(in ctx: CGContext) {
        guard let first = points.first else { return }
        let width = kind.width(for: size)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setStrokeColor(color.cgColor)
        ctx.setFillColor(color.cgColor)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        switch kind {
        case .pencil:
            ctx.setShouldAntialias(false)
            ctx.setLineWidth(width)
            strokeSmoothPath(in: ctx, dotRadius: width / 2)
        case .brush:
            ctx.setShadow(offset: .zero, blur: width * 0.6, color: color.cgColor)
            ctx.setAlpha(0.85)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.setLineWidth(width)
            strokeSmoothPath(in: ctx, dotRadius: width / 2)
            ctx.endTransparencyLayer()
        case .pen:
            // Flat nib at 45°: each segment sweeps a parallelogram.
            let half = width / 2
            let nib = CGVector(dx: half * cos(Double.pi / 4), dy: -half * sin(Double.pi / 4))
            if points.count == 1 {
                ctx.move(to: first + nib)
                ctx.addLine(to: CGPoint(x: first.x - nib.dx, y: first.y - nib.dy))
                ctx.setLineWidth(1)
                ctx.strokePath()
                return
            }
            // One path for all segments so overlapping edges don't leave anti-aliasing seams.
            // Quads share one orientation so non-zero winding never cancels overlaps into holes.
            let path = CGMutablePath()
            func addQuad(_ a: CGPoint, _ b: CGPoint, _ v: CGVector) {
                var q = [a + v, b + v, CGPoint(x: b.x - v.dx, y: b.y - v.dy), CGPoint(x: a.x - v.dx, y: a.y - v.dy)]
                let area = zip(q, q.dropFirst() + [q[0]]).reduce(0.0) { $0 + $1.0.x * $1.1.y - $1.1.x * $1.0.y }
                if area < 0 { q.reverse() }
                path.addLines(between: q)
                path.closeSubpath()
            }
            for (a, b) in zip(points, points.dropFirst()) {
                addQuad(a, b, nib)
                // 1 px core keeps strokes along the nib visible.
                let len = max(hypot(b.x - a.x, b.y - a.y), 0.0001)
                addQuad(a, b, CGVector(dx: -(b.y - a.y) / len * 0.5, dy: (b.x - a.x) / len * 0.5))
            }
            ctx.addPath(path)
            ctx.fillPath(using: .winding)
        }
    }

    /// Quadratic smoothing through segment midpoints.
    private func strokeSmoothPath(in ctx: CGContext, dotRadius: Double) {
        guard points.count > 1 else {
            let p = points[0]
            ctx.fillEllipse(in: CGRect(x: p.x - dotRadius, y: p.y - dotRadius, width: dotRadius * 2, height: dotRadius * 2))
            return
        }
        ctx.move(to: points[0])
        for i in 1..<points.count - 1 {
            let mid = CGPoint(x: (points[i].x + points[i + 1].x) / 2, y: (points[i].y + points[i + 1].y) / 2)
            ctx.addQuadCurve(to: mid, control: points[i])
        }
        ctx.addLine(to: points[points.count - 1])
        ctx.strokePath()
    }
}

/// Canvas-sized PNG bitmap. `id` changes on every edit so renderers can cache the decoded image.
public struct LayerRaster: Codable, Hashable, Sendable {
    public var id: UUID
    public var png: Data

    public init(id: UUID = UUID(), png: Data) {
        self.id = id
        self.png = png
    }
}

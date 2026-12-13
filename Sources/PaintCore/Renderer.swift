import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Draws a document into a CGContext whose user space is document pixels with y pointing down.
public enum DocumentRenderer {
    private static let imageCache = NSCache<NSUUID, CGImage>()

    public static func drawBackground(_ model: PaintDocumentModel, in ctx: CGContext) {
        ctx.setFillColor(RGBAColor.white.cgColor)
        ctx.fill(CGRect(origin: .zero, size: model.canvasSize))
    }

    /// Draws visible layers in paint order: each layer's brush raster, then its objects.
    /// `skipping` hides an object (e.g. one being edited inline); `liveStroke` previews an unfinished brush stroke.
    public static func drawLayers(_ model: PaintDocumentModel, in ctx: CGContext, skipping: UUID? = nil,
                                  liveStroke: (layerID: UUID, stroke: BrushStroke)? = nil) {
        for layer in model.layers where layer.isVisible {
            if let raster = layer.raster, let image = cgImage(for: raster.id, png: raster.png) {
                drawFlipped(image, in: CGRect(origin: .zero, size: model.canvasSize), ctx: ctx)
            }
            if let live = liveStroke, live.layerID == layer.id { live.stroke.draw(in: ctx) }
            for object in layer.objects where object.id != skipping {
                draw(object, in: ctx)
            }
        }
    }

    private static func drawFlipped(_ image: CGImage, in rect: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    /// New layer bitmap with `stroke` painted over `base`.
    public static func rasterize(_ stroke: BrushStroke, onto base: LayerRaster?, canvasSize: CGSize) -> LayerRaster? {
        let image = makeImage(width: Int(canvasSize.width), height: Int(canvasSize.height), opaqueBackground: false) { ctx in
            if let base, let old = cgImage(for: base.id, png: base.png) {
                drawFlipped(old, in: CGRect(origin: .zero, size: canvasSize), ctx: ctx)
            }
            stroke.draw(in: ctx)
        }
        guard let image, let png = pngData(image) else { return nil }
        let raster = LayerRaster(png: png)
        imageCache.setObject(image, forKey: raster.id as NSUUID)
        return raster
    }

    public static func draw(_ object: PaintObject, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let style = object.style
        switch object.geometry {
        case let .line(start, end):
            ctx.setStrokeColor(style.strokeColor.cgColor)
            ctx.setLineWidth(style.lineWidth)
            ctx.setLineCap(.round)
            ctx.move(to: start)
            ctx.addLine(to: end)
            ctx.strokePath()
        case let .square(origin, side):
            let rect = CGRect(x: origin.x, y: origin.y, width: side, height: side)
            if let fill = style.fillColor {
                ctx.setFillColor(fill.cgColor)
                ctx.fill(rect)
            }
            ctx.setStrokeColor(style.strokeColor.cgColor)
            ctx.setLineWidth(style.lineWidth)
            ctx.stroke(rect)
        case let .text(origin, string):
            let font = TextMetrics.font(size: style.fontSize)
            let lineHeight = TextMetrics.lineHeight(fontSize: style.fontSize)
            let ascent = CTFontGetAscent(font)
            let attrs: [NSAttributedString.Key: Any] = [
                kCTFontAttributeName as NSAttributedString.Key: font,
                kCTForegroundColorAttributeName as NSAttributedString.Key: style.strokeColor.cgColor,
            ]
            for (i, line) in TextMetrics.lines(string).enumerated() {
                let ctLine = CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: attrs))
                ctx.saveGState()
                ctx.translateBy(x: origin.x, y: origin.y + ascent + Double(i) * lineHeight)
                ctx.scaleBy(x: 1, y: -1)
                ctx.textMatrix = .identity
                ctx.textPosition = .zero
                CTLineDraw(ctLine, ctx)
                ctx.restoreGState()
            }
        case let .image(frame, png):
            guard let image = cgImage(for: object.id, png: png) else { return }
            drawFlipped(image, in: frame, ctx: ctx)
        case let .dimension(start, end, unit, custom, scale):
            drawDimension(start: start, end: end, unit: unit, custom: custom, mmPerPixel: scale ?? 1, style: style, in: ctx)
        }
    }

    private static func drawDimension(start: CGPoint, end: CGPoint, unit: MeasureUnit, custom: String?, mmPerPixel: Double, style: ObjectStyle, in ctx: CGContext) {
        let color = style.strokeColor.cgColor
        ctx.setStrokeColor(color)
        ctx.setLineWidth(max(1, style.lineWidth / 2))
        ctx.move(to: start)
        ctx.addLine(to: end)
        // End ticks perpendicular to the segment.
        let n = DimensionStyle.normal(start, end)
        let t = DimensionStyle.tick
        for p in [start, end] {
            ctx.move(to: CGPoint(x: p.x + n.dx * t, y: p.y + n.dy * t))
            ctx.addLine(to: CGPoint(x: p.x - n.dx * t, y: p.y - n.dy * t))
        }
        ctx.strokePath()

        let box = DimensionStyle.labelRect(start: start, end: end, unit: unit, custom: custom, mmPerPixel: mmPerPixel)
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.85))
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: 3, cornerHeight: 3, transform: nil))
        ctx.fillPath()
        if DimensionStyle.normalizedCustomLabel(custom) != nil {
            // Manually entered value: orange outline plus a corner tab.
            let marker = DimensionStyle.customMarkerColor.cgColor
            ctx.setStrokeColor(marker)
            ctx.setLineWidth(0.75)
            ctx.addPath(CGPath(roundedRect: box.insetBy(dx: 0.375, dy: 0.375), cornerWidth: 3, cornerHeight: 3, transform: nil))
            ctx.strokePath()
            let m = DimensionStyle.customMarkerSize
            ctx.setFillColor(marker)
            ctx.move(to: CGPoint(x: box.maxX - m, y: box.minY))
            ctx.addLine(to: CGPoint(x: box.maxX, y: box.minY))
            ctx.addLine(to: CGPoint(x: box.maxX, y: box.minY + m))
            ctx.closePath()
            ctx.fillPath()
        }
        var labelStyle = style
        labelStyle.fontSize = DimensionStyle.fontSize
        let origin = CGPoint(x: box.minX + DimensionStyle.labelPadding.width, y: box.minY + DimensionStyle.labelPadding.height)
        draw(PaintObject(geometry: .text(origin: origin, string: DimensionStyle.label(start: start, end: end, unit: unit, custom: custom, mmPerPixel: mmPerPixel)), style: labelStyle), in: ctx)
    }

    static func cgImage(for id: UUID, png: Data) -> CGImage? {
        if let cached = imageCache.object(forKey: id as NSUUID) { return cached }
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        imageCache.setObject(image, forKey: id as NSUUID)
        return image
    }

    // MARK: Bitmap output

    /// Renders into an RGBA bitmap. `region` is in document pixels; defaults to the full canvas.
    public static func makeImage(width: Int, height: Int, origin: CGPoint = .zero, opaqueBackground: Bool, draw: (CGContext) -> Void) -> CGImage? {
        guard width > 0, height > 0,
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        if opaqueBackground {
            ctx.setFillColor(RGBAColor.white.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.translateBy(x: -origin.x, y: -origin.y)
        draw(ctx)
        return ctx.makeImage()
    }

    public static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// Flattened PNG of the visible layers only. The model itself is not modified.
    public static func exportPNG(_ model: PaintDocumentModel) -> Data? {
        let image = makeImage(width: Int(model.canvasWidth), height: Int(model.canvasHeight), opaqueBackground: true) { ctx in
            drawLayers(model, in: ctx)
        }
        return image.flatMap(pngData)
    }

    /// Transparent PNG of the given objects cropped to their bounds (clipboard image fallback).
    public static func pngForObjects(_ objects: [PaintObject]) -> Data? {
        guard let first = objects.first else { return nil }
        let bounds = objects.dropFirst().reduce(first.bounds) { $0.union($1.bounds) }.integral
        let image = makeImage(width: Int(bounds.width), height: Int(bounds.height), origin: bounds.origin, opaqueBackground: false) { ctx in
            objects.forEach { draw($0, in: ctx) }
        }
        return image.flatMap(pngData)
    }
}

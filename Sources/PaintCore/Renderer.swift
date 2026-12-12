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

    /// Draws visible layers in paint order. `skipping` hides an object (e.g. one being edited inline).
    public static func drawLayers(_ model: PaintDocumentModel, in ctx: CGContext, skipping: UUID? = nil) {
        for layer in model.layers where layer.isVisible {
            for object in layer.objects where object.id != skipping {
                draw(object, in: ctx)
            }
        }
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
            ctx.translateBy(x: frame.minX, y: frame.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(origin: .zero, size: frame.size))
        }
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

// Draws the Mac Paint app icon (1024×1024 PNG) with CoreGraphics.
// Usage: swift scripts/make-icon.swift <output.png>   (scripts/make-icon.sh builds AppIcon.icns from it)
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// Work in a y-down space like the app's document coordinates.
ctx.translateBy(x: 0, y: CGFloat(size))
ctx.scaleBy(x: 1, y: -1)

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }

// macOS icon grid: 824 pt body centred on the 1024 canvas.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let bodyPath = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 12), blur: 28, color: rgb(0, 0, 0, 0.35))
ctx.addPath(bodyPath)
ctx.setFillColor(rgb(0.2, 0.3, 0.8))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(bodyPath)
ctx.clip()
let bg = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [rgb(0.18, 0.47, 0.98), rgb(0.47, 0.25, 0.92)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 200, y: 100), end: CGPoint(x: 824, y: 924), options: [])

// Paper sheet, slightly tilted.
ctx.saveGState()
ctx.translateBy(x: 500, y: 500)
ctx.rotate(by: -0.07)
let sheet = CGRect(x: -265, y: -300, width: 530, height: 600)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 14), blur: 30, color: rgb(0, 0, 0, 0.3))
ctx.addPath(CGPath(roundedRect: sheet, cornerWidth: 26, cornerHeight: 26, transform: nil))
ctx.setFillColor(rgb(1, 1, 1))
ctx.fillPath()
ctx.restoreGState()

// Ruler ticks along the top edge of the sheet.
ctx.setStrokeColor(rgb(0.55, 0.6, 0.7))
ctx.setLineWidth(5)
for i in 0...10 {
    let x = sheet.minX + 45 + CGFloat(i) * 44
    ctx.move(to: CGPoint(x: x, y: sheet.minY + 30))
    ctx.addLine(to: CGPoint(x: x, y: sheet.minY + 30 + (i % 5 == 0 ? 40 : 22)))
}
ctx.strokePath()

// Square outline.
ctx.setStrokeColor(rgb(0.12, 0.14, 0.2))
ctx.setLineWidth(16)
ctx.stroke(CGRect(x: sheet.minX + 70, y: sheet.minY + 120, width: 170, height: 170))

// Paint stroke.
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
ctx.setStrokeColor(rgb(1, 0.36, 0.25))
ctx.setLineWidth(44)
ctx.move(to: CGPoint(x: sheet.minX + 290, y: sheet.minY + 160))
ctx.addCurve(to: CGPoint(x: sheet.maxX - 70, y: sheet.minY + 330),
             control1: CGPoint(x: sheet.minX + 470, y: sheet.minY + 80),
             control2: CGPoint(x: sheet.minX + 300, y: sheet.minY + 380))
ctx.strokePath()

// Dimension line with end ticks and a label carrying the "manual value" corner tab.
let dimY = sheet.maxY - 110
let dimA = CGPoint(x: sheet.minX + 70, y: dimY), dimB = CGPoint(x: sheet.maxX - 70, y: dimY)
ctx.setStrokeColor(rgb(0.12, 0.14, 0.2))
ctx.setLineWidth(10)
ctx.setLineCap(.butt)
ctx.move(to: dimA); ctx.addLine(to: dimB)
for p in [dimA, dimB] {
    ctx.move(to: CGPoint(x: p.x, y: p.y - 34)); ctx.addLine(to: CGPoint(x: p.x, y: p.y + 34))
}
ctx.strokePath()
let label = CGRect(x: -95, y: dimY - 105, width: 190, height: 74)
ctx.addPath(CGPath(roundedRect: label, cornerWidth: 12, cornerHeight: 12, transform: nil))
ctx.setFillColor(rgb(1, 1, 1))
ctx.fillPath()
ctx.addPath(CGPath(roundedRect: label, cornerWidth: 12, cornerHeight: 12, transform: nil))
ctx.setStrokeColor(rgb(1, 0.5, 0))
ctx.setLineWidth(6)
ctx.strokePath()
ctx.setFillColor(rgb(1, 0.5, 0))
ctx.move(to: CGPoint(x: label.maxX - 30, y: label.minY)); ctx.addLine(to: CGPoint(x: label.maxX, y: label.minY))
ctx.addLine(to: CGPoint(x: label.maxX, y: label.minY + 30)); ctx.closePath(); ctx.fillPath()
let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 54, nil)
let line = CTLineCreateWithAttributedString(NSAttributedString(string: "5 cm", attributes: [
    kCTFontAttributeName as NSAttributedString.Key: font,
    kCTForegroundColorAttributeName as NSAttributedString.Key: rgb(0.12, 0.14, 0.2),
]))
let textWidth = CTLineGetTypographicBounds(line, nil, nil, nil)
ctx.saveGState()
ctx.translateBy(x: label.midX - textWidth / 2 - 8, y: label.midY + 19)
ctx.scaleBy(x: 1, y: -1)
ctx.textPosition = .zero
CTLineDraw(line, ctx)
ctx.restoreGState()
ctx.restoreGState() // sheet

// Paintbrush across the lower right corner.
ctx.saveGState()
ctx.translateBy(x: 770, y: 740)
ctx.rotate(by: -.pi / 4)
ctx.setShadow(offset: CGSize(width: 0, height: 10), blur: 20, color: rgb(0, 0, 0, 0.35))
ctx.beginTransparencyLayer(auxiliaryInfo: nil)
// handle
ctx.addPath(CGPath(roundedRect: CGRect(x: 40, y: -26, width: 300, height: 52), cornerWidth: 26, cornerHeight: 26, transform: nil))
let wood = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [rgb(0.98, 0.78, 0.35), rgb(0.85, 0.5, 0.18)] as CFArray, locations: [0, 1])!
ctx.saveGState(); ctx.clip()
ctx.drawLinearGradient(wood, start: CGPoint(x: 0, y: -26), end: CGPoint(x: 0, y: 26), options: [])
ctx.restoreGState()
// ferrule
let metal = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [rgb(0.95, 0.96, 0.98), rgb(0.6, 0.63, 0.7)] as CFArray, locations: [0, 1])!
ctx.addPath(CGPath(roundedRect: CGRect(x: -50, y: -34, width: 100, height: 68), cornerWidth: 10, cornerHeight: 10, transform: nil))
ctx.saveGState(); ctx.clip()
ctx.drawLinearGradient(metal, start: CGPoint(x: 0, y: -34), end: CGPoint(x: 0, y: 34), options: [])
ctx.restoreGState()
// bristles with paint
ctx.move(to: CGPoint(x: -48, y: -32))
ctx.addCurve(to: CGPoint(x: -190, y: 0), control1: CGPoint(x: -110, y: -40), control2: CGPoint(x: -160, y: -22))
ctx.addCurve(to: CGPoint(x: -48, y: 32), control1: CGPoint(x: -160, y: 22), control2: CGPoint(x: -110, y: 40))
ctx.closePath()
ctx.setFillColor(rgb(1, 0.36, 0.25))
ctx.fillPath()
ctx.endTransparencyLayer()
ctx.restoreGState()
ctx.restoreGState() // body clip

// Subtle inner highlight on the body edge.
ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 2, dy: 2), cornerWidth: 183, cornerHeight: 183, transform: nil))
ctx.setStrokeColor(rgb(1, 1, 1, 0.25))
ctx.setLineWidth(4)
ctx.strokePath()

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png")
let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
guard CGImageDestinationFinalize(dest) else { fatalError("could not write \(out.path)") }

import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PaintCore

private func square(_ x: Double, _ y: Double, _ side: Double) -> PaintObject {
    PaintObject(geometry: .square(origin: CGPoint(x: x, y: y), side: side))
}

private func line(_ a: CGPoint, _ b: CGPoint, width: Double = 1) -> PaintObject {
    PaintObject(geometry: .line(start: a, end: b), style: ObjectStyle(lineWidth: width))
}

@Suite struct ClipboardIdentityTests {
    @Test func pasteTwiceGivesIndependentIdentities() throws {
        var model = PaintDocumentModel()
        let original = square(10, 10, 50)
        model.addToActiveLayer(original)

        let payload = try ClipboardPayload.decode(ClipboardPayload(objects: [original]).encoded())
        let firstPaste = model.paste(payload, offset: CGVector(dx: 10, dy: 10))
        let secondPaste = model.paste(payload, offset: CGVector(dx: 20, dy: 20))
        let first = try #require(firstPaste)
        let second = try #require(secondPaste)

        #expect(Set([original.id] + first + second).count == 3)
        model.moveObject(first[0], by: CGVector(dx: 200, dy: 0))
        #expect(model.object(original.id)?.bounds.origin == CGPoint(x: 10, y: 10))
        #expect(model.object(second[0])?.bounds.origin == CGPoint(x: 30, y: 30))
        #expect(model.object(first[0])?.bounds.origin == CGPoint(x: 220, y: 20))
    }

    @Test func pasteRefusedOnLockedOrHiddenActiveLayer() {
        var model = PaintDocumentModel()
        let payload = ClipboardPayload(objects: [square(0, 0, 10)])
        model.setLayerLocked(model.activeLayerID, true)
        #expect(model.paste(payload, offset: .zero) == nil)
        model.setLayerLocked(model.activeLayerID, false)
        model.setLayerVisible(model.activeLayerID, false)
        #expect(model.paste(payload, offset: .zero) == nil)
        #expect(model.allObjectIDs.isEmpty)
    }

    @Test func pasteGoesToActiveLayer() throws {
        var model = PaintDocumentModel()
        let bottom = model.activeLayerID
        let top = model.addLayer()
        let pasted = model.paste(ClipboardPayload(objects: [square(0, 0, 10)]), offset: .zero)
        let ids = try #require(pasted)
        #expect(model.layerContaining(ids[0])?.id == top)
        #expect(model.layers[model.layerIndex(bottom)!].objects.isEmpty)
    }
}

@Suite struct HitTestAndLayerOrderTests {
    @Test func thinLineIsHitWithinTolerance() {
        var model = PaintDocumentModel()
        let l = line(CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), width: 1)
        model.addToActiveLayer(l)
        #expect(model.hitTest(CGPoint(x: 50, y: 3), tolerance: 3)?.objectID == l.id)
        #expect(model.hitTest(CGPoint(x: 50, y: 6), tolerance: 3) == nil)
    }

    @Test func topmostObjectWinsAndFollowsLayerOrder() {
        var model = PaintDocumentModel()
        let bottomLayer = model.activeLayerID
        let a = square(0, 0, 100)
        let b = square(50, 50, 100)
        model.addToActiveLayer(a)
        model.addToActiveLayer(b)
        #expect(model.hitTest(CGPoint(x: 60, y: 60))?.objectID == b.id)

        let topLayer = model.addLayer()
        let c = square(40, 40, 30)
        model.addToActiveLayer(c)
        #expect(model.hitTest(CGPoint(x: 60, y: 60))?.objectID == c.id)

        model.moveLayer(topLayer, toIndex: 0)
        #expect(model.layers.map(\.id) == [topLayer, bottomLayer])
        #expect(model.hitTest(CGPoint(x: 60, y: 60))?.objectID == b.id)

        model.moveLayer(topLayer, toIndex: 1)
        model.setLayerVisible(topLayer, false)
        #expect(model.hitTest(CGPoint(x: 60, y: 60))?.objectID == b.id)
        model.setLayerVisible(topLayer, true)
        model.setLayerLocked(topLayer, true)
        #expect(model.hitTest(CGPoint(x: 60, y: 60))?.objectID == b.id)
        model.setLayerLocked(bottomLayer, true)
        #expect(model.hitTest(CGPoint(x: 60, y: 60)) == nil)
    }

    @Test func layerLifecycle() {
        var model = PaintDocumentModel()
        let first = model.activeLayerID
        let second = model.addLayer()
        #expect(model.layers.count == 2 && model.activeLayerID == second)
        model.renameLayer(second, to: "  Ink  ")
        #expect(model.layers[1].name == "Ink")
        model.renameLayer(second, to: "   ")
        #expect(model.layers[1].name == "Ink")
        model.deleteLayer(second)
        #expect(model.layers.map(\.id) == [first] && model.activeLayerID == first)
        model.deleteLayer(first)
        #expect(model.layers.count == 1)
    }
}

@Suite struct MeasurementTests {
    @Test func threeFourFive() {
        let a = CGPoint(x: 10, y: 20)
        let b = CGPoint(x: 40, y: 60)
        #expect(Measurement.length(from: a, to: b) == 50)
        #expect(Measurement.label(50) == "50 px")
        #expect(Measurement.label(42.426) == "42.4 px")
    }

    @Test func shiftConstrainsTo45Degrees() {
        let o = CGPoint(x: 0, y: 0)
        #expect(Geometry.constrain45(from: o, to: CGPoint(x: 100, y: 10)) == CGPoint(x: hypot(100.0, 10.0), y: 0))
        #expect(Geometry.constrain45(from: o, to: CGPoint(x: 3, y: -80)) == CGPoint(x: 0, y: -hypot(3.0, 80.0)))
        let d = Geometry.constrain45(from: o, to: CGPoint(x: 30, y: 40))
        #expect(abs(d.x - d.y) < 1e-9)
        #expect(abs(Measurement.length(from: o, to: d) - 50) < 1e-9)
    }

    @Test func squareInAnyDirection() {
        let s = CGPoint(x: 100, y: 100)
        #expect(Geometry.squareRect(from: s, to: CGPoint(x: 130, y: 110)) == CGRect(x: 100, y: 100, width: 30, height: 30))
        #expect(Geometry.squareRect(from: s, to: CGPoint(x: 80, y: 40)) == CGRect(x: 40, y: 40, width: 60, height: 60))
    }
}

@Suite struct PersistenceTests {
    @Test func roundTripPreservesEverything() throws {
        var model = PaintDocumentModel(canvasWidth: 300, canvasHeight: 200)
        model.addToActiveLayer(square(10, 10, 40))
        model.addToActiveLayer(PaintObject(geometry: .text(origin: CGPoint(x: 5, y: 5), string: "Hi\nthere"),
                                           style: ObjectStyle(strokeColor: RGBAColor(red: 1, green: 0, blue: 0), fontSize: 30)))
        let layer2 = model.addLayer(name: "Images")
        let png = try #require(DocumentRenderer.pngForObjects([square(0, 0, 8)]))
        model.addToActiveLayer(PaintObject(geometry: .image(frame: CGRect(x: 1, y: 2, width: 8, height: 8), png: png)))
        model.setLayerLocked(layer2, true)

        let restored = try PaintDocumentModel.decode(model.encoded())
        #expect(restored == model)
        #expect(restored.allObjectIDs == model.allObjectIDs)
    }

    @Test func exportShowsOnlyVisibleLayersAndKeepsModel() throws {
        var model = PaintDocumentModel(canvasWidth: 100, canvasHeight: 100)
        var red = square(10, 10, 20)
        red.style.fillColor = RGBAColor(red: 1, green: 0, blue: 0)
        model.addToActiveLayer(red)
        let hidden = model.addLayer()
        var blue = square(60, 60, 20)
        blue.style.fillColor = RGBAColor(red: 0, green: 0, blue: 1)
        model.addToActiveLayer(blue)
        model.setLayerVisible(hidden, false)
        let before = model

        let png = try #require(DocumentRenderer.exportPNG(model))
        #expect(model == before)
        let pixels = try rgba(png)
        #expect(pixels(20, 20) == [255, 0, 0])
        #expect(pixels(70, 70) == [255, 255, 255])
    }

    private func rgba(_ png: Data) throws -> (Int, Int) -> [UInt8] {
        let src = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        let w = image.width, h = image.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try #require(CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let copy = buf
        // Bitmap rows are top-down in memory, matching document y.
        return { x, y in Array(copy[(y * w + x) * 4 ..< (y * w + x) * 4 + 3]) }
    }
}

@Suite struct UnitAndDimensionTests {
    @Test func unitsAreFixedLabelScale() {
        #expect(MeasureUnit.px.format(50) == "50 px")
        #expect(MeasureUnit.mm.format(50) == "50 mm")
        #expect(MeasureUnit.cm.format(50) == "5 cm")
        #expect(MeasureUnit.mm.format(42.426) == "42.4 mm")
        #expect(MeasureUnit.cm.format(42.426) == "4.24 cm")
    }

    @Test func dimensionLabelKeepsItsUnitAndFollowsGeometry() throws {
        var model = PaintDocumentModel()
        model.measureUnit = .cm
        let dim = PaintObject(geometry: .dimension(start: CGPoint(x: 10, y: 10), end: CGPoint(x: 40, y: 50), unit: model.measureUnit))
        model.addToActiveLayer(dim)
        model.measureUnit = .mm
        guard case let .dimension(s, e, unit, _, _)? = model.object(dim.id)?.geometry else { Issue.record("missing"); return }
        #expect(DimensionStyle.label(start: s, end: e, unit: unit) == "5 cm")
        // Label box sits beside the line and is hittable.
        let box = DimensionStyle.labelRect(start: s, end: e, unit: unit)
        #expect(model.hitTest(CGPoint(x: box.midX, y: box.midY))?.objectID == dim.id)
        #expect(Geometry.distance(from: CGPoint(x: box.midX, y: box.midY), toSegment: s, e) > 4)

        let restored = try PaintDocumentModel.decode(model.encoded())
        #expect(restored == model && restored.measureUnit == .mm)
    }

    @Test func scaleChangesPhysicalUnitsOnly() {
        #expect(MeasureUnit.px.format(50, mmPerPixel: 10) == "50 px")
        #expect(MeasureUnit.mm.format(50, mmPerPixel: 10) == "500 mm")
        #expect(MeasureUnit.cm.format(50, mmPerPixel: 2.5) == "12.5 cm")
    }

    @Test func dimensionLabelsFollowDocumentScale() throws {
        let s = CGPoint(x: 10, y: 10), e = CGPoint(x: 40, y: 50)
        var model = PaintDocumentModel()
        let dim = PaintObject(geometry: .dimension(start: s, end: e, unit: .mm))
        model.addToActiveLayer(dim)
        model.measureScale = 10
        #expect(model.object(dim.id)?.dimensionLabel == "500 mm")
        // Pasted dimensions (e.g. from a document at another scale) adopt this document's scale.
        let foreign = PaintObject(geometry: .dimension(start: s, end: e, unit: .cm, mmPerPixel: 1))
        let pasted = try #require(model.paste(ClipboardPayload(objects: [foreign]), offset: .zero)?.first)
        #expect(model.object(pasted)?.dimensionLabel == "50 cm")

        let restored = try PaintDocumentModel.decode(model.encoded())
        #expect(restored == model && restored.measureScale == 10)
        model.measureScale = 1
        #expect(model.object(dim.id)?.dimensionLabel == "50 mm")
        // The default scale is not written, so files stay as before.
        #expect(!String(decoding: try model.encoded(), as: UTF8.self).contains("mmPerPixel"))
        #expect(!String(decoding: try model.encoded(), as: UTF8.self).contains("measureScale"))
    }

    @Test func customLabelOverridesAutomaticLength() throws {
        let s = CGPoint(x: 10, y: 10), e = CGPoint(x: 40, y: 50)
        #expect(DimensionStyle.label(start: s, end: e, unit: .mm, custom: " 2.5 m ") == "2.5 m")
        #expect(DimensionStyle.label(start: s, end: e, unit: .mm, custom: "   ") == "50 mm")

        var model = PaintDocumentModel()
        let auto = PaintObject(geometry: .dimension(start: s, end: e, unit: .px))
        let custom = PaintObject(geometry: .dimension(start: s + CGVector(dx: 0, dy: 100), end: e + CGVector(dx: 0, dy: 100),
                                                      unit: .px, customLabel: "Kitchen wall 3.2 m"))
        model.addToActiveLayer(auto)
        model.addToActiveLayer(custom)
        #expect(model.object(custom.id)?.dimensionLabel == "Kitchen wall 3.2 m")
        // The wider custom label is hittable over its whole width.
        let box = DimensionStyle.labelRect(start: s + CGVector(dx: 0, dy: 100), end: e + CGVector(dx: 0, dy: 100), unit: .px, custom: "Kitchen wall 3.2 m")
        #expect(model.hitTest(CGPoint(x: box.maxX - 3, y: box.midY))?.objectID == custom.id)
        // Moving keeps the custom label; documents written without it still decode as automatic.
        #expect(model.object(custom.id)?.translated(by: CGVector(dx: 5, dy: 5)).dimensionLabel == "Kitchen wall 3.2 m")
        let restored = try PaintDocumentModel.decode(model.encoded())
        #expect(restored == model && restored.object(auto.id)?.dimensionLabel == "50 px")
        // Automatic labels omit the key, so the round trip above also covers files saved before custom labels.
        var autoOnly = PaintDocumentModel()
        autoOnly.addToActiveLayer(auto)
        #expect(!String(decoding: try autoOnly.encoded(), as: UTF8.self).contains("customLabel"))
    }

    @Test func customLabelsCarryAMarker() {
        let s = CGPoint(x: 20, y: 60), e = CGPoint(x: 80, y: 60)
        func cornerPixel(_ custom: String?) -> [UInt8] {
            let box = DimensionStyle.labelRect(start: s, end: e, unit: .px, custom: custom)
            let obj = PaintObject(geometry: .dimension(start: s, end: e, unit: .px, customLabel: custom))
            let img = DocumentRenderer.makeImage(width: 100, height: 100, opaqueBackground: true) { DocumentRenderer.draw(obj, in: $0) }!
            var px = [UInt8](repeating: 0, count: 4)
            let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let x = Int(box.maxX) - 2, y = Int(box.minY) + 1
            ctx.draw(img, in: CGRect(x: -x, y: -(99 - y), width: 100, height: 100))
            return Array(px[0..<3])
        }
        let marked = cornerPixel("60 px")
        #expect(marked[0] > 200 && marked[1] > 90 && marked[1] < 170 && marked[2] < 60, "\(marked)")
        #expect(cornerPixel(nil)[2] > 200, "automatic label has no marker")
        let widened = DimensionStyle.labelRect(start: s, end: e, unit: .px, custom: "60 px").width
            - DimensionStyle.labelRect(start: s, end: e, unit: .px).width
        #expect(abs(widened - DimensionStyle.customMarkerSize) < 1e-9, "label box makes room for the marker")
    }

    @Test func version1DocumentsStillOpen() throws {
        var json = try JSONSerialization.jsonObject(with: PaintDocumentModel().encoded()) as! [String: Any]
        json["formatVersion"] = 1
        json["measureUnit"] = nil
        let model = try PaintDocumentModel.decode(JSONSerialization.data(withJSONObject: json))
        #expect(model.measureUnit == .px && model.layers[0].raster == nil)
    }
}

@Suite struct BrushTests {
    private func pixel(_ model: PaintDocumentModel, _ x: Int, _ y: Int) throws -> [UInt8] {
        let png = try #require(DocumentRenderer.exportPNG(model))
        let src = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = try #require(CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return Array(px[0..<3])
    }

    private let red = RGBAColor(red: 1, green: 0, blue: 0)

    @Test(arguments: BrushKind.allCases)
    func everyBrushPaintsInColourOnTheActiveLayer(kind: BrushKind) throws {
        var model = PaintDocumentModel(canvasWidth: 100, canvasHeight: 100)
        let stroke = BrushStroke(kind: kind, color: red, size: 4, points: [CGPoint(x: 10, y: 50), CGPoint(x: 50, y: 50), CGPoint(x: 90, y: 50)])
        let painted = model.paint(stroke)
        #expect(painted)
        let p = try pixel(model, 50, 50)
        #expect(p[0] > 200 && p[1] < 80 && p[2] < 80, "\(p)")
        #expect(try pixel(model, 50, 90) == [255, 255, 255])
    }

    @Test func penWidthDependsOnDirection() {
        // 45° nib: a stroke along the nib is thin, across it is wide.
        let along = BrushStroke(kind: .pen, color: red, size: 5, points: [CGPoint(x: 20, y: 80), CGPoint(x: 80, y: 20)])
        let across = BrushStroke(kind: .pen, color: red, size: 5, points: [CGPoint(x: 20, y: 20), CGPoint(x: 80, y: 80)])
        func inked(_ s: BrushStroke) -> Int {
            let img = DocumentRenderer.makeImage(width: 100, height: 100, opaqueBackground: false) { s.draw(in: $0) }!
            var buf = [UInt8](repeating: 0, count: 100 * 100 * 4)
            let ctx = CGContext(data: &buf, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 400,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: 100, height: 100))
            return stride(from: 3, to: buf.count, by: 4).filter { buf[$0] > 128 }.count
        }
        #expect(inked(across) > inked(along) * 4)
    }

    @Test func paintingRespectsLayerStateAndPersists() throws {
        var model = PaintDocumentModel(canvasWidth: 60, canvasHeight: 60)
        let stroke = BrushStroke(kind: .brush, color: red, size: 3, points: [CGPoint(x: 10, y: 30), CGPoint(x: 50, y: 30)])
        model.setLayerLocked(model.activeLayerID, true)
        let refused = !model.paint(stroke)
        #expect(refused && model.layers[0].raster == nil)
        model.setLayerLocked(model.activeLayerID, false)
        let painted = model.paint(stroke)
        #expect(painted)
        let restored = try PaintDocumentModel.decode(model.encoded())
        #expect(restored == model)
        model.setLayerVisible(model.activeLayerID, false)
        #expect(try pixel(model, 30, 30) == [255, 255, 255])
    }
}

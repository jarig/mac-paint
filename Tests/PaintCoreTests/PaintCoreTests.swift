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

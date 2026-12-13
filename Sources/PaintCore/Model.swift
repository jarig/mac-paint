import CoreGraphics
import Foundation

/// sRGB colour stored as plain components so documents stay portable.
public struct RGBAColor: Codable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public static let black = RGBAColor(red: 0, green: 0, blue: 0)
    public static let white = RGBAColor(red: 1, green: 1, blue: 1)

    public var cgColor: CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }
}

public struct ObjectStyle: Codable, Hashable, Sendable {
    public var strokeColor: RGBAColor
    public var lineWidth: Double
    public var fillColor: RGBAColor?
    public var fontSize: Double

    public init(strokeColor: RGBAColor = .black, lineWidth: Double = 2, fillColor: RGBAColor? = nil, fontSize: Double = 24) {
        self.strokeColor = strokeColor
        self.lineWidth = lineWidth
        self.fillColor = fillColor
        self.fontSize = fontSize
    }
}

/// All geometry is in document pixels with the origin at the top-left corner and y growing downwards.
public enum ObjectGeometry: Codable, Hashable, Sendable {
    case line(start: CGPoint, end: CGPoint)
    case square(origin: CGPoint, side: Double)
    case text(origin: CGPoint, string: String)
    case image(frame: CGRect, png: Data)
    /// Measure-tool dimension line. Its label is computed from the length (unit fixed at creation)
    /// unless the user typed a custom label. `mmPerPixel` mirrors the document's measure scale
    /// (nil = 1) so the label follows scale changes; the document keeps it in sync.
    case dimension(start: CGPoint, end: CGPoint, unit: MeasureUnit, customLabel: String? = nil, mmPerPixel: Double? = nil)
}

public struct PaintObject: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var geometry: ObjectGeometry
    public var style: ObjectStyle

    public init(id: UUID = UUID(), geometry: ObjectGeometry, style: ObjectStyle = ObjectStyle()) {
        self.id = id
        self.geometry = geometry
        self.style = style
    }

    public var kindName: String {
        switch geometry {
        case .line: return "Line"
        case .square: return "Square"
        case .text: return "Text"
        case .image: return "Image"
        case .dimension: return "Dimension"
        }
    }

    public var bounds: CGRect {
        switch geometry {
        case let .line(start, end):
            let r = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                           width: abs(end.x - start.x), height: abs(end.y - start.y))
            return r.insetBy(dx: -style.lineWidth / 2, dy: -style.lineWidth / 2)
        case let .square(origin, side):
            return CGRect(x: origin.x, y: origin.y, width: side, height: side)
        case let .text(origin, string):
            let size = TextMetrics.size(of: string, fontSize: style.fontSize)
            return CGRect(origin: origin, size: size)
        case let .image(frame, _):
            return frame
        case let .dimension(start, end, unit, custom, scale):
            let line = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                              width: abs(end.x - start.x), height: abs(end.y - start.y))
                .insetBy(dx: -DimensionStyle.tick, dy: -DimensionStyle.tick)
            return line.union(DimensionStyle.labelRect(start: start, end: end, unit: unit, custom: custom, mmPerPixel: scale ?? 1))
        }
    }

    /// Whether `point` (document pixels) touches this object, allowing `tolerance` extra pixels.
    public func contains(_ point: CGPoint, tolerance: Double) -> Bool {
        switch geometry {
        case let .line(start, end):
            return Geometry.distance(from: point, toSegment: start, end) <= style.lineWidth / 2 + tolerance
        case .square, .text, .image:
            return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        case let .dimension(start, end, unit, custom, scale):
            return Geometry.distance(from: point, toSegment: start, end) <= style.lineWidth / 2 + tolerance
                || DimensionStyle.labelRect(start: start, end: end, unit: unit, custom: custom, mmPerPixel: scale ?? 1).insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        }
    }

    public func translated(by d: CGVector) -> PaintObject {
        var copy = self
        switch geometry {
        case let .line(start, end):
            copy.geometry = .line(start: start + d, end: end + d)
        case let .square(origin, side):
            copy.geometry = .square(origin: origin + d, side: side)
        case let .text(origin, string):
            copy.geometry = .text(origin: origin + d, string: string)
        case let .image(frame, png):
            copy.geometry = .image(frame: frame.offsetBy(dx: d.dx, dy: d.dy), png: png)
        case let .dimension(start, end, unit, custom, scale):
            copy.geometry = .dimension(start: start + d, end: end + d, unit: unit, customLabel: custom, mmPerPixel: scale)
        }
        return copy
    }

    /// Text shown on a dimension line (custom label or automatic length).
    public var dimensionLabel: String? {
        if case let .dimension(s, e, u, custom, scale) = geometry {
            return DimensionStyle.label(start: s, end: e, unit: u, custom: custom, mmPerPixel: scale ?? 1)
        }
        return nil
    }

    /// Copy whose dimension label uses `mmPerPixel` (other kinds are returned unchanged).
    public func withMeasureScale(_ mmPerPixel: Double) -> PaintObject {
        guard case let .dimension(s, e, u, custom, _) = geometry else { return self }
        var copy = self
        copy.geometry = .dimension(start: s, end: e, unit: u, customLabel: custom, mmPerPixel: mmPerPixel == 1 ? nil : mmPerPixel)
        return copy
    }

    public var textString: String? {
        if case let .text(_, s) = geometry { return s }
        return nil
    }
}

public struct Layer: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var isVisible: Bool
    public var isLocked: Bool
    /// Brush paint for this layer (canvas-sized bitmap), drawn beneath the layer's objects.
    public var raster: LayerRaster?
    /// Paint order: first object is drawn first (bottom).
    public var objects: [PaintObject]

    public init(id: UUID = UUID(), name: String, isVisible: Bool = true, isLocked: Bool = false,
                raster: LayerRaster? = nil, objects: [PaintObject] = []) {
        self.id = id
        self.name = name
        self.isVisible = isVisible
        self.isLocked = isLocked
        self.raster = raster
        self.objects = objects
    }

    public var isEditable: Bool { isVisible && !isLocked }
}

public struct ObjectRef: Hashable, Sendable {
    public var layerID: UUID
    public var objectID: UUID
}

public struct PaintDocumentModel: Codable, Equatable, Sendable {
    /// 2 adds layer rasters, dimension objects and the document unit.
    public static let currentFormatVersion = 2

    public var formatVersion: Int
    public var canvasWidth: Double
    public var canvasHeight: Double
    /// Paint order: first layer is the bottom layer.
    public var layers: [Layer]
    public var activeLayerID: UUID
    /// Unit for rulers, live lengths and new dimension labels.
    public var measureUnit: MeasureUnit
    /// Millimetres per document pixel for mm/cm values on rulers, live lengths and every automatic dimension label.
    public var measureScale: Double { didSet { if measureScale != oldValue { syncDimensionScale() } } }

    public init(canvasWidth: Double = 1200, canvasHeight: Double = 800) {
        let layer = Layer(name: "Layer 1")
        self.formatVersion = Self.currentFormatVersion
        self.canvasWidth = canvasWidth
        self.canvasHeight = canvasHeight
        self.layers = [layer]
        self.activeLayerID = layer.id
        self.measureUnit = .px
        self.measureScale = 1
    }

    private enum CodingKeys: String, CodingKey {
        case formatVersion, canvasWidth, canvasHeight, layers, activeLayerID, measureUnit, measureScale
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try c.decode(Int.self, forKey: .formatVersion)
        canvasWidth = try c.decode(Double.self, forKey: .canvasWidth)
        canvasHeight = try c.decode(Double.self, forKey: .canvasHeight)
        layers = try c.decode([Layer].self, forKey: .layers)
        activeLayerID = try c.decode(UUID.self, forKey: .activeLayerID)
        measureUnit = try c.decodeIfPresent(MeasureUnit.self, forKey: .measureUnit) ?? .px
        let scale = try c.decodeIfPresent(Double.self, forKey: .measureScale) ?? 1
        measureScale = scale.isFinite && scale > 0 ? scale : 1
        syncDimensionScale()
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(formatVersion, forKey: .formatVersion)
        try c.encode(canvasWidth, forKey: .canvasWidth)
        try c.encode(canvasHeight, forKey: .canvasHeight)
        try c.encode(layers, forKey: .layers)
        try c.encode(activeLayerID, forKey: .activeLayerID)
        try c.encode(measureUnit, forKey: .measureUnit)
        if measureScale != 1 { try c.encode(measureScale, forKey: .measureScale) }
    }

    /// Makes every dimension label use the document scale.
    private mutating func syncDimensionScale() {
        for li in layers.indices {
            for oi in layers[li].objects.indices { layers[li].objects[oi] = layers[li].objects[oi].withMeasureScale(measureScale) }
        }
    }

    public var canvasSize: CGSize { CGSize(width: canvasWidth, height: canvasHeight) }

    // MARK: Lookup

    public func layerIndex(_ id: UUID) -> Int? { layers.firstIndex { $0.id == id } }

    public var activeLayerIndex: Int? { layerIndex(activeLayerID) }

    public var activeLayer: Layer? { activeLayerIndex.map { layers[$0] } }

    public var canEditActiveLayer: Bool { activeLayer?.isEditable ?? false }

    public func location(of objectID: UUID) -> (layer: Int, object: Int)? {
        for (li, layer) in layers.enumerated() {
            if let oi = layer.objects.firstIndex(where: { $0.id == objectID }) { return (li, oi) }
        }
        return nil
    }

    public func object(_ id: UUID) -> PaintObject? {
        location(of: id).map { layers[$0.layer].objects[$0.object] }
    }

    public func layerContaining(_ objectID: UUID) -> Layer? {
        location(of: objectID).map { layers[$0.layer] }
    }

    public var allObjectIDs: [UUID] { layers.flatMap { $0.objects.map(\.id) } }

    /// Topmost visible, unlocked object under `point`, following paint order.
    public func hitTest(_ point: CGPoint, tolerance: Double = 3) -> ObjectRef? {
        for layer in layers.reversed() where layer.isEditable {
            for object in layer.objects.reversed() where object.contains(point, tolerance: tolerance) {
                return ObjectRef(layerID: layer.id, objectID: object.id)
            }
        }
        return nil
    }

    // MARK: Object editing

    /// Appends to the active layer. Returns false when the active layer is hidden or locked.
    @discardableResult
    public mutating func addToActiveLayer(_ object: PaintObject) -> Bool {
        guard let li = activeLayerIndex, layers[li].isEditable else { return false }
        layers[li].objects.append(object.withMeasureScale(measureScale))
        return true
    }

    /// Rasterises a brush stroke into the active layer's bitmap. Returns false when the layer is hidden or locked.
    @discardableResult
    public mutating func paint(_ stroke: BrushStroke) -> Bool {
        guard let li = activeLayerIndex, layers[li].isEditable,
              let raster = DocumentRenderer.rasterize(stroke, onto: layers[li].raster, canvasSize: canvasSize) else { return false }
        layers[li].raster = raster
        return true
    }

    public mutating func updateObject(_ id: UUID, _ body: (inout PaintObject) -> Void) {
        guard let loc = location(of: id) else { return }
        body(&layers[loc.layer].objects[loc.object])
    }

    public mutating func moveObject(_ id: UUID, by delta: CGVector) {
        updateObject(id) { $0 = $0.translated(by: delta) }
    }

    public mutating func removeObject(_ id: UUID) {
        guard let loc = location(of: id) else { return }
        layers[loc.layer].objects.remove(at: loc.object)
    }

    /// Inserts copies of the payload objects with fresh identities on the active layer.
    /// Returns the new IDs, or nil when the active layer cannot be edited.
    public mutating func paste(_ payload: ClipboardPayload, offset: CGVector) -> [UUID]? {
        guard canEditActiveLayer, let li = activeLayerIndex else { return nil }
        let fresh = payload.instantiate(offset: offset).map { $0.withMeasureScale(measureScale) }
        layers[li].objects.append(contentsOf: fresh)
        return fresh.map(\.id)
    }

    // MARK: Layers

    /// Creates a layer directly above the active one and makes it active.
    @discardableResult
    public mutating func addLayer(name: String? = nil) -> UUID {
        let layer = Layer(name: name ?? nextLayerName())
        let insertAt = (activeLayerIndex.map { $0 + 1 }) ?? layers.count
        layers.insert(layer, at: insertAt)
        activeLayerID = layer.id
        return layer.id
    }

    public func nextLayerName() -> String {
        var n = layers.count + 1
        while layers.contains(where: { $0.name == "Layer \(n)" }) { n += 1 }
        return "Layer \(n)"
    }

    public mutating func renameLayer(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let i = layerIndex(id), !trimmed.isEmpty else { return }
        layers[i].name = trimmed
    }

    /// Moves a layer to `newIndex` in paint order (0 = bottom).
    public mutating func moveLayer(_ id: UUID, toIndex newIndex: Int) {
        guard let i = layerIndex(id) else { return }
        let target = max(0, min(layers.count - 1, newIndex))
        guard target != i else { return }
        let layer = layers.remove(at: i)
        layers.insert(layer, at: target)
    }

    public mutating func setLayerVisible(_ id: UUID, _ visible: Bool) {
        guard let i = layerIndex(id) else { return }
        layers[i].isVisible = visible
    }

    public mutating func setLayerLocked(_ id: UUID, _ locked: Bool) {
        guard let i = layerIndex(id) else { return }
        layers[i].isLocked = locked
    }

    /// Deletes a layer; the last remaining layer cannot be deleted.
    public mutating func deleteLayer(_ id: UUID) {
        guard layers.count > 1, let i = layerIndex(id) else { return }
        layers.remove(at: i)
        if activeLayerID == id {
            activeLayerID = layers[max(0, i - 1)].id
        }
    }

    // MARK: Persistence

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> PaintDocumentModel {
        let model = try JSONDecoder().decode(PaintDocumentModel.self, from: data)
        guard model.formatVersion <= currentFormatVersion else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "This document was created by a newer version of Mac Paint."])
        }
        guard !model.layers.isEmpty else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "The document has no layers."])
        }
        var fixed = model
        fixed.formatVersion = currentFormatVersion
        if fixed.layerIndex(fixed.activeLayerID) == nil { fixed.activeLayerID = fixed.layers[fixed.layers.count - 1].id }
        return fixed
    }
}

/// Native clipboard representation: editable objects. Identities are replaced on paste.
public struct ClipboardPayload: Codable, Equatable, Sendable {
    public static let pasteboardType = "com.jarig.macpaint.objects"

    public var objects: [PaintObject]

    public init(objects: [PaintObject]) { self.objects = objects }

    public func instantiate(offset: CGVector) -> [PaintObject] {
        objects.map { object in
            var copy = object.translated(by: offset)
            copy.id = UUID()
            return copy
        }
    }

    public func encoded() throws -> Data { try JSONEncoder().encode(self) }

    public static func decode(_ data: Data) throws -> ClipboardPayload {
        try JSONDecoder().decode(ClipboardPayload.self, from: data)
    }
}

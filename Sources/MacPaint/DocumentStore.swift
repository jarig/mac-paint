import AppKit
import Combine
import PaintCore

enum Tool: String, CaseIterable, Identifiable {
    case select, brush, line, square, text, measure
    var id: String { rawValue }

    var title: String {
        switch self {
        case .select: return "Select"
        case .brush: return "Brush"
        case .line: return "Line"
        case .square: return "Square"
        case .text: return "Text"
        case .measure: return "Measure"
        }
    }

    var symbol: String {
        switch self {
        case .select: return "cursorarrow"
        case .brush: return "paintbrush.pointed"
        case .line: return "line.diagonal"
        case .square: return "square"
        case .text: return "textformat"
        case .measure: return "ruler"
        }
    }

    /// Single-key shortcut used by the canvas.
    var key: Character {
        switch self {
        case .select: return "v"
        case .brush: return "b"
        case .line: return "l"
        case .square: return "s"
        case .text: return "t"
        case .measure: return "m"
        }
    }
}

/// Temporary measurement guide (never stored in the document or exported).
struct MeasureGuide: Equatable {
    var start: CGPoint
    var end: CGPoint
    var length: Double { Measurement.length(from: start, to: end) }
}

/// Per-window state: the native document model plus transient UI state. Every completed edit is one undo step.
final class DocumentStore: ObservableObject {
    @Published var model = PaintDocumentModel()
    @Published var selectedObjectID: UUID?
    @Published var tool: Tool = .select { didSet { if tool != oldValue { measureGuide = nil } } }
    @Published var zoom: CGFloat = 1
    @Published var style = ObjectStyle()
    @Published var brushKind: BrushKind = .pencil
    @Published var measureGuide: MeasureGuide?
    /// Live segment while dragging with the Line tool (for the length readout).
    @Published var lineDraft: MeasureGuide?
    @Published var cursorDocPoint: CGPoint?
    @Published var statusMessage: String = ""
    /// Set to ask the layer panel to show its inline rename field for a layer.
    @Published var renamingLayerID: UUID?

    weak var undoManager: UndoManager?
    weak var canvasView: CanvasView?

    /// Length currently shown to the user: a live Line/Measure drag, or the selected line/dimension.
    var displayedLength: Double? {
        if let live = lineDraft ?? measureGuide { return live.length }
        switch selectedObject?.geometry {
        case let .line(s, e)?, let .dimension(s, e, _, _, _)?: return Measurement.length(from: s, to: e)
        default: return nil
        }
    }

    var unit: MeasureUnit { model.measureUnit }

    func setUnit(_ unit: MeasureUnit) {
        guard unit != model.measureUnit else { return }
        perform("Change Units") { $0.measureUnit = unit }
    }

    /// Millimetres per document pixel used for mm/cm values.
    var scale: Double { model.measureScale }

    func setScale(_ mmPerPixel: Double) {
        guard mmPerPixel.isFinite, mmPerPixel > 0, mmPerPixel != model.measureScale else { return }
        perform("Change Scale") { $0.measureScale = mmPerPixel }
    }

    /// Length in document pixels formatted in the current unit and scale, e.g. "42.4 mm".
    func format(_ pixels: Double) -> String { unit.format(pixels, mmPerPixel: scale) }

    /// Number only, in the current unit and scale.
    func formatValue(_ pixels: Double) -> String { unit.formatValue(pixels, mmPerPixel: scale) }

    static let zoomLevels: [CGFloat] = [0.25, 0.5, 0.75, 1, 1.5, 2, 3, 4, 6, 8]

    var selectedObject: PaintObject? { selectedObjectID.flatMap { model.object($0) } }

    // MARK: Undo

    /// Applies an edit as a single undo step.
    func perform(_ actionName: String, _ body: (inout PaintDocumentModel) -> Void) {
        let old = model
        body(&model)
        commit(actionName, from: old)
    }

    /// Registers an undo step for changes already applied live (e.g. during a drag).
    func commit(_ actionName: String, from old: PaintDocumentModel) {
        guard old != model else { return }
        registerUndo(restoring: old, actionName: actionName)
    }

    private func registerUndo(restoring old: PaintDocumentModel, actionName: String) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { store in
            let current = store.model
            store.model = old
            store.sanitizeSelection()
            store.registerUndo(restoring: current, actionName: actionName)
        }
        undoManager.setActionName(actionName)
    }

    func sanitizeSelection() {
        if let id = selectedObjectID, model.object(id) == nil || !(model.layerContaining(id)?.isEditable ?? false) {
            selectedObjectID = nil
        }
    }

    // MARK: Objects

    @discardableResult
    func addObject(_ object: PaintObject, actionName: String) -> Bool {
        guard model.canEditActiveLayer else {
            reportLockedLayer()
            return false
        }
        perform(actionName) { $0.addToActiveLayer(object) }
        return true
    }

    func deleteSelection() {
        guard let id = selectedObjectID else { return }
        perform("Delete") { $0.removeObject(id) }
        selectedObjectID = nil
    }

    func reportLockedLayer() {
        NSSound.beep()
        statusMessage = "The active layer is hidden or locked."
    }

    // MARK: Layers

    func setActiveLayer(_ id: UUID) {
        guard model.activeLayerID != id, model.layerIndex(id) != nil else { return }
        // Active layer is part of the saved document but switching it is not an undoable edit.
        model.activeLayerID = id
    }

    func addLayer() {
        perform("New Layer") { $0.addLayer() }
    }

    func renameLayer(_ id: UUID, to name: String) {
        perform("Rename Layer") { $0.renameLayer(id, to: name) }
    }

    func deleteLayer(_ id: UUID) {
        perform("Delete Layer") { $0.deleteLayer(id) }
        sanitizeSelection()
    }

    func setLayerVisible(_ id: UUID, _ visible: Bool) {
        perform(visible ? "Show Layer" : "Hide Layer") { $0.setLayerVisible(id, visible) }
        sanitizeSelection()
    }

    func setLayerLocked(_ id: UUID, _ locked: Bool) {
        perform(locked ? "Lock Layer" : "Unlock Layer") { $0.setLayerLocked(id, locked) }
        sanitizeSelection()
    }

    /// Moves the layer one step up (toward the top of the paint order) or down.
    func moveLayer(_ id: UUID, up: Bool) {
        guard let i = model.layerIndex(id) else { return }
        perform("Reorder Layers") { $0.moveLayer(id, toIndex: up ? i + 1 : i - 1) }
    }

    /// Handles a List.onMove in the panel, whose rows are shown top layer first.
    func moveLayersInDisplayOrder(from source: IndexSet, to destination: Int) {
        var display = Array(model.layers.reversed())
        display.move(fromOffsets: source, toOffset: destination)
        let newOrder = Array(display.reversed())
        perform("Reorder Layers") { $0.layers = newOrder }
    }

    // MARK: Zoom

    func zoomIn() { zoom = Self.zoomLevels.first { $0 > zoom + 0.001 } ?? zoom }
    func zoomOut() { zoom = Self.zoomLevels.last { $0 < zoom - 0.001 } ?? zoom }
    func actualSize() { zoom = 1 }

    func zoomToFit() {
        if let container = canvasView?.enclosingScrollView?.superview as? CanvasContainerView { zoom = container.fitZoom() }
    }
}

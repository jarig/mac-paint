import AppKit
import PaintCore
import SwiftUI
import UniformTypeIdentifiers

/// Native document: a JSON file holding layers, object IDs, geometry, styling, text and embedded PNG images.
@objc(PaintDocument)
final class PaintDocument: NSDocument {
    static let typeIdentifier = "com.jarig.macpaint.document"

    let store = DocumentStore()

    override init() {
        super.init()
        store.undoManager = undoManager
    }

    override class var autosavesInPlace: Bool { true }

    override func makeWindowControllers() {
        addWindowController(PaintWindowController(document: self))
    }

    override func data(ofType typeName: String) throws -> Data {
        store.canvasView?.finishTextEditing()
        return try store.model.encoded()
    }

    override func read(from data: Data, ofType typeName: String) throws {
        store.model = try PaintDocumentModel.decode(data)
        store.selectedObjectID = nil
    }

    // MARK: Export

    @IBAction func exportPNG(_ sender: Any?) {
        guard let window = windowForSheet else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = ((displayName ?? "Untitled") as NSString).deletingPathExtension + ".png"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            do { try self.exportPNG(to: url) } catch { self.presentError(error) }
        }
    }

    /// Writes visible layers only; selection, rulers and measurement guides are view overlays and never exported.
    func exportPNG(to url: URL) throws {
        store.canvasView?.finishTextEditing()
        guard let data = DocumentRenderer.exportPNG(store.model) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try data.write(to: url)
        store.statusMessage = "Exported \(url.lastPathComponent)"
    }
}

final class PaintWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    init(document: PaintDocument) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.minSize = NSSize(width: 700, height: 450)
        window.contentViewController = NSHostingController(rootView: ContentView(store: document.store))
        window.setContentSize(NSSize(width: 1180, height: 780))
        window.center()
        super.init(window: window)
        window.delegate = self
        shouldCascadeWindows = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var store: DocumentStore? { (document as? PaintDocument)?.store }

    // View and Layer menu actions live here so they work whatever has focus (canvas, layer list, …).
    @objc func zoomIn(_ sender: Any?) { store?.zoomIn() }
    @objc func zoomOut(_ sender: Any?) { store?.zoomOut() }
    @objc func actualSize(_ sender: Any?) { store?.actualSize() }
    @objc func zoomToFit(_ sender: Any?) { store?.zoomToFit() }
    @objc func newLayer(_ sender: Any?) { store?.addLayer() }

    @objc func deleteLayer(_ sender: Any?) {
        guard let store else { return }
        store.deleteLayer(store.model.activeLayerID)
    }

    @objc func moveLayerUp(_ sender: Any?) {
        guard let store else { return }
        store.moveLayer(store.model.activeLayerID, up: true)
    }

    @objc func moveLayerDown(_ sender: Any?) {
        guard let store else { return }
        store.moveLayer(store.model.activeLayerID, up: false)
    }

    @objc func toggleLayerVisibility(_ sender: Any?) {
        guard let store, let layer = store.model.activeLayer else { return }
        store.setLayerVisible(layer.id, !layer.isVisible)
    }

    @objc func toggleLayerLock(_ sender: Any?) {
        guard let store, let layer = store.model.activeLayer else { return }
        store.setLayerLocked(layer.id, !layer.isLocked)
    }

    @objc func renameLayer(_ sender: Any?) {
        store?.renamingLayerID = store?.model.activeLayerID
    }

    @objc func selectLayerAbove(_ sender: Any?) { selectNeighbourLayer(1) }
    @objc func selectLayerBelow(_ sender: Any?) { selectNeighbourLayer(-1) }

    private func selectNeighbourLayer(_ step: Int) {
        guard let store, let i = store.model.activeLayerIndex, store.model.layers.indices.contains(i + step) else { return }
        store.setActiveLayer(store.model.layers[i + step].id)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let store else { return false }
        let model = store.model
        let i = model.activeLayerIndex ?? 0
        switch item.action {
        case #selector(deleteLayer(_:)): return model.layers.count > 1
        case #selector(moveLayerUp(_:)), #selector(selectLayerAbove(_:)): return i < model.layers.count - 1
        case #selector(moveLayerDown(_:)), #selector(selectLayerBelow(_:)): return i > 0
        case #selector(toggleLayerVisibility(_:)):
            item.title = model.activeLayer?.isVisible == false ? "Show Layer" : "Hide Layer"
            return true
        case #selector(toggleLayerLock(_:)):
            item.title = model.activeLayer?.isLocked == true ? "Unlock Layer" : "Lock Layer"
            return true
        case #selector(zoomIn(_:)): return store.zoom < DocumentStore.zoomLevels.last!
        case #selector(zoomOut(_:)): return store.zoom > DocumentStore.zoomLevels.first!
        default: return true
        }
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        (document as? NSDocument)?.undoManager
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if let canvas = (document as? PaintDocument)?.store.canvasView, window?.firstResponder === window {
            window?.makeFirstResponder(canvas)
        }
    }
}

import AppKit
import Combine
import PaintCore

/// AppKit canvas: mouse tracking, drawing tools, selection, clipboard and inline text editing.
/// The view's coordinate space is document pixels multiplied by the zoom factor (y down).
final class CanvasView: NSView, NSTextViewDelegate, NSTextFieldDelegate, NSMenuItemValidation {
    let store: DocumentStore
    private var cancellables: Set<AnyCancellable> = []
    private var lastZoom: CGFloat
    private var lastTool: Tool

    private enum Drag {
        case move(id: UUID, start: CGPoint, original: PaintDocumentModel)
        /// Dragging one endpoint handle (0 = start, 1 = end) of a selected line or dimension.
        case endpoint(id: UUID, index: Int, original: PaintDocumentModel)
        case line(start: CGPoint)
        case square(start: CGPoint)
        case measure(start: CGPoint)
        case paint
    }

    private var drag: Drag?
    private var draft: PaintObject?
    /// Brush stroke being painted; rasterised into the active layer on mouse-up.
    private(set) var liveStroke: BrushStroke?

    private(set) var textEditor: NSTextView?
    private var editingObjectID: UUID?
    private var editingOrigin: CGPoint = .zero
    private var editingStyle = ObjectStyle()

    /// Inline field for typing a custom measure label.
    private(set) var labelEditor: NSTextField?
    private var labelEditingID: UUID?

    private var pasteCount = 0
    private var lastPasteChangeCount = -1

    init(store: DocumentStore) {
        self.store = store
        self.lastZoom = store.zoom
        self.lastTool = store.tool
        super.init(frame: NSRect(origin: .zero, size: store.model.canvasSize))
        store.canvasView = self
        store.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.storeDidChange() }
            .store(in: &cancellables)
        updateFrameSize()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var zoom: CGFloat { store.zoom }
    private var hitTolerance: Double { 4 / zoom }

    // MARK: Store sync

    private func storeDidChange() {
        if store.zoom != lastZoom { finishTextEditing() }
        if store.tool != lastTool {
            lastTool = store.tool
            finishTextEditing()
            window?.invalidateCursorRects(for: self)
        }
        updateFrameSize()
        needsDisplay = true
    }

    private func updateFrameSize() {
        let size = NSSize(width: store.model.canvasWidth * zoom, height: store.model.canvasHeight * zoom)
        guard frame.size != size else { return }
        let visible = visibleRect
        let docCenter = CGPoint(x: visible.midX / lastZoom, y: visible.midY / lastZoom)
        setFrameSize(size)
        if lastZoom != zoom, !visible.isEmpty {
            scroll(NSPoint(x: docCenter.x * zoom - visible.width / 2, y: docCenter.y * zoom - visible.height / 2))
        }
        lastZoom = zoom
    }

    // MARK: Coordinates

    func docPoint(fromView p: NSPoint) -> CGPoint {
        CGPoint(x: (p.x / zoom).rounded(), y: (p.y / zoom).rounded())
    }

    func viewPoint(fromDoc p: CGPoint) -> NSPoint {
        NSPoint(x: p.x * zoom, y: p.y * zoom)
    }

    private func docPoint(_ event: NSEvent) -> CGPoint {
        docPoint(fromView: convert(event.locationInWindow, from: nil))
    }

    /// Visible area in document pixels.
    var visibleDocRect: CGRect {
        let v = visibleRect
        return CGRect(x: v.minX / zoom, y: v.minY / zoom, width: v.width / zoom, height: v.height / zoom)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.scaleBy(x: zoom, y: zoom)
        DocumentRenderer.drawBackground(store.model, in: ctx)
        DocumentRenderer.drawLayers(store.model, in: ctx, skipping: textEditor == nil ? nil : editingObjectID,
                                    liveStroke: liveStroke.map { (store.model.activeLayerID, $0) })
        if let draft { DocumentRenderer.draw(draft, in: ctx) }
        ctx.restoreGState()

        if let selected = store.selectedObject, selected.id != editingObjectID || textEditor == nil {
            drawSelection(selected)
        }
        if let guide = store.measureGuide { drawGuide(guide, dashed: true) }
        if let live = store.lineDraft { drawLengthLabel(live) }
    }

    private func drawSelection(_ object: PaintObject) {
        let accent = NSColor.controlAccentColor
        let handles: [CGPoint]
        switch object.geometry {
        case let .line(start, end), let .dimension(start, end, _, _, _):
            handles = [start, end]
        default:
            let b = object.bounds
            let r = NSRect(x: b.minX * zoom, y: b.minY * zoom, width: b.width * zoom, height: b.height * zoom).insetBy(dx: -2, dy: -2)
            let path = NSBezierPath(rect: r)
            path.lineWidth = 1
            path.setLineDash([4, 3], count: 2, phase: 0)
            accent.setStroke()
            path.stroke()
            handles = [CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.minX, y: b.maxY), CGPoint(x: b.maxX, y: b.maxY)]
        }
        for h in handles {
            let p = viewPoint(fromDoc: h)
            let r = NSRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7)
            NSColor.white.setFill()
            r.fill()
            accent.setStroke()
            NSBezierPath(rect: r).stroke()
        }
    }

    private func drawGuide(_ guide: MeasureGuide, dashed: Bool) {
        let a = viewPoint(fromDoc: guide.start), b = viewPoint(fromDoc: guide.end)
        let path = NSBezierPath()
        path.move(to: a)
        path.line(to: b)
        path.lineWidth = 1.5
        if dashed { path.setLineDash([6, 4], count: 2, phase: 0) }
        NSColor.systemOrange.setStroke()
        path.stroke()
        for p in [a, b] {
            NSColor.systemOrange.setFill()
            NSBezierPath(ovalIn: NSRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)).fill()
        }
        drawLengthLabel(guide)
    }

    private func drawLengthLabel(_ guide: MeasureGuide) {
        let text = store.format(guide.length) as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let size = text.size(withAttributes: attrs)
        let end = viewPoint(fromDoc: guide.end)
        let box = NSRect(x: end.x + 10, y: end.y + 10, width: size.width + 10, height: size.height + 4)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
        text.draw(at: NSPoint(x: box.minX + 5, y: box.minY + 2), withAttributes: attrs)
    }

    // MARK: Cursor tracking

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func resetCursorRects() {
        let cursor: NSCursor
        switch store.tool {
        case .select: cursor = .arrow
        case .text: cursor = .iBeam
        default: cursor = .crosshair
        }
        addCursorRect(visibleRect, cursor: cursor)
    }

    override func mouseMoved(with event: NSEvent) { store.cursorDocPoint = docPoint(event) }
    override func mouseExited(with event: NSEvent) { store.cursorDocPoint = nil }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        if textEditor != nil || labelEditor != nil {
            // A click outside the inline editor finishes editing.
            finishTextEditing()
            return
        }
        window?.makeFirstResponder(self)
        let p = docPoint(event)
        let raw = convert(event.locationInWindow, from: nil)
        let precise = CGPoint(x: raw.x / zoom, y: raw.y / zoom)
        store.cursorDocPoint = p
        store.statusMessage = ""

        switch store.tool {
        case .select:
            store.measureGuide = nil
            if let id = store.selectedObjectID, let index = endpointHandle(of: store.selectedObject, at: precise) {
                drag = .endpoint(id: id, index: index, original: store.model)
                return
            }
            guard let hit = store.model.hitTest(precise, tolerance: hitTolerance) else {
                store.selectedObjectID = nil
                return
            }
            store.selectedObjectID = hit.objectID
            if event.clickCount >= 2, let object = store.model.object(hit.objectID) {
                if object.textString != nil { return beginTextEditing(existing: object) }
                if object.dimensionLabel != nil { return beginLabelEditing(object) }
            }
            drag = .move(id: hit.objectID, start: p, original: store.model)
        case .line, .square:
            guard store.model.canEditActiveLayer else {
                store.reportLockedLayer()
                return
            }
            store.selectedObjectID = nil
            drag = store.tool == .line ? .line(start: p) : .square(start: p)
        case .measure:
            if event.clickCount >= 2, let hit = store.model.hitTest(precise, tolerance: hitTolerance),
               let object = store.model.object(hit.objectID), object.dimensionLabel != nil {
                store.measureGuide = nil
                store.selectedObjectID = object.id
                return beginLabelEditing(object)
            }
            store.selectedObjectID = nil
            drag = .measure(start: p)
            store.measureGuide = MeasureGuide(start: p, end: p)
        case .brush:
            guard store.model.canEditActiveLayer else {
                store.reportLockedLayer()
                return
            }
            store.selectedObjectID = nil
            liveStroke = BrushStroke(kind: store.brushKind, color: store.style.strokeColor, size: store.style.lineWidth, points: [precise])
            drag = .paint
            needsDisplay = true
        case .text:
            if let hit = store.model.hitTest(precise, tolerance: hitTolerance),
               let object = store.model.object(hit.objectID), object.textString != nil {
                store.selectedObjectID = hit.objectID
                beginTextEditing(existing: object)
            } else if store.model.canEditActiveLayer {
                store.selectedObjectID = nil
                beginTextEditing(at: p)
            } else {
                store.reportLockedLayer()
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = docPoint(event)
        store.cursorDocPoint = p
        let shift = event.modifierFlags.contains(.shift)
        switch drag {
        case .paint:
            let raw = convert(event.locationInWindow, from: nil)
            let q = CGPoint(x: raw.x / zoom, y: raw.y / zoom)
            if let last = liveStroke?.points.last, hypot(q.x - last.x, q.y - last.y) >= 0.5 {
                liveStroke?.points.append(q)
                needsDisplay = true
            }
        case let .move(id, start, original):
            var moved = original
            moved.moveObject(id, by: p - start)
            store.model = moved
        case let .endpoint(id, index, original):
            guard let ends = Self.endpoints(of: original.object(id)) else { break }
            let fixed = index == 0 ? ends.1 : ends.0
            let q = shift ? Geometry.constrain45(from: fixed, to: p) : p
            var edited = original
            edited.updateObject(id) { Self.setEndpoint(of: &$0, index: index, to: q) }
            store.model = edited
        case let .line(start):
            let end = shift ? Geometry.constrain45(from: start, to: p) : p
            draft = PaintObject(geometry: .line(start: start, end: end), style: store.style)
            store.lineDraft = MeasureGuide(start: start, end: end)
            needsDisplay = true
        case let .square(start):
            let r = Geometry.squareRect(from: start, to: p)
            draft = PaintObject(geometry: .square(origin: r.origin, side: r.width), style: store.style)
            needsDisplay = true
        case let .measure(start):
            let end = shift ? Geometry.constrain45(from: start, to: p) : p
            store.measureGuide = MeasureGuide(start: start, end: end)
        case nil:
            break
        }
        autoscroll(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            drag = nil
            draft = nil
            store.lineDraft = nil
            needsDisplay = true
        }
        switch drag {
        case let .move(_, _, original):
            store.commit("Move", from: original)
        case let .endpoint(id, _, original):
            store.commit(original.object(id)?.kindName == "Dimension" ? "Edit Dimension" : "Edit Line", from: original)
        case .line:
            if let draft, case let .line(s, e) = draft.geometry, s != e {
                store.addObject(draft, actionName: "Draw Line")
            }
        case .square:
            if let draft, case let .square(_, side) = draft.geometry, side > 0 {
                store.addObject(draft, actionName: "Draw Square")
            }
        case .paint:
            if let stroke = liveStroke {
                liveStroke = nil
                store.perform("Paint \(stroke.kind.title)") { $0.paint(stroke) }
            }
        case .measure:
            // A measure drag leaves a saved dimension line with an automatic label in the current unit.
            if let guide = store.measureGuide, guide.length > 0, store.model.canEditActiveLayer {
                var style = store.style
                style.fillColor = nil
                let object = PaintObject(geometry: .dimension(start: guide.start, end: guide.end, unit: store.unit), style: style)
                store.addObject(object, actionName: "Add Dimension")
                store.measureGuide = nil
                store.selectedObjectID = object.id
            } else if let guide = store.measureGuide, guide.length > 0 {
                store.reportLockedLayer()
            } else {
                store.measureGuide = nil
            }
        case nil:
            break
        }
    }

    // MARK: Endpoint editing

    static func endpoints(of object: PaintObject?) -> (CGPoint, CGPoint)? {
        switch object?.geometry {
        case let .line(s, e)?, let .dimension(s, e, _, _, _)?: return (s, e)
        default: return nil
        }
    }

    static func setEndpoint(of object: inout PaintObject, index: Int, to p: CGPoint) {
        switch object.geometry {
        case let .line(s, e):
            object.geometry = .line(start: index == 0 ? p : s, end: index == 1 ? p : e)
        case let .dimension(s, e, unit, custom, scale):
            object.geometry = .dimension(start: index == 0 ? p : s, end: index == 1 ? p : e, unit: unit, customLabel: custom, mmPerPixel: scale)
        default:
            break
        }
    }

    /// Index of the endpoint handle under `point` (document pixels), if any.
    private func endpointHandle(of object: PaintObject?, at point: CGPoint) -> Int? {
        guard let (s, e) = Self.endpoints(of: object), let layer = object.flatMap({ store.model.layerContaining($0.id) }),
              layer.isEditable else { return nil }
        let radius = 6 / zoom
        if hypot(point.x - e.x, point.y - e.y) <= radius { return 1 }
        if hypot(point.x - s.x, point.y - s.y) <= radius { return 0 }
        return nil
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        if mods.isEmpty, let ch = event.charactersIgnoringModifiers?.lowercased().first,
           let tool = Tool.allCases.first(where: { $0.key == ch }) {
            store.tool = tool
            return
        }
        switch event.keyCode {
        case 36, 76: // return, enter: edit the selected measure line's label
            if let object = store.selectedObject, object.dimensionLabel != nil {
                beginLabelEditing(object)
            } else {
                super.keyDown(with: event)
            }
        case 51, 117: // delete, forward delete
            store.deleteSelection()
        case 53: // escape
            store.selectedObjectID = nil
            store.measureGuide = nil
        case 123, 124, 125, 126:
            guard let id = store.selectedObjectID else { return super.keyDown(with: event) }
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            let d: CGVector = [123: CGVector(dx: -step, dy: 0), 124: CGVector(dx: step, dy: 0),
                               125: CGVector(dx: 0, dy: step), 126: CGVector(dx: 0, dy: -step)][event.keyCode]!
            store.perform("Move") { $0.moveObject(id, by: d) }
        default:
            super.keyDown(with: event)
        }
    }

    // MARK: Edit menu

    @objc func copy(_ sender: Any?) {
        guard let object = store.selectedObject else { return NSSound.beep() }
        Clipboard.write([object])
        store.statusMessage = "Copied \(object.kindName.lowercased())"
    }

    @objc func cut(_ sender: Any?) {
        guard let object = store.selectedObject else { return NSSound.beep() }
        Clipboard.write([object])
        store.perform("Cut") { $0.removeObject(object.id) }
        store.selectedObjectID = nil
    }

    @objc func paste(_ sender: Any?) {
        guard store.model.canEditActiveLayer else { return store.reportLockedLayer() }
        let pasteboard = NSPasteboard.general
        guard let content = Clipboard.read(pasteboard) else { return NSSound.beep() }
        if pasteboard.changeCount == lastPasteChangeCount {
            pasteCount += 1
        } else {
            pasteCount = 1
            lastPasteChangeCount = pasteboard.changeCount
        }
        switch content {
        case let .native(payload):
            let offset = CGFloat(10 * pasteCount)
            var ids: [UUID] = []
            store.perform("Paste") { ids = $0.paste(payload, offset: CGVector(dx: offset, dy: offset)) ?? [] }
            store.selectedObjectID = ids.last
        case let .image(png, pixelSize):
            let visible = visibleDocRect
            let step = CGFloat(10 * (pasteCount - 1))
            let origin = CGPoint(x: max(0, visible.minX.rounded()) + 10 + step, y: max(0, visible.minY.rounded()) + 10 + step)
            let object = PaintObject(geometry: .image(frame: CGRect(origin: origin, size: pixelSize), png: png))
            if store.addObject(object, actionName: "Paste Image") { store.selectedObjectID = object.id }
        }
        store.tool = .select
    }

    @objc func delete(_ sender: Any?) { store.deleteSelection() }

    @objc func chooseTool(_ sender: NSMenuItem) {
        if let tool = Tool(rawValue: sender.representedObject as? String ?? "") { store.tool = tool }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)), #selector(cut(_:)), #selector(delete(_:)):
            return store.selectedObject != nil
        case #selector(paste(_:)):
            return Clipboard.canRead()
        case #selector(chooseTool(_:)):
            item.state = (item.representedObject as? String) == store.tool.rawValue ? .on : .off
            return true
        default:
            return true
        }
    }

    // MARK: Inline text editing

    private func beginTextEditing(existing object: PaintObject) {
        guard case let .text(origin, string) = object.geometry else { return }
        editingObjectID = object.id
        startEditor(origin: origin, style: object.style, string: string)
    }

    private func beginTextEditing(at point: CGPoint) {
        editingObjectID = nil
        startEditor(origin: point, style: store.style, string: "")
    }

    private func startEditor(origin: CGPoint, style: ObjectStyle, string: String) {
        editingOrigin = origin
        editingStyle = style
        let tv = NSTextView(frame: NSRect(origin: viewPoint(fromDoc: origin), size: NSSize(width: 20, height: 20)))
        tv.font = NSFont(name: TextMetrics.fontName, size: style.fontSize * zoom)
        tv.textColor = NSColor(cgColor: style.strokeColor.cgColor)
        tv.insertionPointColor = .controlAccentColor
        tv.drawsBackground = false
        tv.isRichText = false
        tv.allowsUndo = false
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.isHorizontallyResizable = true
        tv.isVerticallyResizable = true
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.minSize = NSSize(width: 8, height: TextMetrics.lineHeight(fontSize: style.fontSize) * zoom)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.string = string
        tv.wantsLayer = true
        tv.layer?.borderWidth = 1
        tv.layer?.borderColor = NSColor.controlAccentColor.cgColor
        tv.setAccessibilityIdentifier("canvas.textEditor")
        tv.delegate = self
        addSubview(tv)
        tv.sizeToFit()
        textEditor = tv
        window?.makeFirstResponder(tv)
        tv.setSelectedRange(NSRange(location: (string as NSString).length, length: 0))
        needsDisplay = true
    }

    func textDidChange(_ notification: Notification) { textEditor?.sizeToFit() }

    func textDidEndEditing(_ notification: Notification) { finishTextEditing() }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(cancelOperation(_:)) {
            finishTextEditing()
            return true
        }
        return false
    }

    // MARK: Custom measure labels

    /// Shows a field over the label; Return commits, Esc cancels, an empty value restores the automatic length.
    func beginLabelEditing(_ object: PaintObject) {
        guard case let .dimension(s, e, unit, custom, scale) = object.geometry,
              store.model.layerContaining(object.id)?.isEditable == true else { return }
        let box = DimensionStyle.labelRect(start: s, end: e, unit: unit, custom: custom, mmPerPixel: scale ?? 1)
        let width = max(box.width * zoom + 24, 90)
        let height = DimensionStyle.fontSize * zoom + 10
        let field = NSTextField(string: object.dimensionLabel ?? "")
        field.frame = NSRect(x: box.midX * zoom - width / 2, y: box.midY * zoom - height / 2, width: width, height: height)
        field.font = NSFont(name: TextMetrics.fontName, size: DimensionStyle.fontSize * zoom)
        field.placeholderString = unit.format(Measurement.length(from: s, to: e), mmPerPixel: scale ?? 1)
        field.alignment = .center
        field.delegate = self
        field.setAccessibilityIdentifier("canvas.labelEditor")
        addSubview(field)
        labelEditor = field
        labelEditingID = object.id
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === labelEditor else { return false }
        if selector == #selector(insertNewline(_:)) {
            finishLabelEditing(commit: true)
            return true
        }
        if selector == #selector(cancelOperation(_:)) {
            finishLabelEditing(commit: false)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        if (notification.object as AnyObject?) === labelEditor { finishLabelEditing(commit: true) }
    }

    func finishLabelEditing(commit: Bool) {
        guard let field = labelEditor, let id = labelEditingID else { return }
        labelEditor = nil
        labelEditingID = nil
        let text = field.stringValue
        field.delegate = nil
        field.removeFromSuperview()
        window?.makeFirstResponder(self)
        needsDisplay = true
        guard commit, case let .dimension(s, e, unit, old, scale)? = store.model.object(id)?.geometry else { return }
        var custom = DimensionStyle.normalizedCustomLabel(text)
        // Typing the automatic value back keeps the label automatic.
        if custom == unit.format(Measurement.length(from: s, to: e), mmPerPixel: scale ?? 1) { custom = nil }
        guard custom != DimensionStyle.normalizedCustomLabel(old) else { return }
        store.perform(custom == nil ? "Reset Measure Label" : "Edit Measure Label") {
            $0.updateObject(id) { $0.geometry = .dimension(start: s, end: e, unit: unit, customLabel: custom, mmPerPixel: scale) }
        }
    }

    /// Commits the inline editor as one undo step (new, edited, or emptied text).
    func finishTextEditing() {
        finishLabelEditing(commit: true)
        guard let tv = textEditor else { return }
        textEditor = nil
        let text = tv.string
        tv.delegate = nil
        tv.removeFromSuperview()
        let isEmpty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if let id = editingObjectID {
            if isEmpty {
                store.perform("Delete Text") { $0.removeObject(id) }
                store.selectedObjectID = nil
            } else if store.model.object(id)?.textString != text {
                let origin = editingOrigin
                store.perform("Edit Text") { $0.updateObject(id) { $0.geometry = .text(origin: origin, string: text) } }
            }
        } else if !isEmpty {
            let object = PaintObject(geometry: .text(origin: editingOrigin, string: text), style: editingStyle)
            if store.addObject(object, actionName: "Add Text") { store.selectedObjectID = object.id }
        }
        editingObjectID = nil
        window?.makeFirstResponder(self)
        needsDisplay = true
    }
}

/// Keeps the canvas centred when it is smaller than the scroll view.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(proposedBounds)
        guard let doc = documentView else { return r }
        if r.width > doc.frame.width { r.origin.x = (doc.frame.width - r.width) / 2 }
        if r.height > doc.frame.height { r.origin.y = (doc.frame.height - r.height) / 2 }
        return r
    }
}

/// Pixel ruler aligned to the document origin; ticks are computed by converting document coordinates through the canvas.
final class RulerView: NSView {
    enum Orientation { case horizontal, vertical }
    let orientation: Orientation
    weak var canvas: CanvasView?

    init(orientation: Orientation) {
        self.orientation = orientation
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// Ruler-local position of a document coordinate.
    func position(ofDoc value: CGFloat) -> CGFloat {
        guard let canvas else { return 0 }
        let p = canvas.convert(canvas.viewPoint(fromDoc: CGPoint(x: value, y: value)), to: self)
        return orientation == .horizontal ? p.x : p.y
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        if orientation == .horizontal {
            NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
        } else {
            NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
        }
        guard let canvas else { return }
        let zoom = canvas.zoom
        let length = orientation == .horizontal ? bounds.width : bounds.height
        let docStart = docValue(atRulerPosition: 0)
        let docEnd = docValue(atRulerPosition: length)
        // Ticks are chosen in the displayed unit (after scale) so labels stay round numbers.
        let unitsPerPixel = canvas.store.unit.value(fromPixels: 1, mmPerPixel: canvas.store.scale)
        let screenPerUnit = zoom / unitsPerPixel
        let ticks = Self.tickSteps(screenPerUnit: screenPerUnit)
        let ratio = Int((ticks.major / ticks.minor).rounded())
        let decimals = max(0, Int((-log10(ticks.major)).rounded(.up)))
        let thickness = orientation == .horizontal ? bounds.height : bounds.width
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular),
                                                    .foregroundColor: NSColor.secondaryLabelColor]
        NSColor.secondaryLabelColor.setFill()
        let limit = min(docEnd, max(canvas.store.model.canvasWidth, canvas.store.model.canvasHeight))
        var i = Int((max(0, docStart) * unitsPerPixel / ticks.minor).rounded(.down))
        while true {
            let value = Double(i) * ticks.minor
            let v = value / unitsPerPixel
            guard v <= limit else { break }
            let pos = position(ofDoc: v).rounded() + 0.5
            let isMajor = i % ratio == 0
            let tick = isMajor ? thickness * 0.6 : thickness * 0.25
            let label = MeasureUnit.formatNumber(value, decimals: decimals) as NSString
            if orientation == .horizontal {
                NSRect(x: pos - 0.5, y: thickness - tick, width: 1, height: tick).fill()
                if isMajor { label.draw(at: NSPoint(x: pos + 2, y: 1), withAttributes: attrs) }
            } else {
                NSRect(x: thickness - tick, y: pos - 0.5, width: tick, height: 1).fill()
                if isMajor { label.draw(at: NSPoint(x: 1, y: pos + 1), withAttributes: attrs) }
            }
            i += 1
        }
        if let cursor = canvas.store.cursorDocPoint {
            let pos = position(ofDoc: orientation == .horizontal ? cursor.x : cursor.y)
            NSColor.systemRed.setFill()
            if orientation == .horizontal {
                NSRect(x: pos - 0.5, y: 0, width: 1, height: thickness).fill()
            } else {
                NSRect(x: 0, y: pos - 0.5, width: thickness, height: 1).fill()
            }
        }
    }

    /// Round 1-2-5 steps (in display units) with labelled majors ≥ 60 pt apart and minors ≥ 6 pt that divide them.
    static func tickSteps(screenPerUnit: Double) -> (major: Double, minor: Double) {
        let steps = (-4...7).flatMap { e in [1.0, 2, 5].map { $0 * pow(10, Double(e)) } }
        let major = steps.first { $0 * screenPerUnit >= 60 } ?? steps.last!
        let minor = steps.last { s in
            let r = major / s
            return s < major && s * screenPerUnit >= 6 && abs(r - r.rounded()) < 1e-6
        } ?? major
        return (major, minor)
    }

    func docValue(atRulerPosition pos: CGFloat) -> CGFloat {
        guard let canvas else { return 0 }
        let p = convert(orientation == .horizontal ? NSPoint(x: pos, y: 0) : NSPoint(x: 0, y: pos), to: canvas)
        return (orientation == .horizontal ? p.x : p.y) / canvas.zoom
    }
}

/// Rulers + scrollable canvas.
final class CanvasContainerView: NSView {
    static let rulerThickness: CGFloat = 22

    let canvas: CanvasView
    let scrollView = NSScrollView()
    let horizontalRuler = RulerView(orientation: .horizontal)
    let verticalRuler = RulerView(orientation: .vertical)
    private let corner = NSView()
    private var cancellables: Set<AnyCancellable> = []

    init(store: DocumentStore) {
        canvas = CanvasView(store: store)
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        scrollView.contentView = CenteringClipView()
        scrollView.documentView = canvas
        scrollView.hasHorizontalScroller = true
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.backgroundColor = NSColor(white: 0.55, alpha: 1)
        scrollView.drawsBackground = true
        horizontalRuler.canvas = canvas
        verticalRuler.canvas = canvas
        horizontalRuler.setAccessibilityIdentifier("ruler.horizontal")
        verticalRuler.setAccessibilityIdentifier("ruler.vertical")
        corner.wantsLayer = true
        corner.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        [scrollView, horizontalRuler, verticalRuler, corner].forEach(addSubview)

        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.publisher(for: NSView.boundsDidChangeNotification, object: scrollView.contentView)
            .merge(with: NotificationCenter.default.publisher(for: NSView.frameDidChangeNotification, object: canvas))
            .sink { [weak self] _ in self?.redrawRulers() }
            .store(in: &cancellables)
        store.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.redrawRulers() }
            .store(in: &cancellables)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private func redrawRulers() {
        horizontalRuler.needsDisplay = true
        verticalRuler.needsDisplay = true
    }

    private var didInitialFit = false

    /// Zoom that shows the whole canvas in the scroll view (capped at 100%).
    func fitZoom() -> CGFloat {
        let size = scrollView.frame.size
        let model = canvas.store.model
        guard size.width > 50, size.height > 50 else { return 1 }
        let z = min(1, (size.width - 2) / model.canvasWidth, (size.height - 2) / model.canvasHeight)
        return max(0.1, (z * 100).rounded(.down) / 100)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        defer {
            // A newly opened window starts zoomed to fit, so the whole canvas shows without scroll bars.
            if !didInitialFit, window?.isVisible == true, scrollView.frame.width > 50 {
                didInitialFit = true
                canvas.store.zoom = fitZoom()
            }
        }
        let t = Self.rulerThickness
        corner.frame = NSRect(x: 0, y: 0, width: t, height: t)
        horizontalRuler.frame = NSRect(x: t, y: 0, width: max(0, bounds.width - t), height: t)
        verticalRuler.frame = NSRect(x: 0, y: t, width: t, height: max(0, bounds.height - t))
        scrollView.frame = NSRect(x: t, y: t, width: max(0, bounds.width - t), height: max(0, bounds.height - t))
        redrawRulers()
    }
}

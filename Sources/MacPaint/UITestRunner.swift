import AppKit
import PaintCore

/// End-to-end check run inside the real app (`MacPaint --ui-test <dir>`).
/// XCUITest needs full Xcode, so this drives the actual document window with synthetic NSEvents
/// (mouse drags, double-clicks, typing), menu key equivalents (⌘C/⌘V/⌘Z) and in-process
/// accessibility presses on the SwiftUI layer-panel buttons. Results go to stdout and `<dir>/report.txt`.
@MainActor
final class UITestRunner {
    let dir: URL
    private var log: [String] = []
    private var failures = 0
    private var doc: PaintDocument!
    private var window: NSWindow!
    private var store: DocumentStore { doc.store }
    private var canvas: CanvasView { store.canvasView! }

    init(outputDirectory: URL) { dir = outputDirectory }

    // MARK: Reporting

    private func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
        let line = (condition ? "PASS " : "FAIL ") + name + (condition ? "" : " — " + detail())
        if !condition { failures += 1 }
        record(line)
    }

    private func note(_ text: String) { record("NOTE " + text) }

    private func record(_ line: String) {
        log.append(line)
        print(line)
        fflush(stdout)
    }

    /// Lets queued events dispatch. Posting a no-op app event also ends AppKit's per-event undo grouping
    /// for actions triggered outside the event queue (menu key equivalents, direct calls).
    private func pause(_ ms: UInt64 = 60) async {
        if let e = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                      windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
            NSApp.postEvent(e, atStart: false)
        }
        try? await Task.sleep(nanoseconds: ms * 1_000_000)
    }

    private func snapshot(_ name: String) {
        guard let view = window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name))
    }

    // MARK: Event synthesis

    private func windowPoint(_ doc: CGPoint) -> NSPoint {
        canvas.convert(canvas.viewPoint(fromDoc: doc), to: nil)
    }

    private func send(_ type: NSEvent.EventType, _ p: NSPoint, clicks: Int = 1, mods: NSEvent.ModifierFlags = []) {
        let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                   clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1)!
        NSApp.postEvent(e, atStart: false)
    }

    private func click(_ doc: CGPoint, clicks: Int = 1) async {
        canvas.scrollToVisible(NSRect(origin: canvas.viewPoint(fromDoc: doc), size: .zero).insetBy(dx: -40, dy: -40))
        let p = windowPoint(doc)
        for n in 1...clicks {
            send(.leftMouseDown, p, clicks: n)
            send(.leftMouseUp, p, clicks: n)
        }
        await pause()
    }

    /// Press, drag in steps, optionally inspect mid-drag, release. One completed drag = one undo step.
    private func drag(from a: CGPoint, to b: CGPoint, mods: NSEvent.ModifierFlags = [], beforeRelease: (() -> Void)? = nil) async {
        let span = NSRect(origin: canvas.viewPoint(fromDoc: a), size: .zero).union(NSRect(origin: canvas.viewPoint(fromDoc: b), size: .zero))
        canvas.scrollToVisible(span.insetBy(dx: -30, dy: -30))
        let pa = windowPoint(a), pb = windowPoint(b)
        send(.leftMouseDown, pa, mods: mods)
        for i in 1...6 {
            let t = CGFloat(i) / 6
            send(.leftMouseDragged, NSPoint(x: pa.x + (pb.x - pa.x) * t, y: pa.y + (pb.y - pa.y) * t), mods: mods)
        }
        await pause(30)
        beforeRelease?()
        send(.leftMouseUp, pb, mods: mods)
        await pause()
    }

    private func keyEvent(_ chars: String, _ keyCode: UInt16, _ mods: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                         windowNumber: window.windowNumber, context: nil, characters: chars,
                         charactersIgnoringModifiers: chars, isARepeat: false, keyCode: keyCode)!
    }

    private func key(_ chars: String, _ keyCode: UInt16 = 0) async {
        if window.isKeyWindow { NSApp.postEvent(keyEvent(chars, keyCode), atStart: false) } else { window.sendEvent(keyEvent(chars, keyCode)) }
        await pause(20)
    }

    private func type(_ text: String) async {
        for ch in text { await key(String(ch)) }
    }

    /// Types into the inline editor with key events; falls back to setting the text if the input system remapped them.
    private func typeIntoEditor(_ text: String, expecting expected: String) async {
        await type(text)
        guard let editor = canvas.textEditor else { return }
        if editor.string != expected {
            note("synthetic typing produced '\(editor.string)'; setting editor text directly")
            editor.string = expected
        }
    }

    private var menuFallbackNoted = false
    private var customLabelID: UUID?

    /// Triggers a main-menu item by its key equivalent. When the app is frontmost this is exactly the
    /// keyboard-shortcut path; otherwise (macOS may refuse to activate an app launched from a background
    /// shell) the same menu item is validated and sent along the window's responder chain.
    @discardableResult
    private func menu(_ chars: String, _ keyCode: UInt16, _ mods: NSEvent.ModifierFlags = .command, _ name: String) async -> Bool {
        await pause(10)
        var handled = false
        if NSApp.keyWindow === window {
            handled = NSApp.mainMenu?.performKeyEquivalent(with: keyEvent(chars, keyCode, mods)) ?? false
        } else if let item = menuItem(key: chars, mods: mods, in: NSApp.mainMenu) {
            if !menuFallbackNoted {
                menuFallbackNoted = true
                note("window not key (app not frontmost); dispatching menu items through the responder chain")
            }
            handled = invoke(item)
        }
        check("menu shortcut \(name) handled", handled)
        await pause()
        return handled
    }

    /// Chooses a menu item that has no shortcut (validated, then sent along the responder chain).
    @discardableResult
    private func menu(titled title: String) async -> Bool {
        await pause(10)
        let handled = menuItem(titled: title, in: NSApp.mainMenu).map(invoke) ?? false
        check("menu \(title) handled", handled)
        await pause()
        return handled
    }

    private func invoke(_ item: NSMenuItem) -> Bool {
        guard let action = item.action, let target = responder(for: action) else { return false }
        let enabled = (target as? NSMenuItemValidation)?.validateMenuItem(item)
            ?? (target as? NSUserInterfaceValidations)?.validateUserInterfaceItem(item) ?? true
        return enabled && NSApp.sendAction(action, to: target, from: item)
    }

    private func menuItem(titled title: String, in menu: NSMenu?) -> NSMenuItem? {
        for item in menu?.items ?? [] {
            if item.title == title { return item }
            if let found = menuItem(titled: title, in: item.submenu) { return found }
        }
        return nil
    }

    private func menuItem(key: String, mods: NSEvent.ModifierFlags, in menu: NSMenu?) -> NSMenuItem? {
        for item in menu?.items ?? [] {
            if let sub = item.submenu, let found = menuItem(key: key, mods: mods, in: sub) { return found }
            if item.keyEquivalent == key && item.keyEquivalentModifierMask.subtracting(.shift) == mods.subtracting(.shift) { return item }
        }
        return nil
    }

    private func responder(for action: Selector) -> AnyObject? {
        var r: NSResponder? = window.firstResponder
        while let current = r {
            if current.responds(to: action) { return current }
            r = current.nextResponder
        }
        for candidate in [window.windowController as AnyObject?, window.delegate as AnyObject?, doc as AnyObject?] where candidate?.responds(to: action) == true {
            return candidate
        }
        return nil
    }

    // MARK: SwiftUI controls

    /// Window-coordinate centre of a tagged SwiftUI control (see `TestAnchors`).
    private func anchorPoint(_ id: String) -> NSPoint? {
        guard let f = TestAnchors.frames[id], let host = window.contentView else { return nil }
        let y = host.isFlipped ? f.midY : host.bounds.height - f.midY
        return host.convert(NSPoint(x: f.midX, y: y), to: nil)
    }

    private func checkFitsWithoutScrollBars(_ label: String) {
        let scroll = canvas.enclosingScrollView
        let hiddenH = scroll?.horizontalScroller.map { $0.isHidden || !(scroll?.hasHorizontalScroller ?? false) } ?? true
        let hiddenV = scroll?.verticalScroller.map { $0.isHidden || !(scroll?.hasVerticalScroller ?? false) } ?? true
        check("\(label) opens zoomed to fit (\(Int(store.zoom * 100))%)", store.zoom < 1 && canvas.visibleRect.contains(canvas.bounds),
              "zoom \(store.zoom) visible \(canvas.visibleRect) bounds \(canvas.bounds)")
        check("\(label) shows no scroll bars", hiddenH && hiddenV, "h hidden \(hiddenH) v hidden \(hiddenV)")
    }

    // MARK: Helpers

    private func objects(_ kind: String) -> [PaintObject] {
        store.model.layers.flatMap(\.objects).filter { $0.kindName == kind }
    }

    private func origin(_ id: UUID) -> CGPoint? { store.model.object(id)?.bounds.origin }

    private func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.01 }

    private func makeTestPNG(width: Int, height: Int) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        for x in 0..<width {
            for y in 0..<height {
                rep.setColor(x < width / 2 ? NSColor(deviceRed: 0.5, green: 0, blue: 0.8, alpha: 1) : NSColor(deviceRed: 0, green: 0.7, blue: 0.2, alpha: 1), atX: x, y: y)
            }
        }
        return rep.representation(using: .png, properties: [:])!
    }

    private func pixel(_ png: Data, _ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
        let rep = NSBitmapImageRep(data: png)!
        let c = rep.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
        return (Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }

    private func isWhite(_ p: (r: Int, g: Int, b: Int)) -> Bool { p.r > 245 && p.g > 245 && p.b > 245 }

    private func attach(_ document: PaintDocument) {
        doc = document
        window = document.windowControllers.first?.window
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(canvas)
    }

    // MARK: Scenario

    func run() async -> Bool {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        TestAnchors.enabled = true
        let savedClipboard = NSPasteboard.general.pasteboardItems?.map { item in
            item.types.reduce(into: [NSPasteboard.PasteboardType: Data]()) { $0[$1] = item.data(forType: $1) }
        } ?? []

        do {
            try NSDocumentController.shared.openUntitledDocumentAndDisplay(true)
        } catch {
            check("open untitled document", false, "\(error)")
            return finish(savedClipboard)
        }
        attach(NSDocumentController.shared.documents.last as! PaintDocument)
        NSApp.activate()
        await pause(600)
        note("app active: \(NSApp.isActive), window key: \(window.isKeyWindow)")
        check("document window is visible", window.isVisible && window.frame.width > 600, "\(String(describing: window?.frame))")
        check("new document starts with one layer", store.model.layers.count == 1)
        checkFitsWithoutScrollBars("new window")
        snapshot("01-launch.png")
        store.actualSize()
        await pause(200)

        await drawingTools()
        await selectionAndClipboard()
        await externateImagePaste()
        await measurementAndRulers()
        await brushes()
        await layers()
        await persistenceAndExport()

        return finish(savedClipboard)
    }

    private func finish(_ savedClipboard: [[NSPasteboard.PasteboardType: Data]]) -> Bool {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(savedClipboard.map { types in
            let item = NSPasteboardItem()
            types.forEach { item.setData($1, forType: $0) }
            return item
        })
        record(failures == 0 ? "RESULT: ALL CHECKS PASSED (\(log.filter { $0.hasPrefix("PASS") }.count))" : "RESULT: \(failures) FAILURE(S)")
        try? log.joined(separator: "\n").write(to: dir.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
        return failures == 0
    }

    // 1. Lines, squares, text
    private func drawingTools() async {
        await key("l")
        check("L key selects Line tool", store.tool == .line)
        await drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 300, y: 100))
        let line1 = objects("Line").first
        if case let .line(s, e)? = line1?.geometry {
            check("line drawn by dragging endpoints", s == CGPoint(x: 100, y: 100) && e == CGPoint(x: 300, y: 100), "\(s) \(e)")
        } else { check("line drawn", false, "no line") }

        await menu("z", 6, .command, "Undo")
        check("undo removes the line (one step per drag)", objects("Line").isEmpty)
        await menu("Z", 6, [.command, .shift], "Redo")
        check("redo restores the same line", objects("Line").first?.id == line1?.id)

        var midDragLength: Double?
        await drag(from: CGPoint(x: 100, y: 160), to: CGPoint(x: 130, y: 200)) { midDragLength = self.store.lineDraft?.length }
        check("Line drag shows live length 50 px for 30×40", midDragLength.map { near($0, 50) } ?? false, "\(String(describing: midDragLength))")
        check("live length cleared after line commit", store.lineDraft == nil)
        check("line commits editable geometry", objects("Line").contains {
            if case let .line(s, e) = $0.geometry { return s == CGPoint(x: 100, y: 160) && e == CGPoint(x: 130, y: 200) }
            return false
        })

        await drag(from: CGPoint(x: 400, y: 100), to: CGPoint(x: 500, y: 112), mods: .shift)
        if case let .line(s, e)? = objects("Line").last?.geometry {
            check("Shift constrains Line to 45° increments", e.y == s.y && near(e.x - s.x, hypot(100.0, 12.0)), "\(e)")
        }

        await key("s")
        await drag(from: CGPoint(x: 300, y: 300), to: CGPoint(x: 250, y: 220))
        if case let .square(o, side)? = objects("Square").first?.geometry {
            check("square drawn up-left is equal-sided", o == CGPoint(x: 220, y: 220) && side == 80, "\(o) \(side)")
        } else { check("square drawn", false, "none") }

        await key("t")
        await click(CGPoint(x: 600, y: 100))
        check("Text tool click opens inline editor", canvas.textEditor != nil && window.firstResponder === canvas.textEditor)
        await typeIntoEditor("Hello", expecting: "Hello")
        await key("\u{1b}", 53)
        let text = objects("Text").first
        check("text committed as editable object", text?.textString == "Hello" && canvas.textEditor == nil, "\(String(describing: text?.textString))")

        await key("v")
        let textCenter = text.map { CGPoint(x: $0.bounds.midX, y: $0.bounds.midY) } ?? .zero
        await click(textCenter, clicks: 2)
        check("double-click reopens text for editing", canvas.textEditor?.string == "Hello")
        await typeIntoEditor(" World", expecting: "Hello World")
        await key("\u{1b}", 53)
        check("edited text keeps identity", objects("Text").first?.id == text?.id && objects("Text").first?.textString == "Hello World")
        await menu("z", 6, .command, "Undo")
        check("undo restores previous text", objects("Text").first?.textString == "Hello")
        await menu("Z", 6, [.command, .shift], "Redo")
        check("redo re-applies text edit", objects("Text").first?.textString == "Hello World")
        snapshot("02-drawing.png")
    }

    // 2. Selection, move, clipboard identity workflow
    private func selectionAndClipboard() async {
        await key("v")
        guard let line1 = objects("Line").first, let original = objects("Square").first else {
            return check("line and square exist for selection tests", false)
        }
        await click(CGPoint(x: 200, y: 103))
        check("thin line selectable within click tolerance", store.selectedObjectID == line1.id)
        await click(CGPoint(x: 200, y: 115))
        check("click away from line selects nothing", store.selectedObjectID == nil)

        await click(CGPoint(x: 260, y: 260))
        check("square selected", store.selectedObjectID == original.id)
        await menu("c", 8, .command, "Copy")
        let pb = NSPasteboard.general
        check("copy writes native objects + PNG fallback", pb.data(forType: .paintObjects) != nil && pb.data(forType: .png) != nil)

        await menu("v", 9, .command, "Paste")
        let copy1 = store.selectedObjectID
        await menu("v", 9, .command, "Paste")
        let copy2 = store.selectedObjectID
        let ids = [original.id, copy1, copy2].compactMap { $0 }
        check("paste twice creates two fresh identities", Set(ids).count == 3, "\(ids)")
        guard let copy1, let copy2 else { return }
        check("pastes land on the active layer", store.model.layerContaining(copy1)?.id == store.model.activeLayerID
            && store.model.layerContaining(copy2)?.id == store.model.activeLayerID)
        check("pastes are offset copies", origin(copy1) == CGPoint(x: 230, y: 230) && origin(copy2) == CGPoint(x: 240, y: 240),
              "\(String(describing: origin(copy1))) \(String(describing: origin(copy2)))")

        await drag(from: CGPoint(x: 315, y: 315), to: CGPoint(x: 715, y: 565))
        check("second copy moved", origin(copy2) == CGPoint(x: 640, y: 490), "\(String(describing: origin(copy2)))")
        await click(CGPoint(x: 305, y: 305))
        check("first copy is topmost at overlap", store.selectedObjectID == copy1)
        await drag(from: CGPoint(x: 305, y: 305), to: CGPoint(x: 455, y: 555))
        check("first copy moved apart", origin(copy1) == CGPoint(x: 380, y: 480), "\(String(describing: origin(copy1)))")

        await click(CGPoint(x: 1100, y: 750))
        check("click on empty canvas deselects", store.selectedObjectID == nil)
        await click(CGPoint(x: 420, y: 520))
        check("reselect first copy", store.selectedObjectID == copy1)
        await drag(from: CGPoint(x: 420, y: 520), to: CGPoint(x: 220, y: 620))
        check("first copy moved again", origin(copy1) == CGPoint(x: 180, y: 580), "\(String(describing: origin(copy1)))")
        check("original did not move", origin(original.id) == CGPoint(x: 220, y: 220), "\(String(describing: origin(original.id)))")
        check("second copy did not move", origin(copy2) == CGPoint(x: 640, y: 490), "\(String(describing: origin(copy2)))")

        await menu("z", 6, .command, "Undo")
        check("undo reverts only the last move", origin(copy1) == CGPoint(x: 380, y: 480) && origin(copy2) == CGPoint(x: 640, y: 490))
        await menu("Z", 6, [.command, .shift], "Redo")
        check("redo re-applies the move", origin(copy1) == CGPoint(x: 180, y: 580))
        snapshot("03-clipboard.png")
    }

    // 2b. External bitmap paste (e.g. a screenshot copied to the clipboard)
    private func externateImagePaste() async {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(makeTestPNG(width: 64, height: 48), forType: .png)
        await menu("v", 9, .command, "Paste")
        guard let imageID = store.selectedObjectID, let image = store.model.object(imageID), case let .image(frame, _) = image.geometry else {
            return check("external PNG pastes as image object", false, "no image selected")
        }
        check("external PNG pastes as image object at pixel size", frame.size == CGSize(width: 64, height: 48), "\(frame)")
        await menu("v", 9, .command, "Paste")
        let image2 = store.selectedObjectID
        check("second image paste has its own identity", image2 != nil && image2 != imageID)
        await menu("z", 6, .command, "Undo")
        check("undo removes second image paste", image2.flatMap { store.model.object($0) } == nil)

        await click(CGPoint(x: 1100, y: 750))
        let center = CGPoint(x: frame.midX, y: frame.midY)
        await click(center)
        check("pasted image can be reselected", store.selectedObjectID == imageID)
        await drag(from: center, to: CGPoint(x: center.x + 50, y: center.y + 400))
        check("pasted image moves", origin(imageID) == CGPoint(x: frame.minX + 50, y: frame.minY + 400), "\(String(describing: origin(imageID)))")

        pb.clearContents()
        let tiff = NSBitmapImageRep(data: makeTestPNG(width: 20, height: 10))!.tiffRepresentation!
        pb.setData(tiff, forType: .tiff)
        await menu("v", 9, .command, "Paste")
        let tiffObject = store.selectedObjectID.flatMap { store.model.object($0) }
        check("TIFF-only clipboard image pastes too", tiffObject?.bounds.size == CGSize(width: 20, height: 10))
    }

    // 3. Rulers and measurement at different zoom/scroll; measure drags leave labelled dimension lines
    private var selectedDimension: (start: CGPoint, end: CGPoint, unit: MeasureUnit)? {
        if case let .dimension(s, e, u, _, _)? = store.selectedObject?.geometry { return (s, e, u) }
        return nil
    }

    private func measureCheck(_ label: String, from a: CGPoint, by d: CGVector) async {
        var live: Double?
        await drag(from: a, to: a + d) { live = self.store.measureGuide?.length }
        let dim = selectedDimension
        let length = dim.map { Measurement.length(from: $0.start, to: $0.end) } ?? -1
        check("Measure 30×40 reads 50 px \(label) (live and committed)", near(live ?? -1, 50) && near(length, 50), "live \(String(describing: live)), dim \(length)")
        check("…labelled automatically \(label)", dim.map { DimensionStyle.label(start: $0.start, end: $0.end, unit: $0.unit) } == "50 px")
    }

    private func measurementAndRulers() async {
        await key("m")
        let hr = (canvas.enclosingScrollView?.superview as? CanvasContainerView)?.horizontalRuler
        let vr = (canvas.enclosingScrollView?.superview as? CanvasContainerView)?.verticalRuler
        func rulerAligned() -> Bool {
            guard let hr, let vr else { return false }
            let origin = canvas.convert(NSPoint.zero, to: nil)
            let p200 = windowPoint(CGPoint(x: 200, y: 200))
            let hx0 = hr.convert(NSPoint(x: hr.position(ofDoc: 0), y: 0), to: nil).x
            let vy0 = vr.convert(NSPoint(x: 0, y: vr.position(ofDoc: 0)), to: nil).y
            let hx200 = hr.convert(NSPoint(x: hr.position(ofDoc: 200), y: 0), to: nil).x
            return abs(hx0 - origin.x) < 0.5 && abs(vy0 - origin.y) < 0.5 && abs(hx200 - p200.x) < 0.5
                && abs(hr.docValue(atRulerPosition: hr.position(ofDoc: 123)) - 123) < 0.01
        }
        check("rulers aligned to document origin at 100%", rulerAligned())
        let objectCount = store.model.layers.flatMap(\.objects).count
        await measureCheck("at 100%", from: CGPoint(x: 700, y: 250), by: CGVector(dx: 30, dy: 40))
        check("measure drag adds one dimension object", store.model.layers.flatMap(\.objects).count == objectCount + 1
            && store.selectedObject?.kindName == "Dimension")
        check("status bar shows measured length", TestAnchors.frames["status.length"] != nil
            && store.unit.format(store.displayedLength ?? 0) == "50 px")
        await menu("z", 6, .command, "Undo")
        check("undo removes the dimension", store.model.layers.flatMap(\.objects).count == objectCount)
        await menu("Z", 6, [.command, .shift], "Redo")
        let shiftStart = CGPoint(x: 700, y: 330)
        await drag(from: shiftStart, to: CGPoint(x: 790, y: 340), mods: .shift)
        check("Shift constrains Measure to 45°", selectedDimension.map { $0.end.y == shiftStart.y } ?? false)
        snapshot("04-measure-100.png")

        store.zoom = 2
        await pause(200)
        check("zoom is 200%", canvas.frame.width == store.model.canvasWidth * 2)
        check("rulers aligned at 200%", rulerAligned())
        await measureCheck("at 200%", from: CGPoint(x: 780, y: 250), by: CGVector(dx: 30, dy: 40))
        let screenDistance = hypot(windowPoint(CGPoint(x: 810, y: 290)).x - windowPoint(CGPoint(x: 780, y: 250)).x,
                                   windowPoint(CGPoint(x: 810, y: 290)).y - windowPoint(CGPoint(x: 780, y: 250)).y)
        check("…while covering 100 screen points", near(screenDistance, 100), "\(screenDistance)")
        snapshot("05-measure-200.png")

        canvas.scroll(NSPoint(x: 1200, y: 900))
        await pause(150)
        check("canvas scrolled", canvas.visibleRect.minX > 1000, "\(canvas.visibleRect)")
        check("rulers aligned after scrolling", rulerAligned())
        let a = CGPoint(x: (canvas.visibleDocRect.midX).rounded(), y: (canvas.visibleDocRect.midY).rounded())
        await measureCheck("at 200% after scrolling", from: a, by: CGVector(dx: 30, dy: 40))
        snapshot("06-measure-scrolled.png")

        store.zoom = 1
        await pause(200)
        canvas.scroll(.zero)
        await pause(100)

        // Units: new labels use the current unit; existing labels keep theirs.
        store.setUnit(.mm)
        await pause()
        await drag(from: CGPoint(x: 900, y: 100), to: CGPoint(x: 930, y: 140))
        let mmDim = store.selectedObjectID
        check("mm: 30×40 labelled 50 mm", selectedDimension.map { DimensionStyle.label(start: $0.start, end: $0.end, unit: $0.unit) } == "50 mm")
        store.setUnit(.cm)
        await pause()
        await drag(from: CGPoint(x: 1000, y: 100), to: CGPoint(x: 1030, y: 140))
        check("cm: 30×40 labelled 5 cm", selectedDimension.map { DimensionStyle.label(start: $0.start, end: $0.end, unit: $0.unit) } == "5 cm")
        check("existing mm label unchanged after switching to cm",
              mmDim.flatMap { store.model.object($0) }.map { if case .dimension(_, _, .mm, _, _) = $0.geometry { return true } else { return false } } ?? false)
        check("rulers and status use the chosen unit", store.format(50) == "5 cm" && hr?.canvas?.store.unit == .cm)
        // Scale: existing automatic labels, rulers and status follow it; one undo step.
        store.setScale(2)
        await pause()
        check("scale 1 px = 2 mm relabels existing measure lines",
              mmDim.flatMap { store.model.object($0)?.dimensionLabel } == "100 mm" && store.selectedObject?.dimensionLabel == "10 cm",
              "\(String(describing: mmDim.flatMap { store.model.object($0)?.dimensionLabel }))")
        check("status uses the scale", store.format(50) == "10 cm")
        let steps = RulerView.tickSteps(screenPerUnit: store.zoom / store.unit.value(fromPixels: 1, mmPerPixel: store.scale))
        check("ruler steps stay round at the new scale", steps == (major: 20, minor: 10), "\(steps) at zoom \(store.zoom)")
        snapshot("06c-scale.png")
        await menu("z", 6, .command, "Undo")
        check("scale change is undoable", store.scale == 1 && mmDim.flatMap { store.model.object($0)?.dimensionLabel } == "50 mm")
        snapshot("06b-units.png")
        await menu("z", 6, .command, "Undo")
        await menu("z", 6, .command, "Undo")
        check("unit change is undoable", store.unit == .mm)
        store.setUnit(.px)
        await pause()

        // Measure lines stay editable: drag an endpoint handle and the label follows.
        await drag(from: CGPoint(x: 420, y: 400), to: CGPoint(x: 450, y: 440))
        guard let dimID = store.selectedObjectID else { return check("dimension for editing", false) }
        await key("v")
        await drag(from: CGPoint(x: 450, y: 440), to: CGPoint(x: 480, y: 480))
        check("dragging the end handle changes the measure line", selectedDimension.map { $0.start == CGPoint(x: 420, y: 400) && $0.end == CGPoint(x: 480, y: 480) } ?? false,
              "\(String(describing: selectedDimension))")
        check("…and its automatic label updates to 100 px", selectedDimension.map { DimensionStyle.label(start: $0.start, end: $0.end, unit: $0.unit) } == "100 px")
        check("…same object identity", store.selectedObjectID == dimID)
        await menu("z", 6, .command, "Undo")
        check("one undo step restores the measure line", selectedDimension.map { $0.end == CGPoint(x: 450, y: 440) } ?? false)
        await drag(from: CGPoint(x: 420, y: 400), to: CGPoint(x: 395, y: 360), mods: .shift)
        let snapped = selectedDimension
        check("Shift-dragging the start handle snaps to 45°", snapped.map {
            $0.end == CGPoint(x: 450, y: 440) && abs(($0.end.x - $0.start.x) - ($0.end.y - $0.start.y)) < 1e-6 && $0.start.x < 420
        } ?? false, "\(String(describing: snapped))")
        if let d = snapped {
            let mid = CGPoint(x: ((d.start.x + d.end.x) / 2).rounded(), y: ((d.start.y + d.end.y) / 2).rounded())
            await drag(from: mid, to: mid + CGVector(dx: 20, dy: 0))
            check("dragging the body still moves the whole measure line",
                  selectedDimension.map { $0.end == CGPoint(x: 470, y: 440) && $0.start.x == d.start.x + 20 } ?? false,
                  "\(String(describing: selectedDimension))")
        }
        await customMeasureLabels(dimID)
        await key("m")

        // The temporary guide shown while dragging is not exported; the committed dimension is.
        var midDragPNG: Data?
        await drag(from: CGPoint(x: 900, y: 200), to: CGPoint(x: 1000, y: 200)) { midDragPNG = DocumentRenderer.exportPNG(self.store.model) }
        check("temporary guide is not exported", midDragPNG.map { isWhite(pixel($0, 950, 200)) } ?? false)
        let png = DocumentRenderer.exportPNG(store.model)!
        check("committed dimension line is exported", !isWhite(pixel(png, 950, 200)), "\(pixel(png, 950, 200))")
        await key("v")
    }

    private func labelCenter(_ id: UUID) -> CGPoint? {
        guard case let .dimension(st, en, u, c, _)? = store.model.object(id)?.geometry else { return nil }
        let box = DimensionStyle.labelRect(start: st, end: en, unit: u, custom: c)
        return CGPoint(x: box.midX.rounded(), y: box.midY.rounded())
    }

    private func typeIntoLabelEditor(_ text: String) async {
        guard let field = canvas.labelEditor else { return }
        await type(text)
        if field.stringValue != text {
            note("synthetic typing produced '\(field.stringValue)'; setting field text directly")
            field.stringValue = text
        }
    }

    /// Typed custom values replace the automatic length label; the line itself is unchanged.
    private func customMeasureLabels(_ id: UUID) async {
        let geometryBefore = store.model.object(id)?.geometry
        let automatic = store.model.object(id)?.dimensionLabel
        guard let center = labelCenter(id) else { return check("measure label located", false) }
        await click(center, clicks: 2)
        check("double-clicking a measure label opens an inline field", canvas.labelEditor != nil
            && (window.firstResponder as? NSTextView)?.delegate === canvas.labelEditor)
        check("…prefilled with the current label", canvas.labelEditor?.stringValue == automatic, "\(String(describing: canvas.labelEditor?.stringValue))")
        await typeIntoLabelEditor("2.5 m")
        await key("\r", 36)
        check("Return commits the custom label", canvas.labelEditor == nil && store.model.object(id)?.dimensionLabel == "2.5 m",
              "\(String(describing: store.model.object(id)?.dimensionLabel))")
        if case let .dimension(s0, e0, _, _, _)? = geometryBefore, case let .dimension(s1, e1, _, _, _)? = store.model.object(id)?.geometry {
            check("custom label leaves the line geometry unchanged", s0 == s1 && e0 == e1)
        }
        await menu("z", 6, .command, "Undo")
        check("undo restores the automatic label", store.model.object(id)?.dimensionLabel == automatic)
        await menu("Z", 6, [.command, .shift], "Redo")
        check("redo re-applies the custom label", store.model.object(id)?.dimensionLabel == "2.5 m")

        store.selectedObjectID = id
        window.makeFirstResponder(canvas)
        await key("\r", 36)
        check("Return on a selected measure line opens the label field", canvas.labelEditor?.stringValue == "2.5 m")
        await typeIntoLabelEditor("ignored")
        await key("\u{1b}", 53)
        check("Esc cancels label editing", canvas.labelEditor == nil && store.model.object(id)?.dimensionLabel == "2.5 m")

        if case let .dimension(st, en, _, _, _)? = store.model.object(id)?.geometry {
            await drag(from: st, to: CGPoint(x: st.x - 20, y: st.y))
            check("custom label survives endpoint edits", store.model.object(id)?.dimensionLabel == "2.5 m")
            await menu("z", 6, .command, "Undo")
            _ = en
        }

        await key("m")
        if let c = labelCenter(id) { await click(c, clicks: 2) }
        check("Measure tool double-click also opens the label field", canvas.labelEditor != nil && store.measureGuide == nil)
        await key("\u{7f}", 51) // Delete the selected text
        check("label field emptied by Delete", canvas.labelEditor.map { ($0.currentEditor()?.string ?? $0.stringValue).isEmpty } ?? false)
        await key("\r", 36)
        check("clearing the value returns to the automatic length", store.model.object(id)?.dimensionLabel == automatic)
        if let c = labelCenter(id) { await click(c, clicks: 2) }
        await typeIntoLabelEditor("Wall A")
        await click(CGPoint(x: 1150, y: 20))
        check("clicking elsewhere commits the label", canvas.labelEditor == nil && store.model.object(id)?.dimensionLabel == "Wall A")
        customLabelID = id
        await key("v")
        snapshot("06c-custom-label.png")
    }

    // 3b. Raster brushes
    private func brushes() async {
        await key("b")
        check("B key selects Brush tool", store.tool == .brush)
        let colours: [(BrushKind, RGBAColor)] = [
            (.pencil, ToolbarView.swatches[3]), (.brush, ToolbarView.swatches[7]), (.pen, ToolbarView.swatches[6]),
        ]
        for (i, (kind, colour)) in colours.enumerated() {
            store.brushKind = kind
            store.style.strokeColor = colour
            store.style.lineWidth = 3
            let y = 690 + Double(i) * 35
            let before = store.model.layers.first { $0.id == store.model.activeLayerID }?.raster
            var preview = false
            await drag(from: CGPoint(x: 760, y: y), to: CGPoint(x: 1100, y: y + 10)) {
                preview = self.canvas.liveStroke != nil && self.store.model.activeLayer?.raster == before
            }
            let after = store.model.activeLayer?.raster
            check("\(kind.title): live preview while dragging", preview)
            check("\(kind.title): stroke rasterised into the active layer on release", after != nil && after != before)
            let png = DocumentRenderer.exportPNG(store.model)!
            let p = pixel(png, 930, Int(y + 5))
            let c = (Int(colour.red * 255), Int(colour.green * 255), Int(colour.blue * 255))
            check("\(kind.title): painted in the chosen colour", abs(p.r - c.0) < 70 && abs(p.g - c.1) < 70 && abs(p.b - c.2) < 70, "\(p) vs \(c)")
            await menu("z", 6, .command, "Undo")
            check("\(kind.title): one undo step per stroke", store.model.activeLayer?.raster == before)
            await menu("Z", 6, [.command, .shift], "Redo")
            check("\(kind.title): redo restores the stroke", store.model.activeLayer?.raster == after)
        }
        store.style.strokeColor = .black
        store.style.lineWidth = 2
        await key("v")
        await click(CGPoint(x: 930, y: 695))
        check("brush paint is not a selectable object", store.selectedObjectID == nil)
        snapshot("07a-brushes.png")
    }

    // 4. Layers (driven through the Layer menu; the panel buttons call the same store operations)
    private func layers() async {
        guard let original = objects("Square").first else { return check("square exists for layer tests", false) }
        let layer1 = store.model.layers[0].id
        store.style.fillColor = RGBAColor(red: 0, green: 0, blue: 1)
        await menu("N", 45, [.command, .shift], "New Layer")
        check("new layer created and active", store.model.layers.count == 2 && store.model.activeLayerID != layer1)
        check("layer panel shows the new layer", TestAnchors.frames["layer.name.Layer 2"] != nil, "\(TestAnchors.frames.keys.sorted())")
        let layer2 = store.model.activeLayerID
        await key("s")
        await drag(from: CGPoint(x: 250, y: 250), to: CGPoint(x: 290, y: 290))
        store.style.fillColor = nil
        let top = store.model.layers.first { $0.id == layer2 }?.objects.first
        check("drawing goes to the active layer", top != nil)
        await key("v")
        await click(CGPoint(x: 270, y: 270))
        check("overlap: top layer object wins", top != nil && store.selectedObjectID == top?.id)

        await menu("[", 33, .command, "Move Layer Down")
        check("layer moved down in paint order", store.model.layers.first?.id == layer2)
        await click(CGPoint(x: 270, y: 270))
        check("after reorder the other layer's object wins", store.selectedObjectID == original.id)
        await menu("]", 30, .command, "Move Layer Up")
        check("layer moved back up", store.model.layers.last?.id == layer2)
        await click(CGPoint(x: 270, y: 270))
        check("after moving back the top object wins again", store.selectedObjectID == top?.id)

        await menu("H", 4, [.command, .shift], "Hide Layer")
        check("layer hidden", store.model.layers.last?.isVisible == false)
        check("hiding clears a selection on that layer", store.selectedObjectID == nil)
        await click(CGPoint(x: 270, y: 270))
        check("hidden layer skipped by hit test", store.selectedObjectID == original.id)
        await key("s")
        let count = store.model.layers.flatMap(\.objects).count
        await drag(from: CGPoint(x: 900, y: 600), to: CGPoint(x: 950, y: 650))
        check("cannot draw on hidden active layer", store.model.layers.flatMap(\.objects).count == count)
        await key("v")
        await menu("H", 4, [.command, .shift], "Show Layer")
        check("layer shown again", store.model.layers.last?.isVisible == true)

        await menu("L", 37, [.command, .shift], "Lock Layer")
        check("layer locked", store.model.layers.last?.isLocked == true)
        await click(CGPoint(x: 270, y: 270))
        check("locked layer skipped by hit test", store.selectedObjectID == original.id)
        await menu("c", 8, .command, "Copy")
        await menu("v", 9, .command, "Paste")
        check("paste refused on locked active layer", store.model.layers.flatMap(\.objects).count == count)
        await key("s")
        await drag(from: CGPoint(x: 900, y: 600), to: CGPoint(x: 950, y: 650))
        check("cannot draw on locked active layer", store.model.layers.flatMap(\.objects).count == count)
        let raster = store.model.activeLayer?.raster
        await key("b")
        await drag(from: CGPoint(x: 900, y: 600), to: CGPoint(x: 950, y: 650))
        check("cannot paint on locked active layer", store.model.activeLayer?.raster == raster)
        await key("v")
        await menu("L", 37, [.command, .shift], "Unlock Layer")
        check("layer unlocked", store.model.layers.last?.isLocked == false)
        snapshot("07-layers.png")

        await renameLayerViaUI(layer2)

        await menu("N", 45, [.command, .shift], "New Layer")
        let layer3 = store.model.activeLayerID
        check("third layer added above the active one", store.model.layers.count == 3 && store.model.layers.last?.id == layer3)
        await menu(titled: "Delete Layer")
        check("layer deleted", store.model.layers.count == 2 && store.model.layerIndex(layer3) == nil)
        await menu("z", 6, .command, "Undo")
        check("undo restores deleted layer", store.model.layerIndex(layer3) != nil)
        await menu("Z", 6, [.command, .shift], "Redo")
        check("redo deletes it again", store.model.layerIndex(layer3) == nil)
        store.setActiveLayer(layer1)
        await pause()
    }

    private func renameLayerViaUI(_ id: UUID) async {
        guard let name = store.model.layers.first(where: { $0.id == id })?.name else { return }
        await menu(titled: "Rename Layer…")
        await pause(300)
        if TestAnchors.frames["layer.renameField"] != nil, let editor = window.firstResponder as? NSTextView {
            editor.selectAll(nil)
            await type("Shapes")
            await key("\r", 36)
            await pause(200)
            check("layer renamed by typing into the panel's name field", store.model.layers.first { $0.id == id }?.name == "Shapes",
                  "\(store.model.layers.map(\.name))")
        } else {
            check("rename field opened in the layer panel", false, "firstResponder=\(String(describing: window.firstResponder))")
            store.renameLayer(id, to: "Shapes")
        }
        window.makeFirstResponder(canvas)
        await menu("z", 6, .command, "Undo")
        check("undo rename", store.model.layers.first { $0.id == id }?.name == name)
        await menu("Z", 6, [.command, .shift], "Redo")
        check("redo rename", store.model.layers.first { $0.id == id }?.name == "Shapes")
    }

    // 5. Save / close / reopen / edit / export
    private func persistenceAndExport() async {
        let url = dir.appendingPathComponent("UITest.macpaint")
        try? FileManager.default.removeItem(at: url)
        var saveError: Error?
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            doc.save(to: url, ofType: PaintDocument.typeIdentifier, for: .saveAsOperation) { saveError = $0; c.resume() }
        }
        check("document saved", saveError == nil && FileManager.default.fileExists(atPath: url.path), "\(String(describing: saveError))")
        check("saved document is clean", !doc.isDocumentEdited)
        let saved = store.model
        let oldWindow = window
        doc.close()
        await pause(300)
        check("document window closed", oldWindow?.isVisible == false && NSDocumentController.shared.documents.isEmpty)

        var reopened: NSDocument?
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { d, _, err in
                reopened = d
                if let err { self.note("reopen error \(err)") }
                c.resume()
            }
        }
        guard let reopened = reopened as? PaintDocument else { return check("document reopened", false) }
        attach(reopened)
        await pause(500)
        check("reopened window visible", window.isVisible)
        checkFitsWithoutScrollBars("reopened window")
        check("reopened model identical (layers, IDs, geometry, styles, text, images)", store.model == saved)
        check("layer names/order/flags persisted", store.model.layers.map(\.name) == saved.layers.map(\.name))
        check("embedded image persisted", !objects("Image").isEmpty)
        check("custom measure label persisted", customLabelID.flatMap { store.model.object($0)?.dimensionLabel } == "Wall A")
        snapshot("08-reopened.png")

        await key("v")
        guard let text = objects("Text").first, let square = objects("Square").first else {
            return check("reopened document has text and square", false)
        }
        await click(CGPoint(x: text.bounds.midX, y: text.bounds.midY), clicks: 2)
        await typeIntoEditor("!", expecting: "Hello World!")
        await key("\u{1b}", 53)
        check("text editable after reopen", store.model.object(text.id)?.textString == "Hello World!")
        await drag(from: CGPoint(x: 225, y: 225), to: CGPoint(x: 245, y: 235))
        check("objects movable after reopen", origin(square.id) == CGPoint(x: 240, y: 230), "\(String(describing: origin(square.id)))")
        check("edits mark the document dirty", reopened.isDocumentEdited)
        await menu("z", 6, .command, "Undo")
        check("undo works after reopen", origin(square.id) == CGPoint(x: 220, y: 220))

        check("brush paint persisted", store.model.layers.contains { $0.raster != nil })

        // Export with a selection on screen.
        await click(CGPoint(x: 260, y: 260))
        check("selection present before export", store.selectedObjectID != nil)
        let before = store.model
        let exportURL = dir.appendingPathComponent("export.png")
        do { try reopened.exportPNG(to: exportURL) } catch { check("export", false, "\(error)") }
        let png = (try? Data(contentsOf: exportURL)) ?? Data()
        let rep = NSBitmapImageRep(data: png)
        check("PNG exported at canvas size", rep?.pixelsWide == Int(store.model.canvasWidth) && rep?.pixelsHigh == Int(store.model.canvasHeight))
        check("export does not flatten or modify the native document", store.model == before && store.model.layers.count == 2)
        if rep != nil {
            check("export contains visible layer content (blue fill)", pixel(png, 270, 270).b > 200 && pixel(png, 270, 270).r < 50, "\(pixel(png, 270, 270))")
            check("export omits selection handles", isWhite(pixel(png, 247, 247)), "\(pixel(png, 247, 247))")
            check("export draws square stroke", !isWhite(pixel(png, 220, 260)))
            check("export includes brush paint", !isWhite(pixel(png, 930, 695)), "\(pixel(png, 930, 695))")
            check("export includes dimension lines", !isWhite(pixel(png, 950, 200)))
            func cornerIsOrange(_ object: PaintObject?) -> Bool {
                guard case let .dimension(st, en, u, c, _)? = object?.geometry else { return false }
                let box = DimensionStyle.labelRect(start: st, end: en, unit: u, custom: c)
                let p = pixel(png, Int(box.maxX) - 2, Int(box.minY) + 1)
                return p.r > 200 && p.g > 90 && p.g < 170 && p.b < 60
            }
            check("manually entered measure label shows the orange marker", cornerIsOrange(customLabelID.flatMap { store.model.object($0) }))
            check("automatic measure labels have no marker",
                  !objects("Dimension").filter { obj in
                      if case .dimension(_, _, _, nil, _) = obj.geometry { return true } else { return false }
                  }.contains { cornerIsOrange($0) })
        }
        // …and with a temporary measure guide on screen.
        await key("m")
        var guidePNG: Data?
        await drag(from: CGPoint(x: 900, y: 300), to: CGPoint(x: 1000, y: 300)) {
            try? reopened.exportPNG(to: exportURL)
            guidePNG = try? Data(contentsOf: exportURL)
        }
        check("export omits the temporary measure guide", guidePNG.map { isWhite(pixel($0, 950, 300)) } ?? false)
        await key("v")
        guard let layer2 = store.model.layers.last?.id, store.model.layers.count > 1 else { return }
        store.setLayerVisible(layer2, false)
        await pause()
        let hiddenPNG = DocumentRenderer.exportPNG(store.model)!
        check("export omits hidden layers", isWhite(pixel(hiddenPNG, 270, 270)), "\(pixel(hiddenPNG, 270, 270))")
        store.setLayerVisible(layer2, true)
        snapshot("09-final.png")
    }
}

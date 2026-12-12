import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// `--ui-test <report-dir>` runs the scripted end-to-end check against a real window, then quits.
    let uiTestDirectory: URL? = {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--ui-test"), i + 1 < args.count else { return nil }
        return URL(fileURLWithPath: args[i + 1], isDirectory: true)
    }()

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.build()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
        if let dir = uiTestDirectory {
            Task { @MainActor in
                let passed = await UITestRunner(outputDirectory: dir).run()
                exit(passed ? 0 : 1)
            }
        }
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { uiTestDirectory == nil }
}

enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            holder.submenu = menu
            main.addItem(holder)
            return menu
        }
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let it = NSMenuItem(title: title, action: action, keyEquivalent: key)
            it.keyEquivalentModifierMask = mods
            return it
        }
        let name = "Mac Paint"
        _ = submenu(name, [
            item("About \(name)", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("Hide \(name)", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit \(name)", #selector(NSApplication.terminate(_:)), "q"),
        ])
        _ = submenu("File", [
            item("New", #selector(NSDocumentController.newDocument(_:)), "n"),
            item("Open…", #selector(NSDocumentController.openDocument(_:)), "o"),
            .separator(),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
            item("Save…", #selector(NSDocument.save(_:)), "s"),
            item("Save As…", #selector(NSDocument.saveAs(_:)), "S", [.command, .shift]),
            item("Revert to Saved", #selector(NSDocument.revertToSaved(_:))),
            .separator(),
            item("Export PNG…", #selector(PaintDocument.exportPNG(_:)), "E", [.command, .shift]),
        ])
        _ = submenu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "Z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Delete", #selector(NSText.delete(_:))),
        ])
        let tools = Tool.allCases.map { tool -> NSMenuItem in
            let it = item("\(tool.title)  (\(String(tool.key).uppercased()))", #selector(CanvasView.chooseTool(_:)))
            it.representedObject = tool.rawValue
            return it
        }
        _ = submenu("Tools", tools)
        typealias W = PaintWindowController
        _ = submenu("View", [
            item("Zoom In", #selector(W.zoomIn(_:)), "="),
            item("Zoom Out", #selector(W.zoomOut(_:)), "-"),
            item("Actual Size", #selector(W.actualSize(_:)), "0"),
            item("Zoom to Fit", #selector(W.zoomToFit(_:)), "9"),
        ])
        _ = submenu("Layer", [
            item("New Layer", #selector(W.newLayer(_:)), "N", [.command, .shift]),
            item("Rename Layer…", #selector(W.renameLayer(_:))),
            item("Delete Layer", #selector(W.deleteLayer(_:))),
            .separator(),
            item("Hide Layer", #selector(W.toggleLayerVisibility(_:)), "H", [.command, .shift]),
            item("Lock Layer", #selector(W.toggleLayerLock(_:)), "L", [.command, .shift]),
            .separator(),
            item("Move Layer Up", #selector(W.moveLayerUp(_:)), "]"),
            item("Move Layer Down", #selector(W.moveLayerDown(_:)), "["),
            item("Select Layer Above", #selector(W.selectLayerAbove(_:)), "]", [.command, .option]),
            item("Select Layer Below", #selector(W.selectLayerBelow(_:)), "[", [.command, .option]),
        ])
        let window = submenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
        ])
        NSApp.windowsMenu = window
        return main
    }
}

UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": false])
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()

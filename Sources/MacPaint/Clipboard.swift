import AppKit
import PaintCore

extension NSPasteboard.PasteboardType {
    static let paintObjects = NSPasteboard.PasteboardType(ClipboardPayload.pasteboardType)
}

/// Bridges the native clipboard payload and bitmap fallbacks to NSPasteboard.
enum Clipboard {
    /// Writes editable native data plus PNG/TIFF image fallbacks for other apps.
    static func write(_ objects: [PaintObject], to pasteboard: NSPasteboard = .general) {
        guard !objects.isEmpty, let native = try? ClipboardPayload(objects: objects).encoded() else { return }
        let item = NSPasteboardItem()
        item.setData(native, forType: .paintObjects)
        if let png = DocumentRenderer.pngForObjects(objects) {
            item.setData(png, forType: .png)
            if let tiff = NSBitmapImageRep(data: png)?.tiffRepresentation { item.setData(tiff, forType: .tiff) }
        }
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }

    enum Content {
        case native(ClipboardPayload)
        /// PNG data and its size in pixels.
        case image(png: Data, pixelSize: CGSize)
    }

    static func canRead(_ pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.availableType(from: [.paintObjects, .png, .tiff]) != nil || NSImage.canInit(with: pasteboard)
    }

    static func read(_ pasteboard: NSPasteboard = .general) -> Content? {
        if let data = pasteboard.data(forType: .paintObjects), let payload = try? ClipboardPayload.decode(data), !payload.objects.isEmpty {
            return .native(payload)
        }
        var rep: NSBitmapImageRep?
        if let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) {
            rep = NSBitmapImageRep(data: data)
        } else if let image = NSImage(pasteboard: pasteboard), let tiff = image.tiffRepresentation {
            rep = NSBitmapImageRep(data: tiff)
        }
        guard let rep, rep.pixelsWide > 0, rep.pixelsHigh > 0, let png = rep.representation(using: .png, properties: [:]) else { return nil }
        // Geometry is in document pixels, so a Retina screenshot keeps its full pixel size.
        return .image(png: png, pixelSize: CGSize(width: rep.pixelsWide, height: rep.pixelsHigh))
    }
}

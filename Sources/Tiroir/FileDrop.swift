import AppKit
import UniformTypeIdentifiers

@MainActor
enum FileDrop {
    static let types: [NSPasteboard.PasteboardType] = [
        .fileURL, .URL, .png, .tiff, .init(UTType.jpeg.identifier), .string
    ]

    static func canAccept(_ board: NSPasteboard, for tool: Tool) -> Bool {
        guard [.pocket, .images, .pdf].contains(tool), let offered = board.types,
              !ClipboardPrivacy.excluded(offered) else { return false }
        if offered.contains(.fileURL) {
            if tool == .pocket { return true }
            return board.pasteboardItems?.contains { item in
                guard !ClipboardPrivacy.excluded(item.types),
                      let path = item.string(forType: .fileURL), let url = URL(string: path) else { return false }
                return !url.hasDirectoryPath && url.fileTool == tool
            } == true
        }
        if tool == .pdf { return false }
        if offered.contains(where: isImage) { return true }
        return tool == .pocket && (offered.contains(.URL) || offered.contains(.string))
    }

    private static func isImage(_ type: NSPasteboard.PasteboardType) -> Bool {
        type == .png || type == .tiff || type.rawValue == UTType.jpeg.identifier
    }

    static func read(_ board: NSPasteboard, for tool: Tool, pocket: Pocket) -> [URL] {
        guard canAccept(board, for: tool), let items = board.pasteboardItems else { return [] }
        return items.compactMap { item in
            guard !ClipboardPrivacy.excluded(item.types) else { return nil }
            if let value = item.string(forType: .fileURL), let url = URL(string: value), url.isFileURL {
                if tool.isFileWorkspace && (url.hasDirectoryPath || url.fileTool != tool) { return nil }
                return url
            }
            if let type = item.types.first(where: isImage), tool != .pdf,
               let data = item.data(forType: type), let png = ClipboardImage(data: data)?.png {
                return try? pocket.makeImage(png)
            }
            if tool == .pocket, let value = item.string(forType: .URL) ?? item.string(forType: .string),
               let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
               let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
               url.host != nil, ClipboardPrivacy.allows(value) {
                return url
            }
            return nil
        }
    }
}

// Les icônes de Tiroir, de Poche et du volet acceptent le même dépôt.
class ShelfDropTarget: NSView {
    weak var shelf: PocketShelf?

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !(sender.draggingSource is PocketDragSource.DragView),
              FileDrop.canAccept(sender.draggingPasteboard, for: .pocket), let shelf else { return [] }
        shelf.enter(at: superview as? NSStatusBarButton)
        (superview as? NSButton)?.highlight(true)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        (superview as? NSButton)?.highlight(false)
        shelf?.exit()
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        (superview as? NSButton)?.highlight(false)
        shelf?.endDrag()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        (superview as? NSButton)?.highlight(false)
        guard !(sender.draggingSource is PocketDragSource.DragView) else { return false }
        return shelf?.accept(sender.draggingPasteboard) ?? false
    }
}

final class StatusDropView: ShelfDropTarget {
    override func rightMouseDown(with event: NSEvent) {
        (superview as? NSButton)?.rightMouseDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        (superview as? NSButton)?.mouseDown(with: event)
    }
}

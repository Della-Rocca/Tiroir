import AppKit
import Darwin
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class ShotPins: NSObject, NSWindowDelegate {
    private var panels: [ShotPinPanel] = []

    private let pasteboard: NSPasteboard

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(screensDidChange),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    func pin(_ png: Data) throws {
        // ImageIO accepte certaines images tronquées. Un PNG complet se termine par IEND.
        guard png.suffix(12).elementsEqual([0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130]),
              let source = CGImageSourceCreateWithData(png as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0,
              let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 4096
              ] as CFDictionary) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else {
            throw CocoaError(.featureUnsupported)
        }

        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let imageSize = (5...8).contains(orientation)
            ? NSSize(width: height, height: width)
            : NSSize(width: width, height: height)
        let available = screen.visibleFrame
        let size = ShotPinGeometry.fit(imageSize, in: NSSize(
            width: min(520, max(44, imageSize.width), available.width * 0.8),
            height: min(520, max(44, imageSize.height), available.height * 0.8)
        ))
        let offset = CGFloat(panels.count % 8) * 22
        let frame = NSRect(x: available.midX - size.width / 2 + offset,
                           y: available.midY - size.height / 2 - offset,
                           width: size.width, height: size.height)
        let panel = ShotPinPanel(frame: ShotPinGeometry.clamp(frame, to: available),
                                 imageSize: imageSize, screen: screen)
        panel.contentView = ShotPinView(png: png, pasteboard: pasteboard, image: NSImage(cgImage: preview, size: .zero))
        panel.delegate = self
        panels.append(panel)
        panel.orderFrontRegardless()
    }

    var hasVisiblePanels: Bool { panels.contains { $0.isVisible } }

    func closeAll() {
        let openPanels = panels
        panels.removeAll()
        for panel in openPanels {
            panel.delegate = nil
            panel.close()
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? ShotPinPanel else { return }
        panels.removeAll { $0 === closing }
    }

    func windowDidChangeScreen(_ notification: Notification) {
        updateLimits(for: notification)
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        updateLimits(for: notification)
    }

    @objc private func screensDidChange() {
        for panel in panels {
            if let screen = panel.screen ?? NSScreen.main { panel.updateLimits(on: screen) }
        }
    }

    private func updateLimits(for notification: Notification) {
        guard let panel = notification.object as? ShotPinPanel, let screen = panel.screen else { return }
        panel.updateLimits(on: screen)
    }
}

enum ShotPinGeometry {
    static func fit(_ size: NSSize, in limit: NSSize) -> NSSize {
        let scale = min(limit.width / size.width, limit.height / size.height)
        return NSSize(width: size.width * scale, height: size.height * scale)
    }

    static func clamp(_ frame: NSRect, to available: NSRect) -> NSRect {
        let size = fit(frame.size, in: NSSize(width: min(frame.width, available.width),
                                            height: min(frame.height, available.height)))
        return NSRect(x: min(max(frame.minX, available.minX), available.maxX - size.width),
                      y: min(max(frame.maxY - size.height, available.minY), available.maxY - size.height),
                      width: size.width, height: size.height)
    }
}

@MainActor
private final class ShotPinPanel: NSPanel {
    private let imageSize: NSSize

    init(frame: NSRect, imageSize: NSSize, screen: NSScreen) {
        self.imageSize = imageSize
        super.init(contentRect: frame, styleMask: [.borderless, .resizable, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = "Capture épinglée"
        isReleasedWhenClosed = false
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isMovableByWindowBackground = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        contentAspectRatio = imageSize
        updateLimits(on: screen)
    }

    override var canBecomeKey: Bool { true }

    func updateLimits(on screen: NSScreen) {
        let available = screen.visibleFrame
        let maximum = ShotPinGeometry.fit(imageSize, in: available.size)
        let scale = min(1, 44 / min(maximum.width, maximum.height), 160 / max(maximum.width, maximum.height))
        contentMinSize = NSSize(width: maximum.width * scale, height: maximum.height * scale)
        contentMaxSize = maximum
        let constrained = ShotPinGeometry.clamp(frame, to: available)
        if constrained != frame { setFrame(constrained, display: true) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "w" {
            close()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
private final class ShotPinView: NSView {
    private let png: Data
    private let image: NSImage
    private let closeButton = ShotPinCloseButton()
    private var hoverArea: NSTrackingArea?

    private let pasteboard: NSPasteboard

    init(png: Data, pasteboard: NSPasteboard, image: NSImage) {
        self.pasteboard = pasteboard
        self.png = png
        self.image = image
        super.init(frame: .zero)

        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Fermer")
        closeButton.bezelStyle = .circular
        closeButton.imagePosition = .imageOnly
        closeButton.target = self
        closeButton.action = #selector(closePin)
        closeButton.setAccessibilityLabel("Fermer la capture épinglée")
        closeButton.toolTip = "Fermer (⌘W)"
        closeButton.isHidden = true
        addSubview(closeButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        image.draw(in: bounds)
    }

    override func layout() {
        super.layout()
        closeButton.frame = NSRect(x: max(0, bounds.width - 32), y: max(0, bounds.height - 32),
                                   width: 26, height: 26)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { closeButton.isHidden = false }
    override func mouseExited(with event: NSEvent) { closeButton.isHidden = true }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        addItem("Copier le PNG", action: #selector(copyPNG), to: menu)
        let opacity = NSMenu()
        for percent in [100, 75, 50, 25] {
            let item = addItem("\(percent)\u{00A0}%",
                               action: #selector(setOpacity(_:)), to: opacity)
            item.tag = percent
            item.state = window?.alphaValue == CGFloat(percent) / 100 ? .on : .off
        }
        menu.addItem(withTitle: "Opacité", action: nil, keyEquivalent: "").submenu = opacity
        menu.addItem(.separator())
        addItem("Fermer", action: #selector(closePin), to: menu)
        return menu
    }

    @discardableResult
    private func addItem(_ title: String, action: Selector, to menu: NSMenu) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func copyPNG() {
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
    }

    @objc private func setOpacity(_ item: NSMenuItem) {
        window?.alphaValue = CGFloat(item.tag) / 100
    }

    @objc private func closePin() { window?.close() }
}

private final class ShotPinCloseButton: NSButton {
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
struct ShotDragHandle: NSViewRepresentable {
    private let png: () -> Data?

    init(png: @escaping () -> Data?) {
        self.png = png
    }

    func makeNSView(context: Context) -> NSView { ShotDragView(png: png) }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? ShotDragView)?.png = png
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        NSSize(width: 42, height: 28)
    }
}

@MainActor
private final class ShotDragView: NSView, NSDraggingSource {
    var png: () -> Data?
    private var mouseDownPoint: NSPoint?
    private let icon = NSImage(systemSymbolName: "doc", accessibilityDescription: nil)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(textStyle: .body)
            .applying(.init(paletteColors: [.labelColor])))

    init(png: @escaping () -> Data?) {
        self.png = png
        super.init(frame: NSRect(x: 0, y: 0, width: 42, height: 28))
        toolTip = "Glisser la capture en PNG"
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(toolTip)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        if let icon {
            let rect = NSRect(x: bounds.midX - icon.size.width / 2, y: bounds.midY - icon.size.height / 2,
                              width: icon.size.width, height: icon.size.height)
            icon.draw(in: rect)
        }
        NSColor.tertiaryLabelColor.setFill()
        for x in [-15.0, -12.0, 12.0, 15.0] {
            for y in [-3.0, 0.0, 3.0] {
                NSBezierPath(ovalIn: NSRect(x: bounds.midX + x - 0.75, y: bounds.midY + y - 0.75,
                                           width: 1.5, height: 1.5)).fill()
            }
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) { mouseDownPoint = event.locationInWindow }
    override func mouseUp(with event: NSEvent) { mouseDownPoint = nil }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let current = event.locationInWindow
        guard hypot(current.x - start.x, current.y - start.y) >= 4 else { return }
        mouseDownPoint = nil
        guard let data = png(), !data.isEmpty else { return }

        let item = NSDraggingItem(pasteboardWriter: ShotPNGDragProvider(png: data))
        let center = convert(current, from: nil)
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 176
           ] as CFDictionary) {
            let bitmap = NSImage(cgImage: image, size: .zero)
            let size = ShotPinGeometry.fit(bitmap.size, in: NSSize(width: 88, height: 88))
            let rect = NSRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                              width: size.width, height: size.height)
            item.setDraggingFrame(rect, contents: bitmap)
        } else {
            item.setDraggingFrame(bounds, contents: icon)
        }
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}

final class ShotPNGDragProvider: NSFilePromiseProvider {
    private let promise: ShotPNGPromise

    init(png: Data) {
        promise = ShotPNGPromise(png: png)
        super.init()
        fileType = UTType.png.identifier
        delegate = promise
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + [.png]
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == .png ? promise.png : super.pasteboardPropertyList(forType: type)
    }

    override func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        type == .png ? [] : super.writingOptions(forType: type, pasteboard: pasteboard)
    }
}

private final class ShotPNGPromise: NSObject, NSFilePromiseProviderDelegate {
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return queue
    }()

    let png: Data
    private let filename: String

    init(png: Data) {
        self.png = png
        let timestamp = Date.now.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
            .replacingOccurrences(of: ":", with: "-")
        filename = "Capture \(timestamp).png"
    }

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { Self.queue }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        filename
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &coordinationError) { destination in
            do {
                try writeExclusively(to: destination)
            } catch {
                writeError = error
            }
        }
        completionHandler(coordinationError ?? writeError)
    }

    private func writeExclusively(to url: URL) throws {
        let descriptor = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL, 0o666)
        }
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try file.write(contentsOf: png)
            try file.close()
        } catch {
            try? file.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}

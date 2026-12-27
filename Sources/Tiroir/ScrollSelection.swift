import SwiftUI

struct ScrollRegion {
    let displayID: CGDirectDisplayID
    let screenFrame: CGRect
    let visibleFrame: CGRect
    let rect: CGRect

    // AppKit part du bas de l’écran principal. ScreenCaptureKit part du haut de l’écran choisi.
    var sourceRect: CGRect {
        CGRect(x: rect.minX - screenFrame.minX, y: screenFrame.maxY - rect.maxY,
               width: rect.width, height: rect.height)
    }

    func controlsOrigin(size: CGSize) -> CGPoint {
        let bounds = visibleFrame.insetBy(dx: 8, dy: 8)
        let x = min(max(rect.midX - size.width / 2, bounds.minX), bounds.maxX - size.width)
        let below = rect.minY - size.height - 8
        let above = rect.maxY + 8
        if below >= bounds.minY { return CGPoint(x: x, y: below) }
        if above + size.height <= bounds.maxY { return CGPoint(x: x, y: above) }
        return CGPoint(x: x, y: bounds.maxY - size.height)
    }
}

@MainActor
final class ScrollSelection {
    private var panels: [NSPanel] = []
    private var completion: CheckedContinuation<ScrollRegion?, Never>?

    func select() async -> ScrollRegion? {
        await withCheckedContinuation { continuation in
            completion = continuation
            for screen in NSScreen.screens {
                guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { continue }
                let frame = screen.frame
                let visible = screen.visibleFrame
                let window = SelectionPanel(contentRect: frame, styleMask: .borderless, backing: .buffered,
                                            defer: false, screen: screen)
                window.setFrame(frame, display: false)
                window.level = .screenSaver
                window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                window.backgroundColor = .clear
                window.isOpaque = false
                window.hasShadow = false
                window.hidesOnDeactivate = false
                window.isReleasedWhenClosed = false
                window.title = "Sélection de la zone à faire défiler"
                let view = SelectionView(frame: CGRect(origin: .zero, size: frame.size))
                view.onSelect = { [weak self] local in
                    self?.finish(local.map {
                        ScrollRegion(displayID: id, screenFrame: frame, visibleFrame: visible,
                                     rect: $0.offsetBy(dx: frame.minX, dy: frame.minY))
                    })
                }
                window.contentView = view
                window.makeFirstResponder(view)
                window.orderFrontRegardless()
                panels.append(window)
            }
            guard !panels.isEmpty else { finish(nil); return }
            NSApp.activate(ignoringOtherApps: true)
            (panels.first { $0.frame.contains(NSEvent.mouseLocation) } ?? panels.first)?.makeKey()
        }
    }

    func finish(_ selection: ScrollRegion?) {
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        completion?.resume(returning: selection)
        completion = nil
    }
}

private final class SelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class SelectionView: NSView {
    var onSelect: ((CGRect?) -> Void)?
    private var start: CGPoint?
    private var selection = CGRect.zero
    private let instructions = SelectionInstructions(rootView: SelectionHint(tooSmall: false))

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil && instructions.superview == nil {
            addSubview(instructions)
            showHint(tooSmall: false)
        }
    }

    private func showHint(tooSmall: Bool) {
        instructions.rootView = SelectionHint(tooSmall: tooSmall)
        let size = instructions.fittingSize
        instructions.frame = NSRect(x: bounds.midX - size.width / 2, y: bounds.maxY - size.height - 54,
                                    width: size.width, height: size.height)
        instructions.isHidden = false
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func cancelOperation(_ sender: Any?) { onSelect?(nil) }
    override func rightMouseDown(with event: NSEvent) { onSelect?(nil) }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onSelect?(nil) } else { super.keyDown(with: event) }
    }

    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
        instructions.isHidden = true
        selection = .zero
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let point = convert(event.locationInWindow, from: nil)
        selection = CGRect(x: start.x, y: start.y, width: point.x - start.x, height: point.y - start.y)
            .standardized.integral.intersection(bounds)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        mouseDragged(with: event)
        start = nil
        guard selection.width >= 64, selection.height >= 100 else {
            showHint(tooSmall: true)
            selection = .zero
            return
        }
        onSelect?(selection)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill()
        bounds.fill()
        if !selection.isEmpty {
            selection.fill(using: .clear)
            NSColor.white.setStroke()
            NSBezierPath(rect: selection).stroke()
        }
    }
}

private struct SelectionHint: View {
    let tooSmall: Bool

    var body: some View {
        Text(tooSmall ? "Tracez une zone de 64 × 100 points minimum."
             : "Cadrez la zone qui défile, sans les barres fixes. Échap pour annuler.")
            .font(.callout.weight(.medium))
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .captureOverlay()
    }
}

private final class SelectionInstructions: NSHostingView<SelectionHint> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

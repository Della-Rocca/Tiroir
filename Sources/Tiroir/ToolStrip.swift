import AppKit

@MainActor
final class ToolStrip: NSObject {
    private static let inset: CGFloat = 6
    private static let cellSize: CGFloat = 32
    private static let height: CGFloat = cellSize + inset * 2

    private weak var button: NSStatusBarButton?
    private let preferences: MenuPreferences
    // Quand le pointeur est fourni par l’appelant, ses événements remplacent ceux du Mac.
    private let pointer: (() -> NSPoint)?
    private var location: NSPoint { pointer?() ?? NSEvent.mouseLocation }
    private var canReveal: Bool { (pointer != nil || NSEvent.pressedMouseButtons == 0) && canShow() }
    private let canShow: () -> Bool
    private let open: (Tool) -> Void
    private var buttonTracking: NSTrackingArea?
    private var panel: ToolStripPanel?
    private(set) var reveal: Task<Void, Never>?
    private var conceal: Task<Void, Never>?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var movementMonitor: Any?

    var isVisible: Bool { panel?.isVisible == true }

    init(button: NSStatusBarButton, preferences: MenuPreferences,
         pointer: (() -> NSPoint)? = nil,
         canShow: @escaping () -> Bool, open: @escaping (Tool) -> Void) {
        self.button = button
        self.preferences = preferences
        self.pointer = pointer
        self.canShow = canShow
        self.open = open
        super.init()
        let tracking = makeTrackingArea()
        button.addTrackingArea(tracking)
        buttonTracking = tracking
        // Sous Tahoe, le centre de contrôle peut recevoir les mouvements à la place du bouton.
        if #available(macOS 26, *), pointer == nil {
            movementMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
                guard let self else { return }
                let point = self.location
                if self.button?.window?.frame.contains(point) == true {
                    self.enter()
                } else if self.reveal != nil || self.isVisible {
                    self.leave()
                }
            }
        }
    }

    deinit {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let movementMonitor { NSEvent.removeMonitor(movementMonitor) }
        MainActor.assumeIsolated {
            if let buttonTracking { button?.removeTrackingArea(buttonTracking) }
            panel?.orderOut(nil)
        }
    }

    func dismiss() {
        reveal?.cancel()
        reveal = nil
        conceal?.cancel()
        conceal = nil
        panel?.orderOut(nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didMoveNotification, object: nil)
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
    }

    @objc func mouseEntered(with event: NSEvent) {
        enter()
    }

    private func enter() {
        conceal?.cancel()
        conceal = nil
        guard !isVisible, reveal == nil, canReveal else { return }
        reveal = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(260)) } catch { return }
            self?.reveal = nil
            self?.show()
        }
    }

    @objc func mouseExited(with event: NSEvent) {
        leave()
    }

    private func leave() {
        reveal?.cancel()
        reveal = nil
        guard isVisible, conceal == nil else { return }
        // Laisse le temps de passer de l’icône à la sous-barre.
        conceal = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            guard let self else { return }
            self.conceal = nil
            let point = self.location
            guard self.anchorRect?.contains(point) != true,
                  self.panel?.frame.contains(point) != true else { return }
            self.dismiss()
        }
    }

    private var anchorRect: NSRect? {
        guard let button, MenuBar.onScreen(button), let window = button.window else { return nil }
        return window.frame
    }

    static func frame(for anchor: NSRect, in bounds: NSRect, toolCount: Int) -> NSRect {
        let margin: CGFloat = 8
        let width = min(inset * 2 + cellSize * CGFloat(toolCount), bounds.width - margin * 2)
        let x = min(max((anchor.midX - width / 2).rounded(), bounds.minX + margin),
                    bounds.maxX - margin - width)
        let y = max(bounds.minY, min(anchor.minY, bounds.maxY) - 4 - height)
        return NSRect(x: x, y: y, width: width, height: height)
    }

    private func show() {
        let point = location
        guard canReveal,
              let anchor = anchorRect, anchor.contains(point),
              let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) else { return }
        let tools = preferences.groups.flatMap(\.tools)
        guard !tools.isEmpty else { return }

        let frame = Self.frame(for: anchor, in: screen.visibleFrame, toolCount: tools.count)
        let panel = panel ?? ToolStripPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                            backing: .buffered, defer: false)
        panel.title = "Mini-apps de Tiroir"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.canHide = false
        panel.hidesOnDeactivate = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let content = NSVisualEffectView(frame: NSRect(origin: .zero, size: frame.size))
        content.material = .popover
        content.blendingMode = .behindWindow
        content.state = .active
        content.wantsLayer = true
        content.layer?.cornerRadius = 11
        content.layer?.masksToBounds = true
        content.addTrackingArea(makeTrackingArea(duringDrag: true))
        let cellWidth = (frame.width - Self.inset * 2) / CGFloat(tools.count)
        for (index, tool) in tools.enumerated() {
            let item = ToolStripButton(tool: tool)
            item.frame = NSRect(x: Self.inset + CGFloat(index) * cellWidth, y: Self.inset,
                                width: cellWidth, height: Self.cellSize)
            item.target = self
            item.action = #selector(selectTool(_:))
            content.addSubview(item)
        }

        panel.contentView = content
        panel.setFrame(frame, display: false)
        self.panel = panel
        panel.orderFrontRegardless()
        NotificationCenter.default.addObserver(self, selector: #selector(anchorMoved),
                                               name: NSWindow.didMoveNotification, object: button?.window)
        if pointer == nil { monitorClicks() }
    }

    @objc private func anchorMoved() { dismiss() }

    private func makeTrackingArea(duringDrag: Bool = false) -> NSTrackingArea {
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]
        if duringDrag { options.insert(.enabledDuringMouseDrag) }
        return NSTrackingArea(rect: .zero, options: options, owner: self, userInfo: nil)
    }

    private func monitorClicks() {
        let mouseDown: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mouseDown) { [weak self] event in
            if let panel = self?.panel, event.window === panel, event.type == .leftMouseDown,
               panel.contentView?.hitTest(event.locationInWindow) is ToolStripButton {
                return event
            }
            self?.dismiss()
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseDown) { [weak self] _ in
            self?.dismiss()
        }
    }

    @objc private func selectTool(_ button: ToolStripButton) {
        dismiss()
        guard canShow() else { return }
        open(button.tool)
    }
}

private final class ToolStripPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class ToolStripButton: NSButton {
    let tool: Tool

    init(tool: Tool) {
        self.tool = tool
        super.init(frame: .zero)
        let symbol = NSImage(systemSymbolName: tool.icon, accessibilityDescription: nil)
        image = symbol?.withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
        imagePosition = .imageOnly
        isBordered = false
        setButtonType(.momentaryPushIn)
        toolTip = tool.menuTitle
        setAccessibilityLabel(tool.menuTitle)
        wantsLayer = true
        layer?.cornerRadius = 6
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseEntered(with event: NSEvent) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.10).cgColor
        }
    }

    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = nil
    }
}

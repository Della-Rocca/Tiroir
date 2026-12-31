import AppKit
import SwiftUI

@MainActor
final class MenuIconStrip: NSObject {
    private var panel: NSPanel?
    private var localMonitor: Any?
    private var globalMonitor: Any?

    var isVisible: Bool { panel?.isVisible == true }

    private var movementMonitor: Any?
    private var tracking: NSTrackingArea?
    private weak var button: NSStatusBarButton?
    private var openStrip: (() -> Void)?
    private(set) var reveal: Task<Void, Never>?
    private(set) var conceal: Task<Void, Never>?
    private var overButton = false
    private(set) var fromHover = false

    func track(_ button: NSStatusBarButton, open: @escaping () -> Void) {
        stopTracking()
        self.button = button
        openStrip = open
        let area = trackingArea()
        button.addTrackingArea(area)
        tracking = area
        // Le Centre de contrôle peut recevoir les mouvements à la place du bouton.
        movementMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            self?.moved()
        }
    }

    private func trackingArea() -> NSTrackingArea {
        NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                       owner: self, userInfo: nil)
    }

    @objc func mouseEntered(with event: NSEvent) { moved() }
    @objc func mouseExited(with event: NSEvent) { moved() }

    private func moved() {
        guard let window = button?.window, let openStrip else { return }
        updateHover(at: NSEvent.mouseLocation, anchor: window.frame, open: openStrip)
    }

    func stopTracking() {
        dismiss()
        if let movementMonitor { NSEvent.removeMonitor(movementMonitor) }
        movementMonitor = nil
        if let tracking { button?.removeTrackingArea(tracking) }
        tracking = nil
        openStrip = nil
        button = nil
        overButton = false
    }

    deinit {
        if let movementMonitor { NSEvent.removeMonitor(movementMonitor) }
        MainActor.assumeIsolated {
            if let tracking { button?.removeTrackingArea(tracking) }
            dismiss()
        }
    }

    func updateHover(at point: NSPoint, anchor: NSRect, open: @escaping () -> Void) {
        let entered = !overButton && anchor.contains(point)
        overButton = anchor.contains(point)
        if !overButton {
            reveal?.cancel()
            reveal = nil
        }
        if overButton || panel?.frame.contains(point) == true {
            conceal?.cancel()
            conceal = nil
            if entered && !isVisible && NSEvent.pressedMouseButtons == 0 {
                reveal = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                    guard let self, self.overButton, NSEvent.pressedMouseButtons == 0 else { return }
                    self.reveal = nil
                    open()
                }
            }
        } else if fromHover && conceal == nil {
            conceal = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
                self?.dismiss()
            }
        }
    }

    func dismiss() {
        reveal?.cancel()
        reveal = nil
        conceal?.cancel()
        conceal = nil
        fromHover = false
        panel?.orderOut(nil)
        panel = nil
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
    }

    static func frame(count: Int, anchor: CGRect, screen: CGRect) -> CGRect {
        let width = min(count == 0 ? 116 : CGFloat(count) * 32 + 8, screen.width - 16)
        let x = max(screen.minX + 8, min((anchor.midX - width / 2).rounded(), screen.maxX - width - 8))
        return CGRect(x: x, y: min(anchor.minY, screen.maxY) - 38, width: width, height: 34)
    }

    func show(_ icons: [MenuIcon], at anchor: NSStatusBarButton,
              hover: Bool, select: @escaping (MenuIcon, Bool) -> Void) {
        dismiss()
        guard let window = anchor.window, let screen = window.screen else { return }
        if hover && (!overButton || icons.isEmpty) { return }
        fromHover = hover
        let frame = Self.frame(count: icons.count, anchor: window.frame, screen: screen.visibleFrame)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.title = "Mini-barre des menus"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.canHide = false
        panel.hidesOnDeactivate = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let view = MenuIconStripView(icons: icons, select: { [weak self] icon in
            let shift = NSEvent.modifierFlags.contains(.shift)
            self?.dismiss()
            select(icon, shift)
        })
        panel.contentView = NSHostingView(rootView: view.frame(width: frame.width, height: frame.height))
        panel.contentView?.addTrackingArea(trackingArea())
        self.panel = panel
        panel.orderFrontRegardless()
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [clicks, .keyDown]) { [weak self, weak window] event in
            if event.type == .keyDown {
                if event.keyCode == 53 { self?.dismiss(); return nil }
            } else if event.window !== self?.panel, event.window !== window {
                self?.dismiss()
            }
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self, weak window] _ in
            if window?.frame.contains(NSEvent.mouseLocation) != true { self?.dismiss() }
        }
    }
}

struct MenuIconStripView: View {
    let icons: [MenuIcon]
    let select: (MenuIcon) -> Void
    @State private var hover: CGWindowID?

    var body: some View {
        Group {
            if icons.isEmpty {
                Text("Aucune icône").font(.callout).foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(icons) { icon in
                            Button { select(icon) } label: {
                                Image(nsImage: icon.image)
                                    .resizable().scaledToFit()
                                    .frame(width: icon.image.isTemplate ? 18 : 30,
                                           height: icon.image.isTemplate ? 16 : 26)
                                    .frame(width: 30, height: 26)
                                    .background(.primary.opacity(hover == icon.id ? 0.12 : 0),
                                                in: RoundedRectangle(cornerRadius: 7))
                                    .frame(width: 32, height: 34)
                                    .contentShape(Rectangle())
                            }
                            .help(icon.title)
                            .accessibilityLabel(icon.title)
                            .onHover { hover = $0 ? icon.id : nil }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(.primary.opacity(0.1), lineWidth: 0.5)
            .allowsHitTesting(false))
    }
}

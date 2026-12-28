import AppKit
import SwiftUI

@MainActor
final class MenuIconStrip {
    private var panel: NSPanel?
    private var localMonitor: Any?
    private var globalMonitor: Any?

    var isVisible: Bool { panel?.isVisible == true }

    func dismiss() {
        panel?.orderOut(nil)
        panel = nil
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
    }

    func show(_ icons: [MenuIcon], at anchor: NSStatusBarButton,
              manage: @escaping () -> Void, select: @escaping (MenuIcon, Bool) -> Void) {
        dismiss()
        guard let window = anchor.window, let screen = window.screen else { return }
        let width = min(max(CGFloat(icons.count) * 38 + 48, icons.isEmpty ? 210 : 0), screen.visibleFrame.width - 16)
        var frame = ToolStrip.frame(for: window.frame, in: screen.visibleFrame, toolCount: 1)
        frame.origin.x = max(screen.visibleFrame.minX + 8,
                             min((window.frame.midX - width / 2).rounded(), screen.visibleFrame.maxX - width - 8))
        frame.size.width = width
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
        let view = MenuIconStripView(icons: icons, manage: { [weak self] in
            self?.dismiss()
            manage()
        }, select: { [weak self] icon in
            let shift = NSEvent.modifierFlags.contains(.shift)
            self?.dismiss()
            select(icon, shift)
        })
        panel.contentView = NSHostingView(rootView: view.frame(width: width, height: frame.height))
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
    let manage: () -> Void
    let select: (MenuIcon) -> Void
    @State private var hover: CGWindowID?

    var body: some View {
        HStack(spacing: 4) {
            if icons.isEmpty {
                Button("Choisir les icônes…", action: manage)
                    .frame(maxWidth: .infinity)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 2) {
                        ForEach(icons) { icon in
                            Button { select(icon) } label: {
                                MenuIconImage(icon: icon)
                                    .background(.white.opacity(hover == icon.id ? 0.22 : 0),
                                                in: RoundedRectangle(cornerRadius: 6))
                            }
                            .help(icon.title)
                            .accessibilityLabel(icon.title)
                            .onHover { hover = $0 ? icon.id : nil }
                        }
                    }
                }
                .scrollIndicators(.hidden)
                Button("Organiser les icônes", systemImage: "slider.horizontal.3", action: manage)
                    .labelStyle(.iconOnly)
                    .frame(width: 28, height: 32)
                    .help("Organiser les icônes")
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(6)
        .background(Color(white: 0.38), in: RoundedRectangle(cornerRadius: 11))
    }
}

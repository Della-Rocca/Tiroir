import AppKit
import Testing
@testable import Tiroir

@MainActor
struct ToolStripTests {
    @Test func centersUnderStatusButtonOnSecondaryScreen() {
        let bounds = NSRect(x: -1440, y: 120, width: 1440, height: 900)
        let anchor = NSRect(x: -450, y: 1020, width: 22, height: 24)
        let frame = ToolStrip.frame(for: anchor, in: bounds, toolCount: 10)

        #expect(frame.midX == anchor.midX)
        #expect(frame.maxY == anchor.minY - 4)
        #expect(bounds.contains(frame))
    }

    @Test func fitsNearEitherEdgeAndOnNarrowDisplays() {
        let bounds = NSRect(x: 1920, y: -200, width: 240, height: 800)
        for anchorX in [bounds.minX, bounds.maxX - 20] {
            let anchor = NSRect(x: anchorX, y: bounds.maxY, width: 20, height: 24)
            let frame = ToolStrip.frame(for: anchor, in: bounds, toolCount: 10)
            #expect(frame.minX == bounds.minX + 8)
            #expect(frame.maxX == bounds.maxX - 8)
            #expect(bounds.contains(frame))
        }
    }

    @Test func matchesMenuBarAlongTopOfTheVisibleFrame() {
        let bounds = NSRect(x: 0, y: 60, width: 1700, height: 800)
        let left = NSRect(x: 0, y: 870, width: 20, height: 24)
        let right = NSRect(x: 1680, y: 870, width: 20, height: 24)
        let leftFrame = ToolStrip.frame(for: left, in: bounds, toolCount: 10)
        let rightFrame = ToolStrip.frame(for: right, in: bounds, toolCount: 10)

        #expect(leftFrame.minX == bounds.minX + 8)
        #expect(rightFrame.maxX == bounds.maxX - 8)
        #expect(leftFrame.maxY == bounds.maxY - 4)
        #expect(rightFrame.size == leftFrame.size)
    }

    @Test func observesTheStatusButtonAndRemovesTrackingWhenReleased() throws {
        _ = NSApplication.shared
        let suite = "TiroirTests.ToolStrip.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        defer { NSStatusBar.system.removeStatusItem(statusItem) }
        let button = try #require(statusItem.button)
        let existingAction = button.action
        let trackingCount = button.trackingAreas.count

        var strip: ToolStrip? = ToolStrip(button: button, preferences: MenuPreferences(defaults: defaults),
                                          canShow: { false }, open: { _ in Issue.record("Ouverture inattendue") })
        #expect(strip?.isVisible == false)
        #expect(button.action == existingAction)
        #expect(button.trackingAreas.count == trackingCount + 1)

        strip?.dismiss()
        strip?.dismiss()
        #expect(strip?.isVisible == false)
        strip = nil
        #expect(button.trackingAreas.count == trackingCount)
    }
}

extension ToolStripTests {
    @Test func hoverFollowsFavoritesAndDismissesOnSelectionOrAnchorMove() async throws {
        let suite = "TiroirTests.Hover.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = MenuPreferences(defaults: defaults)
        preferences.favorites = [.pdf]
        _ = NSApplication.shared
        // Les autres tests ajoutent des icônes et déplacent celles de la barre système.
        let screen = try #require(NSScreen.main)
        let frame = NSRect(x: screen.frame.midX, y: screen.visibleFrame.maxY - 24, width: 24, height: 24)
        let window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        let button = NSStatusBarButton(frame: NSRect(origin: .zero, size: frame.size))
        window.contentView = button
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try #require(MenuBar.onScreen(button))
        let event = try #require(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, trackingNumber: 0, userData: nil))
        var selected: Tool?
        let strip = ToolStrip(button: button, preferences: preferences, pointer: {
            NSPoint(x: window.frame.midX, y: window.frame.midY)
        }, canShow: { true }, open: { selected = $0 })
        defer { strip.dismiss() }
        func hover() async throws {
            strip.mouseEntered(with: event)
            let pending = try #require(strip.reveal)
            await pending.value
            try #require(strip.isVisible)
        }

        strip.mouseEntered(with: event)
        let cancelled = try #require(strip.reveal)
        strip.mouseExited(with: event)
        await cancelled.value
        #expect(cancelled.isCancelled)
        #expect(!strip.isVisible)
        try await hover()
        let panel = try #require(NSApp.windows.first { $0.isVisible && $0.title == "Mini-apps de Tiroir" })
        #expect(!panel.canBecomeKey)
        let buttons = try #require(panel.contentView).subviews.compactMap { $0 as? NSButton }
        #expect(buttons.compactMap(\.toolTip) == preferences.groups.flatMap(\.tools).map(\.menuTitle))
        let first = try #require(buttons.first)
        first.performClick(nil)
        #expect(selected == .pdf)
        #expect(!strip.isVisible)
        try await hover()
        NotificationCenter.default.post(name: NSWindow.didMoveNotification, object: window)
        #expect(!strip.isVisible)
    }
}

import AppKit
import Testing
@testable import Tiroir

@MainActor
struct MenuIconStripTests {
    @Test func compactFrameFitsSecondaryScreen() {
        let screen = CGRect(x: -1440, y: 120, width: 1440, height: 900)
        let anchor = CGRect(x: -25, y: 1020, width: 24, height: 24)
        let one = MenuIconStrip.frame(count: 1, anchor: anchor, screen: screen)
        #expect(one.size == CGSize(width: 40, height: 34))
        #expect(one.maxY == anchor.minY - 4)
        #expect(one.maxX == screen.maxX - 8)
        let many = MenuIconStrip.frame(count: 60, anchor: anchor, screen: screen)
        #expect(many.width == screen.width - 16)
        #expect(screen.contains(many))
    }

    @Test func hoverAcrossGapAndExit() async throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.main)
        let anchor = CGRect(x: screen.frame.midX, y: screen.visibleFrame.maxY - 24, width: 24, height: 24)
        let window = NSPanel(contentRect: anchor, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        let button = NSStatusBarButton(frame: CGRect(origin: .zero, size: anchor.size))
        window.contentView = button
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let strip = MenuIconStrip()
        defer { strip.stopTracking() }
        let icon = MenuIcon(id: 1, key: "test", frame: .zero, title: "Test", image: NSImage(size: anchor.size),
                            hiddenWhenCollapsed: true, movable: true)
        func move(_ y: CGFloat) {
            strip.updateHover(at: CGPoint(x: anchor.midX, y: y), anchor: anchor) {
                strip.show([icon], at: button, hover: true) { _, _ in }
            }
        }
        move(anchor.midY)
        let cancelled = try #require(strip.reveal)
        move(anchor.minY - 50)
        await cancelled.value
        #expect(!strip.isVisible)
        move(anchor.midY)
        let reveal = try #require(strip.reveal)
        await reveal.value
        try #require(strip.isVisible)
        move(anchor.minY - 2)
        let crossing = try #require(strip.conceal)
        move(anchor.minY - 18)
        await crossing.value
        #expect(strip.isVisible)
        move(anchor.minY - 50)
        let exit = try #require(strip.conceal)
        await exit.value
        #expect(!strip.isVisible)
    }
}

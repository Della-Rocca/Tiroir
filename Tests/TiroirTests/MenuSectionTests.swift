import AppKit
import Testing
@testable import Tiroir

@MainActor
struct MenuSectionTests {
    private let screen = CGRect(x: -1440, y: -180, width: 1440, height: 900)

    private func item(_ x: CGFloat) -> CGRect {
        CGRect(x: x, y: screen.minY, width: 32, height: 24)
    }

    @Test func groupsOnlyStatusItemsOnTheDividersScreen() {
        let layout = MenuBarLayout(screen: screen, divider: item(-300), chevron: item(-268), main: item(-236))
        #expect(layout.canCollapse)
        #expect(layout.isIcon(item(-340)))
        #expect(layout.isIcon(item(-200)))
        #expect(!layout.isIcon(layout.divider))
        #expect(!layout.isIcon(layout.chevron))
        #expect(!layout.isIcon(layout.main))
        #expect(!layout.isIcon(item(30)))
        #expect(!layout.isIcon(item(-200).offsetBy(dx: 0, dy: 28)))
        #expect(!layout.isIcon(screen))
    }

    @Test func cannotHideTheChevronOrTiroirItself() {
        let beforeChevron = MenuBarLayout(screen: screen, divider: item(-200), chevron: item(-240), main: item(-160))
        let beforeMain = MenuBarLayout(screen: screen, divider: item(-200), chevron: item(-160), main: item(-240))
        #expect(!beforeChevron.canCollapse)
        #expect(!beforeMain.canCollapse)
    }

    @Test func activationIsOptionalAndIndependentOfPinnedTools() throws {
        _ = NSApplication.shared
        let suite = "TiroirTests.MenuSection.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = MenuPreferences(defaults: defaults)
        preferences.icons = [.pocket, .notes]
        let section = MenuSection(defaults: defaults)
        defer { section.uninstall() }
        section.install(main: nil) {}
        #expect(section.state == .disabled)
        section.toggle()
        #expect(section.state == .disabled)
        section.setEnabled(true)
        #expect(section.state == .expanded)
        section.toggle()
        #expect(section.state == .expanded)
        #expect(section.notice != nil)
        section.uninstall()
        section.install(main: nil) {}
        #expect(section.state == .expanded)
        section.setEnabled(false)
        section.install(main: nil) {}
        #expect(section.state == .disabled)
        #expect(MenuPreferences(defaults: defaults).icons == [.notes, .pocket])
    }

    @Test func movementKeepsCommandHeldAndReleasesTheMouseOnBothSides() throws {
        for x in [-360.0, -180.0] {
            let start = CGPoint(x: x, y: -168)
            let end = CGPoint(x: -284, y: -168)
            let events = MenuIcon.commandDrag(from: start, to: end)
            #expect(events.first?.type == .leftMouseDown)
            #expect(events.first?.location == start)
            #expect(events.last?.type == .leftMouseUp)
            #expect(events.last?.location == end)
            #expect(events.allSatisfy { $0.flags == .maskCommand && $0.location.y == start.y })
            let steps = events.dropFirst().dropLast()
            #expect(!steps.isEmpty)
            #expect(steps.allSatisfy { $0.type == .leftMouseDragged })
            let distance = steps.map { $0.getIntegerValueField(.mouseEventDeltaX) }.reduce(0, +)
            #expect(distance == Int64(end.x - start.x))
            #expect(Set(events.map { $0.getIntegerValueField(.mouseEventNumber) }).count == 1)
        }
    }
}

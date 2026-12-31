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

extension MenuSectionTests {
    @Test func genericIconsDoNotInheritTheHiddenStateOfAnotherWindow() {
        let owner = "com.apple.controlcenter"
        let first = MenuIcon.identity(owner: owner, name: "Item-0", id: 15, duplicate: true)
        let second = MenuIcon.identity(owner: owner, name: "Item-0", id: 16, duplicate: false)
        #expect(first != second)
        #expect(second == MenuIcon.identity(owner: owner, name: "Item-0", id: 16, duplicate: true))
        #expect(MenuIcon.identity(owner: owner, name: "WiFi", id: 17, duplicate: false)
                == MenuIcon.identity(owner: owner, name: "WiFi", id: 25, duplicate: false))
    }

    @Test func threeGroupsRespectTheRealSideOfTheChevron() {
        let layout = MenuBarLayout(screen: screen, divider: item(-300), chevron: item(-268), main: item(-236))
        func icon(_ hidden: Bool) -> MenuIcon {
            MenuIcon(id: 1, key: "external", frame: item(hidden ? -360 : -180), title: "Test",
                     image: NSImage(size: .init(width: 32, height: 24)), hiddenWhenCollapsed: hidden, movable: true)
        }
        #expect(icon(false).group(hiddenKeys: []) == .visible)
        #expect(icon(false).group(hiddenKeys: ["external"]) == .visible)
        #expect(icon(true).group(hiddenKeys: []) == .mini)
        #expect(icon(true).group(hiddenKeys: ["external"]) == .hidden)
        #expect(layout.destination(for: icon(false).frame, movingRight: false).x < layout.divider.minX)
        #expect(layout.destination(for: icon(true).frame, movingRight: true).x > layout.divider.maxX)
        #expect(MenuIcon.label(for: "Item-0", owner: "Autre app", index: 4) == "Autre app")
        #expect(MenuIcon.label(for: "WiFi", owner: nil, index: 1) == "Wi-Fi")
        #expect(MenuIcon.label(for: "Tiroir.colors", owner: nil, index: 1) == Tool.colors.menuTitle)
    }
}

extension MenuSectionTests {
    private func sample(_ id: CGWindowID, _ x: CGFloat, movable: Bool = true) -> MenuIcon {
        MenuIcon(id: id, key: "key-\(id)", frame: item(x), title: "Test", image: NSImage(size: item(x).size),
                 hiddenWhenCollapsed: x < -300, movable: movable)
    }

    @Test func reordersVisibleIconsWithoutCrossingFixedSystemItems() {
        let first = sample(10, -200)
        let second = sample(11, -168)
        let third = sample(12, -136)
        let clock = sample(13, -104, movable: false)
        let all = [sample(9, -340), first, second, third, clock]
        let right = MenuIconPlacement.plan(for: first, group: .visible, index: 3, icons: all)
        let left = MenuIconPlacement.plan(for: third, group: .visible, index: 0, icons: all)
        #expect(right.neighbor?.id == third.id)
        #expect(left.neighbor?.id == first.id)
        #expect(!right.matches(first, in: all))
        #expect(!left.matches(third, in: all))
        #expect(right.matches(sample(10, -136), in: [second, sample(12, -168), sample(10, -136), clock]))
        #expect(left.matches(sample(12, -200), in: [sample(12, -200), sample(10, -168), sample(11, -136), clock]))
        guard case .unchanged = MenuIconPlacement.plan(for: second, group: .visible, index: 1, icons: all)
        else { Issue.record("Un dépôt sur place ne doit pas simuler de clic."); return }
    }

    @Test func localMovesDoNotNeedToDragAWindowUnderTheNotch() {
        let folded = sample(1, -370)
        let visible = sample(2, -200)
        let all = [folded, visible]
        for group in [MenuIconGroup.mini, .hidden] {
            guard case .folded = MenuIconPlacement.plan(for: folded, group: group, index: 0, icons: all),
                  case .across = MenuIconPlacement.plan(for: visible, group: group, index: 0, icons: all)
            else { Issue.record("Le changement de côté doit dépendre de la position réelle."); return }
        }
        let target = MenuIconPlacement.plan(for: folded, group: .visible, index: 1, icons: all)
        #expect(target.neighbor?.id == visible.id)
    }

    @Test func nativeDestinationClearsTheNeighborsMidpointWithoutOvershooting() {
        let layout = MenuBarLayout(screen: screen, divider: item(-300), chevron: item(-268), main: item(-236))
        let right = layout.destination(for: item(-200), beside: item(-136), after: true)
        let left = layout.destination(for: item(-136), beside: item(-200), after: false)
        #expect(right.x > item(-136).midX && item(-136).contains(right))
        #expect(left.x < item(-200).midX && item(-200).contains(left))
        #expect(layout.destination(for: item(-340), movingRight: true).x > layout.chevron.maxX)
    }
}

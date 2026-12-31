import AppKit
import Testing
@testable import Tiroir

@MainActor
struct FoldedIconOrderTests {
    private let preference = "menu.foldedIconOrder"

    private func icon(_ key: String, _ id: CGWindowID, folded: Bool = true) -> MenuIcon {
        MenuIcon(id: id, key: key, frame: .zero, title: key, image: NSImage(size: .init(width: 16, height: 16)),
                 hiddenWhenCollapsed: folded, movable: true)
    }

    @Test func ranksAreFinalAndOnlyTheDestinationGroupChangesOrder() throws {
        let suite = "TiroirTests.FoldedIconOrder.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = icon("first", 1)
        let second = icon("second", 2)
        let third = icon("third", 3)
        let hiddenFirst = icon("hidden-first", 4)
        let hiddenSecond = icon("hidden-second", 5)
        let visibleFirst = icon("visible-first", 6, folded: false)
        let visibleSecond = icon("visible-second", 7, folded: false)
        let icons = [first, visibleFirst, hiddenFirst, second, hiddenSecond, visibleSecond, third]
        let hiddenKeys: Set<String> = [hiddenFirst.key, hiddenSecond.key]
        var order = FoldedIconOrder(defaults: defaults)

        #expect(order.sorted(icons).map(\.id) == icons.map(\.id))
        order.place(first, in: .mini, at: 0, icons: icons, hiddenKeys: hiddenKeys)
        #expect(defaults.object(forKey: preference) == nil)

        order.place(first, in: .mini, at: 1, icons: icons, hiddenKeys: hiddenKeys)
        #expect(order.sorted(icons).filter { $0.group(hiddenKeys: hiddenKeys) == .mini }.map(\.id) == [2, 1, 3])
        #expect(order.sorted(icons).filter { $0.group(hiddenKeys: hiddenKeys) == .hidden }.map(\.id) == [4, 5])
        #expect(order.sorted(icons)[1].id == 6)
        #expect(order.sorted(icons)[5].id == 7)

        order.place(first, in: .mini, at: .max, icons: icons, hiddenKeys: hiddenKeys)
        #expect(order.sorted(icons).filter { $0.group(hiddenKeys: hiddenKeys) == .mini }.map(\.id) == [2, 3, 1])
        let updatedHiddenKeys = hiddenKeys.union([third.key])
        order.place(third, in: .hidden, at: .min, icons: icons, hiddenKeys: updatedHiddenKeys)
        #expect(order.sorted(icons).filter { $0.group(hiddenKeys: updatedHiddenKeys) == .hidden }.map(\.id) == [3, 4, 5])
        #expect(order.sorted(icons).filter { $0.group(hiddenKeys: updatedHiddenKeys) == .mini }.map(\.id) == [2, 1])
    }

    @Test func sessionIconsMoveInMemoryAndKeepDistinctIdentities() throws {
        let suite = "TiroirTests.FoldedIconOrder.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = icon("first", 1)
        let second = icon("second", 2)
        let sessionFirst = icon(MenuIcon.identity(owner: "app", name: "same", id: 3, duplicate: true), 3)
        let sessionSecond = icon(MenuIcon.identity(owner: "app", name: "same", id: 4, duplicate: true), 4)
        let icons = [first, sessionFirst, second, sessionSecond]
        var order = FoldedIconOrder(defaults: defaults)

        order.place(sessionSecond, in: .mini, at: 0, icons: icons, hiddenKeys: [])
        #expect(order.sorted(icons).map(\.id) == [4, 1, 3, 2])
        #expect(defaults.object(forKey: preference) == nil)

        order.place(second, in: .mini, at: 1, icons: icons, hiddenKeys: [])
        #expect(order.sorted(icons).map(\.id) == [4, 2, 1, 3])
        #expect(defaults.stringArray(forKey: preference) == ["second", "first"])
        let restarted = FoldedIconOrder(defaults: defaults)
        #expect(restarted.sorted(icons).map(\.id) == [2, 1, 3, 4])
    }

    @Test func storedRanksSurviveMissingIconsAndIgnoreDuplicateKeys() throws {
        let suite = "TiroirTests.FoldedIconOrder.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let initial = ["missing", "second", "second", "first", "session:9"]
        defaults.set(initial, forKey: preference)
        let first = icon("first", 1)
        let second = icon("second", 2)
        let missing = icon("missing", 3)
        let session = icon("session:9", 9)
        let duplicate = icon("second", 10)
        let icons = [session, first, second, duplicate]
        var order = FoldedIconOrder(defaults: defaults)

        #expect(order.sorted(icons).map(\.id) == [2, 10, 1, 9])
        #expect(defaults.stringArray(forKey: preference) == initial)

        order.place(first, in: .mini, at: 0, icons: icons, hiddenKeys: [])
        #expect(order.sorted(icons).map(\.id) == [1, 2, 10, 9])
        #expect(defaults.stringArray(forKey: preference) == ["missing", "first", "second"])
        let restarted = FoldedIconOrder(defaults: defaults)
        #expect(restarted.sorted([second, first, missing, session]).map(\.id) == [3, 1, 2, 9])
    }
}

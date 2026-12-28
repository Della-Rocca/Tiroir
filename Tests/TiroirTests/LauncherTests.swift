import AppKit
import Carbon.HIToolbox
import Testing
@testable import Tiroir

@MainActor
struct LauncherTests {
    @Test func startsWithOneIconAndEveryToolExactlyOnce() throws {
        let suite = "TiroirTests.Menu.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let preferences = MenuPreferences(defaults: defaults)
        #expect(preferences.icons.isEmpty)
        #expect(preferences.groups.map(\.tools) == [Tool.daily, Tool.creation])
        preferences.favorites = [.images, .capture]
        preferences.icons = [.notes, .capture]
        let restored = MenuPreferences(defaults: defaults)
        #expect(restored.icons == [.notes, .capture])
        #expect(restored.groups.first?.tools == [.capture, .images])
        #expect(restored.groups.dropFirst().flatMap { $0.tools } == Tool.utilities.filter { !preferences.favorites.contains($0) })
        #expect(restored.groups.flatMap { $0.tools }.count == Tool.utilities.count)
        restored.favorites = Set(Tool.allCases)
        #expect(restored.groups.map(\.tools) == [Tool.utilities])
        restored.icons = []
        restored.favorites = []
        #expect(MenuPreferences(defaults: defaults).icons.isEmpty)
        #expect(MenuPreferences(defaults: defaults).favorites.isEmpty)
    }

    @Test func everyActionHasAnIndependentIDAndSymbol() {
        let actions = LaunchAction.all
        #expect(actions.count == 17)
        #expect(Set(actions.map(\.id)).count == actions.count)
        #expect(Set(actions.map(\.title)).count == actions.count)
        #expect(LaunchAction.open(.clipboard).id == "open.clipboard")
        #expect(LaunchAction.capture(.region).id == "capture.region")
        for tool in Tool.allCases { #expect(actions.contains(.open(tool))) }
        for mode in CaptureMode.allCases { #expect(actions.contains(.capture(mode))) }
        for action in actions {
            #expect(NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil) != nil)
        }
    }

    @Test func dashboardReusesLauncherAndReceivesDrops() {
        #expect(LaunchAction.open(.dashboard).id == "menu")
        #expect(Tool.dashboard.dropTarget == .pocket)
        #expect(!Tool.utilities.contains(.dashboard))
        #expect(Set(Tool.utilities) == Set(Tool.allCases).subtracting([.dashboard]))
        for tool in Tool.utilities { #expect(tool.dropTarget == tool) }
    }

    @Test func globalKeysLeavePanelNavigationIntact() {
        let digit = UInt16(kVK_ANSI_1)
        #expect(KeyChord(keyCode: digit, modifiers: [.command]).conflictsWithAppCommands)
        #expect(!KeyChord(keyCode: digit, modifiers: [.command, .option]).conflictsWithAppCommands)
        #expect(KeyChord(keyCode: UInt16(kVK_Space), modifiers: [.control]).menuKeyEquivalent == " ")
    }
}

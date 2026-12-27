import AppKit
import Testing
@testable import Tiroir

@MainActor
struct InterfaceTests {
    @Test func navigationRetainsAllTenShortcuts() throws {
        let expected: [Tool] = [.notes, .reminders, .capture, .colors, .dashboard,
                                .clipboard, .pocket, .caffeine, .images, .pdf]
        #expect(Tool.allCases == expected)
        for (index, tool) in expected.enumerated() {
            let digit = String((index + 1) % 10)
            #expect(tool.shortcut == digit)
            let command = try key(digit, modifiers: .command)
            #expect(Tool.shortcut(for: command) == tool)
            let plainText = try key(digit, modifiers: [])
            #expect(Tool.shortcut(for: plainText) == nil)
            let otherShortcut = try key(digit, modifiers: [.command, .option])
            #expect(Tool.shortcut(for: otherShortcut) == nil)
        }
    }

    @Test func systemSymbolsAreAvailableAndAnnotationKeysAreUnique() {
        for tool in Tool.allCases {
            #expect(NSImage(systemSymbolName: tool.icon, accessibilityDescription: nil) != nil)
        }
        let keys = MarkTool.allCases.map(\.shortcut)
        #expect(Set(keys).count == keys.count)
        for tool in MarkTool.allCases {
            #expect(NSImage(systemSymbolName: tool.info.icon, accessibilityDescription: nil) != nil)
        }
    }

    private func key(_ value: String, modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                     timestamp: 0, windowNumber: 0, context: nil, characters: value,
                                     charactersIgnoringModifiers: value, isARepeat: false, keyCode: 0))
    }
}

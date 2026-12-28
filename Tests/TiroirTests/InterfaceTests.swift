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

    @Test func settingsToolbarKeepsTheWindowSizeOnEveryPage() async throws {
        let application = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appending(path: "Tiroir-\(UUID())")
        let domain = "local.tiroir.test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        let pasteboard = NSPasteboard.withUniqueName()
        defer {
            pasteboard.releaseGlobally()
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: directory)
        }
        let settings = SettingsWindow(updater: AppUpdater(defaults: defaults),
                                      preferences: MenuPreferences(defaults: defaults),
                                      shortcuts: GlobalShortcuts(defaults: defaults),
                                      notebook: Notebook(directory: directory.appending(path: "Notes")),
                                      clipboard: ClipboardHistory(board: pasteboard, directory: directory.appending(path: "Copies"),
                                                                  defaults: defaults))
        let window = try #require(settings.window)
        let toolbar = try #require(window.toolbar)
        window.orderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(100))
        let size = window.frame.size
        #expect(toolbar.items.count == 4)

        for item in toolbar.items {
            let action = try #require(item.action)
            #expect(application.sendAction(action, to: item.target, from: item))
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            #expect(toolbar.selectedItemIdentifier == item.itemIdentifier)
            #expect(window.frame.size == size, "La fenêtre change de taille dans l’onglet \(item.label).")
        }
    }

    private func key(_ value: String, modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                     timestamp: 0, windowNumber: 0, context: nil, characters: value,
                                     charactersIgnoringModifiers: value, isARepeat: false, keyCode: 0))
    }
}

import AppKit
import SwiftUI
import Testing
@testable import Tiroir

@MainActor
struct InterfaceTests {
    @Test func navigationRetainsAllTenShortcuts() throws {
        let expected: [Tool] = [.notes, .reminders, .capture, .colors, .dashboard,
                                .clipboard, .pocket, .caffeine, .images, .pdf]
        #expect(Tool.allCases == expected + [.menuBar])
        #expect(Tool.menuBar.shortcut == nil)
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
        #expect(NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: nil) != nil)
        for tool in Tool.allCases {
            #expect(NSImage(systemSymbolName: tool.icon, accessibilityDescription: nil) != nil)
        }
        let keys = MarkTool.allCases.map(\.shortcut)
        #expect(Set(keys).count == keys.count)
        for tool in MarkTool.allCases {
            #expect(NSImage(systemSymbolName: tool.info.icon, accessibilityDescription: nil) != nil)
        }
    }

    @Test func separateIconsOpenJustTheToolAndResetTheSidebar() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appending(path: "Tiroir-\(UUID())")
        let domain = "local.tiroir.test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: directory)
        }
        let app = Tiroir(notebook: Notebook(directory: directory.appending(path: "Notes")),
                         clipboard: ClipboardHistory(board: board, directory: directory.appending(path: "Copies"),
                                                     defaults: defaults),
                         defaults: defaults, pocket: Pocket(copyBoard: board))
        // Des ancres hors écran permettent de mesurer le panneau sans déplacer les icônes du Mac.
        let capture = NSView()
        let pocket = NSView()
        app.openPanel(.capture, at: capture, standalone: true, toggle: true)
        let window = try #require(NSApp.windows.first { ($0.contentView as? ToolSurface)?.owner === app })
        defer { window.close() }
        let right = window.frame.maxX
        #expect(app.presentation == .compact)
        #expect(window.contentView?.bounds.size == CGSize(width: 431, height: 492))
        app.toggleSidebar()
        #expect(app.presentation == .expanded)
        #expect(app.tool == .capture)
        #expect(window.contentView?.bounds.size == CGSize(width: 586, height: 492))
        #expect(window.frame.maxX == right)
        app.tool = .pocket
        app.toggleSidebar()
        #expect(app.tool == .pocket)
        #expect(app.presentation == .compact)
        app.toggleSidebar()
        app.openPanel(.pocket, at: pocket, standalone: true, toggle: true)
        #expect(app.visible && app.presentation == .compact)
        app.openPanel(.pocket, at: pocket, standalone: true, toggle: true)
        #expect(!app.visible)
        app.openPanel(.dashboard, at: nil, toggle: true)
        #expect(app.visible && app.presentation == .standard)
        app.toggleSidebar()
        #expect(app.presentation.showsSidebar)
        app.openPanel(.dashboard, at: nil, toggle: true)
        #expect(!app.visible)
    }

    @Test(arguments: [ColorScheme.light, .dark], [false, true])
    func menuIconSwitchShowsWhiteThumbOnFirstDisplay(scheme: ColorScheme, enabled: Bool) throws {
        _ = NSApplication.shared
        let view = NSHostingView(rootView: MenuIconSwitch(title: "Notes", isOn: .constant(enabled))
            .environment(\.colorScheme, scheme)
            .environment(\.layoutDirection, .leftToRight))
        view.setFrameSize(view.fittingSize)
        view.layoutSubtreeIfNeeded()
        let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)

        func whiteness(at x: Int) throws -> CGFloat {
            let color = try #require(image.colorAt(x: x, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            return min(color.redComponent, color.greenComponent, color.blueComponent) * color.alphaComponent
        }
        let inset = image.pixelsWide / 5
        let thumb = try whiteness(at: enabled ? image.pixelsWide - inset : inset)
        let track = try whiteness(at: enabled ? inset : image.pixelsWide - inset)
        #expect(thumb > 0.95)
        #expect(thumb > track + 0.05)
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

    @Test func changingToolAndClosingNotesSaveImmediately() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let domain = "local.tiroir.leave.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: directory)
        }
        let notebook = Notebook(directory: directory.appending(path: "Notes"))
        let app = Tiroir(notebook: notebook, clipboard: ClipboardHistory(
            board: board, directory: directory.appending(path: "Copies"), defaults: defaults
        ), defaults: defaults, pocket: Pocket(copyBoard: board))
        app.openPanel(.notes, at: nil)
        defer { if app.visible { app.openPanel(app.tool, at: nil, toggle: true) } }
        let file = try #require(notebook.pages.first?.file)
        notebook.edit("Changement d’outil", on: 0)
        app.tool = .capture
        #expect(try String(contentsOf: file, encoding: .utf8) == "Changement d’outil")
        app.tool = .notes
        notebook.edit("Fermeture", on: 0)
        app.openPanel(.notes, at: nil, toggle: true)
        #expect(!app.visible)
        #expect(try String(contentsOf: file, encoding: .utf8) == "Fermeture")
    }

    private func key(_ value: String, modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                     timestamp: 0, windowNumber: 0, context: nil, characters: value,
                                     charactersIgnoringModifiers: value, isARepeat: false, keyCode: 0))
    }
}

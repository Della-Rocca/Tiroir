import AppKit
import Combine

extension Tool {
    static let daily: [Tool] = [.notes, .reminders, .clipboard, .pocket, .caffeine, .menuBar]
    static let creation: [Tool] = [.capture, .colors, .images, .pdf]
    static let utilities = daily + creation

    var menuTitle: String {
        switch self {
        case .capture: "Capture d’écran"
        case .colors: "Couleurs et contraste"
        case .clipboard: "Presse-papiers"
        case .menuBar: "Barre des menus"
        default: rawValue
        }
    }
}

enum LaunchAction: Hashable, Identifiable {
    case open(Tool)
    case capture(CaptureMode)
    case sample

    static let quick: [Self] = [.open(.dashboard), .sample]
    static let captures = CaptureMode.allCases.map(Self.capture)
    static let tools = Tool.utilities.map(Self.open)
    static let all = quick + captures + tools

    // Identifiants indépendants des libellés français et de l’ordre du menu.
    var id: String {
        switch self {
        case .open(.dashboard): "menu"
        case .sample: "sample"
        case .open(let tool): "open.\(tool)"
        case .capture(let mode): "capture.\(mode)"
        }
    }

    var title: String {
        switch self {
        case .open(.dashboard): "Afficher le tableau de bord"
        case .open(let tool): tool.menuTitle
        case .sample: "Prélever une couleur"
        case .capture(.text): "Copier du texte (OCR)"
        case .capture(.scroll): "Faire une capture défilante"
        case .capture(let mode): mode.help
        }
    }

    var symbol: String {
        switch self {
        case .open(.dashboard): "tray.2"
        case .open(let tool): tool.icon
        case .sample: "eyedropper"
        case .capture(let mode): mode.symbol
        }
    }
}

@MainActor
final class MenuPreferences: ObservableObject {
    private let defaults: UserDefaults
    @Published var favorites: Set<Tool> {
        didSet { defaults.set(favorites.map(\.rawValue), forKey: "menu.favorites") }
    }
    @Published var icons: Set<Tool> {
        didSet { defaults.set(icons.map(\.rawValue), forKey: "menu.icons") }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        favorites = Set((defaults.stringArray(forKey: "menu.favorites") ?? []).compactMap(Tool.init))
        icons = Set((defaults.stringArray(forKey: "menu.icons") ?? []).compactMap(Tool.init))
    }

    var groups: [(title: String, tools: [Tool])] {
        [("Favoris", Tool.utilities.filter(favorites.contains)),
         ("Quotidien", Tool.daily.filter { !favorites.contains($0) }),
         ("Création", Tool.creation.filter { !favorites.contains($0) })]
            .filter { !$0.1.isEmpty }
    }
}

@MainActor
final class MenuBar: NSObject {
    private unowned let app: Tiroir
    private let main = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var extras: [Tool: NSStatusItem] = [:]
    private var observation: AnyCancellable?
    private(set) var strip: ToolStrip?
    var button: NSStatusBarButton? { main.button }

    init(app: Tiroir) {
        self.app = app
        super.init()
        main.autosaveName = "Tiroir.menu"
        if let button {
            button.target = self
            button.action = #selector(openDirectly(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            installDrop(on: button)
            strip = ToolStrip(button: button, preferences: app.preferences, canShow: { [weak app] in
                app?.canShowStrip == true
            }, open: { [weak app, weak button] tool in
                app?.openPanel(tool, at: button)
            })
        }
        observation = app.preferences.$icons.combineLatest(app.caffeine.$active)
            .sink { [weak self] icons, active in self?.update(icons, active: active) }
        app.menuSection.install(main: button) { [weak app, weak button] in
            app?.openPanel(.menuBar, at: button)
        }
    }

    private func installDrop(on button: NSStatusBarButton) {
        let drop = StatusDropView(frame: button.bounds)
        drop.autoresizingMask = [.width, .height]
        drop.shelf = app.shelf
        drop.registerForDraggedTypes(FileDrop.types)
        button.addSubview(drop)
    }

    static func visibleIcons(_ icons: Set<Tool>, active: Bool) -> Set<Tool> {
        active ? icons.union([.caffeine]) : icons
    }

    private func update(_ preferences: Set<Tool>, active: Bool) {
        let icons = Self.visibleIcons(preferences, active: active)
        for tool in Tool.utilities {
            if !icons.contains(tool) {
                if let item = extras.removeValue(forKey: tool) { NSStatusBar.system.removeStatusItem(item) }
                continue
            }
            if extras[tool] == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
                item.autosaveName = "Tiroir.\(tool)"
                item.button?.target = self
                item.button?.action = #selector(openDirectly(_:))
                item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
                if tool == .pocket, let button = item.button { installDrop(on: button) }
                extras[tool] = item
            }
            let running = active && tool == .caffeine
            let pointSize: CGFloat? = tool == .notes || tool == .reminders ? 16 : nil
            setIcon(extras[tool]?.button, symbol: running ? "cup.and.saucer.fill" : tool.icon,
                    title: running ? "Caféine active" : tool.menuTitle, pointSize: pointSize)
        }
        setIcon(button, symbol: nil,
                title: active ? "Tiroir, Caféine active" : "Tiroir")
    }

    private static let drawers: NSImage = {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            defer { context.restoreGState() }
            context.scaleBy(x: rect.width / 18, y: rect.height / 18)
            context.setFillColor(NSColor.black.cgColor)
            for y: CGFloat in [1, 10] {
                let front = CGRect(x: 1, y: y, width: 16, height: 7)
                context.addPath(CGPath(roundedRect: front, cornerWidth: 1.6, cornerHeight: 1.6, transform: nil))
                context.fillPath()
                context.saveGState()
                context.setBlendMode(.clear)
                let notch = CGRect(x: 6, y: y + 5, width: 6, height: 4)
                context.addPath(CGPath(roundedRect: notch, cornerWidth: 1.2, cornerHeight: 1.2, transform: nil))
                context.fillPath()
                context.restoreGState()
            }
            return true
        }
        image.isTemplate = true
        return image
    }()

    private func setIcon(_ button: NSButton?, symbol: String?, title: String, pointSize: CGFloat? = nil) {
        var image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: title) } ?? Self.drawers
        if let pointSize {
            image = image.withSymbolConfiguration(.init(pointSize: pointSize, weight: .regular)) ?? image
        }
        image.isTemplate = true
        button?.contentTintColor = nil
        button?.image = image
        button?.toolTip = title
        button?.setAccessibilityLabel(title)
    }

    @objc private func openDirectly(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if sender === button || event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            app.openPanel(.dashboard, at: sender, toggle: true)
        } else if let tool = extras.first(where: { $0.value.button === sender })?.key {
            app.openPanel(tool, at: sender, standalone: true, toggle: true)
        }
    }

    func shelfAnchor(on screen: NSScreen) -> NSView? {
        [button, extras[.pocket]?.button].compactMap { $0 }.first {
            Self.onScreen($0) && $0.window?.frame.intersects(screen.frame) == true
        }
    }

    static func onScreen(_ view: NSView) -> Bool {
        guard let window = view.window, window.isVisible else { return false }
        return NSScreen.screens.contains { $0.frame.intersects(window.frame) }
    }
}

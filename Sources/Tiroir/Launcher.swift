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
    @Published var shelfIcon: Bool {
        didSet { defaults.set(shelfIcon, forKey: "menu.shelfIcon") }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        favorites = Set((defaults.stringArray(forKey: "menu.favorites") ?? []).compactMap(Tool.init))
        icons = Set((defaults.stringArray(forKey: "menu.icons") ?? []).compactMap(Tool.init))
        shelfIcon = defaults.object(forKey: "menu.shelfIcon") as? Bool ?? true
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
    private var shelfItem: NSStatusItem?
    private var extras: [Tool: NSStatusItem] = [:]
    private var observation: AnyCancellable?
    private var shelfObservation: AnyCancellable?
    private(set) var strip: ToolStrip?
    var button: NSStatusBarButton? { main.button }

    init(app: Tiroir) {
        self.app = app
        super.init()
        main.autosaveName = "Tiroir.menu"
        if let button {
            configure(button, acceptsDrops: true)
            strip = ToolStrip(button: button, preferences: app.preferences, canShow: { [weak app] in
                app?.canShowStrip == true
            }, open: { [weak app, weak button] tool in
                app?.openPanel(tool, at: button)
            })
        }
        shelfObservation = app.preferences.$shelfIcon.combineLatest(app.shelf.$items.map(\.count).removeDuplicates())
            .sink { [weak self] enabled, count in self?.updateShelf(enabled: enabled, count: count) }
        observation = app.preferences.$icons.combineLatest(app.caffeine.$active)
            .sink { [weak self] icons, active in self?.update(icons, active: active) }
        app.menuSection.install(main: button) { [weak app, weak button] in
            if app?.visible == true, app?.tool == .menuBar { app?.menuSection.edit() }
            app?.openPanel(.menuBar, at: button)
        }
        app.menuSection.canHover = { [weak app] in app?.canShowStrip == true }
        app.menuSection.openTool = { [weak self] tool, shift, anchor in
            self?.open(tool, at: anchor, flags: shift ? .shift : [])
        }
        app.menuSection.openShelf = { [weak app] anchor in app?.toggleShelf(at: anchor) }
        app.menuSection.compactableItems = { [weak self] in
            guard let self else { return [] }
            return Array(self.extras.values) + [self.shelfItem].compactMap { $0 }
        }
    }

    private func updateShelf(enabled: Bool, count: Int) {
        guard enabled else {
            if let shelfItem { NSStatusBar.system.removeStatusItem(shelfItem) }
            shelfItem = nil
            return
        }
        if shelfItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.autosaveName = PocketShelf.statusName
            if let button = item.button { configure(button, acceptsDrops: true) }
            shelfItem = item
        }
        let quantity = count == 1 ? "1 élément" : "\(count) éléments"
        setIcon(shelfItem?.button, symbol: count == 0 ? PocketShelf.icon : "tray.and.arrow.down.fill",
                title: count == 0 ? PocketShelf.title : "\(PocketShelf.title), \(quantity)")
    }

    private func configure(_ button: NSStatusBarButton, acceptsDrops: Bool) {
        button.target = self
        button.action = #selector(openDirectly(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        guard acceptsDrops else { return }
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
                let item = NSStatusBar.system.statusItem(withLength: tool == .colors ? NSStatusItem.variableLength : NSStatusItem.squareLength)
                item.autosaveName = "Tiroir.\(tool)"
                if let button = item.button { configure(button, acceptsDrops: tool == .pocket) }
                extras[tool] = item
            }
            let running = active && tool == .caffeine
            let pointSize: CGFloat? = tool == .notes || tool == .reminders ? 16 : nil
            setIcon(extras[tool]?.button, symbol: running ? "cup.and.saucer.fill" : tool.icon,
                    title: running ? "Caféine active" : tool.menuTitle, pointSize: pointSize)
            if tool == .colors, let button = extras[tool]?.button {
                button.imagePosition = .imageLeading
                button.attributedTitle = NSAttributedString(string: "⇧", attributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                    .foregroundColor: NSColor.secondaryLabelColor
                ])
                button.toolTip = "Clic pour le texte, Maj + clic pour le fond"
                button.setAccessibilityLabel("Prélever la couleur du texte. Maj + clic pour la couleur du fond.")
            }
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
        } else if sender === shelfItem?.button {
            app.toggleShelf(at: sender)
        } else if let tool = extras.first(where: { $0.value.button === sender })?.key {
            open(tool, at: sender, flags: event?.modifierFlags ?? [])
        }
    }

    private func open(_ tool: Tool, at anchor: NSStatusBarButton, flags: NSEvent.ModifierFlags) {
        if tool == .colors {
            app.sampleColor(.target(for: flags))
        } else {
            app.openPanel(tool, at: anchor, standalone: true, toggle: true)
        }
    }

    func shelfAnchor(on screen: NSScreen) -> NSView? {
        [shelfItem?.button, button, extras[.pocket]?.button].compactMap { $0 }.first {
            Self.onScreen($0) && $0.window?.frame.intersects(screen.frame) == true
        }
    }

    static func onScreen(_ view: NSView) -> Bool {
        guard let window = view.window, window.isVisible else { return false }
        return NSScreen.screens.contains { $0.frame.intersects(window.frame) }
    }
}

import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
@MainActor
final class Tiroir: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate, ObservableObject {
    static func main() {
        let app = NSApplication.shared
        let delegate = Tiroir(notebook: Notebook())
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    private let popover = NSPopover()
    private lazy var tools = ToolController(app: self)
    private var fallback: NSPanel?
    private weak var panelAnchor: NSView?
    @Published private(set) var presentation: PanelPresentation = .standard
    private var panelWindow: NSWindow? { tools.view.window }
    let preferences: MenuPreferences
    let shortcuts: GlobalShortcuts
    private lazy var menuBar = MenuBar(app: self)
    let menuSection: MenuSection
    private let updater: AppUpdater
    private var settings: SettingsWindow?
    private let sampler: NSColorSampler
    private let defaults: UserDefaults
    private var usingScreen = false
    let notebook: Notebook
    let captures: Captures
    let clipboard: ClipboardHistory
    let caffeine: Caffeine
    private let cleaning = Cleaning()
    let pocket: Pocket
    lazy var shelf = PocketShelf(pocket: pocket)
    let images = FileBatch<URL>()
    let pdf = FileBatch<PDFPageRef>()
    @Published var imageSettings = ImageSettings()
    @Published var pdfOperation = PDFOperation.merge
    @Published var tool: Tool = .dashboard {
        didSet {
            if visible, oldValue == .notes, tool != .notes { notebook.leaveNotes() }
        }
    }
    @Published var dragging = false
    @Published var backgroundSampleRequest = 0
    private var choosing = false

    @Published private(set) var visible = false
    // Le choix de l’épingle dans Images et PDF reste indépendant des autres outils.
    @Published private var filePanelPinned = true
    @Published private var standardPanelPinned = false

    var pinned: Bool {
        get { tool.isFileWorkspace ? filePanelPinned : standardPanelPinned }
        set {
            if tool.isFileWorkspace { filePanelPinned = newValue }
            else { standardPanelPinned = newValue }
        }
    }

    init(notebook: Notebook, clipboard: ClipboardHistory? = nil, defaults: UserDefaults = .standard,
         sampler: NSColorSampler = NSColorSampler(), pocket: Pocket? = nil) {
        updater = AppUpdater(defaults: defaults)
        caffeine = Caffeine(defaults: defaults)
        menuSection = MenuSection(defaults: defaults)
        self.pocket = pocket ?? Pocket()
        imageSettings = ImageSettings(
            format: defaults.string(forKey: "images.format").flatMap(ImageFormat.init(rawValue:)) ?? .webp,
            quality: defaults.object(forKey: "images.quality") as? Double ?? 0.85,
            strip: defaults.object(forKey: "images.strip") as? Bool ?? true
        )
        pdfOperation = defaults.bool(forKey: "pdf.compress") ? .compress : .merge
        self.sampler = sampler
        self.defaults = defaults
        captures = Captures(defaults: defaults)
        preferences = MenuPreferences(defaults: defaults)
        shortcuts = GlobalShortcuts(defaults: defaults)
        self.notebook = notebook
        self.clipboard = clipboard ?? ClipboardHistory()
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setUpMenus()
        captures.toPocket = { [weak self] png in
            guard let self else { return }
            self.pocket.add([try self.pocket.makeImage(png)])
        }
        _ = menuBar
        shelf.willPresent = { [weak self] in self?.menuBar.strip?.dismiss() }
        shelf.anchor = { [weak self] screen in self?.menuBar.shelfAnchor(on: screen) }
        shelf.prefersPanel = { [weak self] in
            guard let self else { return false }
            return self.visible && self.tool.isFileWorkspace
        }
        shelf.start()
        shortcuts.onTrigger = { [weak self] id in
            guard let action = LaunchAction.all.first(where: { $0.id == id }) else { return }
            self?.perform(action)
        }
        shortcuts.start(ids: LaunchAction.all.map(\.id))
        popover.delegate = self
        popover.behavior = .applicationDefined
        AccessWindow.shared.presentIfNeeded()
        updater.start()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        DispatchQueue.main.async { [weak self] in self?.openPanel(.dashboard, at: self?.menuBar.button) }
        return true
    }

    private var canLaunch: Bool { !cleaning.active && !usingScreen && !choosing && NSApp.modalWindow == nil }
    var canShowStrip: Bool {
        canLaunch && !visible && !dragging && !shelf.isVisible && !captures.reading && !menuSection.isShowingStrip
    }

    func perform(_ action: LaunchAction) {
        guard canLaunch else { return }
        switch action {
        case .open(.capture): showCaptureMenu(at: menuBar.button)
        case .open(let target): openPanel(target, at: menuBar.button, toggle: true)
        case .capture(let mode):
            capture(mode)
        case .sample:
            sampleColor(.text, showResult: true)
        }
    }

    @objc func showSettings() {
        guard canLaunch else { return }
        menuBar.strip?.dismiss()
        if visible && !pinned { hide() }
        if settings == nil { settings = SettingsWindow(updater: updater, preferences: preferences, shortcuts: shortcuts, notebook: notebook, clipboard: clipboard) }
        settings?.present()
    }

    func openPanel(_ target: Tool, at anchor: NSView?, standalone: Bool = false, toggle: Bool = false) {
        guard canLaunch else { return }
        if toggle, visible, target == tool, panelAnchor === anchor, standalone == presentation.standalone {
            hide()
            return
        }
        tool = target
        show(relativeTo: anchor, presentation: standalone ? .compact : .standard)
    }

    func toggleSidebar() {
        guard visible, presentation.standalone else { return }
        presentation = presentation.showsSidebar ? .compact : .expanded
        resizePanel()
    }

    func toggleShelf(at button: NSStatusBarButton) {
        guard canLaunch else { return }
        if visible && !pinned { hide() }
        shelf.toggle(at: button)
    }

    private func showCaptureMenu(at anchor: NSView?) {
        hide()
        let menu = NSMenu(title: Tool.capture.menuTitle)
        for mode in CaptureMode.allCases {
            let item = menu.addItem(withTitle: LaunchAction.capture(mode).title,
                                    action: #selector(selectCapture(_:)), keyEquivalent: "")
            item.image = NSImage(systemSymbolName: mode.symbol, accessibilityDescription: nil)
            item.target = self
            item.representedObject = mode.rawValue
        }
        if let anchor, MenuBar.onScreen(anchor) {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.minY), in: anchor)
        } else {
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }

    @objc private func selectCapture(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String, let mode = CaptureMode(rawValue: value) else { return }
        capture(mode)
    }

    fileprivate func closePanel() { if visible { hide() } }

    private func resizePanel() {
        let size = presentation.size
        if let panel = fallback {
            // Le bord droit reste en place quand la liste apparaît à gauche.
            var frame = panel.frameRect(forContentRect: NSRect(origin: .zero, size: size))
            frame.origin = NSPoint(x: panel.frame.maxX - frame.width, y: panel.frame.maxY - frame.height)
            if let screen = panel.screen {
                frame.origin.x = max(screen.visibleFrame.minX, min(frame.minX, screen.visibleFrame.maxX - frame.width))
            }
            panel.setFrame(frame, display: true)
        } else {
            popover.contentSize = size
        }
    }

    private func show(relativeTo anchor: NSView?, presentation: PanelPresentation = .standard) {
        guard !usingScreen else { return }
        menuBar.strip?.dismiss()
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        NSApp.activate()
        panelAnchor = anchor
        self.presentation = presentation
        if let button = anchor, MenuBar.onScreen(button) {
            fallback?.close()
            if !popover.isShown { popover.contentViewController = tools }
            popover.animates = !popover.isShown && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            resizePanel()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        } else if visible, let panelWindow, panelWindow.isVisible {
            resizePanel()
            panelWindow.makeKeyAndOrderFront(nil)
            return
        }
        if popover.isShown {
            panelWindow?.hidesOnDeactivate = false
            panelWindow?.level = .floating
            panelWindow?.makeKey()
        } else {
            // Si la barre de menus est saturée, le Finder doit toujours pouvoir ouvrir Tiroir.
            showDetached()
        }
        visible = panelWindow?.isVisible == true || popover.isShown
    }

    private func showDetached() {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: presentation.size),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = "Tiroir"
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        popover.contentViewController = nil
        tools.view.setFrameSize(presentation.size)
        panel.contentViewController = tools
        fallback = panel
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let frame = screen.visibleFrame.insetBy(dx: 8, dy: 8)
            panel.setFrameTopLeftPoint(NSPoint(x: frame.maxX - panel.frame.width, y: frame.maxY))
        }
        panel.makeKeyAndOrderFront(nil)
    }

    func startCleaning() {
        guard canLaunch, !captures.reading else { return }
        let result = cleaning.begin()
        if result == .started {
            hide()
            return
        }
        let alert = NSAlert()
        alert.messageText = "Le clavier reste actif"
        if result == .unavailable {
            alert.informativeText = "L’accès est autorisé, mais Tiroir n’a pas pu bloquer le clavier. Réessayez."
            alert.runModal()
            return
        }
        alert.informativeText = "Autorisez Tiroir dans Réglages Système › Confidentialité et sécurité › Accessibilité, puis réessayez."
        alert.addButton(withTitle: "Ouvrir Accessibilité")
        alert.addButton(withTitle: "Annuler")
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func hide() {
        menuBar.strip?.dismiss()
        if popover.isShown {
            popover.animates = false
            popover.close()
        }
        fallback?.close()
        didHide()
    }

    private func didHide() {
        guard visible else { return }
        visible = false
        dragging = false
        if tool == .notes { notebook.leaveNotes() }
        else { notebook.flush() }
    }

    func popoverWillShow(_ notification: Notification) {
        guard let window = panelWindow else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(windowDidResignKey(_:)),
                                               name: NSWindow.didResignKeyNotification, object: window)
    }

    func popoverWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: panelWindow)
        didHide()
    }

    func windowWillClose(_ notification: Notification) {
        guard let panel = fallback, panel === notification.object as? NSWindow else { return }
        didHide()
        panel.contentViewController = nil
        fallback = nil
    }

    func didCopy() {
        guard visible, tool == .clipboard, !pinned else { return }
        hide()
        if !captures.hasVisibleWindows && settings?.window?.isVisible != true { NSApp.hide(nil) }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard visible, !pinned, !choosing, NSApp.modalWindow == nil else { return }
        // Un menu ou une feuille peut rendre la main à la fenêtre au tour de boucle suivant.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.visible, !self.pinned, !self.choosing, NSApp.modalWindow == nil,
                  self.panelWindow?.isKeyWindow != true, self.panelWindow?.attachedSheet == nil else { return }
            self.hide()
        }
    }

    var readyForAutomaticUpdate: Bool {
        !visible && menuBar.strip?.isVisible != true && !menuSection.isShowingStrip && !menuSection.busy
            && !dragging && !caffeine.active
            && !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeKey })
            && pocket.items.isEmpty && shelf.items.isEmpty && images.items.isEmpty && pdf.items.isEmpty
            && captures.last == nil && notebook.appleNotes.status != .running && readyForUpdate
    }

    var readyForUpdate: Bool {
        canLaunch && images.progress == nil && pdf.progress == nil && !captures.reading && notebook.flush()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if images.progress != nil || pdf.progress != nil {
            let alert = NSAlert()
            alert.messageText = "Un traitement est en cours."
            alert.informativeText = "Attendez la fin du traitement avant de quitter Tiroir."
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return .terminateCancel
        }
        guard !notebook.flush() else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Une note n’a pas pu être enregistrée."
        alert.informativeText = "Si vous quittez Tiroir, les changements non enregistrés seront perdus."
        alert.addButton(withTitle: "Annuler")
        alert.addButton(withTitle: "Quitter sans enregistrer")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        menuBar.strip?.dismiss()
        menuSection.uninstall()
        cleaning.stop()
        shortcuts.stop()
        caffeine.stop()
        shelf.stop()
        pocket.cleanUp()
    }

    private func pick(export: Bool) -> [URL] {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = export || tool == .pocket
        picker.canChooseFiles = !export
        picker.allowsMultipleSelection = !export
        picker.canCreateDirectories = export
        if export {
            picker.prompt = "Exporter ici"
            picker.message = "Choisissez le dossier où créer les nouveaux fichiers."
        } else {
            picker.prompt = "Ajouter"
            if tool == .images { picker.allowedContentTypes = [.image] }
            if tool == .pdf { picker.allowedContentTypes = [.pdf] }
        }
        choosing = true
        defer {
            choosing = false
            if visible { panelWindow?.makeKeyAndOrderFront(nil) }
        }
        return picker.runModal() == .OK ? picker.urls : []
    }

    func chooseInputs() {
        let urls = pick(export: false)
        guard !urls.isEmpty else { return }
        send(urls, to: tool)
    }

    func destination() -> URL? { pick(export: true).first }

    func addToPocket(_ urls: [URL]) { send(urls, to: .pocket) }

    func send(_ urls: [URL], to target: Tool) {
        switch target {
        case .pocket: pocket.add(urls)
        case .images:
            guard images.progress == nil else {
                pocket.notice = "Une conversion est en cours. Réessayez à la fin du traitement."
                return
            }
            images.addImages(urls)
        case .pdf:
            guard pdf.progress == nil else {
                pocket.notice = "Un traitement PDF est en cours. Réessayez à la fin du traitement."
                return
            }
            pdf.addPDFs(urls)
        default: return
        }
        tool = target
    }

    func canDrop(into target: Tool) -> Bool {
        !usingScreen && !choosing &&
            (target != .images || images.progress == nil) &&
            (target != .pdf || pdf.progress == nil)
    }

    func acceptDrop(_ board: NSPasteboard, into target: Tool) -> Bool {
        guard canDrop(into: target) else { return false }
        let urls = FileDrop.read(board, for: target, pocket: pocket)
        guard !urls.isEmpty else { return false }
        send(urls, to: target)
        if !visible { show(relativeTo: menuBar.button) }
        return true
    }

    // Fermer le panneau avant de déclencher les outils de sélection de macOS.
    func sample(_ receive: @escaping (NSColor) -> Void) {
        sample(showResult: true, receive)
    }

    func sampleColor(_ role: ColorsView.Role, showResult: Bool = false) {
        sample(showResult: showResult) { [defaults] color in
            if let hex = HexColor(color) { defaults.set(hex.hex, forKey: role.storageKey) }
        }
    }

    private func sample(showResult: Bool, _ receive: @escaping (NSColor) -> Void) {
        guard canLaunch else { return }
        usingScreen = true
        let returnToPanel = visible
        let previousLayout = returnToPanel ? presentation : .standard
        hide()
        DispatchQueue.main.async {
            self.sampler.show { color in
                DispatchQueue.main.async {
                    if let color {
                        if showResult { self.tool = .colors }
                        receive(color)
                    }
                    self.usingScreen = false
                    if showResult && (color != nil || returnToPanel) {
                        let anchor = returnToPanel ? self.panelAnchor : self.menuBar.button
                        self.show(relativeTo: anchor, presentation: previousLayout)
                    }
                }
            }
        }
    }

    func capture(_ mode: CaptureMode) {
        guard canLaunch, !captures.reading else { return }
        usingScreen = true
        captures.notice.dismiss()
        captures.suspendEditors()
        hide()
        Task {
            try? await Task.sleep(for: .milliseconds(mode == .text ? 60 : 180))
            let result = await captures.take(mode)
            usingScreen = false
            captures.restoreEditors()
            switch result {
            case .image:
                if captures.edit() {
                    if let notice = captures.message { captures.currentEditor?.report(notice) }
                } else {
                    captures.notice.show(captures.message ?? "Impossible d’ouvrir l’éditeur.")
                }
            case .copied(let text):
                captures.notice.show("Texte copié", text: text)
            case .failed:
                captures.notice.show(captures.message ?? "Capture impossible.")
            case .cancelled:
                break
            }
        }
    }

    private func setUpMenus() {
        let menu = NSMenu()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Réglages…", action: #selector(showSettings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quitter Tiroir", action: #selector(NSApp.terminate(_:)), keyEquivalent: "q")
        menu.addItem(withTitle: "Tiroir", action: nil, keyEquivalent: "").submenu = appMenu
        let file = NSMenu(title: "Fichier")
        file.addItem(withTitle: "Fermer", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        menu.addItem(withTitle: file.title, action: nil, keyEquivalent: "").submenu = file
        let edit = NSMenu(title: "Édition")
        edit.addItem(withTitle: "Annuler", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Rétablir", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(withTitle: "Couper", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copier", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Coller", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Tout sélectionner", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        menu.addItem(withTitle: edit.title, action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = menu
    }
}

private final class ToolController: NSViewController {
    private let app: Tiroir

    init(app: Tiroir) {
        self.app = app
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let surface = ToolSurface(frame: NSRect(origin: .zero, size: app.presentation.size))
        surface.owner = app
        surface.registerForDraggedTypes(FileDrop.types)
        let content = NSHostingView(rootView: Panel(app: app))
        content.frame = surface.bounds
        content.autoresizingMask = [.width, .height]
        surface.addSubview(content)
        view = surface
    }

    override func cancelOperation(_ sender: Any?) { app.closePanel() }
}

// Le dépôt et les raccourcis suivent le contenu dans les deux présentations.
final class ToolSurface: NSView {
    weak var owner: Tiroir?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let owner, owner.tool == .colors,
           event.modifierFlags.intersection([.command, .shift, .control, .option]) == [.command, .shift],
           event.charactersIgnoringModifiers?.lowercased() == "b" {
            owner.backgroundSampleRequest &+= 1
            return true
        }
        if let owner, let item = Tool.shortcut(for: event) {
            owner.tool = item
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let owner, owner.canDrop(into: owner.tool.dropTarget),
              FileDrop.canAccept(sender.draggingPasteboard, for: owner.tool.dropTarget) else { return [] }
        owner.dragging = true
        return .copy
    }

    override func draggingEnded(_ sender: NSDraggingInfo) { owner?.dragging = false }

    override func draggingExited(_ sender: NSDraggingInfo?) { owner?.dragging = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let owner else { return false }
        owner.dragging = false
        return owner.acceptDrop(sender.draggingPasteboard, into: owner.tool.dropTarget)
    }
}

import AppKit

@MainActor
final class MenuSection: NSObject, ObservableObject {
    enum State: String { case disabled, expanded, collapsed }

    @Published private(set) var state: State = .disabled
    @Published private(set) var notice: String?
    @Published private(set) var icons: [MenuIcon] = []
    @Published private(set) var busy = false
    @Published private(set) var loading = false
    private var collapseAfterOperation = false
    var openTool: ((Tool, Bool, NSStatusBarButton) -> Void)?
    var openShelf: ((NSStatusBarButton) -> Void)?
    @Published private(set) var hiddenKeys: Set<String>
    private let defaults: UserDefaults
    private static let key = "menu.section"
    private static let hiddenKey = "menu.hiddenIcons"
    private weak var main: NSStatusBarButton?
    private var manage: (() -> Void)?
    private var chevron: NSStatusItem?
    private var divider: NSStatusItem?
    private var restoration: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private let strip = MenuIconStrip()
    var isShowingStrip: Bool { strip.isVisible }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        hiddenKeys = Set(defaults.stringArray(forKey: Self.hiddenKey) ?? [])
    }

    func install(main: NSStatusBarButton?, manage: @escaping () -> Void) {
        self.main = main
        self.manage = manage
        guard let value = defaults.string(forKey: Self.key),
              let saved = State(rawValue: value), saved != .disabled else { return }
        expand()
        if saved == .collapsed {
            // Le centre de contrôle place les éléments de façon asynchrone au lancement.
            restoration = Task { [weak self] in
                for _ in 0..<12 {
                    do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                    guard let self, self.layout?.canCollapse == true else { continue }
                    await self.readIcons()
                    if !Task.isCancelled { self.collapse() }
                    return
                }
            }
        }
    }

    func uninstall() {
        restoration?.cancel()
        restoration = nil
        operation?.cancel()
        operation = nil
        busy = false
        loading = false
        collapseAfterOperation = false
        strip.dismiss()
        for item in [divider, chevron].compactMap({ $0 }) {
            NSStatusBar.system.removeStatusItem(item)
        }
        divider = nil
        chevron = nil
        icons = []
        state = .disabled
        notice = nil
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != (state != .disabled) else { return }
        if enabled { expand() } else { uninstall() }
        defaults.set(state.rawValue, forKey: Self.key)
    }

    func toggle() {
        restoration?.cancel()
        switch state {
        case .disabled: return
        case .expanded:
            if busy || loading {
                collapseAfterOperation = true
            } else if layout?.canCollapse == true, CGPreflightScreenCaptureAccess() {
                collapseAfterOperation = true
                refresh()
            } else {
                collapse()
            }
        case .collapsed:
            strip.dismiss()
            expand()
            defaults.set(state.rawValue, forKey: Self.key)
        }
    }

    func edit() {
        collapseAfterOperation = false
        restoration?.cancel()
        strip.dismiss()
        if state == .collapsed { expand() }
    }

    func refresh() {
        guard state == .expanded, !busy else { return }
        operation?.cancel()
        loading = true
        operation = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            guard let self else { return }
            await self.readIcons()
            self.finishOperation()
        }
    }

    private func finishOperation() {
        guard !Task.isCancelled else { return }
        busy = false
        loading = false
        if collapseAfterOperation {
            collapseAfterOperation = false
            collapse()
        }
    }

    private func readIcons() async {
        guard CGPreflightScreenCaptureAccess() else { icons = []; return }
        guard let layout, layout.canCollapse else {
            notice = "Placez le chevron à gauche de Tiroir avec ⌘, puis actualisez."
            return
        }
        do {
            let results = try await MenuIcon.read(in: layout)
            try Task.checkCancellation()
            guard self.layout == layout else { return }
            icons = results
            notice = results.isEmpty ? "Aucune icône détectée. Actualisez la barre." : nil
        } catch {
            if !Task.isCancelled { notice = "Impossible de lire la barre des menus. Actualisez pour réessayer." }
        }
    }

    func move(_ icon: MenuIcon, to group: MenuIconGroup) {
        guard state == .expanded, !busy, icon.movable, let layout,
              icons.contains(where: { $0.id == icon.id }), icon.group(hiddenKeys: hiddenKeys) != group else { return }
        let shouldHide = group != .visible
        if shouldHide == icon.hiddenWhenCollapsed {
            assign(icon, to: group)
            return
        }
        guard AXIsProcessTrusted() else {
            notice = "Autorisez le déplacement ou glissez l’icône avec ⌘ dans la barre du Mac."
            return
        }
        busy = true
        loading = false
        operation?.cancel()
        operation = Task { [weak self] in
            // Laisser macOS terminer le dépôt SwiftUI avant de déplacer l’icône système.
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            guard let self else { return }
            defer { self.finishOperation() }
            let moved = await icon.move(across: layout)
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            await self.readIcons()
            guard !Task.isCancelled else { return }
            guard moved, let updated = self.icons.first(where: { $0.id == icon.id }),
                  updated.hiddenWhenCollapsed == shouldHide else {
                self.notice = "Déplacement refusé. Essayez avec ⌘ dans la barre du Mac."
                return
            }
            self.assign(updated, to: group)
        }
    }

    private func assign(_ icon: MenuIcon, to group: MenuIconGroup) {
        var keys = hiddenKeys
        if group == .hidden { keys.insert(icon.key) }
        else { keys.remove(icon.key) }
        saveHidden(keys)
        notice = nil
    }

    private func saveHidden(_ keys: Set<String>) {
        guard keys != hiddenKeys else { return }
        hiddenKeys = keys
        defaults.set(keys.filter { !$0.hasPrefix("session:") }.sorted(), forKey: Self.hiddenKey)
    }

    private func expand() {
        if chevron == nil {
            chevron = item("Tiroir.chevron", length: NSStatusItem.squareLength)
            divider = item("Tiroir.divider", length: 0)
            divider?.button?.image = nil
            divider?.button?.isEnabled = false
            divider?.button?.setAccessibilityElement(false)
        }
        divider?.length = 0
        setChevron("chevron.right", label: "Replier les icônes à gauche du chevron")
        notice = nil
        state = .expanded
    }

    private func collapse() {
        guard let layout, layout.canCollapse else {
            notice = "Placez le chevron à gauche de Tiroir avec ⌘, puis actualisez."
            return
        }
        // Un espace invisible repousse les icônes hors écran. Le chevron garde sa taille.
        divider?.length = 10_000
        setChevron("chevron.down", label: "Afficher la mini-barre. Clic droit pour organiser les icônes.")
        notice = nil
        state = .collapsed
        defaults.set(state.rawValue, forKey: Self.key)
    }

    private func item(_ name: String, length: CGFloat) -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: length)
        item.autosaveName = name
        item.button?.target = self
        item.button?.action = #selector(pressed(_:))
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        return item
    }

    private func setChevron(_ symbol: String, label: String) {
        let button = chevron?.button
        button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        button?.setAccessibilityLabel(label)
        button?.toolTip = label
    }

    @objc private func pressed(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            strip.dismiss()
            manage?()
        } else if strip.isVisible {
            strip.dismiss()
        } else if state == .expanded || !CGPreflightScreenCaptureAccess() || event?.modifierFlags.contains(.option) == true {
            toggle()
            if notice != nil { manage?() }
        } else {
            showStrip()
        }
    }

    func showStrip() {
        guard state == .collapsed, CGPreflightScreenCaptureAccess() else { return }
        let hidden = collapsedWindowIDs
        if let hidden, !hidden.isSubset(of: Set(icons.map(\.id))) {
            // Une app lancée ou quittée pendant le repli a modifié la rangée.
            expand()
            restoration?.cancel()
            restoration = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                guard let self else { return }
                await self.readIcons()
                guard !Task.isCancelled else { return }
                self.collapse()
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                self.presentStrip(hidden: self.collapsedWindowIDs)
            }
        } else {
            presentStrip(hidden: hidden)
        }
    }

    // macOS peut redistribuer les icônes autour de l’encoche quand la barre se replie.
    private var collapsedWindowIDs: Set<CGWindowID>? {
        guard let spacer = divider?.button?.window?.frame, spacer.width > 100,
              let primary = NSScreen.screens.first, let screen = chevron?.button?.window?.screen,
              let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        let current = list.compactMap { info -> CGWindowID? in
            guard info[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.statusWindow)),
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.width > 0, frame.width < screen.frame.width / 2,
                  frame.maxX <= spacer.minX, frame.midX > spacer.minX - screen.frame.width,
                  abs(frame.midY - (primary.frame.maxY - spacer.midY)) < 3,
                  abs(frame.height - spacer.height) < 5 else { return nil }
            return info[kCGWindowNumber as String] as? CGWindowID
        }
        return Set(current)
    }

    private func presentStrip(hidden: Set<CGWindowID>?) {
        guard state == .collapsed, let button = chevron?.button else { return }
        let items = icons.filter {
            (hidden?.contains($0.id) ?? $0.hiddenWhenCollapsed) && !hiddenKeys.contains($0.key)
        }
        strip.show(items, at: button, manage: { [weak self] in self?.manage?() },
                   select: { [weak self] icon, shift in self?.activate(icon, shift: shift) })
    }

    private func activate(_ icon: MenuIcon, shift: Bool) {
        guard state == .collapsed, !busy else { return }
        if let openShelf, let button = chevron?.button, icon.matchesStatusItem(PocketShelf.statusName) {
            openShelf(button)
            return
        }
        if let openTool, let button = chevron?.button, let tool = icon.tool {
            openTool(tool, shift, button)
            return
        }
        // Révéler les vraies fenêtres avant le clic, puis vérifier à nouveau la cible.
        expand()
        guard AXIsProcessTrusted() else {
            defaults.set(state.rawValue, forKey: Self.key)
            notice = "Autorisez le déplacement pour ouvrir une icône depuis la mini-barre."
            manage?()
            return
        }
        restoration?.cancel()
        restoration = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
            guard let self, let layout = self.layout, icon.activate(in: layout, shift: shift) else {
                self?.notice = "Cette icône a changé de place ou n’est plus disponible."
                self?.manage?()
                return
            }
            do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
            if self.state == .expanded { self.collapse() }
        }
    }

    var layout: MenuBarLayout? {
        guard state == .expanded, let primary = NSScreen.screens.first,
              let divider = divider?.button?.window, divider.frame.width < 100,
              let main = main?.window, let chevron = chevron?.button?.window, let screen = chevron.screen,
              main.screen == screen, [main, chevron].allSatisfy({ $0.isVisible && screen.frame.intersects($0.frame) })
        else { return nil }
        func rect(_ frame: CGRect) -> CGRect {
            CGRect(x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
        }
        return MenuBarLayout(screen: rect(screen.frame), divider: rect(divider.frame),
                             chevron: rect(chevron.frame), main: rect(main.frame))
    }
}

struct MenuBarLayout: Equatable {
    let screen: CGRect
    let divider: CGRect
    let chevron: CGRect
    let main: CGRect

    var canCollapse: Bool {
        divider.maxX <= min(chevron.minX, main.minX) && abs(divider.midY - chevron.midY) < 3 &&
            screen.contains(CGPoint(x: divider.midX, y: divider.midY))
    }

    func destination(for frame: CGRect, movingRight: Bool) -> CGPoint {
        let margin = max(6, frame.width / 2)
        return CGPoint(x: movingRight ? divider.maxX + margin : divider.minX - margin, y: divider.midY)
    }

    func isIcon(_ frame: CGRect) -> Bool {
        guard frame.width > 0, frame.width < screen.width / 2,
              abs(frame.midY - divider.midY) < 3, abs(frame.height - divider.height) < 5,
              screen.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return false }
        return ![divider, chevron, main].contains { $0.contains(CGPoint(x: frame.midX, y: frame.midY)) }
    }
}

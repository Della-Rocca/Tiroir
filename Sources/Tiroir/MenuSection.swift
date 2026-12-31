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
    var canHover: () -> Bool = { true }
    var openTool: ((Tool, Bool, NSStatusBarButton) -> Void)?
    var openShelf: ((NSStatusBarButton) -> Void)?
    @Published private(set) var hiddenKeys: Set<String>
    var compactableItems: () -> [NSStatusItem] = { [] }
    private var foldedOrder: FoldedIconOrder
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
        foldedOrder = FoldedIconOrder(defaults: defaults)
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
        strip.stopTracking()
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

    @discardableResult
    private func readIcons() async -> Bool {
        guard CGPreflightScreenCaptureAccess() else { icons = []; return false }
        // Une autre icône peut apparaître pendant la lecture des aperçus.
        for _ in 0..<2 {
            guard let layout, layout.canCollapse else {
                notice = "Placez le chevron à gauche de Tiroir avec ⌘, puis actualisez."
                return false
            }
            do {
                let results = try await MenuIcon.read(in: layout)
                try Task.checkCancellation()
                guard self.layout == layout else { continue }
                icons = foldedOrder.sorted(results)
                notice = results.isEmpty ? "Aucune icône détectée. Actualisez la barre." : nil
                return true
            } catch { break }
        }
        if !Task.isCancelled { notice = "Impossible de lire la barre des menus. Actualisez pour réessayer." }
        return false
    }

    func move(_ source: MenuIcon, to group: MenuIconGroup, at index: Int?) {
        guard state == .expanded, !busy, source.movable else { return }
        guard let icon = icons.first(where: { $0.id == source.id && $0.key == source.key && $0.movable }) else {
            notice = "Cette icône a changé. Actualisez la barre."
            return
        }
        let placement = MenuIconPlacement.plan(for: icon, group: group, index: index, icons: icons)
        switch placement {
        case .unchanged: return
        case .folded:
            assign(icon, to: group, at: index)
            return
        default: break
        }
        guard AXIsProcessTrusted() else {
            notice = "Autorisez le déplacement ou glissez l’icône avec ⌘ dans la barre du Mac."
            return
        }
        busy = true
        loading = false
        notice = nil
        operation?.cancel()
        operation = Task { [weak self] in
            guard let self else { return }
            defer { self.finishOperation() }
            do {
                try await Task.sleep(for: .milliseconds(90))
                let moved = try await self.performMove(icon, placement: placement)
                try await Task.sleep(for: .milliseconds(230))
                guard await self.readIcons(), !Task.isCancelled else { return }
                guard moved, let updated = self.icons.first(where: { $0.id == icon.id }),
                      updated.hiddenWhenCollapsed == (group != .visible), placement.matches(updated, in: self.icons) else {
                    self.notice = "Déplacement refusé. Essayez avec ⌘ dans la barre du Mac."
                    return
                }
                self.assign(updated, to: group, at: index)
            } catch { return }
        }
    }

    private func performMove(_ icon: MenuIcon, placement: MenuIconPlacement) async throws -> Bool {
        guard let initial = layout, let source = icon.position(in: initial) else { return false }
        var reduced: [(NSStatusItem, CGFloat)] = []
        defer { for (item, length) in reduced { item.length = length } }

        // Réserver de la place à droite de l’encoche sans retirer ni recréer les icônes épinglées.
        if !source.onScreen || placement.neighbor?.position(in: initial)?.onScreen == false {
            for item in compactableItems() {
                guard let name = item.autosaveName, !icon.matchesStatusItem(name),
                      placement.neighbor?.matchesStatusItem(name) != true else { continue }
                reduced.append((item, item.length))
                item.length = 0
            }
            try await Task.sleep(for: .milliseconds(220))
        }
        guard let current = layout, let position = icon.position(in: current), position.onScreen else { return false }
        let end: CGPoint
        switch placement {
        case .beside(let neighbor, let after):
            guard let other = neighbor.position(in: current), other.onScreen else { return false }
            end = current.destination(for: position.frame, beside: other.frame, after: after)
        case .across:
            end = current.destination(for: position.frame, movingRight: icon.hiddenWhenCollapsed)
        default: return false
        }
        let sent = await icon.move(in: current, to: end)
        if !reduced.isEmpty { try await Task.sleep(for: .milliseconds(180)) }
        return sent
    }

    private func assign(_ icon: MenuIcon, to group: MenuIconGroup, at index: Int?) {
        var keys = hiddenKeys
        if group == .hidden { keys.insert(icon.key) }
        else { keys.remove(icon.key) }
        saveHidden(keys)
        if let index, group != .visible {
            foldedOrder.place(icon, in: group, at: index, icons: icons, hiddenKeys: keys)
            icons = foldedOrder.sorted(icons)
        }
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
            if let button = chevron?.button {
                strip.track(button) { [weak self] in
                    guard let self, self.canHover(), !self.busy, !self.loading else { return }
                    self.showStrip(hover: true)
                }
            }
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
        button?.toolTip = symbol == "chevron.down" ? nil : label
    }

    @objc private func pressed(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            strip.dismiss()
            manage?()
        } else if state == .expanded || !CGPreflightScreenCaptureAccess() || event?.modifierFlags.contains(.option) == true {
            toggle()
            if notice != nil { manage?() }
        } else if strip.isVisible {
            if !strip.fromHover { strip.dismiss() }
        } else {
            showStrip()
        }
    }

    func showStrip() { showStrip(hover: false) }

    private func showStrip(hover: Bool) {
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
                self.presentStrip(hidden: self.collapsedWindowIDs, hover: hover)
            }
        } else {
            presentStrip(hidden: hidden, hover: hover)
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

    private func presentStrip(hidden: Set<CGWindowID>?, hover: Bool) {
        guard state == .collapsed, let button = chevron?.button else { return }
        let items = icons.filter {
            (hidden?.contains($0.id) ?? $0.hiddenWhenCollapsed) && !hiddenKeys.contains($0.key)
        }
        strip.show(items, at: button, hover: hover,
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
        return CGPoint(x: movingRight ? chevron.maxX + margin : divider.minX - margin, y: divider.midY)
    }

    func destination(for frame: CGRect, beside other: CGRect, after: Bool) -> CGPoint {
        // À mi-largeur macOS hésite entre les deux emplacements. Viser l’intérieur du côté choisi.
        let inset = min(other.width, frame.width) / 5
        let x = after ? other.maxX - inset : other.minX + inset
        return CGPoint(x: x, y: divider.midY)
    }

    func isIcon(_ frame: CGRect) -> Bool {
        guard frame.width > 0, frame.width < screen.width / 2,
              abs(frame.midY - divider.midY) < 3, abs(frame.height - divider.height) < 5,
              screen.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return false }
        return ![divider, chevron, main].contains { $0.contains(CGPoint(x: frame.midX, y: frame.midY)) }
    }
}

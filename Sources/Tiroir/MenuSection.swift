import AppKit

/// La position du trait, enregistrée par macOS, détermine quelles icônes sont repliées.
@MainActor
final class MenuSection: NSObject, ObservableObject {
    enum State: String { case disabled, expanded, collapsed }

    @Published private(set) var state: State = .disabled
    @Published private(set) var notice: String?
    private let defaults: UserDefaults
    private static let key = "menu.section"
    private weak var main: NSStatusBarButton?
    private var manage: (() -> Void)?
    private var chevron: NSStatusItem?
    private var divider: NSStatusItem?
    private var restoration: Task<Void, Never>?

    init(defaults: UserDefaults) {
        self.defaults = defaults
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
                    if self?.layout?.canCollapse == true { self?.collapse(); return }
                }
            }
        }
    }

    func uninstall() {
        restoration?.cancel()
        restoration = nil
        for item in [divider, chevron].compactMap({ $0 }) {
            NSStatusBar.system.removeStatusItem(item)
        }
        divider = nil
        chevron = nil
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
        case .expanded: collapse()
        case .collapsed: expand()
        }
        defaults.set(state.rawValue, forKey: Self.key)
    }

    private func expand() {
        if chevron == nil {
            chevron = item("Tiroir.chevron", length: NSStatusItem.squareLength)
            divider = item("Tiroir.divider", length: 10)
        }
        divider?.length = 10
        let label = "Maintenez ⌘ et glissez les icônes à masquer à gauche du trait."
        let line = NSImage(size: NSSize(width: 2, height: 15), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1).fill()
            return true
        }
        line.isTemplate = true
        divider?.button?.isEnabled = true
        divider?.button?.image = line
        divider?.button?.setAccessibilityLabel("Séparateur des icônes")
        divider?.button?.toolTip = label
        setChevron("chevron.right", label: "Masquer les icônes à gauche du trait")
        notice = nil
        state = .expanded
    }

    private func collapse() {
        guard let layout, layout.canCollapse else {
            notice = "Avec la touche ⌘, faites glisser le trait à gauche du chevron et de Tiroir."
            return
        }
        // Agrandir uniquement le séparateur. Le chevron et Tiroir doivent rester accessibles.
        divider?.button?.image = nil
        divider?.button?.isEnabled = false
        divider?.button?.toolTip = nil
        divider?.length = 10_000
        setChevron("chevron.left", label: "Afficher les icônes masquées")
        notice = nil
        state = .collapsed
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
        button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button?.setAccessibilityLabel(label)
        button?.toolTip = label
    }

    @objc private func pressed(_ sender: NSStatusBarButton) {
        if sender === divider?.button || NSApp.currentEvent?.type == .rightMouseUp ||
            NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            manage?()
        } else {
            toggle()
            if notice != nil { manage?() }
        }
    }

    // Les fenêtres de la barre fournies par Core Graphics partent du haut de l’écran principal.
    var layout: MenuBarLayout? {
        guard state == .expanded, let primary = NSScreen.screens.first,
              let divider = divider?.button?.window, divider.frame.width < 100, let screen = divider.screen,
              let main = main?.window, let chevron = chevron?.button?.window,
              main.screen == screen, chevron.screen == screen,
              [divider, main, chevron].allSatisfy({ $0.isVisible && screen.frame.intersects($0.frame) })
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

    var canCollapse: Bool { divider.maxX <= min(chevron.minX, main.minX) }

    func isIcon(_ frame: CGRect) -> Bool {
        guard frame.width > 0, frame.width < screen.width / 2,
              abs(frame.midY - divider.midY) < 3, abs(frame.height - divider.height) < 5,
              screen.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return false }
        return ![divider, chevron, main].contains { $0.contains(CGPoint(x: frame.midX, y: frame.midY)) }
    }
}

import AppKit
import ScreenCaptureKit

enum MenuIconGroup: String, CaseIterable {
    case visible = "Barre des menus"
    case mini = "Mini-barre"
    case hidden = "Masquées"
}

struct MenuIcon: Identifiable {
    let id: CGWindowID
    let key: String
    let frame: CGRect
    let title: String
    let image: NSImage
    let hiddenWhenCollapsed: Bool
    let movable: Bool

    func group(hiddenKeys: Set<String>) -> MenuIconGroup {
        guard hiddenWhenCollapsed else { return .visible }
        return hiddenKeys.contains(key) ? .hidden : .mini
    }

    var tool: Tool? {
        Tool.utilities.first { matchesStatusItem("Tiroir.\($0)") }
    }

    func matchesStatusItem(_ name: String) -> Bool {
        key == "com.apple.controlcenter/\(name)" || key == "local.tiroir.macos/\(name)"
    }

    /// Sur les versions récentes de macOS, le Centre de contrôle héberge aussi les icônes des autres apps.
    @MainActor static func read(in layout: MenuBarLayout) async throws -> [MenuIcon] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        let windows = content.windows.filter {
            $0.windowLayer == Int(CGWindowLevelForKey(.statusWindow)) && layout.isIcon($0.frame)
        }.sorted { $0.frame.midX < $1.frame.midX }
        var icons = [MenuIcon]()
        let identities = windows.map { ($0.owningApplication?.bundleIdentifier ?? "") + "/" + ($0.title ?? "") }
        let counts = Dictionary(grouping: identities, by: { $0 }).mapValues(\.count)
        for (index, window) in windows.enumerated() {
            try Task.checkCancellation()
            let name = window.title ?? ""
            let app = window.owningApplication
            let owner = app?.bundleIdentifier ?? ""
            let label = label(for: name, owner: owner == "com.apple.controlcenter" ? nil : app?.applicationName,
                              index: index)
            let key = identity(owner: owner, name: name, id: window.windowID, duplicate: counts[identities[index]] != 1)
            let image = await thumbnail(window) ?? fallbackIcon(name: name, app: app, index: index)
            icons.append(MenuIcon(id: window.windowID, key: key, frame: window.frame, title: label, image: image,
                                  hiddenWhenCollapsed: window.frame.midX < layout.divider.midX,
                                  movable: !["Clock", "BentoBox-0", "AudioVideoModule"].contains(name)))
        }
        return icons
    }

    static func identity(owner: String, name: String, id: CGWindowID, duplicate: Bool) -> String {
        // Une position ou un numéro générique du Centre de contrôle peut désigner une autre app demain.
        if duplicate || owner.isEmpty || (owner == "com.apple.controlcenter" && (name.isEmpty || name.hasPrefix("Item-"))) {
            return "session:\(id)"
        }
        return owner + "/" + name
    }

    @MainActor private static func fallbackIcon(name: String, app: SCRunningApplication?, index: Int) -> NSImage {
        if let app, app.bundleIdentifier != "com.apple.controlcenter",
           let icon = NSRunningApplication(processIdentifier: app.processID)?.icon { return icon }
        let symbol = name == PocketShelf.statusName ? PocketShelf.icon
            : Tool.utilities.first { name == "Tiroir.\($0)" }?.icon ?? "\(index + 1).circle"
        return NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSApp.applicationIconImage
    }

    static func label(for name: String, owner: String?, index: Int) -> String {
        if let tool = Tool.utilities.first(where: { "Tiroir.\($0)" == name }) { return tool.menuTitle }
        switch name {
        case PocketShelf.statusName: return PocketShelf.title
        case "Clock": return "Horloge"
        case "BentoBox-0": return "Centre de contrôle"
        case "WiFi": return "Wi-Fi"
        case "AudioVideoModule": return "Micro et caméra"
        case "NowPlaying": return "Lecture en cours"
        case "Sound": return "Son"
        case "Battery": return "Batterie"
        case "FocusModes": return "Concentration"
        default:
            if let owner, !owner.isEmpty { return owner }
            return name.isEmpty || name.hasPrefix("Item-") ? "Icône \(index + 1)" : name
        }
    }

    @MainActor private static func thumbnail(_ window: SCWindow) async -> NSImage? {
        // Une icône sous l’encoche peut encore être capturée quand isOnScreen vaut false.
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.width = Int(window.frame.width * 2)
        config.height = Int(window.frame.height * 2)
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        else { return nil }
        return NSImage(cgImage: image, size: window.frame.size)
    }
}

extension MenuIcon {
    // macOS garde les fenêtres sous l’encoche dans la liste des icônes, sans accepter de clic dessus.
    struct Position {
        let frame: CGRect
        let onScreen: Bool
    }

    func position(in layout: MenuBarLayout) -> Position? {
        guard let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?.first,
              info[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.statusWindow)),
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let current = CGRect(dictionaryRepresentation: bounds), layout.isIcon(current),
              hiddenWhenCollapsed == (current.midX < layout.divider.midX) else { return nil }
        return Position(frame: current, onScreen: info[kCGWindowIsOnscreen as String] as? Bool == true)
    }

    @MainActor func move(in layout: MenuBarLayout, to end: CGPoint) async -> Bool {
        guard movable, layout.canCollapse, AXIsProcessTrusted(), CGPreflightScreenCaptureAccess(),
              NSEvent.pressedMouseButtons == 0, NSApp.isActive, layout.screen.contains(end),
              let current = position(in: layout), current.onScreen,
              Self.isAtFront(id, frame: current.frame) else { return false }
        let start = CGPoint(x: current.frame.midX, y: current.frame.midY)
        let drag = Self.commandDrag(from: start, to: end)
        guard !drag.isEmpty, let cursor = CGEvent(source: nil)?.location else { return false }
        // Un glissement commencé doit toujours se terminer, même si le panneau se ferme.
        for event in drag {
            // Le Centre de contrôle doit avoir fini de déplacer les voisins avant le relâchement.
            if event.type == .leftMouseUp { try? await Task.sleep(for: .milliseconds(90)) }
            event.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(16))
        }
        if let location = CGEvent(source: nil)?.location,
           hypot(location.x - end.x, location.y - end.y) < 3 {
            CGWarpMouseCursorPosition(cursor)
        }
        return true
    }

    /// La fenêtre peut avoir changé de place ou disparu depuis la création de la mini-barre.
    @MainActor func activate(in layout: MenuBarLayout, shift: Bool) -> Bool {
        guard AXIsProcessTrusted(), CGPreflightScreenCaptureAccess(), NSEvent.pressedMouseButtons == 0,
              let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?.first,
              info[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.statusWindow)),
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let current = CGRect(dictionaryRepresentation: bounds), layout.isIcon(current) else { return false }
        if info[kCGWindowIsOnscreen as String] as? Bool != true {
            // Une icône sous l’encoche ne reçoit pas de clic par coordonnées.
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t else { return false }
            return Self.pressMenuItem(of: pid, at: current)
        }
        guard Self.isAtFront(id, frame: current) else { return false }
        let point = CGPoint(x: current.midX, y: current.midY)
        let source = CGEventSource(stateID: .combinedSessionState)
        guard let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown,
                                 mouseCursorPosition: point, mouseButton: .left),
              let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp,
                               mouseCursorPosition: point, mouseButton: .left) else { return false }
        for event in [down, up] {
            event.flags = shift ? .maskShift : []
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            event.post(tap: .cghidEventTap)
        }
        return true
    }

    private static func pressMenuItem(of pid: pid_t, at frame: CGRect) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
            return value
        }
        guard let bar = attribute(kAXExtrasMenuBarAttribute, of: app), CFGetTypeID(bar) == AXUIElementGetTypeID(),
              let items = attribute(kAXChildrenAttribute, of: bar as! AXUIElement) as? [AXUIElement] else { return false }
        for item in items {
            var position = CGPoint.zero
            var size = CGSize.zero
            guard let point = attribute(kAXPositionAttribute, of: item), CFGetTypeID(point) == AXValueGetTypeID(),
                  AXValueGetValue(point as! AXValue, .cgPoint, &position), position == frame.origin,
                  let dimensions = attribute(kAXSizeAttribute, of: item), CFGetTypeID(dimensions) == AXValueGetTypeID(),
                  AXValueGetValue(dimensions as! AXValue, .cgSize, &size), size == frame.size else { continue }
            return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
        }
        return false
    }

    private static func isAtFront(_ id: CGWindowID, frame: CGRect) -> Bool {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        for info in windows {
            guard let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds),
                  rect.contains(CGPoint(x: frame.midX, y: frame.midY)) else { continue }
            return info[kCGWindowNumber as String] as? CGWindowID == id && rect == frame
        }
        return false
    }

    static func commandDrag(from start: CGPoint, to end: CGPoint) -> [CGEvent] {
        let steps = min(24, max(8, Int(ceil(abs(end.x - start.x) / 12))))
        var events = [CGEvent]()
        var previous = start
        let source = CGEventSource(stateID: .combinedSessionState)
        let number = Int64.random(in: 1...Int64(Int32.max))
        for index in 0...(steps + 1) {
            let ratio = CGFloat(min(index, steps)) / CGFloat(steps)
            let point = CGPoint(x: start.x + (end.x - start.x) * ratio, y: start.y + (end.y - start.y) * ratio)
            let type: CGEventType = index == 0 ? .leftMouseDown : index > steps ? .leftMouseUp : .leftMouseDragged
            guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                      mouseCursorPosition: point, mouseButton: .left) else { return [] }
            event.flags = .maskCommand
            event.setIntegerValueField(.mouseEventNumber, value: number)
            // Les deltas de souris sont entiers. Arrondir les positions évite de perdre des pixels à chaque pas.
            event.setIntegerValueField(.mouseEventDeltaX, value: Int64(point.x.rounded() - previous.x.rounded()))
            event.setIntegerValueField(.mouseEventDeltaY, value: Int64(point.y.rounded() - previous.y.rounded()))
            events.append(event)
            previous = point
        }
        return events
    }
}

enum MenuIconPlacement {
    case unchanged, folded, across
    case beside(MenuIcon, after: Bool)

    var neighbor: MenuIcon? {
        if case .beside(let icon, _) = self { return icon }
        return nil
    }

    // Le rang de dépôt est calculé dans la rangée sans l’icône soulevée.
    static func plan(for icon: MenuIcon, group: MenuIconGroup, index: Int?, icons: [MenuIcon]) -> Self {
        guard group == .visible else { return icon.hiddenWhenCollapsed ? .folded : .across }
        guard let index else { return icon.hiddenWhenCollapsed ? .across : .unchanged }
        let visible = icons.filter { !$0.hiddenWhenCollapsed }
        let others = visible.filter { $0.id != icon.id }
        let end = others.lastIndex(where: { $0.movable }).map { $0 + 1 } ?? 0
        let rank = min(max(0, index), end)
        let oldRank = visible.firstIndex { $0.id == icon.id }
        if oldRank == rank { return .unchanged }
        if rank > 0 && (oldRank ?? -1) < rank { return .beside(others[rank - 1], after: true) }
        if rank < end { return .beside(others[rank], after: false) }
        return .across
    }

    func matches(_ icon: MenuIcon, in icons: [MenuIcon]) -> Bool {
        switch self {
        case .across: return true // Le changement de côté est vérifié par l’appelant.
        case .beside(let reference, let after):
            guard !icon.hiddenWhenCollapsed, let other = icons.first(where: { $0.id == reference.id }) else { return false }
            return after == (icon.frame.midX > other.frame.midX)
        case .unchanged, .folded: return false
        }
    }
}

import AppKit
import ScreenCaptureKit

/// Uniquement les fenêtres des icônes sur l’écran du séparateur. Les images restent en mémoire.
struct MenuIcon: Identifiable {
    let id: CGWindowID
    let frame: CGRect
    let title: String
    let image: NSImage
    let hiddenWhenCollapsed: Bool
    let movable: Bool

    @MainActor static func read(in layout: MenuBarLayout) async throws -> [MenuIcon] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let windows = content.windows.filter {
            $0.windowLayer == Int(CGWindowLevelForKey(.statusWindow)) && layout.isIcon($0.frame)
        }.sorted { $0.frame.midX < $1.frame.midX }
        var icons = [MenuIcon]()
        for (index, window) in windows.enumerated() {
            try Task.checkCancellation()
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let config = SCStreamConfiguration()
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            config.width = Int(window.frame.width * 2)
            config.height = Int(window.frame.height * 2)
            guard let cgImage = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            else { continue }
            let name = window.title ?? ""
            let label: String
            switch name {
            case "Clock": label = "Horloge"
            case "BentoBox-0": label = "Centre de contrôle"
            case "WiFi": label = "Wi-Fi"
            case "AudioVideoModule": label = "Micro et caméra"
            default:
                if let app = window.owningApplication, app.bundleIdentifier != "com.apple.controlcenter" {
                    label = app.applicationName
                } else {
                    label = "Icône \(index + 1)"
                }
            }
            icons.append(MenuIcon(id: window.windowID, frame: window.frame, title: label,
                                  image: NSImage(cgImage: cgImage, size: window.frame.size),
                                  hiddenWhenCollapsed: window.frame.midX < layout.divider.midX,
                                  movable: !["Clock", "BentoBox-0", "AudioVideoModule"].contains(name)))
        }
        return icons
    }
}

extension MenuIcon {
    /// Ne transporte une icône que si elle est encore à la même place et au premier plan.
    @MainActor func move(across layout: MenuBarLayout) async -> Bool {
        guard movable, layout.canCollapse, layout.isIcon(frame),
              hiddenWhenCollapsed == (frame.midX < layout.divider.midX), AXIsProcessTrusted(),
              CGPreflightScreenCaptureAccess(), NSEvent.pressedMouseButtons == 0,
              NSApp.isActive, isAtFront else { return false }
        let start = CGPoint(x: frame.midX, y: frame.midY)
        let end = CGPoint(x: hiddenWhenCollapsed ? layout.divider.maxX : layout.divider.minX,
                          y: layout.divider.midY)
        let drag = Self.commandDrag(from: start, to: end)
        guard !drag.isEmpty, let cursor = CGEvent(source: nil)?.location else { return false }
        // Un glissement commencé doit toujours se terminer, même si le panneau se ferme.
        for event in drag {
            event.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(16))
        }
        if let location = CGEvent(source: nil)?.location,
           hypot(location.x - end.x, location.y - end.y) < 3 {
            CGWarpMouseCursorPosition(cursor)
        }
        return true
    }

    private var isAtFront: Bool {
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
        let steps = 8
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

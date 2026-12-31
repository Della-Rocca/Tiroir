import AppKit
import SwiftUI

@MainActor
final class PocketShelf {
    nonisolated static let title = "Volet de dépôt"
    nonisolated static let icon = "tray.and.arrow.down"
    nonisolated static let statusName = "Tiroir.shelf"

    var prefersPanel: () -> Bool = { false }
    var willPresent: (() -> Void)?
    var isVisible: Bool { panel?.isVisible == true }
    var anchor: ((NSScreen) -> NSView?)?
    private weak var dropButton: NSStatusBarButton?
    private let pocket: Pocket
    private var panel: NSPanel?
    private var host: NSHostingView<PocketShelfView>?
    private var monitor: Any?
    private var timer: Timer?
    private var lastChange = 0
    private var dragging = false
    private var targeted = false
    private var waitingForFirstDrop = false
    private var manuallyPlaced = false
    private var dismissal: Task<Void, Never>?
    @Published private(set) var items: [URL] = []

    init(pocket: Pocket) { self.pocket = pocket }

    func start() {
        guard monitor == nil else { return }
        lastChange = NSPasteboard(name: .drag).changeCount
        // N’observer que la souris des autres apps. Aucun accès au presse-papiers général.
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self else { return }
            if event.type == .leftMouseUp {
                self.finishTracking()
            } else if event.type == .leftMouseDown {
                self.lastChange = NSPasteboard(name: .drag).changeCount
                self.watchDrag()
            } else if self.timer == nil {
                self.watchDrag()
            }
        }
    }

    private func watchDrag() {
        guard timer == nil, items.isEmpty || panel?.isVisible != true, !prefersPanel() else { return }
        // Le Finder peut prendre en charge les événements après le début du glisser.
        let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                guard NSEvent.pressedMouseButtons & 1 != 0 else { self.finishTracking(); return }
                self.inspect(NSPasteboard(name: .drag))
            }
        }
        timer.tolerance = 0.012
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func inspect(_ board: NSPasteboard) {
        if board.changeCount != lastChange {
            // Les formats peuvent arriver après le changement de compteur.
            guard let types = board.types, !types.isEmpty else { return }
            lastChange = board.changeCount
            dragging = types.contains(.fileURL) && FileDrop.canAccept(board, for: .pocket)
            if !dragging { closeIfEmpty(); return }
        }
        guard dragging, !targeted, let screen = currentScreen else { return }
        // Un dépôt explicite sur une icône reste possible.
        if prefersPanel() {
            closeIfEmpty()
            return
        }
        if panel?.isVisible != true || (items.isEmpty && panel?.screen != screen) { present(on: screen) }
    }

    func finishTracking() {
        timer?.invalidate()
        timer = nil
        dragging = false
        if !targeted { closeIfEmpty() }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        close()
    }

    func toggle(at button: NSStatusBarButton) {
        guard !isVisible else { close(); return }
        dismissal?.cancel()
        waitingForFirstDrop = items.isEmpty
        dropButton = button
        manuallyPlaced = false
        present(on: button.window?.screen ?? currentScreen)
    }

    func enter(at button: NSStatusBarButton? = nil) {
        if let button { dropButton = button }
        dismissal?.cancel()
        targeted = true
        present(on: currentScreen)
    }

    func exit() {
        targeted = false
        refresh()
        dismissal?.cancel()
        dismissal = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            if self?.dragging == false { self?.closeIfEmpty() }
        }
    }

    func endDrag() {
        dragging = false
        targeted = false
        closeIfEmpty()
        refresh()
    }

    @discardableResult
    func accept(_ board: NSPasteboard) -> Bool {
        let urls = FileDrop.read(board, for: .pocket, pocket: pocket)
        stage(urls)
        endDrag()
        if !items.isEmpty { present(on: currentScreen) }
        return !urls.isEmpty
    }

    func stage(_ urls: [URL]) {
        if !urls.isEmpty { waitingForFirstDrop = false }
        var seen = Set(items)
        items.append(contentsOf: urls.filter { seen.insert($0).inserted })
    }

    func fold() {
        guard !items.isEmpty else { return }
        pocket.add(items)
        clear()
    }

    func clear() {
        waitingForFirstDrop = false
        items.removeAll()
        endDrag()
    }

    func remove(_ url: URL) {
        items.removeAll { $0 == url }
        closeIfEmpty()
        refresh()
    }

    func close() {
        waitingForFirstDrop = false
        dismissal?.cancel()
        targeted = false
        finishTracking()
        dropButton = nil
        panel?.orderOut(nil)
    }

    private func closeIfEmpty() {
        // Un clic dans le Finder peut simplement compléter la sélection en cours.
        if items.isEmpty && !waitingForFirstDrop {
            dropButton = nil
            panel?.orderOut(nil)
        }
    }

    private var currentScreen: NSScreen? {
        NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    }

    private var view: PocketShelfView {
        PocketShelfView(pocket: pocket, items: items, targeted: targeted,
                        fold: { [weak self] in self?.fold() },
                        clear: { [weak self] in self?.clear() },
                        remove: { [weak self] in self?.remove($0) },
                        close: { [weak self] in self?.close() },
                        move: { [weak self] in self?.manuallyPlaced = true })
    }

    private func refresh() {
        host?.rootView = view
    }

    static func topLeft(in bounds: NSRect, button: NSRect?, width: CGFloat) -> NSPoint {
        let right = bounds.maxX - width - 8
        let x = button.map { ($0.midX - width / 2).rounded() } ?? right
        return NSPoint(x: max(bounds.minX + 8, min(right, x)),
                       y: min(bounds.maxY, button?.minY ?? bounds.maxY) - 6)
    }

    private func present(on screen: NSScreen?) {
        guard let screen else { return }
        if !isVisible { willPresent?() }
        if panel == nil {
            let frame = NSRect(origin: .zero, size: PocketShelfView.size)
            let panel = NSPanel(contentRect: frame,
                                styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.title = Self.title
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.isMovable = true
            panel.isMovableByWindowBackground = false
            panel.canHide = false
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            let target = ShelfDropTarget(frame: frame)
            target.shelf = self
            target.registerForDraggedTypes(FileDrop.types)
            let host = NSHostingView(rootView: view)
            host.sizingOptions = []
            host.frame = frame
            host.autoresizingMask = [.width, .height]
            target.addSubview(host)
            panel.contentView = target
            self.host = host
            self.panel = panel
        }
        refresh()
        guard let panel else { return }
        if !manuallyPlaced || panel.screen != screen {
            manuallyPlaced = false
            let button = [dropButton, anchor?(screen)].compactMap { $0 }.first {
                $0.window?.isVisible == true && $0.window?.frame.intersects(screen.frame) == true
            }
            let rect = button.flatMap { $0.window?.convertToScreen($0.convert($0.bounds, to: nil)) }
            panel.setFrameTopLeftPoint(Self.topLeft(in: screen.visibleFrame, button: rect, width: panel.frame.width))
        }
        panel.orderFrontRegardless()
    }
}

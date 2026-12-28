import AppKit
import SwiftUI

struct ShotState: Equatable {
    var crop: CGRect
    var marks: [ShotMark] = []
}

struct ShotHistory {
    private(set) var current: ShotState
    private var past: [ShotState] = []
    private var future: [ShotState] = []

    init(bounds: CGRect) { current = ShotState(crop: bounds) }
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    mutating func commit(_ state: ShotState) {
        guard state != current else { return }
        past.append(current)
        if past.count > 100 { past.removeFirst() }
        future.removeAll()
        current = state
    }

    mutating func undo() {
        guard let previous = past.popLast() else { return }
        future.append(current)
        current = previous
    }

    mutating func redo() {
        guard let next = future.popLast() else { return }
        past.append(current)
        current = next
    }
}

@MainActor
final class ShotEditor: NSObject, ObservableObject, NSWindowDelegate {
    let source: Captures.Shot
    let renderer: ShotRenderer
    private let board: NSPasteboard
    private let pins: ShotPins
    private var window: EditorWindow?
    weak var canvas: ShotCanvas?
    weak var noticePanel: CaptureNotice?
    var onClose: ((ShotEditor) -> Void)?
    var onChange: (() -> Void)?
    var toPocket: ((Data) throws -> Void)?
    @Published private(set) var history: ShotHistory
    @Published private(set) var tool = MarkTool.select
    @Published private(set) var selected: UUID?
    @Published var color = NSColor(srgbRed: 0.96, green: 0.23, blue: 0.18, alpha: 1)
    @Published var width: CGFloat = 5
    @Published var filterStrength: CGFloat = 12
    @Published var fontSize: CGFloat = 32
    @Published var filled = false
    @Published var zoom: CGFloat = 1
    @Published var sample: String?
    @Published private(set) var notice: String?
    @Published private(set) var reading = false
    private var cached: Data?
    private var feedback: Task<Void, Never>?
    private var revision = 0

    init(shot: Captures.Shot, board: NSPasteboard, pins: ShotPins) throws {
        self.source = shot
        self.board = board
        self.pins = pins
        renderer = try ShotRenderer(png: shot.png)
        history = ShotHistory(bounds: renderer.bounds)
        super.init()
        if renderer.bounds.width < 850 {
            width = 3
            fontSize = 22
        }
    }

    var state: ShotState { history.current }
    var selection: ShotMark? { state.marks.first { $0.id == selected } }
    var effectiveTool: MarkTool { selection?.tool ?? tool }
    var isOpen: Bool { window?.isVisible == true || window?.isMiniaturized == true }

    func open() {
        if window == nil {
            let frame = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1200, height: 800)
            let preferredWidth = min(1050, max(940, state.crop.width * 0.6 + 110))
            let size = CGSize(width: min(preferredWidth, frame.width - 32),
                              height: min(max(490, state.crop.height * 0.6 + 190), frame.height * 0.85))
            let win = EditorWindow(contentRect: CGRect(origin: .zero, size: size),
                                   styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                   backing: .buffered, defer: false)
            win.editor = self
            win.delegate = self
            win.title = source.isScrolling ? "Capture défilante" : "Capture"
            win.titleVisibility = .hidden
            win.toolbarStyle = .unified
            win.isReleasedWhenClosed = false
            win.acceptsMouseMovedEvents = true
            win.contentMinSize = NSSize(width: 650, height: 310)
            let host = NSHostingController(rootView: ShotEditorView(editor: self))
            host.sizingOptions = []
            win.contentViewController = host
            win.setContentSize(size)
            win.center()
            window = win
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        if let canvas { window?.makeFirstResponder(canvas) }
    }

    func suspend() -> Bool {
        guard window?.isVisible == true, window?.isMiniaturized == false else { return false }
        canvas?.finishText()
        window?.orderOut(nil)
        return true
    }

    func restoreAfterCapture() { window?.orderFront(nil) }

    func close() { window?.performClose(nil) }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        canvas?.finishText()
        return output() != nil
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        onClose?(self)
    }

    func choose(_ next: MarkTool) {
        canvas?.finishText()
        canvas?.cancelGesture()
        tool = next
        selected = nil
        if let canvas {
            window?.makeFirstResponder(canvas)
            window?.invalidateCursorRects(for: canvas)
        }
    }

    func select(_ id: UUID?) {
        selected = id
        canvas?.needsDisplay = true
        guard let mark = selection else { return }
        color = mark.color
        if mark.tool.isFilter { filterStrength = mark.width }
        else { width = mark.width }
        fontSize = mark.fontSize
        filled = mark.filled
    }

    func makeMark(at point: CGPoint) -> ShotMark {
        let lastNumber = state.marks.last { $0.tool == .number }?.number ?? 0
        return ShotMark(tool: tool, points: [point], color: color,
                        width: tool.isFilter ? filterStrength : width,
                        number: lastNumber + 1, fontSize: fontSize, filled: filled)
    }

    func replace(_ mark: ShotMark) {
        var next = state
        if let index = next.marks.firstIndex(where: { $0.id == mark.id }) {
            next.marks[index] = mark
        } else {
            next.marks.append(mark)
        }
        commit(next)
        select(mark.id)
    }

    func setStyle(_ change: (inout ShotMark) -> Void) {
        guard var mark = selection else { return }
        change(&mark)
        replace(mark)
    }

    func deleteSelection() {
        guard let selected else { return }
        var next = state
        next.marks.removeAll { $0.id == selected }
        select(nil)
        commit(next)
    }

    func duplicate() {
        guard let old = selection else { return }
        let shifted = old.points.map { CGPoint(x: $0.x + 14, y: $0.y + 14) }
        let copy = ShotMark(tool: old.tool, points: shifted, color: old.color, width: old.width,
                            text: old.text, number: old.number, fontSize: old.fontSize, filled: old.filled)
        replace(copy)
    }

    func moveSelection(dx: CGFloat, dy: CGFloat) {
        setStyle { mark in mark.points = mark.points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) } }
    }

    func crop(to rect: CGRect) {
        let clipped = rect.standardized.intersection(state.crop)
        guard !clipped.isEmpty else { return }
        // Round both edges independently after converting the gesture back to source pixels.
        let x = clipped.minX.rounded(), y = clipped.minY.rounded()
        let region = CGRect(x: x, y: y, width: clipped.maxX.rounded() - x, height: clipped.maxY.rounded() - y)
        guard region.width >= 2, region.height >= 2 else { return }
        var next = state
        next.crop = region
        choose(.select)
        commit(next)
    }

    func reset() {
        choose(.select)
        commit(ShotState(crop: renderer.bounds))
    }

    func undo() {
        canvas?.finishText()
        canvas?.cancelGesture()
        guard history.canUndo else { return }
        let old = state.crop
        history.undo()
        selected = nil
        changed(from: old)
    }

    func redo() {
        canvas?.finishText()
        canvas?.cancelGesture()
        guard history.canRedo else { return }
        let old = state.crop
        history.redo()
        selected = nil
        changed(from: old)
    }

    private func commit(_ next: ShotState) {
        guard next != state else { return }
        let old = state.crop
        history.commit(next)
        changed(from: old)
    }

    private func changed(from crop: CGRect) {
        cached = nil
        revision += 1
        notice = nil
        onChange?()
        if state.crop != crop {
            sample = nil
            canvas?.fit()
        }
        canvas?.needsDisplay = true
    }

    func output() -> Data? {
        canvas?.finishText()
        if let cached { return cached }
        if state.marks.isEmpty && state.crop == renderer.bounds { return source.png }
        do {
            let data = try renderer.png(marks: state.marks, crop: state.crop)
            cached = data
            return data
        } catch {
            report("Impossible de préparer cette image.")
            return nil
        }
    }

    func report(_ message: String) {
        feedback?.cancel()
        notice = message
        feedback = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2.6)) } catch { return }
            self?.notice = nil
        }
    }

    func copyPNG() {
        guard let png = output() else { return }
        board.clearContents()
        report(board.setData(png, forType: .png) ? "Image copiée." : "Copie impossible.")
    }

    func copyColor() {
        guard let sample else { return }
        board.clearContents()
        report(board.setString(sample, forType: .string) ? "\(sample) copié." : "Copie impossible.")
    }

    func saveAs() {
        guard let data = output() else { return }
        if let message = Captures.savePNG(data) { report(message) }
    }

    func save() {
        guard let data = output() else { return }
        let destination = UserDefaults.standard.string(forKey: "capture.destination")
            .flatMap(CaptureDestination.init(rawValue:)) ?? .downloads
        do {
            let directory = try FileManager.default.url(for: destination.directory, in: .userDomainMask,
                                                        appropriateFor: nil, create: true)
            _ = try Captures.writePNG(data, to: directory)
            report("Image enregistrée.")
        } catch {
            report("Enregistrement impossible. Vérifiez le dossier dans les réglages de Capture.")
        }
    }

    func pin() {
        guard let png = output() else { return }
        do {
            try pins.pin(png)
            report("Capture épinglée.")
        } catch { report("Impossible d’épingler l’image.") }
    }

    func pocket() {
        guard let png = output(), let toPocket else { return }
        do {
            try toPocket(png)
            report("Image ajoutée à Poche.")
        } catch { report("Impossible d’ajouter l’image à Poche.") }
    }

    func recognize() {
        guard !reading, let data = output() else { return }
        reading = true
        let expected = revision
        Task {
            defer { reading = false }
            let settings = OCRSettings()
            let text = try? settings.formatted(await settings.read(data))
            guard expected == revision, isOpen else { return }
            guard let text, !text.isEmpty else { report("Aucun texte détecté."); return }
            board.clearContents()
            guard board.setString(text, forType: .string) else { report("Copie impossible."); return }
            noticePanel?.show("Texte copié", text: text)
        }
    }
}

private final class EditorWindow: NSWindow {
    weak var editor: ShotEditor?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let editor, event.modifierFlags.contains(.command),
              let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        if firstResponder is NSTextView && !["w", "s"].contains(key) {
            return super.performKeyEquivalent(with: event)
        }
        switch key {
        case "c", "s":
            let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
            guard modifiers == .command || (key == "s" && modifiers == [.command, .shift]) else {
                return super.performKeyEquivalent(with: event)
            }
            guard !event.isARepeat else { return true }
            if key == "c" { editor.copyPNG() }
            else if modifiers.contains(.shift) { editor.saveAs() }
            else { editor.save() }
        case "w": editor.close()
        case "z": event.modifierFlags.contains(.shift) ? editor.redo() : editor.undo()
        case "d": editor.duplicate()
        case "0": editor.canvas?.fit()
        case "+", "=": editor.canvas?.zoom(by: 1.25)
        case "-": editor.canvas?.zoom(by: 0.8)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}

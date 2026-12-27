import SwiftUI

struct EditorSurface: NSViewRepresentable {
    let editor: ShotEditor

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = EditorScroll()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.backgroundColor = NSColor.underPageBackgroundColor
        let canvas = ShotCanvas(editor: editor)
        scroll.documentView = canvas
        editor.canvas = canvas
        return scroll
    }

    // Only gestures and actual document changes invalidate the bitmap, never a color sample.
    func updateNSView(_ scroll: NSScrollView, context: Context) {}
}

private final class EditorScroll: NSScrollView {
    private var previousSize = CGSize.zero
    override func layout() {
        super.layout()
        let size = contentSize
        guard size != previousSize, size.width > 0, size.height > 0 else { return }
        previousSize = size
        (documentView as? ShotCanvas)?.resized()
    }
}

final class ShotCanvas: NSView, NSTextViewDelegate {
    private let editor: ShotEditor
    private var scale: CGFloat = 1
    private var fitToWindow = true
    private var start: CGPoint?
    private var draft: ShotMark?
    private var original: ShotMark?
    private var handle: Int?
    private var textInput: NSTextView?
    private var editing: ShotMark?
    private var tracking: NSTrackingArea?
    private var panOrigin: CGPoint?
    private var holdingSpace = false
    private var imageFrame = CGRect.zero
    private let margin: CGFloat = 22

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private var crop: CGRect { editor.state.crop }
    private var displayScale: CGFloat { window?.backingScaleFactor ?? 1 }

    init(editor: ShotEditor) {
        self.editor = editor
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityLabel("Image à annoter")
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil else { return }
            self.fit()
            self.window?.makeFirstResponder(self)
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        resized()
    }

    func resized() {
        guard window != nil else { return }
        if fitToWindow { fit() } else { layoutImage(scale: editor.zoom / displayScale) }
    }

    func fit(whole: Bool = false) {
        guard let size = enclosingScrollView?.contentSize, size.width > margin * 2, size.height > margin * 2 else { return }
        let sx = (size.width - 2 * margin) / crop.width
        let sy = (size.height - 2 * margin) / crop.height
        let tall = !whole && (editor.source.isScrolling || crop.height > crop.width * 2)
        fitToWindow = !whole
        layoutImage(scale: min(1, tall ? sx : min(sx, sy)), top: true)
    }

    func zoom(by multiplier: CGFloat, around location: CGPoint? = nil) {
        finishText()
        fitToWindow = false
        let factor = max(0.01, min(12, scale * displayScale * multiplier))
        layoutImage(scale: factor / displayScale, around: location)
    }

    private func layoutImage(scale newScale: CGFloat, top: Bool = false, around location: CGPoint? = nil) {
        guard let scroll = enclosingScrollView, newScale > 0 else { return }
        let viewport = scroll.contentSize
        let anchor = location ?? CGPoint(x: visibleRect.midX, y: visibleRect.midY)
        let offset = CGPoint(x: anchor.x - visibleRect.minX, y: anchor.y - visibleRect.minY)
        let preserved = sourcePoint(anchor)
        scale = newScale
        let width = crop.width * scale, height = crop.height * scale
        let size = CGSize(width: max(viewport.width, ceil(width + 2 * margin)),
                          height: max(viewport.height, ceil(height + 2 * margin)))
        imageFrame = CGRect(x: floor((size.width - width) / 2), y: floor((size.height - height) / 2),
                            width: width, height: height)
        if frame.size != size { setFrameSize(size) }
        let target = viewPoint(preserved)
        scroll.contentView.scroll(to: top ? .zero : CGPoint(x: target.x - offset.x, y: target.y - offset.y))
        scroll.reflectScrolledClipView(scroll.contentView)
        needsDisplay = true
        if let mark = editing { positionText(mark) }
        let factor = newScale * displayScale
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil, abs(self.editor.zoom - factor) > 0.0001 else { return }
            self.editor.zoom = factor
        }
    }

    func sourcePoint(_ location: CGPoint) -> CGPoint {
        CGPoint(x: crop.minX + (location.x - imageFrame.minX) / scale,
                y: crop.minY + (location.y - imageFrame.minY) / scale)
    }

    func viewPoint(_ location: CGPoint) -> CGPoint {
        CGPoint(x: imageFrame.minX + (location.x - crop.minX) * scale,
                y: imageFrame.minY + (location.y - crop.minY) * scale)
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, around: convert(event.locationInWindow, from: nil))
    }

    override func resetCursorRects() {
        addCursorRect(visibleRect, cursor: holdingSpace ? .openHand :
                       editor.tool == .select ? .arrow : editor.tool == .text ? .iBeam : .crosshair)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseMoved, .activeInKeyWindow],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = sourcePoint(convert(event.locationInWindow, from: nil))
        if crop.contains(point), let hex = editor.renderer.hex(at: point), editor.sample != hex {
            editor.sample = hex
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        NSColor.underPageBackgroundColor.setFill()
        dirtyRect.fill()
        let region = dirtyRect.intersection(imageFrame)
        guard !region.isEmpty else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: imageFrame.minX, y: imageFrame.minY)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -crop.minX, y: -crop.minY)
        context.clip(to: crop)
        context.interpolationQuality = scale > 1 ? .none : .high

        var marks = editor.state.marks
        if let editing { marks.removeAll { $0.id == editing.id } }
        if let draft, draft.tool != .crop {
            if let index = marks.firstIndex(where: { $0.id == draft.id }) { marks[index] = draft }
            else { marks.append(draft) }
        }
        let visible = CGRect(origin: sourcePoint(region.origin),
                             size: CGSize(width: region.width / scale, height: region.height / scale))
        editor.renderer.draw(in: context, marks: marks, visible: visible)
        if let draft, draft.tool == .crop {
            context.addRect(crop)
            context.addRect(draft.bounds)
            context.setFillColor(NSColor.black.withAlphaComponent(0.55).cgColor)
            context.fillPath(using: .evenOdd)
            outline(draft.bounds, in: context)
        } else if editor.tool == .select, editing == nil, let mark = draft ?? editor.selection {
            outline(mark.bounds.insetBy(dx: -3 / scale, dy: -3 / scale), in: context)
            for point in handles(mark) {
                let radius = 4 / scale
                let circle = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
                context.setFillColor(NSColor.white.cgColor)
                context.fillEllipse(in: circle)
                context.setStrokeColor(NSColor.controlAccentColor.cgColor)
                context.strokeEllipse(in: circle)
            }
        }
    }

    private func outline(_ rect: CGRect, in context: CGContext) {
        context.setLineWidth(1 / scale)
        context.setStrokeColor(NSColor.white.cgColor)
        context.stroke(rect)
        context.setLineDash(phase: 0, lengths: [5 / scale, 4 / scale])
        context.setStrokeColor(NSColor.controlAccentColor.cgColor)
        context.stroke(rect)
        context.setLineDash(phase: 0, lengths: [])
    }

    private func handles(_ mark: ShotMark) -> [CGPoint] {
        guard mark.points.count == 2, mark.tool != .pen else { return [] }
        let a = mark.points[0], b = mark.points[1]
        if [.arrow, .line, .measure].contains(mark.tool) { return [a, b] }
        return [a, b, CGPoint(x: a.x, y: b.y), CGPoint(x: b.x, y: a.y)]
    }

    override func mouseDown(with event: NSEvent) {
        finishText()
        window?.makeFirstResponder(self)
        cancelGesture()
        if holdingSpace {
            panOrigin = event.locationInWindow
            NSCursor.closedHand.set()
            return
        }
        let location = convert(event.locationInWindow, from: nil)
        guard imageFrame.contains(location) else { editor.select(nil); return }
        let point = sourcePoint(location)
        start = point
        switch editor.tool {
        case .select:
            if let mark = editor.selection, let index = handles(mark).firstIndex(where: {
                hypot($0.x - point.x, $0.y - point.y) < 8 / scale
            }) {
                handle = index
                original = mark
            } else {
                let hit = editor.state.marks.last { $0.contains(point, tolerance: 5 / scale) }
                editor.select(hit?.id)
                if event.clickCount == 2, let hit, hit.tool == .text { beginText(hit) }
                else { original = hit }
            }
        case .number:
            editor.replace(editor.makeMark(at: point))
        case .text:
            beginText(editor.makeMark(at: point))
        default:
            editor.select(nil)
            draft = editor.makeMark(at: point)
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        if let panOrigin, let scroll = enclosingScrollView {
            let p = event.locationInWindow
            scroll.contentView.scroll(to: CGPoint(x: visibleRect.minX - p.x + panOrigin.x,
                                                  y: visibleRect.minY + p.y - panOrigin.y))
            scroll.reflectScrolledClipView(scroll.contentView)
            self.panOrigin = p
            return
        }
        guard let start else { return }
        autoscroll(with: event)
        var point = sourcePoint(convert(event.locationInWindow, from: nil))
        point.x = min(crop.maxX, max(crop.minX, point.x))
        point.y = min(crop.maxY, max(crop.minY, point.y))
        if var mark = original {
            switch handle {
            case let index? where index == 0 || index == 1: mark.points[index] = point
            case 2: mark.points[0].x = point.x; mark.points[1].y = point.y
            case 3: mark.points[1].x = point.x; mark.points[0].y = point.y
            default:
                mark.points = mark.points.map {
                    CGPoint(x: $0.x + point.x - start.x, y: $0.y + point.y - start.y)
                }
            }
            draft = mark
        } else if var mark = draft {
            if mark.tool == .pen {
                mark.points.append(point)
            } else {
                let dx = point.x - start.x, dy = point.y - start.y
                if event.modifierFlags.contains(.shift) {
                    if [.arrow, .line, .measure].contains(mark.tool) {
                        let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
                        point = CGPoint(x: start.x + hypot(dx, dy) * cos(angle),
                                        y: start.y + hypot(dx, dy) * sin(angle))
                    } else {
                        let side = min(abs(dx), abs(dy))
                        point = CGPoint(x: start.x + (dx < 0 ? -side : side), y: start.y + (dy < 0 ? -side : side))
                    }
                }
                mark.points = [start, point]
            }
            draft = mark
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { cancelGesture() }
        guard let mark = draft else { return }
        if mark.tool == .crop { editor.crop(to: mark.bounds) }
        else if mark.tool == .pen || original != nil || (mark.points.count == 2 &&
            hypot(mark.points[1].x - mark.points[0].x, mark.points[1].y - mark.points[0].y) * scale > 2) {
            editor.replace(mark)
        }
    }

    func cancelGesture() {
        draft = nil
        original = nil
        start = nil
        handle = nil
        panOrigin = nil
        needsDisplay = true
    }

    private func beginText(_ mark: ShotMark) {
        editing = mark
        let input = NSTextView()
        input.isRichText = false
        input.isAutomaticQuoteSubstitutionEnabled = false
        input.backgroundColor = .textBackgroundColor
        input.textColor = .textColor
        input.insertionPointColor = .textColor
        input.textContainerInset = NSSize(width: 4, height: 3)
        input.string = mark.text
        input.delegate = self
        input.allowsUndo = true
        input.isVerticallyResizable = true
        input.textContainer?.widthTracksTextView = true
        textInput = input
        addSubview(input)
        positionText(mark)
        window?.makeFirstResponder(input)
        input.selectAll(nil)
    }

    private func positionText(_ mark: ShotMark) {
        guard let input = textInput, let point = mark.points.first else { return }
        let p = viewPoint(point)
        let size = max(13, mark.fontSize * scale)
        let width = min(max(180, imageFrame.maxX - p.x), visibleRect.width - 12)
        input.font = .systemFont(ofSize: size, weight: .semibold)
        input.frame = CGRect(x: min(p.x, visibleRect.maxX - width - 5), y: min(p.y, visibleRect.maxY - size * 1.6 - 12),
                             width: width, height: ceil(size * 1.5 + 9))
    }

    func finishText(cancel: Bool = false) {
        guard let input = textInput, var mark = editing else { return }
        editing = nil
        textInput = nil
        input.delegate = nil
        let value = input.string
        input.removeFromSuperview()
        if window?.firstResponder == nil || window?.firstResponder == input { window?.makeFirstResponder(self) }
        if !cancel && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            mark.text = value
            editor.replace(mark)
        }
        needsDisplay = true
    }

    func textDidEndEditing(_ notification: Notification) { finishText() }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            finishText()
            window?.makeFirstResponder(self)
        case #selector(NSResponder.cancelOperation(_:)):
            finishText(cancel: true)
            window?.makeFirstResponder(self)
        default: return false
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 48: editor.copyColor()
        case 51, 117: editor.deleteSelection()
        case 53:
            if draft != nil { cancelGesture() }
            else if editor.selected != nil || editor.tool != .select { editor.choose(.select) }
            else { editor.close() }
        case 49:
            holdingSpace = true
            window?.invalidateCursorRects(for: self)
        case 123: editor.moveSelection(dx: -step, dy: 0)
        case 124: editor.moveSelection(dx: step, dy: 0)
        case 125: editor.moveSelection(dx: 0, dy: step)
        case 126: editor.moveSelection(dx: 0, dy: -step)
        case 36:
            if let mark = editor.selection, mark.tool == .text { beginText(mark) }
        default:
            if !event.modifierFlags.contains(.control),
               let key = event.charactersIgnoringModifiers?.lowercased(),
               let tool = MarkTool.allCases.first(where: { $0.shortcut == key }) {
                editor.choose(tool)
            } else { super.keyDown(with: event) }
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            holdingSpace = false
            window?.invalidateCursorRects(for: self)
        } else { super.keyUp(with: event) }
    }
}

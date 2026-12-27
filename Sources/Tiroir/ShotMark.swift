import AppKit
import CoreText

enum MarkTool: CaseIterable, Sendable {
    case select, arrow, text, measure, rectangle, blur, pen, number, ellipse, line, highlight, pixelate, cover, crop

    var isFilter: Bool { self == .blur || self == .pixelate }
}

struct ShotMark: Identifiable, Equatable {
    let id = UUID()
    var tool: MarkTool
    var points: [CGPoint]
    var color: NSColor
    var width: CGFloat
    var text: String = ""
    var number: Int = 1
    var fontSize: CGFloat = 32
    var filled: Bool = false

    var bounds: CGRect {
        let geometry = geometry
        var rect = geometry.fill?.boundingBoxOfPath ?? .null
        if let stroke = geometry.stroke {
            rect = rect.union(stroke.copy(strokingWithWidth: strokeWidth, lineCap: .round,
                                          lineJoin: .round, miterLimit: 0).boundingBoxOfPath)
        }
        if let label = geometry.label {
            rect = rect.union(label.bounds)
        }
        return rect.isNull ? pointBounds : rect
    }

    func contains(_ point: CGPoint, tolerance: CGFloat) -> Bool {
        guard point.x.isFinite, point.y.isFinite else { return false }
        let tolerance = tolerance.isFinite ? max(0, tolerance) : 0
        let geometry = geometry
        if let fill = geometry.fill {
            if fill.contains(point) { return true }
            if tolerance > 0, fill.copy(strokingWithWidth: 2 * tolerance, lineCap: .round,
                                       lineJoin: .round, miterLimit: 0).contains(point) { return true }
        }
        if let stroke = geometry.stroke,
           stroke.copy(strokingWithWidth: strokeWidth + 2 * tolerance, lineCap: .round,
                       lineJoin: .round, miterLimit: 0).contains(point) { return true }
        if tool != .number, let label = geometry.label,
           label.bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point) { return true }
        guard geometry.fill == nil, geometry.stroke == nil, geometry.label == nil,
              !pointBounds.isNull else { return false }
        let rect = pointBounds
        return point.x >= rect.minX - tolerance && point.x <= rect.maxX + tolerance
            && point.y >= rect.minY - tolerance && point.y <= rect.maxY + tolerance
    }

    func draw(in context: CGContext) {
        switch tool {
        case .select, .crop, .blur, .pixelate: return
        default: break
        }

        let geometry = geometry
        let pigment = color.usingColorSpace(.deviceRGB) ?? .black
        let ink: NSColor
        switch tool {
        case .highlight:
            ink = pigment.withAlphaComponent(pigment.alphaComponent * 0.32)
        case .cover, .number:
            ink = pigment.withAlphaComponent(1)
        default:
            ink = pigment
        }

        context.saveGState()
        defer { context.restoreGState() }
        context.setBlendMode(.normal)
        context.setAlpha(1)
        if let fill = geometry.fill {
            context.beginPath()
            context.setFillColor(ink.cgColor)
            context.addPath(fill)
            context.fillPath()
        }
        if let stroke = geometry.stroke {
            context.beginPath()
            context.setStrokeColor(ink.cgColor)
            context.setLineWidth(strokeWidth)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.setLineDash(phase: 0, lengths: [])
            context.addPath(stroke)
            context.strokePath()
        }
        guard let label = geometry.label else { return }
        switch tool {
        case .number:
            label.draw(in: context, ink: ink.contrastingInk)
        case .measure:
            let path = CGPath(roundedRect: label.bounds, cornerWidth: label.layout.lineHeight / 3,
                              cornerHeight: label.layout.lineHeight / 3, transform: nil)
            context.beginPath()
            context.setFillColor(NSColor(white: 0.10, alpha: 0.94).cgColor)
            context.addPath(path)
            context.fillPath()
            label.draw(in: context, ink: .white)
        case .text:
            label.draw(in: context, ink: ink, halo: ink.contrastingInk.withAlphaComponent(0.85))
        default: break
        }
    }

    private struct Geometry {
        var fill: CGPath?
        var stroke: CGPath?
        var label: Label?
    }

    private var strokeWidth: CGFloat {
        width.isFinite ? max(1, width) : 1
    }

    private var textSize: CGFloat {
        fontSize.isFinite ? max(1, fontSize) : 32
    }

    private var pointBounds: CGRect {
        let relevantPoints: ArraySlice<CGPoint>
        switch tool {
        case .pen: relevantPoints = points[...]
        case .text, .number: relevantPoints = points.prefix(1)
        default: relevantPoints = points.prefix(2)
        }
        return relevantPoints.reduce(.null) { bounds, point in
            guard point.x.isFinite, point.y.isFinite else { return bounds }
            return bounds.union(CGRect(origin: point, size: .zero))
        }
    }

    private var geometry: Geometry {
        guard let start = points.first, start.x.isFinite, start.y.isFinite else { return Geometry() }
        let end = points.dropFirst().first ?? start
        switch tool {
        case .pen:
            return lineGeometry(points)
        case .number:
            let layout = TextLayout(String(number), size: textSize, weight: .bold)
            let radius = max(layout.size.width / 2 + textSize * 0.28, textSize * 0.72, strokeWidth)
            let circle = CGRect(x: start.x - radius, y: start.y - radius,
                                width: 2 * radius, height: 2 * radius)
            let label = Label(layout: layout, bounds: circle, centered: true)
            return Geometry(fill: CGPath(ellipseIn: circle, transform: nil), label: label)
        case .text:
            guard !text.isEmpty else { return Geometry() }
            let layout = TextLayout(text, size: textSize, weight: .semibold)
            let padding = ceil(max(1, textSize * 0.04))
            let rect = CGRect(origin: start, size: CGSize(width: layout.size.width + 2 * padding,
                                                          height: layout.size.height + 2 * padding))
            return Geometry(label: Label(layout: layout, bounds: rect, centered: false))
        default: break
        }

        guard end.x.isFinite, end.y.isFinite else { return Geometry() }
        switch tool {
        case .line:
            return lineGeometry([start, end])
        case .arrow, .measure:
            return directionalGeometry(from: start, to: end)
        case .rectangle, .ellipse, .select, .blur, .pixelate, .crop, .highlight, .cover:
            let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                              width: abs(end.x - start.x), height: abs(end.y - start.y))
            if rect.isEmpty {
                if (tool == .rectangle || tool == .ellipse) && !filled {
                    return lineGeometry([start, end])
                }
                return Geometry()
            }
            let path = tool == .ellipse ? CGPath(ellipseIn: rect, transform: nil)
                                        : CGPath(rect: tool == .cover ? rect.integral : rect, transform: nil)
            if (tool == .rectangle || tool == .ellipse) && !filled {
                return Geometry(stroke: path)
            }
            return Geometry(fill: path)
        case .pen, .text, .number:
            return Geometry()
        }
    }

    private func lineGeometry(_ points: [CGPoint]) -> Geometry {
        guard let start = points.first, points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else {
            return Geometry()
        }
        guard points.dropFirst().contains(where: { $0 != start }) else {
            let radius = strokeWidth / 2
            let dot = CGRect(x: start.x - radius, y: start.y - radius, width: 2 * radius, height: 2 * radius)
            return Geometry(fill: CGPath(ellipseIn: dot, transform: nil))
        }
        let path = CGMutablePath()
        path.addLines(between: points)
        return Geometry(stroke: path)
    }

    private func directionalGeometry(from start: CGPoint, to end: CGPoint) -> Geometry {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length.isFinite, length > 0 else { return lineGeometry([start, end]) }

        let direction = CGVector(dx: dx / length, dy: dy / length)
        let normal = CGVector(dx: -direction.dy, dy: direction.dx)
        let path = CGMutablePath()
        if tool == .arrow {
            let headLength = min(length * 0.68, max(10, strokeWidth * 3.4))
            let headRadius = headLength * 0.53
            let shaftRadius = min(strokeWidth / 2, headRadius * 0.66)
            let neck = end.offset(along: direction, by: -headLength)
            path.addLines(between: [
                start.offset(along: normal, by: shaftRadius),
                neck.offset(along: normal, by: shaftRadius),
                neck.offset(along: normal, by: headRadius),
                end,
                neck.offset(along: normal, by: -headRadius),
                neck.offset(along: normal, by: -shaftRadius),
                start.offset(along: normal, by: -shaftRadius)
            ])
            path.closeSubpath()
            return Geometry(fill: path)
        }

        let cap = max(4, strokeWidth * 1.6)
        path.move(to: start)
        path.addLine(to: end)
        for endpoint in [start, end] {
            path.move(to: endpoint.offset(along: normal, by: -cap))
            path.addLine(to: endpoint.offset(along: normal, by: cap))
        }

        let distance = Double(length).formatted(.number.precision(.fractionLength(0...1)))
        let layout = TextLayout(distance + " px", size: textSize,
                                weight: .semibold)
        let size = CGSize(width: layout.size.width + layout.lineHeight * 0.8,
                          height: layout.size.height + layout.lineHeight * 0.2)
        let reverseNormal = normal.dy > 0 || (normal.dy == 0 && normal.dx < 0)
        let labelNormal = reverseNormal ? CGVector(dx: -normal.dx, dy: -normal.dy) : normal
        let clearance = abs(labelNormal.dx) * size.width / 2 + abs(labelNormal.dy) * size.height / 2
        let center = start.offset(along: direction, by: length / 2)
                          .offset(along: labelNormal, by: clearance + strokeWidth / 2 + 3)
        let box = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                         width: size.width, height: size.height)
        return Geometry(stroke: path, label: Label(layout: layout, bounds: box, centered: true))
    }
}

private struct Label {
    let layout: TextLayout
    let bounds: CGRect
    let centered: Bool

    func draw(in context: CGContext, ink: NSColor, halo: NSColor? = nil) {
        let x = bounds.midX - layout.size.width / 2
        let y = bounds.midY - layout.size.height / 2
        layout.draw(in: context, at: CGPoint(x: x, y: y), centered: centered, ink: ink, halo: halo)
    }
}

private struct TextLayout {
    private struct Line {
        let text: String
        let width: CGFloat
        let left: CGFloat
    }

    private let lines: [Line]
    private let font: CTFont
    private let ascent: CGFloat
    let lineHeight: CGFloat
    let size: CGSize

    init(_ text: String, size: CGFloat, weight: NSFont.Weight) {
        let systemFont = NSFont.systemFont(ofSize: size, weight: weight)
        let font = CTFontCreateWithName(systemFont.fontName as CFString, size, nil)
        self.font = font
        ascent = ceil(CTFontGetAscent(font))
        lineHeight = ascent + ceil(CTFontGetDescent(font) + max(0, CTFontGetLeading(font)))
        let attributes: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font]
        lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines).map { text in
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            let advance = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            let glyphs = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            let left = glyphs.isNull ? 0 : min(0, glyphs.minX)
            let right = glyphs.isNull ? advance : max(advance, glyphs.maxX)
            return Line(text: text, width: ceil(right - left), left: left)
        }
        self.size = CGSize(width: lines.map(\.width).max() ?? 0, height: lineHeight * CGFloat(lines.count))
    }

    func draw(in context: CGContext, at origin: CGPoint, centered: Bool, ink: NSColor, halo: NSColor?) {
        var attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink.cgColor
        ]
        if let halo {
            attributes[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] = halo.cgColor
            attributes[NSAttributedString.Key(kCTStrokeWidthAttributeName as String)] = -5
        }

        context.saveGState()
        defer { context.restoreGState() }
        // Core Text expects an upward y axis. Flip only the text around its top edge.
        context.translateBy(x: origin.x, y: origin.y)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        context.setTextDrawingMode(.fill)
        for (index, line) in lines.enumerated() where !line.text.isEmpty {
            let inset = centered ? (size.width - line.width) / 2 : 0
            context.textPosition = CGPoint(x: inset - line.left, y: -(ascent + CGFloat(index) * lineHeight))
            let value = NSAttributedString(string: line.text, attributes: attributes)
            CTLineDraw(CTLineCreateWithAttributedString(value), context)
        }
    }
}

private extension CGPoint {
    func offset(along vector: CGVector, by distance: CGFloat) -> CGPoint {
        CGPoint(x: x + vector.dx * distance, y: y + vector.dy * distance)
    }
}

private extension NSColor {
    var contrastingInk: NSColor {
        func linear(_ value: CGFloat) -> CGFloat {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }

        let rgb = usingColorSpace(.sRGB) ?? .black
        let luminance = 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent)
                      + 0.0722 * linear(rgb.blueComponent)
        return luminance > 0.179 ? .black : .white
    }
}

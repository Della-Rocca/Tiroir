import AppKit
import Testing
@testable import Tiroir

@Suite struct ShotMarkTests {
    @Test func reverseDragUsesNormalizedImageCoordinates() throws {
        let start = CGPoint(x: 70, y: 58)
        let end = CGPoint(x: 22, y: 14)
        let mark = ShotMark(tool: .rectangle, points: [start, end], color: .red, width: 4, filled: true)
        #expect(mark.bounds == CGRect(x: 22, y: 14, width: 48, height: 44))
        #expect(mark.contains(CGPoint(x: 42, y: 28), tolerance: 0))
        #expect(mark.contains(CGPoint(x: 20, y: 28), tolerance: 3))
        #expect(!mark.contains(CGPoint(x: 17, y: 28), tolerance: 3))

        let bitmap = try Bitmap()
        mark.draw(in: bitmap.context)
        #expect(bitmap.rgba(x: 42, y: 28) == [255, 0, 0, 255])
        #expect(bitmap.rgba(x: 42, y: 100)[3] == 0)
    }

    @Test func ellipseAndRectangleHitTestsFollowTheirGeometry() {
        let points = [CGPoint(x: 60, y: 52), CGPoint(x: 20, y: 20)]
        var mark = ShotMark(tool: .ellipse, points: points, color: .red, width: 4)
        #expect(mark.bounds == CGRect(x: 18, y: 18, width: 44, height: 36))
        #expect(mark.contains(CGPoint(x: 40, y: 20), tolerance: 0))
        #expect(!mark.contains(CGPoint(x: 40, y: 36), tolerance: 0))
        #expect(!mark.contains(CGPoint(x: 21, y: 21), tolerance: 0))
        mark.filled = true
        #expect(mark.contains(CGPoint(x: 40, y: 36), tolerance: 0))
        #expect(!mark.contains(CGPoint(x: 21, y: 21), tolerance: 0))
        mark.tool = .rectangle
        mark.filled = false
        #expect(mark.contains(CGPoint(x: 21, y: 21), tolerance: 0))
        #expect(!mark.contains(CGPoint(x: 40, y: 36), tolerance: 0))
    }

    @Test func penAndLineHitSegmentsAndRenderAnIsolatedPoint() throws {
        let start = CGPoint(x: 16, y: 20)
        let turn = CGPoint(x: 56, y: 20)
        let end = CGPoint(x: 56, y: 68)
        var mark = ShotMark(tool: .pen, points: [start, turn, end], color: .red, width: 4)
        #expect(mark.contains(CGPoint(x: 36, y: 23), tolerance: 2))
        #expect(mark.contains(CGPoint(x: 56, y: 40), tolerance: 0))
        #expect(!mark.contains(CGPoint(x: 36, y: 40), tolerance: 2))

        mark.tool = .line
        mark.points = [end, start]
        #expect(mark.contains(CGPoint(x: 36, y: 44), tolerance: 0))
        #expect(!mark.contains(CGPoint(x: 36, y: 20), tolerance: 2))

        mark.tool = .pen
        mark.points = [start, start]
        let bitmap = try Bitmap()
        mark.draw(in: bitmap.context)
        #expect(bitmap.rgba(x: 16, y: 20)[3] == 255)
        #expect(mark.contains(start, tolerance: 0))
        mark.points = []
        #expect(mark.bounds.isNull)
        #expect(!mark.contains(start, tolerance: 8))
    }

    @Test func arrowHeadAndMeasureCapsFollowTheDragDirection() throws {
        let start = CGPoint(x: 76, y: 50)
        let end = CGPoint(x: 24, y: 50)
        var mark = ShotMark(tool: .arrow, points: [start, end], color: .red, width: 5)
        let arrow = try Bitmap()
        mark.draw(in: arrow.context)
        #expect(arrow.rgba(x: 60, y: 50)[3] == 255)
        #expect(arrow.rgba(x: 38, y: 55)[3] == 255)
        #expect(arrow.rgba(x: 60, y: 55)[3] == 0)
        #expect(mark.bounds.minX == end.x)
        #expect(mark.contains(CGPoint(x: 38, y: 55), tolerance: 0))

        mark.tool = .measure
        let measure = try Bitmap()
        mark.draw(in: measure.context)
        #expect(measure.rgba(x: 24, y: 56) == [255, 0, 0, 255])
        #expect(measure.rgba(x: 76, y: 56) == [255, 0, 0, 255])
        #expect(measure.rgba(x: 50, y: 56)[3] == 0)
        #expect(measure.rgba(x: 50, y: 34)[3] > 170)
        #expect(mark.contains(CGPoint(x: 50, y: 34), tolerance: 0))
    }

    @Test func multilineTextIsUprightAndAnchoredAtTheTopLeft() throws {
        let mark = ShotMark(tool: .text, points: [CGPoint(x: 13, y: 11)], color: .black, width: 1,
                            text: "L\nLL", fontSize: 24)
        let bitmap = try Bitmap()
        mark.draw(in: bitmap.context)
        #expect(mark.bounds.origin == CGPoint(x: 13, y: 11))
        let rows = (0..<Bitmap.side).map { y in
            (0..<Bitmap.side).filter { x in
                let pixel = bitmap.rgba(x: x, y: y)
                return pixel[0] < 30 && pixel[3] > 200
            }.count
        }
        let first = try #require(rows.firstIndex { $0 > 0 })
        let last = try #require(rows.lastIndex { $0 > 0 })
        #expect(first >= 11)
        #expect(CGFloat(last) < mark.bounds.maxY)
        let firstEnd = try #require(rows[first...].firstIndex(of: 0))
        let second = try #require(rows[firstEnd...].firstIndex { $0 > 0 })
        // A capital L widens at the baseline when its glyph is upright.
        #expect(rows[first..<firstEnd].suffix(3).max()! > rows[first..<firstEnd].prefix(3).max()!)
        #expect(rows[second...last].suffix(3).max()! > rows[second...last].prefix(3).max()!)
        #expect(rows[second...last].max()! > rows[first..<firstEnd].max()!)
    }

    @Test func numberIsCenteredAndUsesInkThatContrastsWithItsDisk() throws {
        let center = CGPoint(x: 38, y: 40)
        let mark = ShotMark(tool: .number, points: [center], color: .black, width: 4,
                            number: 12, fontSize: 24)
        let bitmap = try Bitmap()
        mark.draw(in: bitmap.context)
        #expect(mark.bounds.midX == center.x)
        #expect(mark.bounds.midY == center.y)
        #expect(mark.contains(center, tolerance: 0))
        #expect(!mark.contains(CGPoint(x: mark.bounds.minX + 1, y: mark.bounds.minY + 1), tolerance: 0))
        #expect(bitmap.rgba(x: 38, y: 24) == [0, 0, 0, 255])
        #expect((29...49).contains { y in
            (23...53).contains { x in bitmap.rgba(x: x, y: y) == [255, 255, 255, 255] }
        })
    }

    @Test func highlightIsTranslucentAndCoverFullyMasksTheImage() throws {
        let points = [CGPoint(x: 55, y: 60), CGPoint(x: 15, y: 12)]
        var mark = ShotMark(tool: .highlight, points: points, color: .red.withAlphaComponent(0.5), width: 4)
        let highlight = try Bitmap()
        mark.draw(in: highlight.context)
        #expect((30...50).contains(highlight.rgba(x: 30, y: 30)[3]))

        mark.tool = .cover
        let covered = try Bitmap()
        covered.context.setFillColor(NSColor.blue.cgColor)
        covered.context.fill(CGRect(x: 0, y: 0, width: Bitmap.side, height: Bitmap.side))
        mark.draw(in: covered.context)
        #expect(covered.rgba(x: 30, y: 30) == [255, 0, 0, 255])
        #expect(covered.rgba(x: 10, y: 10) == [0, 0, 255, 255])
    }

    @Test func dynamicColorFollowsTheDrawingAppearance() throws {
        let color = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .blue : .red
        }
        let mark = ShotMark(tool: .cover, points: [CGPoint(x: 12, y: 12), CGPoint(x: 42, y: 42)],
                            color: color, width: 4)
        let light = try Bitmap()
        let dark = try Bitmap()
        let lightAppearance = try #require(NSAppearance(named: .aqua))
        let darkAppearance = try #require(NSAppearance(named: .darkAqua))
        lightAppearance.performAsCurrentDrawingAppearance { mark.draw(in: light.context) }
        darkAppearance.performAsCurrentDrawingAppearance { mark.draw(in: dark.context) }
        #expect(light.rgba(x: 20, y: 20) == [255, 0, 0, 255])
        #expect(dark.rgba(x: 20, y: 20) == [0, 0, 255, 255])
    }

    @Test func toolsWithoutInkKeepTheirSelectionGeometry() throws {
        let bitmap = try Bitmap()
        for tool in [MarkTool.select, .crop, .blur, .pixelate] {
            let mark = ShotMark(tool: tool, points: [CGPoint(x: 65, y: 67), CGPoint(x: 20, y: 25)],
                                color: .red, width: 4)
            #expect(mark.bounds == CGRect(x: 20, y: 25, width: 45, height: 42))
            #expect(mark.contains(CGPoint(x: 40, y: 40), tolerance: 0))
            #expect(!mark.contains(CGPoint(x: 5, y: 5), tolerance: 4))
            mark.draw(in: bitmap.context)
        }
        #expect(bitmap.rgba(x: 40, y: 40)[3] == 0)
    }
}

private struct Bitmap {
    static let side = 128
    let context: CGContext

    init() throws {
        context = try #require(CGContext(data: nil, width: Self.side, height: Self.side,
                                        bitsPerComponent: 8, bytesPerRow: Self.side * 4,
                                        space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.translateBy(x: 0, y: CGFloat(Self.side))
        context.scaleBy(x: 1, y: -1)
    }

    func rgba(x: Int, y: Int) -> [UInt8] {
        let offset = y * context.bytesPerRow + x * 4
        let data = context.data!.assumingMemoryBound(to: UInt8.self)
        return Array(UnsafeBufferPointer(start: data + offset, count: 4))
    }
}

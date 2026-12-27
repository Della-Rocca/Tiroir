import AppKit
import Testing
@testable import Tiroir

@MainActor
struct ShotEditorTests {
    private func editor(_ board: NSPasteboard, height: Int = 96) throws -> ShotEditor {
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 128, pixelsHigh: height, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        let context = try #require(NSGraphicsContext(bitmapImageRep: rep)).cgContext
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 128, height: height))
        let png = try #require(rep.representation(using: .png, properties: [:]))
        let shot = try Captures.Shot(png: png, isScrolling: height > 1000)
        return try ShotEditor(shot: shot, board: board, pins: ShotPins())
    }

    @Test func copyAndPocketUseSameFlattenedImageAndUndoRestoresSource() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = try editor(board)
        let source = editor.source.png
        #expect(editor.output() == source)
        editor.replace(ShotMark(tool: .cover, points: [.zero, .init(x: 35, y: 35)], color: .black, width: 1))
        let annotated = try #require(editor.output())
        #expect(annotated != source)
        editor.copyPNG()
        var received: Data?
        editor.toPocket = { received = $0 }
        editor.pocket()
        #expect(received == annotated)
        #expect(board.data(forType: .png) == annotated)
        editor.sample = "#4B368F"
        editor.copyColor()
        #expect(board.string(forType: .string) == "#4B368F")
        editor.undo()
        #expect(editor.output() == source)
        editor.redo()
        #expect(editor.output() == annotated)
        editor.reset()
        #expect(editor.output() == source)
        editor.undo()
        #expect(editor.output() == annotated)
    }

    @Test func laterFiltersCannotRestorePixelsInsideOpaqueMask() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = try editor(board)
        editor.replace(ShotMark(tool: .cover, points: [.init(x: 31.7, y: 33.3), .init(x: 62.1, y: 61.2)],
                                color: NSColor.black.withAlphaComponent(0.1), width: 5))
        for tool in [MarkTool.blur, .pixelate] {
            editor.replace(ShotMark(tool: tool, points: [.zero, .init(x: 90, y: 90)], color: .white, width: 8))
            let output = try ShotRenderer(png: #require(editor.output()))
            #expect(output.hex(at: .init(x: 31, y: 33)) == "#000000")
            #expect(output.hex(at: .init(x: 62, y: 61)) == "#000000")
            #expect(output.hex(at: .init(x: 50, y: 50)) == "#000000")
            #expect(output.hex(at: .init(x: 63, y: 61)) == "#FFFFFF")
        }
    }

    @Test func cropAlignsToPixelsAtBottomOfScrollingCapture() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = try editor(board, height: 30_000)
        editor.zoom = 0.175
        editor.replace(ShotMark(tool: .cover, points: [.init(x: 10, y: 29_970), .init(x: 30, y: 29_990)],
                                color: .black, width: 1))
        editor.crop(to: CGRect(x: 5 - 1e-8, y: 29_950 - 1e-8, width: 100 + 2e-8, height: 60))
        let output = try ShotRenderer(png: #require(editor.output()))
        #expect(output.bounds == CGRect(x: 0, y: 0, width: 100, height: 50))
        #expect(output.hex(at: .init(x: 5, y: 20)) == "#000000")
        #expect(output.hex(at: .init(x: 5, y: 19)) == "#FFFFFF")
        editor.undo()
        #expect(editor.state.crop == editor.renderer.bounds)
        #expect(editor.state.marks.count == 1)
        editor.redo()
        #expect(editor.state.crop.minY == 29_950)
        editor.crop(to: .zero)
        #expect(editor.state.crop.minY == 29_950)
    }

    @Test func selectionEditsAreUndoableAndBranchingClearsRedo() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = try editor(board)
        editor.choose(.number)
        let first = editor.makeMark(at: .init(x: 40, y: 34))
        editor.replace(first)
        #expect(editor.makeMark(at: .zero).number == 2)
        editor.duplicate()
        let copy = try #require(editor.selection)
        #expect(copy.id != first.id)
        editor.moveSelection(dx: 5, dy: -2)
        #expect(editor.selection?.points == [.init(x: 59, y: 46)])
        editor.setStyle { $0.fontSize = 48 }
        #expect(editor.selection?.fontSize == 48)
        editor.deleteSelection()
        #expect(editor.state.marks == [first])
        editor.undo()
        #expect(editor.state.marks.count == 2)
        editor.select(first.id)
        editor.moveSelection(dx: 4, dy: 2)
        #expect(!editor.history.canRedo)
        #expect(editor.selection?.points == [.init(x: 44, y: 36)])
    }

    @Test func choosingAFilterKeepsThePenWidthAndMeasureUsesSelectedFont() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = try editor(board)
        editor.width = 3
        editor.filterStrength = 16
        editor.choose(.blur)
        var mark = editor.makeMark(at: .zero)
        mark.points.append(.init(x: 50, y: 30))
        editor.replace(mark)
        #expect(mark.width == 16)
        editor.choose(.pen)
        #expect(editor.makeMark(at: .zero).width == 3)
        mark.tool = .measure
        mark.fontSize = 12
        let small = mark.bounds
        mark.fontSize = 48
        #expect(mark.bounds.height > small.height)
    }
}

import AppKit
import Testing
@testable import Tiroir

@MainActor
struct PocketTests {
    @Test func dropsKeepFilesFoldersLinksAndOriginals() throws {
        let pocket = Pocket()
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            pocket.cleanUp()
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let original = root.appending(path: "Plan du site.pdf")
        let bytes = Data("source".utf8)
        try bytes.write(to: original)
        let link = try #require(URL(string: "https://example.test/fiche"))
        #expect(board.writeObjects([original as NSURL, root as NSURL, link as NSURL]))
        #expect(FileDrop.canAccept(board, for: .pocket))
        let urls = FileDrop.read(board, for: .pocket, pocket: pocket)
        #expect(urls.map(\.absoluteString) == [original, root, link].map(\.absoluteString))
        pocket.add(urls)
        pocket.add([original])
        #expect(pocket.items.count == 3)
        #expect(pocket.items.first?.fileTool == .pdf)
        pocket.remove(original)
        #expect(pocket.items.count == 2)
        pocket.clear()
        #expect(pocket.items.isEmpty)
        #expect(try Data(contentsOf: original) == bytes)
    }

    @Test func rejectsUnsafeLinksAndConfidentialDrops() throws {
        let pocket = Pocket()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for link in ["javascript:alert(1)", "https://user:pass@example.test", "https://example.test/?token=demo"] {
            board.clearContents()
            board.setString(link, forType: .string)
            #expect(FileDrop.read(board, for: .pocket, pocket: pocket).isEmpty)
        }
        board.clearContents()
        board.setString("https://example.test", forType: .string)
        board.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        #expect(!FileDrop.canAccept(board, for: .pocket))
        #expect(FileDrop.read(board, for: .pocket, pocket: pocket).isEmpty)
    }

    @Test func rawImagesStayAvailableForConversionUntilCleanup() throws {
        let pocket = Pocket()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); pocket.cleanUp() }
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 30, pixelsHigh: 20,
                          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try #require(rep.representation(using: .png, properties: [:]))
        board.setData(png, forType: .png)
        #expect(!FileDrop.canAccept(board, for: .pdf))
        let image = try #require(FileDrop.read(board, for: .pocket, pocket: pocket).first)
        pocket.add([image])
        #expect(image.fileTool == .images)
        pocket.clear()
        #expect(ImageEngine.thumbnail(for: image) != nil)
        pocket.cleanUp()
        #expect(!FileManager.default.fileExists(atPath: image.path))
    }

    @Test func reorderPagesAndRemoveBeforeExport() {
        let batch = FileBatch<PDFPageRef>()
        let file = URL(filePath: "/tmp/test.pdf")
        let pages = (0...3).map { PDFPageRef(url: file, index: $0) }
        batch.append(pages)
        batch.move(3, by: -3)
        batch.move(0, by: -1)
        batch.remove(pages[1])
        #expect(batch.items.map(\.index) == [3, 0, 2])
        batch.clear()
        #expect(batch.items.isEmpty)
    }
}

extension PocketTests {
    @Test func clickCopiesLinkAsTextAndKeepsTheOriginal() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let pocket = Pocket(copyBoard: board)
        let url = try #require(URL(string: "https://example.test/fiche?objet=12"))
        pocket.add([url])
        #expect(pocket.copyItem(url))
        #expect(board.string(forType: .string) == url.absoluteString)
        #expect(pocket.items == [url])
        #expect(pocket.notice == nil)
    }
}

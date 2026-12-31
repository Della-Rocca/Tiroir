import AppKit
import Testing
@testable import Tiroir

@MainActor
struct PocketShelfTests {
    @Test func manualShelfSurvivesFinderSelectionAndCancelledDrags() throws {
        _ = NSApplication.shared
        let shelf = PocketShelf(pocket: Pocket())
        defer { shelf.stop() }
        let button = NSStatusBarButton(frame: .zero)
        shelf.toggle(at: button)
        try #require(shelf.isVisible)
        for _ in 0..<4 { shelf.finishTracking() }
        #expect(shelf.isVisible)
        shelf.enter()
        shelf.endDrag()
        #expect(shelf.isVisible)
        shelf.toggle(at: button)
        #expect(!shelf.isVisible)
        shelf.enter()
        shelf.endDrag()
        #expect(!shelf.isVisible)

        shelf.toggle(at: button)
        let urls = (1...3).map { URL(filePath: "/tmp/Selection-\($0)") }
        shelf.stage(urls)
        shelf.endDrag()
        shelf.finishTracking()
        #expect(shelf.isVisible)
        #expect(shelf.items == urls)
        shelf.fold()
        #expect(!shelf.isVisible)
    }

    @Test func clearEmptiesOnlyTheShelfAndKeepsOriginalsAvailable() throws {
        let board = NSPasteboard.withUniqueName()
        let pocket = Pocket(copyBoard: board)
        let shelf = PocketShelf(pocket: pocket)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer {
            board.releaseGlobally()
            pocket.cleanUp()
            try? FileManager.default.removeItem(at: folder)
        }
        let original = folder.appending(path: "Plan.txt")
        let bytes = Data("Relevé de terrain".utf8)
        try bytes.write(to: original)
        let link = try #require(URL(string: "https://example.test/plan"))
        let temporary = try pocket.makeImage(bytes)
        pocket.add([original, temporary])
        shelf.stage([original, folder, temporary, link])
        shelf.close()
        shelf.clear()
        #expect(shelf.items.isEmpty)
        #expect(!shelf.isVisible)
        #expect(pocket.items == [original, temporary])
        #expect(try Data(contentsOf: original) == bytes)
        #expect(try Data(contentsOf: temporary) == bytes)
        shelf.stage([link])
        #expect(shelf.items == [link])
    }

    @Test func foldingTransfersOnlyTheRemainingFilesOnce() {
        let pocket = Pocket()
        let shelf = PocketShelf(pocket: pocket)
        let urls = (1...5).map { URL(filePath: "/tmp/Exemple-\($0)") }
        pocket.add([urls[0]])
        shelf.stage([urls[1], urls[2], urls[1]])
        shelf.endDrag()
        shelf.stage([urls[2], urls[3], urls[4]])
        shelf.endDrag()
        #expect(pocket.items == [urls[0]])
        #expect(shelf.items == Array(urls.dropFirst()))
        shelf.remove(urls[2])
        shelf.fold()
        #expect(shelf.items.isEmpty)
        #expect(pocket.items == [urls[1], urls[3], urls[4], urls[0]])
        shelf.fold()
        #expect(pocket.notice == nil)
        shelf.stage([urls[3], urls[2]])
        shelf.fold()
        #expect(pocket.items == [urls[2], urls[1], urls[3], urls[4], urls[0]])
    }

    @Test func cancellationAndConfidentialDragsPreserveTheCurrentBatch() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let pocket = Pocket()
        let shelf = PocketShelf(pocket: pocket)
        let url = URL(filePath: "/tmp/Dossier")
        shelf.stage([url])
        shelf.endDrag()
        board.setString("file:///tmp/privé", forType: .fileURL)
        board.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        shelf.inspect(board)
        shelf.endDrag()
        #expect(shelf.items == [url])
        shelf.remove(url)
        shelf.fold()
        #expect(pocket.items.isEmpty)
    }

    @Test func closingPreservesTheBatchForTheNextDrop() {
        let pocket = Pocket()
        let shelf = PocketShelf(pocket: pocket)
        let first = URL(filePath: "/tmp/Plan")
        let next = URL(filePath: "/tmp/Inventaire")
        shelf.stage([first])
        shelf.close()
        #expect(shelf.items == [first])
        #expect(pocket.items.isEmpty)
        shelf.stage([next])
        shelf.fold()
        #expect(pocket.items == [first, next])
    }
}

extension PocketShelfTests {
    @Test func anchorFollowsTheIconAndStaysInsideItsDisplay() {
        let bounds = NSRect(x: -1440, y: 120, width: 1440, height: 820)
        func position(_ x: CGFloat?) -> NSPoint {
            let frame = x.map { NSRect(x: $0, y: 938, width: 32, height: 30) }
            return PocketShelf.topLeft(in: bounds, button: frame, width: PocketShelfView.size.width)
        }
        #expect(position(-600) == NSPoint(x: -692, y: 932))
        #expect(position(-1440).x == -1432)
        #expect(position(-34).x == -224)
        #expect(position(nil) == NSPoint(x: -224, y: 934))
    }

    @Test func copyWritesFinderItemsAndPreservesClipboardIfMissing() throws {
        let pocket = Pocket()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Plan du musée.txt")
        try Data("Plan".utf8).write(to: file)
        pocket.add([file, folder])
        for url in [file, folder] {
            #expect(pocket.copyFile(url, to: board))
            #expect(board.types?.contains(.fileURL) == true)
            let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
            #expect(urls == [url])
        }
        let last = board.changeCount
        #expect(!pocket.copyFile(folder.appending(path: "absent"), to: board))
        #expect(board.changeCount == last)
        #expect(pocket.notice != nil)
        #expect(pocket.items == [file, folder])
    }
}

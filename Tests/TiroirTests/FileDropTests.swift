import AppKit
import Testing
@testable import Tiroir

@MainActor
struct FileDropTests {
    @Test func mixedDropKeepsCompatibleFilesInOrder() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let pocket = Pocket()
        let files = ["Plan A.png", "Dossier.pdf", "Vue.jpg", "Notes.txt"].map {
            URL(filePath: "/tmp").appending(path: $0)
        }
        #expect(board.writeObjects(files.map { $0 as NSURL }))
        #expect(FileDrop.read(board, for: .images, pocket: pocket) == [files[0], files[2]])
        #expect(FileDrop.read(board, for: .pdf, pocket: pocket) == [files[1]])
        #expect(FileDrop.read(board, for: .pocket, pocket: pocket) == files)
    }

    @Test func incompatibleFilesDoNotAdvertiseADrop() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for (file, target) in [("Image.png", Tool.images), ("Rapport.pdf", .pdf)] {
            board.clearContents()
            #expect(board.writeObjects([URL(filePath: "/tmp").appending(path: file) as NSURL]))
            #expect(FileDrop.canAccept(board, for: target))
            #expect(!FileDrop.canAccept(board, for: target == .images ? .pdf : .images))
        }
    }
}

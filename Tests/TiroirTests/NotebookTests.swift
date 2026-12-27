import Foundation
import Testing
@testable import Tiroir

@MainActor
struct NotebookTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    @Test func startsWithOneNoteAndPersistsMoreThanSeven() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = Notebook(directory: directory)
        #expect(!book.loadFailed)
        #expect(book.pages.map(\.text) == [""])
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        let empty = try #require(book.pages.first).id
        for number in 1...12 {
            let id = try book.create()
            book.edit("Note \(number)", on: id)
        }
        #expect(book.flush())

        let reopened = Notebook(directory: directory)
        #expect(reopened.pages.count == 13)
        #expect(reopened.pages.map(\.id) == book.pages.map(\.id))
        #expect(reopened.pages.first?.id == empty)
        #expect(reopened.pages.map(\.text) == [""] + (1...12).map { "Note \($0)" })
    }

    @Test func loadsLegacyTextFilesAndPreservesUnreadableFiles() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacy = directory.appending(path: "Note 7.txt")
        let unrelated = directory.appending(path: "image.png")
        let unreadable = directory.appending(path: "Note 2.txt")
        let invalidUTF8 = Data([0xFF, 0xFE, 0x00])
        try "  Église \r\nRendez-vous à 15 h".write(to: legacy, atomically: true, encoding: .utf8)
        try invalidUTF8.write(to: unreadable)
        try Data().write(to: unrelated)
        try FileManager.default.createDirectory(at: directory.appending(path: "Dossier.txt"),
                                                withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: directory.appending(path: "Lien.txt"),
                                                   withDestinationURL: legacy)

        let book = Notebook(directory: directory)
        #expect(book.pages.map(\.id) == ["Note 2.txt", "Note 7.txt"])
        #expect(book.pages.last?.text == "  Église \r\nRendez-vous à 15 h")
        #expect(book.pages.first?.unreadable == true)
        book.edit("Remplacement", on: "Note 2.txt")
        book.edit("Brouillon\nTexte", on: "Note 7.txt")
        #expect(book.flush())
        #expect(try Data(contentsOf: unreadable) == invalidUTF8)
        #expect(try String(contentsOf: legacy, encoding: .utf8) == "Brouillon\nTexte")
    }

    @Test func savesEditsAutomaticallyAcrossNotes() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = Notebook(directory: directory)
        let first = try #require(book.pages.first).id
        let second = try book.create()
        book.edit("Brouillon", on: first)
        book.edit("Première note", on: first)
        book.edit("Deuxième note", on: second)

        let deadline = ContinuousClock.now + .seconds(3)
        while book.pages.contains(where: \.pending), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let reopened = Notebook(directory: directory)
        #expect(reopened.pages.first { $0.id == first }?.text == "Première note")
        #expect(reopened.pages.first { $0.id == second }?.text == "Deuxième note")
    }

    @Test func trashSavesPendingTextAndRemovesTheSelectedIdentity() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = Notebook(directory: directory)
        let first = try #require(book.pages.first).id
        let second = try book.create()
        let trash = directory.appending(path: "Corbeille")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
        book.edit("Dernière version", on: first)
        book.edit("À garder", on: second)

        try book.trash(first) { file in
            try FileManager.default.moveItem(at: file, to: trash.appending(path: file.lastPathComponent))
        }
        book.edit("Édition tardive", on: first)
        #expect(book.flush())
        #expect(book.pages.map(\.id) == [second])
        #expect(Notebook(directory: directory).pages.map(\.text) == ["À garder"])
        #expect(try String(contentsOf: trash.appending(path: first), encoding: .utf8) == "Dernière version")
    }

    @Test func failedTrashKeepsTheNote() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = Notebook(directory: directory)
        let id = try #require(book.pages.first).id
        book.edit("À garder", on: id)

        #expect(throws: CocoaError.self) {
            try book.trash(id) { _ in throw CocoaError(.fileWriteNoPermission) }
        }
        #expect(book.pages.map(\.id) == [id])
        #expect(Notebook(directory: directory).pages.map(\.text) == ["À garder"])
    }

    @Test func trashingTheLastNoteLeavesAnUnstoredBlankNote() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = Notebook(directory: directory)
        let first = try #require(book.pages.first).id
        book.edit("Dernière note", on: first)

        try book.trash(first) { file in
            #expect(try String(contentsOf: file, encoding: .utf8) == "Dernière note")
            try FileManager.default.removeItem(at: file)
        }
        #expect(book.pages.map(\.text) == [""])
        let replacement = try #require(book.pages.first).id
        #expect(replacement != first)

        book.edit("Brouillon", on: replacement)
        book.edit("", on: replacement)
        try book.trash(replacement) { _ in
            Issue.record("La note vide n’a pas de fichier à supprimer.")
        }
        #expect(book.flush())
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        #expect(Notebook(directory: directory).pages.map(\.text) == [""])

        let newPage = try #require(book.pages.first).id
        book.edit("Une nouvelle note", on: newPage)
        #expect(book.flush())
        #expect(Notebook(directory: directory).pages.map(\.text) == ["Une nouvelle note"])
    }
}

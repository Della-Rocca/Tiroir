import Foundation
import Testing
@testable import Tiroir

@MainActor
@Test func notesPersistSeparately() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let book = Notebook(directory: directory)
    let first = try #require(book.pages.first).id
    for _ in 0..<7 { try book.create() }
    let last = try book.create()
    book.edit("Premier jet", on: first)
    book.edit("Repérage à 15 h\nÉglise", on: first)
    book.edit("Liste", on: last)
    #expect(book.flush())
    let reopened = Notebook(directory: directory)
    #expect(reopened.pages.count == 9)
    #expect(reopened.pages.first { $0.id == first }?.text == "Repérage à 15 h\nÉglise")
    #expect(reopened.pages.first { $0.id == last }?.text == "Liste")
    reopened.edit("", on: last)
    #expect(reopened.flush())
    #expect(Notebook(directory: directory).pages.first { $0.id == last }?.text == "")
}

@MainActor
@Test func unreadableNoteIsPreserved() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appending(path: "Note 1.txt")
    let original = Data([0xFF, 0xFE, 0x00])
    try original.write(to: file)
    let book = Notebook(directory: directory)
    #expect(book.pages[0].unreadable)
    book.edit("Test", on: 0)
    #expect(book.flush())
    #expect(try Data(contentsOf: file) == original)
}

@MainActor
@Test func noteWordCountHandlesWhitespace() {
    #expect(NotesView.wordCount("") == 0)
    #expect(NotesView.wordCount(" \n\t") == 0)
    #expect(NotesView.wordCount("  L’été\tà\nParis\u{a0}2026  ") == 4)
}

@MainActor
@Test func noteReminderUsesFirstNonEmptyLine() {
    #expect(NotesView.reminderTitle(from: "") == nil)
    #expect(NotesView.reminderTitle(from: " \r\n\t") == nil)
    #expect(NotesView.reminderTitle(from: "\n\t\r\n  Repérage à 15 h \t\r\nÉglise") == "Repérage à 15 h")
}

import SwiftUI
import Testing
@testable import Tiroir

@MainActor
struct NoteFormatTests {
    @Test func legacyRichNoteUsesTheLargerBodyFontAndKeepsFormatting() throws {
        _ = NSApplication.shared
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "Note 1.txt")
        let content = NSMutableAttributedString(string: "Titre\n", attributes: [.font: NoteFormat.title])
        content.append(NSAttributedString(string: "Relevé", attributes: [.font: NSFont.boldSystemFont(ofSize: 14)]))
        try NoteFormat.save(content, text: content.string, to: file)

        let book = Notebook(directory: directory)
        let page = try #require(book.pages.first)
        let rich = try #require(page.rich)
        let title = try #require(rich.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        let body = try #require(rich.attribute(.font, at: 6, effectiveRange: nil) as? NSFont)
        #expect(title.pointSize == NoteFormat.title.pointSize)
        #expect(body.pointSize == 15)
        #expect(NSFontManager.shared.traits(of: body).contains(.boldFontMask))
        #expect(page.html == NoteFormat.html(content))
    }

    @Test func pasteUsesNoteFontAndKeepsEmphasis() throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let sourceFont = try #require(NSFont(name: "TimesNewRomanPS-BoldItalicMT", size: 31))
        let heading = NSAttributedString(string: "Relief", attributes: [
            .font: sourceFont, .underlineStyle: NSUnderlineStyle.single.rawValue
        ])
        let rtf = try #require(heading.rtf(from: NSRange(location: 0, length: heading.length)))
        #expect(board.setData(rtf, forType: .rtf))
        let scroll = NoteTextView.scrollableTextView()
        let editor = try #require(scroll.documentView as? NoteTextView)
        editor.isRichText = true
        editor.typingAttributes = NoteFormat.base
        #expect(editor.readSelection(from: board))
        #expect(editor.string == heading.string)
        let attributes = editor.attributedString().attributes(at: 0, effectiveRange: nil)
        let pastedFont = try #require(attributes[.font] as? NSFont)
        #expect(pastedFont.familyName == NoteFormat.body.familyName)
        #expect(pastedFont.pointSize == NoteFormat.body.pointSize)
        #expect(NSFontManager.shared.traits(of: pastedFont).contains([.boldFontMask, .italicFontMask]))
        #expect(attributes[.underlineStyle] as? Int == NSUnderlineStyle.single.rawValue)
    }

    @Test func bulletsContinueAndCanBeRemovedFromSelectedLines() {
        _ = NSApplication.shared
        let editor = NoteTextView(frame: NSRect(x: 0, y: 0, width: 350, height: 280))
        editor.typingAttributes = NoteFormat.base
        let commands = NoteCommands()
        commands.editor = editor

        commands.toggleBullets()
        editor.insertText("Mur", replacementRange: editor.selectedRange())
        editor.insertNewline(nil)
        editor.insertText("Sol", replacementRange: editor.selectedRange())
        editor.insertNewline(nil)
        #expect(editor.string == "• Mur\n• Sol\n• ")
        editor.insertNewline(nil)
        #expect(editor.string == "• Mur\n• Sol\n")
        #expect(NoteFormat.html(editor.attributedString()).contains("•&nbsp;Sol"))
        #expect(NotesView.wordCount(editor.string) == 2)

        editor.setSelectedRange(NSRange(location: 0, length: (editor.string as NSString).length))
        commands.toggleBullets()
        #expect(editor.string == "Mur\nSol\n")
    }

    @Test func editingAndRestoringFormattedNote() throws {
        _ = NSApplication.shared
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let book = Notebook(directory: dir)
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 350, height: 280))
        editor.isRichText = true
        _ = editor.layoutManager
        editor.typingAttributes = NoteFormat.base
        let commands = NoteCommands()
        commands.editor = editor
        editor.insertText("Relevé\nMur & sol", replacementRange: editor.selectedRange())
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        commands.heading()
        editor.setSelectedRange(NSRange(location: 7, length: 3))
        commands.style(.boldFontMask)
        commands.insertTable(rows: 3, columns: 2)
        editor.insertText("Lieu", replacementRange: editor.selectedRange())
        let content = NSAttributedString(attributedString: editor.attributedString())
        let html = NoteFormat.html(content)
        #expect(html.contains("<h1><b>Relevé</b></h1>"))
        #expect(html.contains("<b>Mur</b>"))
        #expect(html.contains("&amp;"))
        #expect(html.contains("<td>Lieu</td>"))
        #expect(html.components(separatedBy: "<td>").count == 7)
        book.edit(content.string, on: book.pages[0].id, rich: content)
        #expect(book.flush())
        let page = Notebook(directory: dir).pages[0]
        #expect(page.text == content.string)
        #expect(page.html == html)
        #expect(page.rich != nil)
    }

    @Test func compilesNotesScript() throws {
        var error: NSDictionary?
        let script = try #require(NSAppleScript(source: ScriptAppleNotesClient.source))
        #expect(script.compileAndReturnError(&error))
    }
}

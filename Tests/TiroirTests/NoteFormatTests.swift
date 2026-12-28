import SwiftUI
import Testing
@testable import Tiroir

@MainActor
struct NoteFormatTests {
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

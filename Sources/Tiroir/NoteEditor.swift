import SwiftUI

@MainActor
final class NoteCommands {
    weak var editor: NSTextView?

    func style(_ trait: NSFontTraitMask) {
        guard let editor else { return }
        let range = editor.selectedRange()
        let font = editor.typingAttributes[.font] as? NSFont ?? NoteFormat.body
        let remove = NSFontManager.shared.traits(of: font).contains(trait)
        changeFonts(range) { old in
            remove ? NSFontManager.shared.convert(old, toNotHaveTrait: trait)
                   : NSFontManager.shared.convert(old, toHaveTrait: trait)
        }
    }

    func heading() {
        guard let editor else { return }
        let range = (editor.string as NSString).paragraphRange(for: editor.selectedRange())
        let font = range.length > 0 ? editor.textStorage?.attribute(.font, at: range.location, effectiveRange: nil) : editor.typingAttributes[.font]
        let normal = ((font as? NSFont) ?? NoteFormat.body).pointSize >= 20
        changeFonts(range) { _ in normal ? NoteFormat.body : NoteFormat.title }
    }

    func toggleBullets() {
        guard let editor, let storage = editor.textStorage else { return }
        editor.window?.makeFirstResponder(editor)
        let selection = editor.selectedRange()
        let text = storage.string as NSString
        let selectedText = NSRange(location: selection.location, length: max(0, selection.length - 1))
        let range = text.paragraphRange(for: selectedText)
        var paragraphs: [NSRange] = []
        var start = range.location
        repeat {
            let paragraph = text.paragraphRange(for: NSRange(location: start, length: 0))
            paragraphs.append(paragraph)
            start = NSMaxRange(paragraph)
        } while start < NSMaxRange(range)

        let remove = paragraphs.allSatisfy { text.substring(with: $0).hasPrefix(NoteTextView.bullet) }
        let prefixLength = NoteTextView.bullet.utf16.count
        let replacement = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        var delta = 0
        for paragraph in paragraphs.reversed() {
            let offset = paragraph.location - range.location
            let hasBullet = text.substring(with: paragraph).hasPrefix(NoteTextView.bullet)
            if remove {
                replacement.deleteCharacters(in: NSRange(location: offset, length: prefixLength))
                delta -= prefixLength
            } else if !hasBullet {
                let attributes = paragraph.length > 0 ? storage.attributes(at: paragraph.location, effectiveRange: nil) : editor.typingAttributes
                replacement.insert(NSAttributedString(string: NoteTextView.bullet, attributes: attributes), at: offset)
                delta += prefixLength
            }
        }
        editor.insertText(replacement, replacementRange: range)
        if selection.length == 0 {
            editor.setSelectedRange(NSRange(location: max(range.location, selection.location + delta), length: 0))
        } else {
            editor.setSelectedRange(NSRange(location: range.location, length: replacement.length))
        }
    }

    private func changeFonts(_ range: NSRange, transform: (NSFont) -> NSFont) {
        guard let editor, let storage = editor.textStorage else { return }
        editor.window?.makeFirstResponder(editor)
        if range.length == 0 {
            editor.typingAttributes[.font] = transform(editor.typingAttributes[.font] as? NSFont ?? NoteFormat.body)
            return
        }
        let copy = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        copy.enumerateAttribute(.font, in: NSRange(location: 0, length: copy.length)) { old, span, _ in
            copy.addAttribute(.font, value: transform(old as? NSFont ?? NoteFormat.body), range: span)
        }
        let selected = editor.selectedRange()
        guard editor.shouldChangeText(in: range, replacementString: nil) else { return }
        storage.replaceCharacters(in: range, with: copy)
        editor.didChangeText()
        editor.setSelectedRange(selected)
    }

    func insertTable(rows: Int, columns: Int) {
        guard let editor else { return }
        editor.window?.makeFirstResponder(editor)
        let text = editor.string as NSString
        let selection = editor.selectedRange()
        let paragraph = text.paragraphRange(for: selection)
        var at = NSMaxRange(paragraph)
        if paragraph.length > 0, let style = editor.textStorage?.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle,
           let block = style.textBlocks.first as? NSTextTableBlock {
            while at < text.length, let next = editor.textStorage?.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle,
                  (next.textBlocks.first as? NSTextTableBlock)?.table === block.table {
                at = NSMaxRange(text.paragraphRange(for: NSRange(location: at, length: 0)))
            }
        }
        let prefix = at > 0 && text.character(at: at - 1) != 10 ? "\n" : ""
        let insertion = NSMutableAttributedString(string: prefix, attributes: NoteFormat.base)
        insertion.append(NoteFormat.table(rows: rows, columns: columns))
        editor.insertText(insertion, replacementRange: NSRange(location: at, length: 0))
        editor.setSelectedRange(NSRange(location: at + prefix.count, length: 0))
    }
}

final class NoteTextView: NSTextView {
    static let bullet = "• "

    override func paste(_ sender: Any?) {
        if !pasteRichText(from: .general) { super.paste(sender) }
    }

    override func readSelection(from pasteboard: NSPasteboard) -> Bool {
        pasteRichText(from: pasteboard) || super.readSelection(from: pasteboard)
    }

    private func pasteRichText(from pasteboard: NSPasteboard) -> Bool {
        let value = pasteboard.data(forType: .rtf).flatMap { NSAttributedString(rtf: $0, documentAttributes: nil) }
            ?? pasteboard.data(forType: .rtfd).flatMap { NSAttributedString(rtfd: $0, documentAttributes: nil) }
            ?? pasteboard.data(forType: .html).flatMap { NSAttributedString(html: $0, documentAttributes: nil) }
        guard let value else { return false }
        let size = (typingAttributes[.font] as? NSFont)?.pointSize ?? NoteFormat.body.pointSize
        let content = NoteFormat.normalizedPaste(value, size: size)
        guard content.length > 0 else { return true }
        insertText(content, replacementRange: selectedRange())
        return true
    }

    override func insertNewline(_ sender: Any?) {
        let selection = selectedRange()
        let text = string as NSString
        let line = text.lineRange(for: selection)
        let body = text.substring(with: line).trimmingCharacters(in: .newlines)
        let isHeading = ((typingAttributes[.font] as? NSFont)?.pointSize ?? 0) >= 20
        if body.hasPrefix(Self.bullet), selection.length == 0 {
            if body.dropFirst(Self.bullet.count).allSatisfy(\.isWhitespace) {
                insertText("", replacementRange: NSRange(location: line.location, length: body.utf16.count))
                return
            }
            if selection.location >= line.location + Self.bullet.utf16.count {
                super.insertNewline(sender)
                if isHeading { typingAttributes[.font] = NoteFormat.body }
                insertText(Self.bullet, replacementRange: selectedRange())
                return
            }
        }
        super.insertNewline(sender)
        if isHeading { typingAttributes[.font] = NoteFormat.body }
    }
}
struct NoteEditor: NSViewRepresentable {
    let page: Notebook.Page
    let commands: NoteCommands
    let changed: (NSAttributedString) -> Void

    final class Coordinator: NSObject, NSTextViewDelegate {
        var changed: (NSAttributedString) -> Void
        init(_ changed: @escaping (NSAttributedString) -> Void) { self.changed = changed }
        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            changed(NSAttributedString(attributedString: editor.attributedString()))
        }

    }

    func makeCoordinator() -> Coordinator { Coordinator(changed) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NoteTextView.scrollableTextView()
        let editor = scroll.documentView as! NoteTextView
        scroll.drawsBackground = false
        editor.drawsBackground = false
        editor.isRichText = true
        // Les bordures de NSTextTable nécessitent le moteur de disposition classique.
        _ = editor.layoutManager
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.delegate = context.coordinator
        editor.setAccessibilityLabel("Contenu de la note")
        editor.typingAttributes = NoteFormat.base
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? NSTextView else { return }
        commands.editor = editor
        context.coordinator.changed = changed
        guard !editor.hasMarkedText(), editor.string != page.text else { return }
        editor.textStorage?.setAttributedString(page.rich ?? NSAttributedString(string: page.text, attributes: NoteFormat.base))
        editor.undoManager?.removeAllActions(withTarget: editor)
    }
}

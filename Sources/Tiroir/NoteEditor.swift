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
        let normal = ((font as? NSFont)?.pointSize ?? 14) >= 20
        changeFonts(range) { _ in normal ? NoteFormat.body : NoteFormat.title }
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

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)),
                  let font = textView.typingAttributes[.font] as? NSFont, font.pointSize >= 20 else { return false }
            textView.insertNewline(nil)
            textView.typingAttributes[.font] = NoteFormat.body
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(changed) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let editor = scroll.documentView as! NSTextView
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

struct NotesConnection: View {
    @ObservedObject var sync: AppleNotesSync
    let pageID: String
    @State private var confirm = false
    var body: some View {
        Menu {
            if sync.enabled {
                Button("Ouvrir dans Notes") { sync.open(pageID) }
                    .disabled(!sync.hasLinkedNote(pageID) || sync.status == .running)
                Button("Synchroniser maintenant") { sync.synchronize() }.disabled(sync.status == .running)
                if case .failed(let reason) = sync.status { Text(reason) }
            } else {
                Button("Relier à Notes iCloud…") { confirm = true }
            }
        } label: {
            Label("Notes iCloud", systemImage: sync.enabled ? "icloud" : "icloud.slash")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .alert("Relier les notes à iCloud ?", isPresented: $confirm) {
            Button("Annuler", role: .cancel) {}
            Button("Synchroniser") { sync.setEnabled(true) }
        } message: {
            Text("Tiroir copiera vos notes locales dans le dossier Tiroir de Notes iCloud et importera le texte des notes de ce dossier.")
        }
    }
}

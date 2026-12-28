import AppKit

enum NoteFormat {
    static let body = NSFont.systemFont(ofSize: 15)
    static let title = NSFont.boldSystemFont(ofSize: 22)
    static let base: [NSAttributedString.Key: Any] = [.font: body, .foregroundColor: NSColor.labelColor]
    private static let attribute = "local.tiroir.note.rtf"

    @MainActor
    static func normalizedPaste(_ value: NSAttributedString, size: CGFloat) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: value)
        let manager = NSFontManager.shared
        value.enumerateAttributes(in: NSRange(location: 0, length: value.length), options: .reverse) { attributes, range, _ in
            if attributes[.attachment] != nil {
                result.deleteCharacters(in: range)
                return
            }
            let source = attributes[.font] as? NSFont ?? body
            let traits = manager.traits(of: source).intersection([.boldFontMask, .italicFontMask])
            let font = NSFont.systemFont(ofSize: size)
            result.addAttributes([.font: manager.convert(font, toHaveTrait: traits), .foregroundColor: NSColor.labelColor], range: range)
            result.removeAttribute(.backgroundColor, range: range)
        }
        return result
    }

    // Le texte et sa mise en forme suivent le même fichier, y compris dans la corbeille.
    static func save(_ rich: NSAttributedString?, text: String, to file: URL) throws {
        let temp = file.deletingLastPathComponent().appending(path: "." + UUID().uuidString)
        try Data(text.utf8).write(to: temp, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: temp) }
        if let rich {
            let data = try rich.data(from: NSRange(location: 0, length: rich.length),
                                     documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
            guard data.withUnsafeBytes({ setxattr(temp.path, attribute, $0.baseAddress, data.count, 0, 0) }) == 0
            else { throw CocoaError(.fileWriteUnknown) }
        }
        guard rename(temp.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    @MainActor
    static func load(_ file: URL, text: String) -> NSAttributedString? {
        let size = getxattr(file.path, attribute, nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var data = Data(count: size)
        guard data.withUnsafeMutableBytes({ getxattr(file.path, attribute, $0.baseAddress, size, 0, 0) }) == size,
              let value = NSMutableAttributedString(rtf: data, documentAttributes: nil),
              value.string == text else { return nil }
        let range = NSRange(location: 0, length: value.length)
        // Les notes enrichies conservent la taille du corps dans leur RTF.
        value.enumerateAttribute(.font, in: range) { attribute, span, _ in
            if let font = attribute as? NSFont, font.pointSize == 14 {
                let resized = NSFontManager.shared.convert(font, toSize: body.pointSize)
                value.addAttribute(.font, value: resized, range: span)
            }
        }
        value.addAttribute(.foregroundColor, value: NSColor.labelColor, range: range)
        return value
    }

    static func table(rows: Int, columns: Int) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let table = NSTextTable()
        table.numberOfColumns = columns
        table.collapsesBorders = true
        table.layoutAlgorithm = .fixedLayoutAlgorithm
        for row in 0..<rows {
            for col in 0..<columns {
                let cell = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: col, columnSpan: 1)
                cell.setWidth(1, type: .absoluteValueType, for: .border)
                cell.setBorderColor(.systemGray)
                cell.setWidth(5, type: .absoluteValueType, for: .padding)
                let style = NSMutableParagraphStyle()
                style.textBlocks = [cell]
                var attrs = base
                attrs[.paragraphStyle] = style
                result.append(NSAttributedString(string: "\n", attributes: attrs))
            }
        }
        result.append(NSAttributedString(string: "\n", attributes: base))
        return result
    }

    static func hasStyles(_ value: NSAttributedString) -> Bool {
        var styled = false
        value.enumerateAttributes(in: NSRange(location: 0, length: value.length)) { attributes, _, stop in
            let font = attributes[.font] as? NSFont ?? body
            let traits = NSFontManager.shared.traits(of: font)
            let style = attributes[.paragraphStyle] as? NSParagraphStyle
            if font.pointSize >= 20 || traits.contains(.boldFontMask) || traits.contains(.italicFontMask)
                || style?.textBlocks.isEmpty == false || style?.textLists.isEmpty == false
                || attributes[.underlineStyle] != nil || attributes[.strikethroughStyle] != nil
                || attributes[.link] != nil || attributes[.superscript] != nil {
                styled = true
                stop.pointee = true
            }
        }
        return styled
    }

    static func html(_ value: NSAttributedString) -> String {
        let text = value.string as NSString
        var output = ""
        var start = 0
        var previous: NSTextTableBlock?
        while start < text.length {
            let range = text.lineRange(for: NSRange(location: start, length: 0))
            let style = value.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle
            let cell = style?.textBlocks.first as? NSTextTableBlock
            let sameTable = previous?.table === cell?.table
            if previous != nil && !sameTable { output += "</tr></table>" }
            if let cell {
                if !sameTable { output += "<table><tr>" }
                else if previous?.startingRow != cell.startingRow { output += "</tr><tr>" }
            }
            var line = ""
            var heading = false
            value.enumerateAttributes(in: range) { attributes, span, _ in
                let font = attributes[.font] as? NSFont ?? body
                let traits = NSFontManager.shared.traits(of: font)
                var part = text.substring(with: span).trimmingCharacters(in: .newlines)
                    .replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;")
                    .replacingOccurrences(of: ">", with: "&gt;")
                    .replacingOccurrences(of: " ", with: "&nbsp;")
                if part.isEmpty { return }
                if font.pointSize >= 20 { heading = true }
                if traits.contains(.boldFontMask) { part = "<b>" + part + "</b>" }
                if traits.contains(.italicFontMask) { part = "<i>" + part + "</i>" }
                if (attributes[.underlineStyle] as? Int ?? 0) != 0 { part = "<u>" + part + "</u>" }
                if (attributes[.strikethroughStyle] as? Int ?? 0) != 0 { part = "<s>" + part + "</s>" }
                line += part
            }
            if line.isEmpty { line = "<br>" }
            if heading { line = "<h1>" + line + "</h1>" }
            output += cell == nil ? "<div>" + line + "</div>" : "<td>" + line + "</td>"
            previous = cell
            start = NSMaxRange(range)
        }
        if previous != nil { output += "</tr></table>" }
        return output
    }
}

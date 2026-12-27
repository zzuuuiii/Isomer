import AppKit

/// Writing Markdown: headings from larger text, lists, bold, italic, links, code and tables
extension Converter {

    func markdownText(_ doc: NSAttributedString) -> String {
        let ns = doc.string as NSString
        guard ns.length > 0 else { return "" }
        let body = bodySize(doc)

        var blocks: [String] = []
        var list: [String] = []
        var code: [String] = []
        // a real table (its cells), or lines with tabs between columns (id nil), as Isomer itself lays out Markdown tables
        var table: (id: ObjectIdentifier?, cells: [Int: [Int: String]])?
        var listOrdered: Bool?

        func flushList() { if !list.isEmpty { blocks.append(list.joined(separator: "\n")); list = []; listOrdered = nil } }
        func flushCode() { if !code.isEmpty { blocks.append("```\n" + code.joined(separator: "\n") + "\n```"); code = [] } }
        func flushTable() {
            guard let t = table else { return }
            table = nil
            let rows = t.cells.keys.sorted().map { t.cells[$0]! }
            // a single line with tabs is no table
            if t.id == nil, rows.count < 2 { blocks += rows.map { r in r.keys.sorted().map { r[$0]! }.joined(separator: " ") }; return }
            let columns = (rows.compactMap { $0.keys.max() }.max() ?? 0) + 1
            func line(_ r: [Int: String]) -> String {
                "| " + (0..<columns).map { r[$0] ?? "" }.joined(separator: " | ") + " |"
            }
            guard var head = rows.first else { return }
            // header cells are bold anyway
            if head.values.allSatisfy({ $0.isEmpty || ($0.hasPrefix("**") && $0.hasSuffix("**") && $0.count > 4) }) {
                head = head.mapValues { $0.isEmpty ? $0 : String($0.dropFirst(2).dropLast(2)) }
            }
            var out = [line(head), "|" + String(repeating: " --- |", count: columns)]
            out += rows.dropFirst().map(line)
            blocks.append(out.joined(separator: "\n"))
        }
        func flush() { flushList(); flushCode(); flushTable() }

        var start = 0
        while start < ns.length {
            let range = ns.paragraphRange(for: NSRange(location: start, length: 0))
            start = NSMaxRange(range)
            var r = range
            while r.length > 0, let c = UnicodeScalar(ns.character(at: NSMaxRange(r) - 1)), CharacterSet.newlines.contains(c) { r.length -= 1 }
            let raw = ns.substring(with: r).replacingOccurrences(of: "\u{FFFC}", with: "").replacingOccurrences(of: "\u{0C}", with: "")
            let style = r.length > 0 ? doc.attribute(.paragraphStyle, at: r.location, effectiveRange: nil) as? NSParagraphStyle : nil

            // table cells: collected per table, written once the table ends
            if let cell = style?.textBlocks.compactMap({ $0 as? NSTextTableBlock }).last {
                let id = ObjectIdentifier(cell.table)
                if table == nil || table?.id != id { flush(); table = (id, [:]) }
                let text = inline(doc, r, body: body, bold: false).replacingOccurrences(of: "|", with: "\\|")
                let old = table!.cells[cell.startingRow, default: [:]][cell.startingColumn]
                table!.cells[cell.startingRow, default: [:]][cell.startingColumn] = [old, text].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " ")
                continue
            }
            if table?.id != nil || (table != nil && !ns.substring(with: r).contains("\t")) { flushTable() }

            if raw.trimmingCharacters(in: .whitespaces).isEmpty { flushList(); flushCode(); continue }

            // code: a paragraph set entirely in a fixed-width font
            if isMonospaced(doc, r) {
                flushList(); flushTable()
                code.append(raw)
                continue
            }
            flushCode()

            if ["⸻", "***", "---", "___"].contains(raw.trimmingCharacters(in: .whitespaces)) { flushList(); blocks.append("---"); continue }

            // list items: "•", "1." at the start, or, as Cocoa reads Word and HTML lists, "\t1\t" with a list in the paragraph style
            let para = ns.substring(with: r)
            let lists = style?.textLists ?? []
            let pattern = lists.isEmpty ? "^\\t*([•◦▪▫‣●○■□–\\-*]|\\(?[0-9]{1,3}[.)]|[a-z]\\))[\\t ]+"
                                        : "^\\t*([^\\t]{1,6}\\t)?"
            if let m = para.range(of: pattern, options: .regularExpression), !lists.isEmpty || !m.isEmpty {
                let marker = para[m].trimmingCharacters(in: .whitespaces)
                let depth = lists.isEmpty ? para[m].prefix { $0 == "\t" }.count : lists.count - 1
                let ordered = lists.last.map { !["{disc}", "{circle}", "{square}", "{hyphen}", "{diamond}", "{check}", "{box}"].contains($0.markerFormat.rawValue) }
                    ?? marker.first.map { $0.isNumber || $0.isLetter || $0 == "(" } ?? false
                let number = marker.filter(\.isNumber)
                let skip = para[..<m.upperBound].utf16.count
                let rest = NSRange(location: r.location + skip, length: r.length - skip)
                let bullet = ordered ? (number.isEmpty ? "1" : number) + "." : "-"
                // a bulleted list right after a numbered one (or the other way round) is a list of its own
                flushTable()
                if depth == 0, let o = listOrdered, o != ordered { flushList() }
                if depth == 0 { listOrdered = ordered }
                list.append(String(repeating: "    ", count: depth) + bullet + " " + inline(doc, rest, body: body, bold: false))
                continue
            }
            flushList()

            // columns separated by tabs: rows of a table
            if para.trimmingCharacters(in: .whitespaces).contains("\t") {
                if table?.id != nil { flushTable() }
                if table == nil { table = (nil, [:]) }
                var cells: [Int: String] = [:]
                var location = r.location
                for (i, part) in para.components(separatedBy: "\t").enumerated() {
                    let length = (part as NSString).length
                    cells[i] = inline(doc, NSRange(location: location, length: length), body: body, bold: false)
                        .trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "|", with: "\\|")
                    location += length + 1
                }
                table!.cells[table!.cells.count] = cells
                continue
            }
            flushTable()

            // heading: a short line set larger than the body text
            let size = (doc.attribute(.font, at: r.location, effectiveRange: nil) as? NSFont)?.pointSize ?? body
            if r.length <= 200, !raw.contains("\u{2028}"), size >= body * 1.15 {
                let level = size >= body * 1.8 ? 1 : size >= body * 1.4 ? 2 : 3
                blocks.append(String(repeating: "#", count: level) + " " + inline(doc, r, body: body, bold: true))
                continue
            }

            let indented = (style?.headIndent ?? 0) > 0 && (style?.firstLineHeadIndent ?? 0) > 0 && style?.textLists.isEmpty != false
            let text = inline(doc, r, body: body, bold: false)
            blocks.append(indented && looksQuoted(doc, r) ? text.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n") : text)
        }
        flush()
        return blocks.joined(separator: "\n\n") + "\n"
    }

    /// The text size most of the document is set in
    private func bodySize(_ doc: NSAttributedString) -> CGFloat {
        var counts: [CGFloat: Int] = [:]
        doc.enumerateAttribute(.font, in: NSRange(location: 0, length: doc.length)) { v, r, _ in
            counts[((v as? NSFont)?.pointSize ?? 12).rounded(), default: 0] += r.length
        }
        return counts.max { $0.value < $1.value }?.key ?? 12
    }

    private func isMonospaced(_ doc: NSAttributedString, _ r: NSRange) -> Bool {
        var mono = true
        doc.enumerateAttribute(.font, in: r) { v, sub, stop in
            if (doc.string as NSString).substring(with: sub).trimmingCharacters(in: .whitespaces).isEmpty { return }
            if (v as? NSFont)?.isFixedPitch != true { mono = false; stop.pointee = true }
        }
        return mono
    }

    /// Grey, indented text: a quote (as Isomer itself lays out Markdown quotes)
    private func looksQuoted(_ doc: NSAttributedString, _ r: NSRange) -> Bool {
        guard let c = (doc.attribute(.foregroundColor, at: r.location, effectiveRange: nil) as? NSColor)?.usingColorSpace(.genericGray) else { return false }
        return c.whiteComponent > 0.2 && c.whiteComponent < 0.8
    }

    /// One paragraph's text with emphasis, code and links; `bold` false inside headings, which are bold anyway
    private func inline(_ doc: NSAttributedString, _ r: NSRange, body: CGFloat, bold allBold: Bool) -> String {
        struct Piece { var text: String; var bold, italic, code, strike: Bool; var link: String? }
        var pieces: [Piece] = []
        doc.enumerateAttributes(in: r) { a, sub, _ in
            var text = (doc.string as NSString).substring(with: sub)
            text = text.replacingOccurrences(of: "\u{FFFC}", with: "").replacingOccurrences(of: "\u{0C}", with: "")
            guard !text.isEmpty else { return }
            let font = a[.font] as? NSFont
            let traits = font.map { NSFontManager.shared.traits(of: $0) } ?? []
            let link: String? = (a[.link] as? URL)?.absoluteString ?? (a[.link] as? String)
            let p = Piece(text: text, bold: !allBold && traits.contains(.boldFontMask), italic: traits.contains(.italicFontMask),
                          code: font?.isFixedPitch == true, strike: (a[.strikethroughStyle] as? Int ?? 0) != 0, link: link)
            if let last = pieces.last, last.bold == p.bold, last.italic == p.italic, last.code == p.code, last.strike == p.strike, last.link == p.link {
                pieces[pieces.count - 1].text += p.text
            } else { pieces.append(p) }
        }
        var out = ""
        for p in pieces {
            // spaces stay outside the marks, or Markdown doesn't see them
            let core = p.text.trimmingCharacters(in: .whitespaces)
            guard !core.isEmpty else { out += p.text; continue }
            let lead = String(p.text.prefix { $0 == " " || $0 == "\t" }), trail = String(p.text.reversed().prefix { $0 == " " || $0 == "\t" })
            var s = p.code ? "`" + core.replacingOccurrences(of: "`", with: "'") + "`" : escape(core)
            if !p.code {
                if p.bold && p.italic { s = "***" + s + "***" } else if p.bold { s = "**" + s + "**" } else if p.italic { s = "*" + s + "*" }
                if p.strike { s = "~~" + s + "~~" }
            }
            if let link = p.link, !link.isEmpty { s = "[" + s + "](" + link.replacingOccurrences(of: " ", with: "%20").replacingOccurrences(of: ")", with: "%29") + ")" }
            out += lead + s + trail
        }
        // line breaks inside a paragraph, and no stray marks at the start that Markdown would read as a heading or list
        out = out.replacingOccurrences(of: "\u{2028}", with: "  \n").replacingOccurrences(of: "\t", with: " ")
        if let m = out.range(of: "^(#{1,6} |> |[-+] )", options: .regularExpression) { out.insert("\\", at: m.lowerBound) }
        if let m = out.range(of: "^[0-9]+\\. ", options: .regularExpression), let dot = out[m].firstIndex(of: ".") { out.insert("\\", at: dot) }
        return out
    }

    /// Characters Markdown would read as formatting
    private func escape(_ s: String) -> String {
        var out = ""
        let chars = Array(s)
        for (i, c) in chars.enumerated() {
            switch c {
            case "\\", "*", "`", "[", "]", "<": out += "\\" + String(c)
            case "_":
                // only where it could start or end emphasis, not inside words like file_name
                let before = i > 0 ? chars[i - 1] : " ", after = i + 1 < chars.count ? chars[i + 1] : " "
                out += before.isLetter || before.isNumber ? (after.isLetter || after.isNumber ? "_" : "\\_") : "\\_"
            default: out.append(c)
            }
        }
        return out
    }
}

import AppKit

/// E-book formats besides EPUB: Kindle (MOBI, AZW, AZW3, PRC) and FictionBook (FB2)
extension Converter {

    // MARK: Reading

    /// Chapters in reading order and the cover image of any e-book format
    func readBook(_ file: URL) throws -> (chapters: [NSAttributedString], cover: URL?) {
        switch Kinds.norm(file) {
        case "fb2": return try readFB2(file)
        case "mobi", "azw", "azw3", "prc": return try readMOBI(file)
        default: return try readEPUB(file)
        }
    }

    /// Chapters of a book, or the whole text as one chapter
    func chapters(_ file: URL, _ doc: NSAttributedString) throws -> [NSAttributedString] {
        Kinds.book.contains(Kinds.norm(file)) ? try readBook(file).chapters : [doc]
    }

    func html(_ markup: String) throws -> NSAttributedString {
        let text = try onMain {
            try NSAttributedString(data: Data(markup.utf8), options: [.documentType: NSAttributedString.DocumentType.html,
                                                                      .characterEncoding: String.Encoding.utf8.rawValue], documentAttributes: nil)
        }
        // without line breaks at the end, which would otherwise start an empty page
        let s = NSMutableAttributedString(attributedString: text)
        while let last = s.string.unicodeScalars.last, CharacterSet.whitespacesAndNewlines.contains(last) {
            s.deleteCharacters(in: NSRange(location: s.length - 1, length: 1))
        }
        return s
    }

    func hasContent(_ s: NSAttributedString) -> Bool {
        !s.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || s.containsAttachments(in: NSRange(location: 0, length: s.length))
    }

    /// Temporary folder that is removed once the conversion is done
    func bookFolder() throws -> URL {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("isomer-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        bookFolders.append(tmp)
        return tmp
    }

    // MARK: FictionBook (FB2)

    func readFB2(_ file: URL) throws -> (chapters: [NSAttributedString], cover: URL?) {
        let fail = Fail(Converter.cantRead)
        // many FB2 files are not quite valid XML: if strict reading fails, repair it
        guard let doc = (try? XMLDocument(contentsOf: file, options: .nodeLoadExternalEntitiesNever)) ?? (try? XMLDocument(contentsOf: file, options: [.documentTidyXML, .nodeLoadExternalEntitiesNever])),
              let root = doc.rootElement() else { throw fail }
        func children(_ e: XMLNode?, _ name: String) -> [XMLElement] {
            (e?.children ?? []).compactMap { $0 as? XMLElement }.filter { $0.localName == name }
        }
        // pictures are stored as base64 in <binary id="…">
        var pictures: [String: String] = [:]
        for b in children(root, "binary") {
            guard let id = b.attribute(forName: "id")?.stringValue else { continue }
            let type = b.attribute(forName: "content-type")?.stringValue ?? "image/jpeg"
            pictures[id] = "data:\(type);base64," + (b.stringValue ?? "").filter { !$0.isWhitespace }
        }
        func picture(_ e: XMLElement) -> String? {
            let ref = e.attributes?.first { $0.localName == "href" }?.stringValue ?? ""
            return pictures[ref.hasPrefix("#") ? String(ref.dropFirst()) : ref]
        }
        func esc(_ t: String) -> String {
            t.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        func inside(_ e: XMLElement, _ depth: Int) -> String { (e.children ?? []).map { markup($0, depth: depth) }.joined() }
        func markup(_ node: XMLNode, depth: Int) -> String {
            guard let e = node as? XMLElement else { return node.kind == .text ? esc(node.stringValue ?? "") : "" }
            let inner = { (d: Int) in inside(e, d) }
            switch e.localName ?? "" {
            case "section": return "<div>" + inner(depth + 1) + "</div>"
            case "title":
                let h = min(depth + 1, 6)
                return children(e, "p").map { "<h\(h)>" + inside($0, depth) + "</h\(h)>" }.joined()
            case "subtitle": return "<h\(min(depth + 2, 6))>" + inner(depth) + "</h\(min(depth + 2, 6))>"
            case "p", "v", "text-author": return "<p>" + inner(depth) + "</p>"
            case "empty-line": return "<p><br></p>"
            case "emphasis": return "<i>" + inner(depth) + "</i>"
            case "strong": return "<b>" + inner(depth) + "</b>"
            case "strikethrough": return "<s>" + inner(depth) + "</s>"
            case "sub", "sup", "code": return "<\(e.localName!)>" + inner(depth) + "</\(e.localName!)>"
            case "epigraph", "cite", "annotation": return "<blockquote>" + inner(depth) + "</blockquote>"
            case "poem", "stanza": return "<div>" + inner(depth) + "</div>"
            case "image": return picture(e).map { "<p><img src=\"\($0)\"></p>" } ?? ""
            default: return inner(depth)
            }
        }
        // the first <body> is the book; later ones hold notes
        let bodies = children(root, "body")
        guard let body = bodies.first else { throw fail }
        var parts: [String] = []
        var lead = ""
        for child in body.children ?? [] {
            if (child as? XMLElement)?.localName == "section" {
                parts.append(lead + markup(child, depth: 1)); lead = ""
            } else {
                lead += markup(child, depth: 0)
            }
        }
        if !lead.isEmpty { parts.append(lead) }
        for notes in bodies.dropFirst() { parts.append(markup(notes, depth: 0)) }
        let chapters = try parts.map { try html("<html><body>\($0)</body></html>") }.filter(hasContent)
        if chapters.isEmpty { throw fail }
        // cover: first image in <coverpage>
        var cover: URL?
        if let page = try? root.nodes(forXPath: "//*[local-name()='coverpage']/*[local-name()='image']").first as? XMLElement,
           let uri = picture(page), let comma = uri.firstIndex(of: ","), let data = Data(base64Encoded: String(uri[uri.index(after: comma)...])) {
            let url = try bookFolder().appendingPathComponent(uri.contains("png") ? "cover.png" : "cover.jpg")
            try data.write(to: url)
            cover = url
        }
        return (chapters, cover)
    }

    /// FictionBook 2 with one section per chapter (pictures are not carried over)
    func writeFB2(_ chapters: [NSAttributedString], title: String, to out: URL) throws {
        func esc(_ t: String) -> String {
            t.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        var body = ""
        for chapter in chapters {
            var open = false
            for p in paragraphs(chapter) {
                let text = p.runs.map { r -> String in
                    var t = esc(r.text)
                    if r.italic { t = "<emphasis>\(t)</emphasis>" }
                    if r.bold && p.level == 0 { t = "<strong>\(t)</strong>" }
                    return t
                }.joined()
                // a heading starts a new section
                if p.level > 0 {
                    if open { body += "</section>\n" }
                    body += "<section><title><p>\(esc(p.runs.map(\.text).joined()))</p></title>\n"
                    open = true
                    continue
                }
                if !open { body += "<section>\n"; open = true }
                body += p.empty ? "<empty-line/>\n" : "<p>\(text)</p>\n"
            }
            if open { body += "</section>\n" }
        }
        if body.isEmpty { body = "<section><empty-line/></section>" }
        let lang = Locale.current.language.languageCode?.identifier ?? "en"
        let date = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        let xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0" xmlns:l="http://www.w3.org/1999/xlink">
            <description>
              <title-info><genre>prose</genre><author><nickname>\(L("Unbekannt", "Unknown"))</nickname></author><book-title>\(esc(title))</book-title><lang>\(lang)</lang></title-info>
              <document-info><author><nickname>Isomer</nickname></author><program-used>Isomer</program-used><date value="\(date)">\(date)</date><id>\(UUID().uuidString)</id><version>1.0</version></document-info>
            </description>
            <body>
            <title><p>\(esc(title))</p></title>
            \(body)</body>
            </FictionBook>
            """
        try xml.write(to: out, atomically: false, encoding: .utf8)
    }

    // MARK: Kindle (MOBI, AZW, AZW3, PRC)

    func readMOBI(_ file: URL) throws -> (chapters: [NSAttributedString], cover: URL?) {
        let fail = Fail(Converter.cantRead)
        let d = [UInt8](try Data(contentsOf: file))
        func u16(_ o: Int) -> Int { o + 2 <= d.count ? Int(d[o]) << 8 | Int(d[o + 1]) : 0 }
        func u32(_ o: Int) -> Int { o + 4 <= d.count ? Int(d[o]) << 24 | Int(d[o + 1]) << 16 | Int(d[o + 2]) << 8 | Int(d[o + 3]) : 0 }
        guard d.count > 78, String(bytes: d[60..<68], encoding: .ascii).map({ ["BOOKMOBI", "TEXtREAd"].contains($0) }) == true else { throw fail }
        let count = u16(76)
        let offsets = (0..<count).map { u32(78 + 8 * $0) } + [d.count]
        func record(_ i: Int) -> ArraySlice<UInt8> {
            guard i >= 0, i < count, offsets[i] <= offsets[i + 1], offsets[i + 1] <= d.count else { return [] }
            return d[offsets[i]..<offsets[i + 1]]
        }
        let r0 = offsets[0]
        let compression = u16(r0), textLength = u32(r0 + 4), textRecords = u16(r0 + 8), encryption = u16(r0 + 12)
        if encryption != 0 {
            throw Fail(L("Das E-Book ist kopiergeschützt (DRM) und lässt sich nicht umwandeln.", "The e-book is copy protected (DRM) and can’t be converted."))
        }
        guard compression == 1 || compression == 2 else {
            throw Fail(L("Dieses Kindle-Format wird nicht unterstützt (Huffman-Komprimierung).", "This Kindle format isn’t supported (Huffman compression)."))
        }
        let isMobi = u32(r0 + 16) == 0x4D4F_4249  // "MOBI"
        let headerLength = isMobi ? u32(r0 + 20) : 0
        let encoding = isMobi ? u32(r0 + 28) : 1252
        let extraFlags = isMobi && headerLength >= 0xE4 ? u16(r0 + 0xF2) : 0
        let firstImage = isMobi ? u32(r0 + 0x6C) : 0xFFFF_FFFF
        // EXTH 201: cover as offset from the first picture record
        var coverIndex: Int?
        if isMobi, u32(r0 + 0x80) & 0x40 != 0 {
            let e = r0 + 16 + headerLength
            if u32(e) == 0x4558_5448 {  // "EXTH"
                var o = e + 12
                for _ in 0..<u32(e + 8) {
                    let type = u32(o), len = u32(o + 4)
                    if type == 201, len == 12 { coverIndex = u32(o + 8) }
                    guard len >= 8 else { break }
                    o += len
                }
            }
        }

        // text records, without their trailing entries
        var text: [UInt8] = []
        text.reserveCapacity(textLength)
        for i in 1...max(1, textRecords) {
            var r = Array(record(i))
            var trail = 0
            var flags = extraFlags >> 1
            while flags != 0 {
                if flags & 1 != 0 {
                    var size = 0
                    for b in r[max(0, r.count - trail - 4)..<max(0, r.count - trail)] {
                        if b & 0x80 != 0 { size = 0 }
                        size = size << 7 | Int(b & 0x7F)
                    }
                    trail += size
                }
                flags >>= 1
            }
            if extraFlags & 1 != 0, r.count > trail { trail += Int(r[r.count - trail - 1] & 3) + 1 }
            r.removeLast(min(trail, r.count))
            text += compression == 2 ? palmDoc(r) : r
        }
        if text.count > textLength, textLength > 0 { text.removeLast(text.count - textLength) }
        // AZW3 keeps style sheets after the book text; the FDST record says where the book text ends
        if isMobi, u32(r0 + 0x24) >= 8 {
            let fdst = record(u32(r0 + 0xC0))
            let f = fdst.startIndex
            if fdst.count >= 20, u32(f) == 0x4644_5354, u32(f + 8) >= 1, u32(f + 16) < text.count { text.removeLast(text.count - u32(f + 16)) }
        }
        var markup = (encoding == 65001 ? String(bytes: text, encoding: .utf8) : nil)
            ?? String(bytes: text, encoding: .windowsCP1252) ?? String(decoding: text, as: UTF8.self)
        if !isMobi {  // plain PalmDoc: text only
            markup = "<pre>" + markup.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;") + "</pre>"
        }

        // pictures: <img recindex="00001"> counts from the first picture record
        func picture(_ n: Int) -> String? {
            guard firstImage != 0xFFFF_FFFF else { return nil }
            let r = record(firstImage + n)
            let type: String
            switch Array(r.prefix(4)) {
            case [0xFF, 0xD8, 0xFF, 0xE0], [0xFF, 0xD8, 0xFF, 0xE1], [0xFF, 0xD8, 0xFF, 0xDB]: type = "jpeg"
            case [0x89, 0x50, 0x4E, 0x47]: type = "png"
            case [0x47, 0x49, 0x46, 0x38]: type = "gif"
            default: return nil
            }
            return "data:image/\(type);base64," + Data(r).base64EncodedString()
        }
        let images = try NSRegularExpression(pattern: #"<img\b[^>]*>"#, options: .caseInsensitive)
        let index = try NSRegularExpression(pattern: #"recindex\s*=\s*["']?(\d+)|kindle:embed:([0-9A-Va-v]{4})"#, options: .caseInsensitive)
        for m in images.matches(in: markup, range: NSRange(markup.startIndex..., in: markup)).reversed() {
            guard let r = Range(m.range, in: markup) else { continue }
            let tag = String(markup[r])
            var src: String?
            if let i = index.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) {
                if let g = Range(i.range(at: 1), in: tag), let n = Int(tag[g]) { src = picture(n - 1) }
                if let g = Range(i.range(at: 2), in: tag), let n = Int(tag[g], radix: 32) { src = picture(n - 1) }
            }
            markup.replaceSubrange(r, with: src.map { "<img src=\"\($0)\">" } ?? "")
        }
        // Kindle files mark chapter starts with page breaks
        // each part after the first starts with the rest of the page break tag
        let parts = markup.components(separatedBy: "<mbp:pagebreak").enumerated()
            .map { $0.offset == 0 ? $0.element : $0.element.replacingOccurrences(of: #"^[^>]*>"#, with: "", options: .regularExpression) }
        var chapters: [NSAttributedString] = []
        for (i, part) in parts.enumerated() {
            if cancelled { break }
            progress(0.3 * Double(i) / Double(parts.count))
            let chapter = try html("<html><head><meta charset=\"utf-8\"></head><body>\(part)</body></html>")
            if hasContent(chapter) { chapters.append(chapter) }
        }
        if chapters.isEmpty { throw fail }
        var cover: URL?
        if let n = coverIndex, let uri = picture(n), let comma = uri.firstIndex(of: ","),
           let data = Data(base64Encoded: String(uri[uri.index(after: comma)...])) {
            let url = try bookFolder().appendingPathComponent(uri.contains("png") ? "cover.png" : "cover.jpg")
            try data.write(to: url)
            cover = url
        }
        return (chapters, cover)
    }

    /// PalmDoc (LZ77) decompression
    func palmDoc(_ src: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(4096)
        var i = 0
        while i < src.count {
            let c = src[i]; i += 1
            switch c {
            case 1...8:
                let end = min(i + Int(c), src.count)
                out += src[i..<end]; i = end
            case 0x80...0xBF:
                guard i < src.count else { break }
                let pair = Int(c) << 8 | Int(src[i]); i += 1
                let dist = (pair >> 3) & 0x7FF, len = (pair & 7) + 3
                guard dist > 0, dist <= out.count else { continue }
                for _ in 0..<len { out.append(out[out.count - dist]) }
            case 0xC0...0xFF:
                out.append(0x20); out.append(c ^ 0x80)
            default:
                out.append(c)
            }
        }
        return out
    }

    /// Kindle book (MOBI 6) with one page break per chapter; runs on all Kindles and in Calibre
    func writeMOBI(_ chapters: [NSAttributedString], title: String, to out: URL) throws {
        func esc(_ t: String) -> String {
            t.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        var html = "<html><head><guide></guide></head><body>"
        for (n, chapter) in chapters.enumerated() {
            if n > 0 { html += "<mbp:pagebreak/>" }
            for p in paragraphs(chapter) {
                let text = p.runs.map { r -> String in
                    var t = esc(r.text)
                    if r.italic { t = "<i>\(t)</i>" }
                    if r.bold && p.level == 0 { t = "<b>\(t)</b>" }
                    return t
                }.joined()
                html += p.level > 0 ? "<h\(p.level)>\(text)</h\(p.level)>" : p.empty ? "<p><br/></p>" : "<p>\(text)</p>"
            }
        }
        html += "</body></html>"

        // text records of at most 4096 bytes, split between characters
        let bytes = [UInt8](html.utf8)
        var records: [[UInt8]] = []
        var start = 0
        while start < bytes.count {
            var end = min(start + 4096, bytes.count)
            while end < bytes.count, end > start, bytes[end] & 0xC0 == 0x80 { end -= 1 }
            records.append(Array(bytes[start..<end]))
            start = end
        }

        func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        func be32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        let name = [UInt8](title.utf8)
        let lang = Locale.current.language.languageCode?.identifier ?? "en"
        // EXTH: author, title and language
        var exth: [[UInt8]] = []
        func add(_ type: Int, _ value: [UInt8]) { exth.append(be32(type) + be32(value.count + 8) + value) }
        add(503, name)
        add(524, Array(lang.utf8))
        let exthBody = exth.flatMap { $0 }
        var exthBlock = Array("EXTH".utf8) + be32(12 + exthBody.count) + be32(exth.count) + exthBody
        while exthBlock.count % 4 != 0 { exthBlock.append(0) }

        let headerLength = 232
        let nameOffset = 16 + headerLength + exthBlock.count
        var r0 = be16(1) + be16(0) + be32(bytes.count) + be16(records.count) + be16(4096) + be16(0) + be16(0)
        var mobi = Array("MOBI".utf8) + be32(headerLength) + be32(2) + be32(65001) + be32(Int.random(in: 1..<0x7FFF_FFFF)) + be32(6)
        mobi += Array(repeating: 0xFF, count: 40)                       // 0x28 index records: none
        mobi += be32(records.count + 1)                                 // 0x50 first non-book record
        mobi += be32(nameOffset) + be32(name.count)                     // 0x54 full name
        let locales = ["en": 9, "de": 7, "fr": 12, "es": 10, "it": 16, "nl": 19, "ru": 25, "pt": 22]
        mobi += be32(locales[lang] ?? 9) + be32(0) + be32(0)            // 0x5C language
        mobi += be32(6)                                                 // 0x68 minimum reader version
        mobi += be32(0xFFFF_FFFF)                                       // 0x6C first picture record: none
        mobi += be32(0) + be32(0) + be32(0) + be32(0)                   // 0x70 Huffman: none
        mobi += be32(0x50)                                              // 0x80 EXTH present
        mobi += Array(repeating: 0, count: 32)                          // 0x84
        mobi += be32(0xFFFF_FFFF)                                       // 0xA4
        mobi += be32(0xFFFF_FFFF) + be32(0) + be32(0) + be32(0)         // 0xA8 DRM: none
        mobi += Array(repeating: 0, count: 8)                           // 0xB8
        mobi += be16(1) + be16(records.count) + be32(1)                 // 0xC0 first and last content record
        mobi += be32(0xFFFF_FFFF) + be32(1) + be32(0xFFFF_FFFF) + be32(1) // 0xC8 FCIS, FLIS: none
        mobi += Array(repeating: 0, count: 8)                           // 0xD8
        mobi += be32(0xFFFF_FFFF) + be32(0) + be32(0xFFFF_FFFF) + be32(0xFFFF_FFFF) // 0xE0
        mobi += be32(0)                                                 // 0xF0 no trailing entries
        mobi += be32(0xFFFF_FFFF)                                       // 0xF4 no index
        precondition(mobi.count == headerLength)
        r0 += mobi + exthBlock + name + [0, 0]
        while r0.count % 4 != 0 { r0.append(0) }

        let all = [r0] + records + [[0xE9, 0x8E, 0x0D, 0x0A]]           // last: end of file
        var db = [UInt8](repeating: 0, count: 32)
        let shortName = Array(title.unicodeScalars.map { $0.isASCII && $0.value >= 0x20 ? UInt8($0.value) : UInt8(ascii: "_") }.prefix(31))
        db.replaceSubrange(0..<shortName.count, with: shortName)
        let now = Int(Date().timeIntervalSince1970)
        db += be16(0) + be16(0) + be32(now) + be32(now) + be32(0) + be32(0) + be32(0) + be32(0)
        db += Array("BOOKMOBI".utf8) + be32(all.count * 2 - 1) + be32(0) + be16(all.count)
        var offset = 78 + 8 * all.count + 2
        for (i, r) in all.enumerated() {
            db += be32(offset) + [0] + [UInt8(i * 2 >> 16 & 0xFF), UInt8(i * 2 >> 8 & 0xFF), UInt8(i * 2 & 0xFF)]
            offset += r.count
        }
        db += [0, 0]
        for r in all { db += r }
        try Data(db).write(to: out)
    }

    // MARK: Plain structure for MOBI and FB2

    struct Paragraph {
        var level = 0  // 0 = body text, 1…3 = heading
        var runs: [(text: String, bold: Bool, italic: Bool)] = []
        var empty: Bool { runs.allSatisfy { $0.text.trimmingCharacters(in: .whitespaces).isEmpty } }
    }

    /// Paragraphs with bold and italic runs; larger text becomes a heading
    func paragraphs(_ doc: NSAttributedString) -> [Paragraph] {
        let full = NSRange(location: 0, length: doc.length)
        // the most used font size is the body text size
        var sizes: [CGFloat: Int] = [:]
        doc.enumerateAttribute(.font, in: full) { v, r, _ in sizes[(v as? NSFont)?.pointSize ?? 12, default: 0] += r.length }
        let base = sizes.max { $0.value < $1.value }?.key ?? 12
        var result: [Paragraph] = []
        (doc.string as NSString).enumerateSubstrings(in: full, options: .byParagraphs) { _, range, _, _ in
            var p = Paragraph()
            var biggest: CGFloat = 0
            doc.enumerateAttributes(in: range) { a, r, _ in
                let t = (doc.string as NSString).substring(with: r).replacingOccurrences(of: "\u{FFFC}", with: "")
                    .replacingOccurrences(of: "\u{0C}", with: "")
                guard !t.isEmpty else { return }
                let font = a[.font] as? NSFont
                let traits = font.map { NSFontManager.shared.traits(of: $0) } ?? []
                if !t.trimmingCharacters(in: .whitespaces).isEmpty { biggest = max(biggest, font?.pointSize ?? base) }
                p.runs.append((t, traits.contains(.boldFontMask), traits.contains(.italicFontMask)))
            }
            if biggest >= base * 1.6 { p.level = 1 } else if biggest >= base * 1.3 { p.level = 2 } else if biggest >= base * 1.1 { p.level = 3 }
            if p.empty { p.level = 0 }
            result.append(p)
        }
        // no runs of empty paragraphs
        return result.enumerated().filter { i, p in !(p.empty && (i == 0 || result[i - 1].empty)) }.map(\.element)
    }

    /// Text from a PDF: lines of one paragraph are joined, words split at the line end are put back together
    /// `keepBreaks`: a line clearly shorter than a full one ends its paragraph, and a numbered line starts a new one
    /// (for Markdown, where paragraphs and lists matter more than in an e-book)
    func reflow(_ s: NSMutableAttributedString, keepBreaks: Bool = false) -> NSAttributedString {
        let ns = s.string as NSString
        func char(_ i: Int) -> Character { Character(UnicodeScalar(ns.character(at: i)) ?? " ") }
        var full = Int.max
        if keepBreaks {
            let lengths = s.string.split(separator: "\n").map(\.count).filter { $0 > 0 }.sorted()
            if lengths.count >= 4 { full = lengths[lengths.count * 9 / 10] }
        }
        func lineLength(endingAt i: Int) -> Int {
            var j = i - 1
            while j >= 0, ns.character(at: j) != 10 { j -= 1 }
            return i - j - 1
        }
        func startsNumbered(_ i: Int) -> Bool {
            let rest = ns.substring(with: NSRange(location: i, length: min(6, ns.length - i)))
            return rest.range(of: "^[0-9]{1,3}[.)] ", options: .regularExpression) != nil
        }
        var i = ns.length - 2
        while i > 0 {
            defer { i -= 1 }
            guard ns.character(at: i) == 10 else { continue }
            let before = char(i - 1), after = char(i + 1)
            guard before.isLetter || before.isNumber || ",;-\u{00AD}".contains(before), after.isLetter || after.isNumber else { continue }
            if keepBreaks, full != .max, lineLength(endingAt: i) < full * 3 / 4 || startsNumbered(i + 1) { continue }
            // a line in another text size is a heading, not part of the paragraph
            guard (s.attribute(.font, at: i - 1, effectiveRange: nil) as? NSFont)?.pointSize
                    == (s.attribute(.font, at: i + 1, effectiveRange: nil) as? NSFont)?.pointSize else { continue }
            if before == "\u{00AD}" || (before == "-" && after.isLowercase && i >= 2 && char(i - 2).isLowercase) {
                s.deleteCharacters(in: NSRange(location: i - 1, length: 2))
            } else if before == "-" {
                s.deleteCharacters(in: NSRange(location: i, length: 1))
            } else {
                s.replaceCharacters(in: NSRange(location: i, length: 1), with: " ")
            }
        }
        return s
    }
}

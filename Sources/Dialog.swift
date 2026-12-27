import AVFoundation
import Cocoa
import PDFKit
import UniformTypeIdentifiers

final class ConvertDialog: NSObject, NSWindowDelegate {
    /// media = videos and audio mixed (everything becomes audio), merge = images and PDFs mixed,
    /// pack = folders with nothing to convert inside (only packing)
    /// photosVideos = photos, videos, audio and PDFs together (made playable everywhere, or smaller),
    /// pack = folders with nothing to convert inside, and selections of different kinds (only packing)
    enum Mode: String { case image, video, audio, media, pdf, document, merge, sheet, slides, archive, pack, photosVideos }

    /// The selection as it came in (folders included)
    let files: [URL]
    /// why only packing is offered, shown under the file name
    private var missing: String?
    /// What gets converted: the selection with folders replaced by the files inside
    private let contents: [URL]
    private let hasFolder: Bool
    let mode: Mode
    private let done: (String?) -> Void
    private var window: NSWindow!
    private var main: NSPopUpButton!
    private var size: NSPopUpButton?
    private var strip: NSButton?
    private var mute: NSButton?
    private var pages: NSTextField?
    private var pagesRow: NSGridRow?
    private var ok: NSButton!
    private var stack: NSStackView!
    private var headerView: FileHeader?
    /// Why the last try didn't work shows below the file name; gone as soon as something is changed
    private var hasMessage = false
    private var answered = false
    /// true: lives inside the app window (opened directly), which stays open on Cancel and Convert
    private let adopted: Bool
    private let defaults = UserDefaults.standard
    /// Folder picked on "Convert" when "Ask Where to Save" is on
    private(set) var outputDir: URL?

    /// Pages, Numbers or Keynote the selection needs and that isn't installed
    static func missingApp(_ urls: [URL]) -> Converter.IWork? {
        let apps = Set(urls.compactMap { u -> Converter.IWork? in
            // .pages documents are read without Pages too (libetonyek)
            let a = Converter.IWork.handling(u)
            return a == .pages ? nil : a
        })
        return apps.first { $0.installed == nil }
    }

    private static func mode(for kinds: Set<FileKind>) -> Mode? {
        if kinds.count > 1 {
            // pages of all kinds become one PDF: pictures, PDFs, Word, spreadsheets, presentations
            if kinds.isSubset(of: [.image, .pdf, .document, .sheet, .slides]) { return .merge }
            if kinds.isSubset(of: [.video, .audio]) { return .media }
            // anything else that can be made smaller: photos with videos, songs or PDFs
            if kinds.isSubset(of: [.image, .video, .audio, .pdf]) { return .photosVideos }
            return nil
        }
        switch kinds.first {
        case .image: return .image
        case .video: return .video
        case .audio: return .audio
        case .pdf: return .pdf
        case .document: return .document
        case .sheet: return .sheet
        case .slides: return .slides
        case .archive: return .archive
        default: return nil
        }
    }

    /// nil if there is nothing to convert for the selection (reason: `problem`)
    init?(files urls: [URL], in host: NSWindow? = nil, done: @escaping (String?) -> Void) {
        guard !urls.isEmpty else { return nil }
        files = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        hasFolder = files.contains(where: Kinds.isFolder)
        if hasFolder {
            // a folder is only converted when it mainly holds one kind of file (photos, music, scans);
            // anything else (projects, downloads, mixed folders) is packed instead
            let all = Kinds.expand(files)
            let look = Kinds.prefetch(all)
            let kind = { Kinds.kind($0, look: look) }
            let known = all.filter { kind($0) != .other }
            let counts = Dictionary(grouping: known, by: kind).mapValues(\.count)
            var m: Mode?
            var inside: [URL] = []
            if let top = counts.max(by: { $0.value < $1.value }), top.value * 10 >= all.count * 8, let tm = Self.mode(for: [top.key]) {
                m = tm
                inside = known.filter { kind($0) == top.key }
            } else if (counts[.image, default: 0] + counts[.video, default: 0] + counts[.audio, default: 0]) * 10 >= all.count * 8 {
                // camera roll exports: photos and videos, maybe voice memos
                m = .photosVideos
                // PDFs in it are made smaller too, so they count as part of the job
                inside = known.filter { [.image, .video, .audio, .pdf].contains(kind($0)) }
            }
            var m2 = m ?? .pack
            // spreadsheets or presentations without Numbers or Keynote: only packing
            if [.sheet, .slides].contains(m2), inside.contains(where: { Converter.IWork.handling($0)?.installed == nil }) { m2 = .pack }
            mode = m2
            contents = m2 == .pack ? [] : inside
        } else {
            let look = Kinds.prefetch(urls)
            var m = Self.mode(for: Set(urls.map { Kinds.kind($0, look: look) }))
            // without Pages, Numbers or Keynote these can only be packed; the header says what's missing
            if m != nil, let app = Self.missingApp(urls) {
                m = nil
                missing = L("Umwandeln braucht \(app.name), kostenlos im App Store", "Converting needs \(app.name), free on the App Store")
            }
            mode = m ?? .pack
            contents = m == nil ? [] : files
        }
        self.done = done
        adopted = host != nil
        super.init()
        window = host
        build()
        readFacts()
    }

    // MARK: Layout

    /// several files to convert (decides "one PDF each" and similar)
    private var multi: Bool { contents.count > 1 }
    private var exts: Set<String> { Set(contents.map(Kinds.norm)) }
    private var single: String? { exts.count == 1 ? exts.first : nil }

    /// Target formats without the format the files already have
    private func targets(_ list: [(String, String)]) -> [(String, String)] {
        list.filter { $0.0 == "-" || $0.0 == "#" || $0.0 != single }
    }

    /// common formats first, rare ones after a line
    static let audioTargets = [("mp3", "MP3"), ("m4a", "M4A"), ("wav", "WAV"), ("-", ""), ("flac", "FLAC"), ("aiff", "AIFF"), ("opus", "Opus"),
                               ("alac", "Apple Lossless"), ("m4r", L("iPhone-Klingelton (M4R)", "iPhone Ringtone (M4R)"))]
    static let packTargets = [("pack:zip", "ZIP"), ("pack:7z", "7z"), ("pack:tgz", "TAR.GZ")]

    private func build() {
        let grid = NSGridView()
        grid.rowSpacing = 10
        grid.columnSpacing = 8

        var labels: [NSTextField] = []
        func row(_ label: String, _ view: NSView) -> NSGridRow {
            let l = NSTextField(labelWithString: label)
            l.alignment = .right
            labels.append(l)
            // VoiceOver reads "Format, JPEG" instead of only the value
            view.setAccessibilityLabel(label.trimmingCharacters(in: CharacterSet(charactersIn: ":")))
            return grid.addRow(with: [l, view])
        }
        func check(_ title: String) -> NSButton {
            let b = KeyButton(checkboxWithTitle: title, target: self, action: #selector(changed))
            b.setContentHuggingPriority(.defaultLow, for: .horizontal)
            _ = grid.addRow(with: [NSGridCell.emptyContentView, b])
            return b
        }

        switch mode {
        case .image:
            // SVG can only be read, so there is no "Unchanged"
            let readOnly = !exts.isDisjoint(with: Kinds.readOnly)
            var list = [("jpg", "JPEG"), ("png", "PNG"), ("heic", "HEIC"), ("webp", "WebP"), ("pdf", multi ? L("PDF je Bild", "PDF per Image") : "PDF")]
            if multi { list.append(("merge", L("Eine PDF mit allen", "One PDF with All"))) }
            // animated GIFs are usually wanted as a video
            if exts == ["gif"] { list.append(("mp4", L("Video (MP4)", "Video (MP4)"))) }
            list += [("-", ""), ("avif", "AVIF"), ("tiff", "TIFF"), ("gif", "GIF"), ("ico", L("ICO-Symbol", "ICO Icon"))]
            main = popup(list, fallback: single == "jpg" || readOnly ? "png" : "jpg")
            _ = row("Format:", main)
            let s = popup([], remember: false)
            s.action = #selector(sizeChanged)
            size = s
            _ = row(L("Größe:", "Size:"), s)
            strip = check(L("Ort und Kameradaten entfernen", "Remove location and camera data"))
            strip?.toolTip = L("Entfernt Aufnahmeort, Kamera und Datum aus der Datei", "Removes where, when and with which camera it was taken")

        case .video:
            let list = [("mp4", "MP4"), ("mov", "MOV"), ("gif", "GIF"), ("-", ""), ("mkv", "MKV"), ("webm", "WebM"),
                        ("-", ""), ("#", L("Nur Ton", "Audio Only")), ("mp3", "MP3"), ("m4a", "M4A"), ("wav", "WAV")]
            main = popup(list, fallback: single == "mp4" ? "mov" : "mp4")
            _ = row("Format:", main)
            let s = popup([], remember: false)
            s.action = #selector(sizeChanged)
            size = s
            _ = row(L("Größe:", "Size:"), s)
            mute = check(L("Ton entfernen", "Remove sound"))

        case .audio:
            // audio has no size menu: the formats alone
            main = popup(targets(Self.audioTargets), fallback: single == "mp3" ? "m4a" : "mp3")
            _ = row("Format:", main)

        case .media:
            // Videos and audio together: everything becomes audio in the chosen format
            let list = [("compress", L("Verkleinern", "Make Smaller")), ("-", ""), ("#", L("Nur Ton", "Audio Only"))] + Self.audioTargets
            main = popup(list, fallback: "mp3")
            smallerHint()
            _ = row("Format:", main)

        case .pdf:
            var list: [(String, String)] = [("compress", L("Verkleinern", "Make Smaller")), ("compress2", L("Stark verkleinern", "Make Much Smaller")), ("-", ""),
                                            ("split", L("Seiten einzeln speichern", "Save Pages Separately")), ("pick", L("Seiten auswählen", "Choose Pages"))]
            if multi { list.append(("merge", L("Zusammenfügen", "Merge"))) }
            list += [("-", ""), ("rotateR", L("Nach rechts drehen", "Rotate Right")), ("rotateL", L("Nach links drehen", "Rotate Left")),
                     ("-", ""), ("#", L("Umwandeln in", "Convert To")), ("jpg", L("JPEG-Bilder", "JPEG Images")), ("docx", "Word"),
                     ("md", "Markdown"), ("epub", L("E-Book (EPUB)", "E-Book (EPUB)")), ("-", "")]
            // protected PDFs can lose their password, the others get one
            // the first PDFs are enough: opening thousands would hold up the window
            let locked = contents.prefix(50).map { PDFDocument(url: $0)?.isEncrypted == true }
            if locked.contains(false) { list.append(("lock", L("Mit Passwort schützen", "Protect with Password"))) }
            if locked.contains(true) { list.append(("unlock", L("Passwort entfernen", "Remove Password"))) }
            main = popup(list, fallback: locked.contains(false) ? "compress" : "unlock")
            // a single page can't be split or picked from: greyed out, as macOS does, instead of a note afterwards
            if contents.count == 1, let doc = PDFDocument(url: contents[0]), !doc.isLocked, doc.pageCount < 2 {
                for item in main.itemArray where ["split", "pick"].contains(item.representedObject as? String) { item.isEnabled = false }
                if main.selectedItem?.isEnabled == false { main.select(main.itemArray.first { $0.representedObject as? String == "compress" }) }
            }
            _ = row(L("Aktion:", "Action:"), main)
            let f = NSTextField(string: "")
            f.placeholderString = L("z. B. 1-3, 5, 8-", "e.g. 1-3, 5, 8-")
            f.delegate = self
            pages = f
            pagesRow = row(L("Seiten:", "Pages:"), f)

        case .document:
            var list = targets([("pdf", "PDF"), ("docx", "Word"), ("txt", L("Text", "Plain Text")),
                                ("-", ""), ("odt", "OpenDocument"), ("rtf", "RTF"), ("html", "HTML"), ("md", "Markdown"), ("epub", L("E-Book (EPUB)", "E-Book (EPUB)")),
                                ("mobi", "Kindle (MOBI)"), ("fb2", "FictionBook (FB2)")])
            // Pages opens Word, RTF and text
            if Converter.IWork.pages.installed != nil, exts.isSubset(of: ["docx", "doc", "rtf", "txt", "text"]) { list.append(("pages", "Pages")) }
            main = popup(list, fallback: "pdf")
            _ = row("Format:", main)

        case .sheet:
            main = popup(targets([("pdf", "PDF"), ("xlsx", "Excel"), ("csv", "CSV"), ("numbers", "Numbers")]), fallback: "pdf")
            _ = row("Format:", main)

        case .slides:
            main = popup(targets([("pdf", "PDF"), ("pptx", "PowerPoint"), ("key", "Keynote"), ("-", ""),
                                  ("jpg", L("Bilder (JPEG)", "Images (JPEG)")), ("png", L("Bilder (PNG)", "Images (PNG)"))]), fallback: "pdf")
            _ = row("Format:", main)

        case .archive:
            main = popup([("unpack", L("Entpacken", "Unpack")), ("-", ""), ("#", L("Umwandeln in", "Convert To"))]
                         + targets([("zip", "ZIP"), ("7z", "7z"), ("tgz", "TAR.GZ"), ("tar", "TAR"), ("txz", "TAR.XZ"), ("tbz2", "TAR.BZ2")]),
                         fallback: "unpack")
            _ = row(L("Aktion:", "Action:"), main)

        case .pack:
            main = popup(Self.packTargets, fallback: "pack:zip")
            _ = row("Format:", main)

        case .merge:
            var list = [("merge", L("Zu einer PDF zusammenfügen", "Merge into one PDF")), ("each", L("Je eine PDF", "One PDF Each"))]
            // only pictures and PDFs: those can also each be made smaller
            if contents.allSatisfy({ [.image, .pdf].contains(Kinds.kind($0)) }) { list += [("-", ""), ("compress", L("Verkleinern", "Make Smaller"))] }
            main = popup(list, fallback: "merge")
            _ = row(L("Aktion:", "Action:"), main)

        case .photosVideos:
            // "JPEG and MP4" only when a photo or video isn't in a format that opens everywhere already
            let needsCompat = contents.contains { u in
                switch Kinds.kind(u) {
                case .image: !["jpg", "png", "gif"].contains(Kinds.norm(u))
                case .video: Kinds.norm(u) != "mp4"
                default: false
                }
            }
            var list = [("compress", L("Verkleinern", "Make Smaller"))]
            if needsCompat { list.insert(("compat", L("JPEG und MP4", "JPEG and MP4")), at: 0) }
            // with songs among them, "JPEG and MP4" would leave most files untouched
            let songs = contents.contains { Kinds.kind($0) == .audio }
            main = popup(list, fallback: needsCompat && !songs ? "compat" : "compress")
            _ = row(L("Aktion:", "Action:"), main)
            smallerHint()
            if needsCompat { main.itemArray.first?.toolTip = L("Fotos werden JPEG, Videos MP4: lässt sich überall öffnen", "Photos become JPEG, videos MP4: opens everywhere") }
        }
        // everything can also be packed as it is (a single archive only converts, packing it again makes no sense)
        if mode != .pack, hasFolder || files.count > 1 || mode != .archive, let menu = main.menu {
            menu.addItem(.separator())
            menu.addItem(NSMenuItem.sectionHeader(title: hasFolder ? L("Ordner packen", "Archive Folder") : L("Packen", "Archive")))
            for (id, title) in Self.packTargets {
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.representedObject = id
                menu.addItem(item)
            }
            if Settings.rememberChoice, let saved = defaults.string(forKey: "letzte.\(mode.rawValue)"), saved.hasPrefix("pack:"),
               let i = main.itemArray.firstIndex(where: { $0.representedObject as? String == saved }) { main.selectItem(at: i) }
        }
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).xPlacement = .fill
        // popups start where the file name above starts (icon 48 + spacing 12 = label column + column spacing)
        grid.column(at: 0).width = max(52, labels.map { ceil($0.intrinsicContentSize.width) }.max() ?? 0)
        grid.rowAlignment = .firstBaseline

        // Buttons
        let cancel = ActionButton(L("Abbrechen", "Cancel"), self, #selector(cancelPressed))
        cancel.keyEquivalent = "\u{1b}"
        ok = ActionButton(L("Umwandeln", "Convert"), self, #selector(okPressed))
        ok.keyEquivalent = "\r"
        let buttons = NSStackView()
        buttons.addView(cancel, in: .trailing)
        buttons.addView(ok, in: .trailing)
        buttons.spacing = 12
        cancel.widthAnchor.constraint(greaterThanOrEqualToConstant: 92).isActive = true
        ok.widthAnchor.constraint(equalTo: cancel.widthAnchor).isActive = true

        let top = header()
        headerView = top as? FileHeader
        stack = NSStackView(views: [top, grid, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 20
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.widthAnchor.constraint(equalToConstant: 400).isActive = true
        grid.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true

        if !adopted {
            // the same window as the app window: buttons and title in the same place, the page below them
            window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.toolbar = NSToolbar()
            window.toolbarStyle = .unified
            window.titleVisibility = .hidden
            window.autorecalculatesKeyViewLoop = true
            window.level = Settings.windowLevel
            window.backgroundColor = Settings.windowBackground
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.title = "Isomer"
            let content = NSView()
            stack.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: content.topAnchor, constant: AppWindow.topInset),
                stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            ])
            window.contentView = content
            AppWindow.addTitle(to: window)
            window.isReleasedWhenClosed = false
            window.animationBehavior = .documentWindow
            window.delegate = self
            update()
        }
    }

    // MARK: Inside the app window

    /// Options as a page of the app window
    var view: NSView { stack }
    /// The app window refits itself when rows appear or disappear
    var onResize: (() -> Void)?

    func prepare() { update() }

    /// Cursor into the page field when choosing pages, otherwise no focus ring
    func focus() { window.makeFirstResponder(mode == .pdf && id(main) == "pick" ? pages : nil) }

    /// Replaced by other options in the app window: no answer anymore
    func discard() { answered = true; stopReading() }

    /// Window closed while the options were showing
    func dismiss() {
        guard !answered else { return }
        answered = true
        stopReading()
        done(nil)
    }

    private func header() -> NSView {
        if hasFolder {
            // folder: what's inside that will be converted, e.g. "Folder – 23 Images, 40 MB", or its whole size when packing
            let folders = files.allSatisfy(Kinds.isFolder)
            let title = files.count == 1 ? files[0].lastPathComponent
                : folders ? L("\(files.count) Ordner", "\(files.count) Folders") : L("\(files.count) Objekte", "\(files.count) Items")
            var parts = [files.count == 1 ? typeName(files[0]) : nil]
            if mode != .pack {
                parts.append(contents.count == 1 ? L("1 Datei", "1 File") : "\(contents.count) \(countNoun)")
                let bytes = contents.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
                parts.append(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
            } else {
                parts.append(ByteCountFormatter.string(fromByteCount: Int64(packFacts.reduce(0) { $0 + $1.1 }), countStyle: .file))
            }
            return FileHeader(files: files, title: title, subtitle: Isomer.facts(parts.compactMap { $0 }))
        }
        let bytes = files.reduce(0) { $0 + FileHeader.size(of: $1) }
        let sizeText = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        // for multiple files, the contained formats, so it's clear what is selected
        let several = files.count > 1
        let type = several ? formats : typeName(files[0])
        return FileHeader(files: files, title: several ? "\(files.count) \(countNoun)" : files[0].lastPathComponent,
                          subtitle: missing ?? Isomer.facts([type, sizeText].compactMap { $0 }))
    }

    /// "JPEG, PNG" or "MP4, MP3" in selection order
    private var formats: String {
        var seen: [String] = []
        for f in files { let e = Kinds.norm(f) == "jpg" ? "JPEG" : Kinds.norm(f).uppercased(); if !seen.contains(e) { seen.append(e) } }
        return seen.count > 4 ? seen.prefix(3).joined(separator: ", ") + " …" : seen.joined(separator: ", ")
    }

    private var countNoun: String {
        switch mode {
        case .image: L("Bilder", "Images")
        case .video: L("Videos", "Videos")
        case .audio: L("Audiodateien", "Audio Files")
        case .pdf: "PDFs"
        case .document: L("Dokumente", "Documents")
        case .sheet: L("Tabellen", "Spreadsheets")
        case .slides: L("Präsentationen", "Presentations")
        case .archive: L("Archive", "Archives")
        case .media, .merge, .pack, .photosVideos: L("Dateien", "Files")
        }
    }

    private func typeName(_ url: URL) -> String? {
        // formats no installed app describes (MKV without a player app): at least the extension
        (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)?.localizedDescription
            ?? (url.pathExtension.isEmpty ? nil : url.pathExtension.uppercased())
    }

    private func popup(_ items: [(String, String)], fallback: String? = nil, remember: Bool = true) -> NSPopUpButton {
        let p = KeyPopUp(frame: .zero, pullsDown: false)
        p.menu?.autoenablesItems = false
        for (id, title) in items {
            switch id {
            case "-": p.menu?.addItem(.separator())
            case "#": p.menu?.addItem(NSMenuItem.sectionHeader(title: title))
            default:
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.representedObject = id
                p.menu?.addItem(item)
            }
        }
        // never preselect the format the files already have: that would only show "Already JPEG."
        let saved = remember && Settings.rememberChoice ? defaults.string(forKey: "letzte.\(mode.rawValue)").flatMap { $0 == single ? nil : $0 } : nil
        for id in [saved, fallback].compactMap({ $0 }) {
            if let i = p.itemArray.firstIndex(where: { $0.representedObject as? String == id }) { p.selectItem(at: i); break }
        }
        if p.selectedItem?.representedObject == nil, let first = p.itemArray.first(where: { $0.representedObject != nil }) { p.select(first) }
        p.target = self
        p.action = #selector(changed)
        return p
    }

    /// "Make Smaller" turns lossless audio into M4A: said on the menu item
    private func smallerHint() {
        let lossless = contents.contains { Kinds.kind($0) == .audio && !["mp3", "opus", "ogg", "m4a", "aac", "m4b"].contains(Kinds.norm($0)) }
        guard lossless else { return }
        main.itemArray.first { $0.representedObject as? String == "compress" }?.toolTip =
            L("WAV, FLAC und andere verlustfreie Audiodateien werden dabei M4A", "WAV, FLAC and other lossless audio become M4A")
    }

    // MARK: State

    private func id(_ p: NSPopUpButton?) -> String { p?.selectedItem?.representedObject as? String ?? "" }
    private func on(_ b: NSButton?) -> Bool { b?.isEnabled == true && b?.state == .on }

    @objc private func changed() { clearMessage(); update() }

    /// What went wrong, shown in the page instead of an alert. `warning`: something failed (triangle on the icon);
    /// without it, it's only a note ("Nothing to do").
    func showMessage(_ title: String, _ text: String, warning: Bool) {
        guard let h = headerView else { return }
        h.note = text
        h.warning = warning
        hasMessage = true
        MessageView.announce(title, text)
    }

    private func clearMessage() {
        guard hasMessage, let h = headerView else { return }
        hasMessage = false
        h.note = nil
        h.warning = false
        resize()
    }

    /// The button names what happens, instead of always "Convert".
    private func buttonTitle(_ m: String) -> String {
        if m.hasPrefix("pack:") { return L("Packen", "Archive") }
        switch (mode, m) {
        case (_, "unpack"): return L("Entpacken", "Unpack")
        case (.pdf, "lock"): return L("Schützen", "Protect")
        case (.pdf, "unlock"): return L("Entfernen", "Remove")
        case (_, "compress"), (_, "compress2"): return L("Verkleinern", "Make Smaller")
        case (.pdf, "rotateR"), (.pdf, "rotateL"): return L("Drehen", "Rotate")
        case (.pdf, "split"), (.pdf, "pick"): return L("Speichern", "Save")
        case (_, "merge"): return L("Zusammenfügen", "Merge")
        // same format: only smaller or without location data / sound
        case (.image, _) where m == single, (.video, _) where m == single:
            return id(size).isEmpty ? L("Speichern", "Save") : L("Verkleinern", "Make Smaller")
        default: return L("Umwandeln", "Convert")
        }
    }

    private func update() {
        let m = id(main)
        // after the sizes below are set: the button depends on them
        defer { ok.title = buttonTitle(m) }
        if m.hasPrefix("pack:") || mode == .pack {
            for c in [size as NSControl?, strip, mute] { c?.isEnabled = false }
            if pagesRow?.isHidden == false { pagesRow?.isHidden = true; resize() }
            ok.isEnabled = true
            return
        }
        // nothing would change (same format, same size): nothing to convert
        var already = false
        switch mode {
        case .image:
            let fixed = ["pdf", "merge", "mp4", "ico"].contains(m)   // no size choice
            let fixedName = m == "ico" ? "256 × 256" : L("Originalgröße", "Actual Size")
            setSizes(fixed ? [("", titled(fixedName, total { imageBytes($0, m, nil) }))] : imageSizes(m), keepOriginal: m != single || on(strip))
            size?.isEnabled = !fixed
            // GIFs hold no location or camera data
            strip?.isEnabled = !fixed && exts != ["gif"]
            already = m == single && id(size).isEmpty && !on(strip)
        case .video:
            if Self.audioOnly.contains(m) {
                setSizes([("", titled(L("Nur Ton", "Audio Only"), total { audioBytes($0, m) }))])
            } else if m == "gif" {
                // 15 frames a second, at most 720 wide, as the converter makes it
                setSizes([("", titled(L("Automatisch", "Automatic"), total(gifBytes)))])
            } else {
                setSizes(videoSizes(m), keepOriginal: m != single || on(mute))
            }
            let other = Self.audioOnly.contains(m) || m == "gif"
            size?.isEnabled = !other
            mute?.isEnabled = !other
            already = m == single && id(size).isEmpty && !on(mute)
        case .audio, .media:
            already = m == single
        case .pdf:
            let pick = m == "pick"
            if pagesRow?.isHidden != !pick {
                pagesRow?.isHidden = !pick
                if pick { window.makeFirstResponder(pages) }
                resize()
            }
            ok.isEnabled = !pick || !(pages?.stringValue.trimmingCharacters(in: .whitespaces).isEmpty ?? true)
            return
        case .document, .merge, .sheet, .slides, .archive, .pack, .photosVideos:
            break
        }
        ok.isEnabled = !already
    }

    // MARK: Expected sizes

    private static let audioOnly = Set(Kinds.audioTargets)

    /// What is known about each file, for the sizes in the menus (empty for very many files)
    private struct Facts: Sendable { var ext = "", bytes = 0.0, w = 0.0, h = 0.0, seconds = 0.0 }
    /// Empty for very many files, and for videos until all of them are read: the menus then show no sizes yet
    private var facts: [Facts] = []
    private var found: [Int: Facts] = [:]
    private var reading: [Operation] = []
    /// shared by all windows, so never more than a few ffprobe processes run at once
    private static let reader: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 4
        q.qualityOfService = .userInitiated
        return q
    }()

    /// Pictures only need their header, read at once; videos are read in the background, as ffprobe takes a while each
    private func readFacts() {
        guard contents.count <= 100 else { return }
        if mode == .image { facts = contents.map(Self.facts(of:)); return update() }
        guard mode == .video else { return }
        reading = contents.enumerated().map { i, url in
            BlockOperation { [weak self] in
                let f = Self.facts(of: url)
                // not while a menu is open (default run loop mode only), so its items don't change under the pointer
                DispatchQueue.main.async {
                    RunLoop.main.perform(inModes: [.default]) { MainActor.assumeIsolated { self?.took(i, f) } }
                }
            }
        }
        Self.reader.addOperations(reading, waitUntilFinished: false)
    }

    /// One file read; with the last one the sizes are filled in, unless this window is already done with
    private func took(_ i: Int, _ f: Facts) {
        guard !answered, !fading else { return }
        found[i] = f
        guard found.count == contents.count else { return }
        facts = contents.indices.compactMap { found[$0] }
        update()
    }

    private func stopReading() {
        reading.forEach { $0.cancel() }
        reading = []
    }

    private nonisolated static func facts(of url: URL) -> Facts {
        var f = Facts(ext: Kinds.norm(url), bytes: Double(FileHeader.size(of: url)))
        switch Kinds.kind(url) {
        case .image:
            if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
               let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
                f.w = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
                f.h = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
            }
        case .video, .audio:
            (f.seconds, f.w, f.h) = media(url)
        default: break
        }
        return f
    }

    /// Duration and picture size; zero for files AVFoundation can't read (MKV, WebM, ...)
    private nonisolated static func media(_ url: URL) -> (Double, Double, Double) {
        final class Box: @unchecked Sendable { var v = (0.0, 0.0, 0.0) }
        let box = Box(), done = DispatchSemaphore(value: 0)
        let asset = AVURLAsset(url: url)
        Task.detached {
            defer { done.signal() }
            guard let d = try? await asset.load(.duration), d.seconds.isFinite else { return }
            var w = 0.0, h = 0.0
            if let t = try? await asset.loadTracks(withMediaType: .video).first,
               let v = try? await t.load(.naturalSize, .preferredTransform) {
                let r = CGRect(origin: .zero, size: v.0).applying(v.1)
                w = abs(r.width); h = abs(r.height)
            }
            box.v = (d.seconds, w, h)
        }
        _ = done.wait(timeout: .now() + 2)
        return box.v.0 > 0 ? box.v : probe(url)
    }

    /// MKV, WebM, AVI and others AVFoundation can't open: asked from the bundled ffprobe
    private nonisolated static func probe(_ url: URL) -> (Double, Double, Double) {
        guard let tool = try? Converter.tool("ffprobe") else { return (0, 0, 0) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = ["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height:format=duration", "-of", "csv=p=0", url.path]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return (0, 0, 0) }
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        var w = 0.0, h = 0.0, seconds = 0.0
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: ",").compactMap { Double($0) }
            if parts.count == 2 { (w, h) = (parts[0], parts[1]) } else if parts.count == 1 { seconds = parts[0] }
        }
        return (seconds, w, h)
    }

    /// Sum over all files, nil if one can't be estimated
    private func total(_ each: (Facts) -> Double?) -> Double? {
        guard !facts.isEmpty else { return nil }
        var sum = 0.0
        for f in facts { guard let b = each(f) else { return nil }; sum += b }
        return sum
    }

    /// "about 3.7 MB"
    private func about(_ bytes: Double) -> String {
        let s = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        return L("ca. \(s)", "about \(s)")
    }

    /// "Medium (about 610 KB)", as Mail shows the image size
    private func titled(_ name: String, _ bytes: Double?) -> String {
        bytes.map { "\(name) (\(about($0)))" } ?? name
    }

    /// Bytes per pixel at full size and when made smaller (smaller steps also save a little harder)
    private static let perPixel: [String: (Double, Double)] = ["jpg": (0.24, 0.18), "heic": (0.18, 0.13), "webp": (0.05, 0.04), "avif": (0.05, 0.04),
                                                                "png": (0.9, 0.9), "tiff": (3, 3), "gif": (0.25, 0.25), "bmp": (3, 3)]
    private static let lossy: Set<String> = ["jpg", "heic", "webp", "avif"]

    private func imageBytes(_ f: Facts, _ fmt: String, _ step: Double?) -> Double? {
        let long = max(f.w, f.h)
        guard long > 0 else { return nil }
        // formats with a fixed result, measured on photos
        switch fmt {
        case "ico": return 32_000
        case "icns": return 160_000 * pow(min(long, 1024) / 1024, 2)
        case "pdf", "merge":
            // the picture goes in as it is, or as JPEG
            return Self.lossy.contains(f.ext) ? f.bytes * 1.1 : min(f.w * f.h * 0.3, f.bytes)
        case "mp4": return f.bytes * 0.3
        default: break
        }
        guard let bpp = Self.perPixel[fmt] else { return nil }
        let k = min(step ?? long, long) / long, smaller = k < 1
        let px = f.w * f.h * k * k
        if fmt == f.ext { return f.bytes * k * k * (smaller && Self.lossy.contains(fmt) ? 0.75 : 1) }
        let rate = smaller ? bpp.1 : bpp.0
        // from a lossy original: relative to how strongly it is already compressed (smooth pictures stay small)
        if let src = Self.perPixel[f.ext], Self.lossy.contains(f.ext) { return min(px * rate, f.bytes * k * k * rate / src.0) }
        // WebP from PNG, GIF or TIFF stays lossless at full size
        if fmt == "webp", !smaller { return min(px * 0.9, f.bytes) * 0.55 }
        if Self.lossy.contains(fmt) { return min(px * rate, f.bytes * k * k) }
        return px * rate
    }

    private func imageSizes(_ fmt: String) -> [(String, String)] {
        let steps: [(String, Double?, String)] = [("", nil, L("Originalgröße", "Actual Size")), ("max1920", 1920, L("Groß", "Large")),
                                                  ("max1280", 1280, L("Mittel", "Medium")), ("max640", 640, L("Klein", "Small"))]
        // only steps that make at least one picture smaller
        let longest = facts.map { max($0.w, $0.h) }.max().flatMap { $0 > 0 ? $0 : nil } ?? .infinity
        return steps.filter { $0.1 == nil || longest > $0.1! }.map { id, step, name in
            // for one picture the pixels say how sharp it stays: "Medium (1280 × 960, about 340 KB)"
            var parts: [String] = []
            if facts.count == 1, let f = facts.first, longest.isFinite {
                let k = min(step ?? longest, longest) / longest
                parts.append("\(Int((f.w * k).rounded())) × \(Int((f.h * k).rounded()))")
            }
            if let b = total({ imageBytes($0, fmt, step) }) { parts.append(about(b)) }
            return (id, parts.isEmpty ? name : "\(name) (\(parts.joined(separator: ", ")))")
        }
    }

    private func videoBytes(_ f: Facts, _ step: Double?) -> Double? {
        let short = min(f.w, f.h)
        guard short > 0, f.seconds > 0 else { return nil }
        guard let step, step < short else { return f.bytes }
        let kbps: Double = (step >= 1080 ? 3000 : step >= 720 ? 1400 : 450) + (on(mute) ? 0 : 128)
        return min(f.bytes * pow(step / short, 2), kbps * 125 * f.seconds)
    }

    private func videoSizes(_ fmt: String) -> [(String, String)] {
        let steps: [(String, Double?, String)] = [("", nil, L("Originalgröße", "Actual Size")), ("1080", 1080, "1080p"), ("720", 720, "720p"), ("480", 480, "480p")]
        let shortest = facts.map { min($0.w, $0.h) }.max().flatMap { $0 > 0 ? $0 : nil } ?? .infinity
        return steps.filter { $0.1 == nil || shortest > $0.1! }.map { id, step, name in
            (id, titled(name, total { videoBytes($0, step) }))
        }
    }

    private func audioBytes(_ f: Facts, _ fmt: String) -> Double? {
        guard f.seconds > 0 else { return nil }
        if fmt == f.ext { return f.bytes }
        // uncompressed size: CD quality unless the original is uncompressed or FLAC
        let pcm = ["wav", "aiff"].contains(f.ext) ? f.bytes : f.ext == "flac" ? f.bytes / 0.55 : 176_400 * f.seconds
        switch fmt {
        case "mp3": return 190 * 125 * f.seconds
        case "m4a": return 256 * 125 * f.seconds
        case "opus": return 160 * 125 * f.seconds
        case "m4r": return 256 * 125 * min(f.seconds, 40)
        case "flac": return pcm * 0.55
        case "alac": return pcm * 0.6
        default: return pcm
        }
    }

    /// 15 frames a second, at most 720 wide, as the converter makes it
    private func gifBytes(_ f: Facts) -> Double? {
        guard f.w > 0, f.seconds > 0 else { return nil }
        let w = min(720, f.w)
        return f.seconds * 15 * w * (f.h * w / f.w) * 0.09
    }

    /// Every file in the selection with its size, for packing (empty for very many files)
    private lazy var packFacts: [(String, Int)] = {
        let all = Kinds.expand(files, limit: 20_000)
        return all.count >= 20_000 ? [] : all.map { (Kinds.norm($0), FileHeader.size(of: $0)) }
    }()

    /// The size the user picked; kept while the format changes, even if a format briefly offers no sizes
    /// Starts at the actual size every time: the size from the last files (maybe a different project) doesn't carry over
    private var chosenSize = ""
    /// The size picked here, to keep it when the same files come back after a failure
    var sizeChoice: String {
        get { chosenSize }
        set { chosenSize = newValue }
    }

    @objc private func sizeChanged() {
        clearMessage()
        chosenSize = id(size)
        update()
    }

    /// Fills the size menu. `keepOriginal` false: the format stays, so the actual size would change nothing
    private func setSizes(_ items: [(String, String)], keepOriginal: Bool = true) {
        guard let size else { return }
        size.removeAllItems()
        for (id, title) in items {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = id
            item.isEnabled = keepOriginal || !id.isEmpty || items.count == 1
            size.menu?.addItem(item)
        }
        let usable = size.itemArray.filter(\.isEnabled)
        size.select(usable.first { $0.representedObject as? String == chosenSize } ?? usable.first)
    }

    /// The options plus the strip with the window buttons above them
    private var ownSize: NSSize {
        let s = stack.fittingSize
        return NSSize(width: s.width, height: s.height + AppWindow.topInset)
    }

    private func resize() {
        if adopted { onResize?(); return }
        guard let window, window.isVisible, shownPage == nil || shownPage === stack else { return }
        stack.layoutSubtreeIfNeeded()
        var f = window.frame
        let content = window.frameRect(forContentRect: NSRect(origin: .zero, size: ownSize))
        f.origin.y += f.height - content.height
        f.size = content.size
        window.setFrame(f, display: true, animate: true)
    }

    /// The action for the converter
    private func action() -> String {
        let m = id(main)
        if m.hasPrefix("pack:") { return "arc.\(m)" }
        func flags(_ pairs: [(String, Bool)]) -> String { pairs.filter { $0.1 }.map { ";\($0.0)=1" }.joined() }
        switch mode {
        case .image:
            if m == "merge" { return "any.merge" }
            if m == "pdf" { return "img.pdf" }
            if m == "mp4" { return "img.mp4" }
            // a smaller step also saves a little harder (lossy formats only, PNG stays exact)
            let smaller = !id(size).isEmpty && Self.lossy.contains(m)
            return "img.custom:fmt=\(m);size=\(id(size))" + flags([("small", smaller), ("strip", on(strip))])
        case .video:
            return "vid.custom:fmt=\(m);size=\(id(size))" + flags([("small", !id(size).isEmpty), ("mute", on(mute))])
        case .audio, .media:
            return m == "compress" ? "mix.compress" : "aud.custom:fmt=\(m)"
        case .pdf:
            if m == "merge" { return "any.merge" }
            if m == "pick" { return "pdf.pick:" + (pages?.stringValue ?? "") }
            return "pdf.\(m)"
        case .document: return "doc.\(m)"
        case .sheet, .slides: return "app.\(m)"
        case .archive, .pack: return "arc.\(m)"
        case .merge:
            // Word, spreadsheets and presentations are turned into PDF pages first
            let docs = contents.contains { [.document, .sheet, .slides].contains(Kinds.kind($0)) }
            if m == "each" { return "mix.pdf" }
            if m == "compress" { return "mix.compress" }
            return docs ? "mix.mergepdf" : "any.merge"
        case .photosVideos: return "mix.\(m)"
        }
    }

    // MARK: Showing and replying

    /// `offset`: other open windows, so a new window doesn't sit exactly on top of the old one
    func show(offset: Int = 0) {
        window.layoutIfNeeded()
        window.setContentSize(ownSize)
        window.placeOnMouseScreen(step: CGFloat(offset % 8) * 24)
        // Appear only once Isomer is the active app: otherwise the window first shows up inactive
        // and switches a moment later, which looks jumpy compared to Apple's windows
        NSApp.activate(ignoringOtherApps: true)
        whenActive { [self] in
            Activation.bring(window)
            // no blue focus ring on open; only the page field gets the cursor right away
            focus()
        }
    }

    private func whenActive(_ action: @escaping () -> Void) {
        if NSApp.isActive { return action() }
        var token: NSObjectProtocol?
        var done = false
        let run = {
            guard !done else { return }
            done = true
            if let token { NotificationCenter.default.removeObserver(token) }
            action()
        }
        token = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in run() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { run() }
    }

    func applyLevel() { if !adopted { window.level = Settings.windowLevel } }

    @objc private func okPressed() {
        // not after Cancel: Return while the window is still fading out
        guard ok.isEnabled, !answered, !fading, window.attachedSheet == nil else { return }
        // protecting a PDF: the new password is the next step in this window; Cancel there goes back to the options
        if !adopted, action() == "pdf.lock", newPassword == nil { return askNewPassword() }
        askWhereThenCommit()
    }

    private func askWhereThenCommit() {
        // the choice as it is now: sizes that arrive while the folder is picked don't change it
        let chosen = action()
        guard Settings.askWhere else { return commit(chosen) }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = files[0].deletingLastPathComponent()
        panel.prompt = L("Hier sichern", "Save Here")
        panel.message = L("Wohin sollen die neuen Dateien?", "Where should the new files go?")
        panel.beginSheetModal(for: window) { [weak self] r in
            guard let self, r == .OK, let dir = panel.url else { return }
            self.outputDir = dir
            self.commit(chosen)
        }
    }

    private func commit(_ a: String) {
        guard !answered, !fading else { return }
        answered = true
        stopReading()
        if Settings.rememberChoice { defaults.set(id(main), forKey: "letzte.\(mode.rawValue)") }
        done(a)
        // not taken over as the job's window (see `handOver`): gone
        if !adopted && !handedOver { fadeOut() }
    }

    /// The password the PDFs get, asked before the job starts (right-click only; the app window asks during the job)
    private(set) var newPassword: String?
    /// The page showing in the window: the options, or the password step
    private var shownPage: NSView?

    private func askNewPassword() {
        let file = contents.first { Kinds.kind($0) == .pdf } ?? files[0]
        let p = PasswordPage(file: file, ask: .protect)
        p.onAnswer = { [weak self] answer in
            guard let self, !self.answered, !self.fading else { return }
            guard let answer else { return self.swap(to: self.stack) { self.focus() } }
            self.newPassword = answer
            self.askWhereThenCommit()
        }
        p.onResize = { [weak self, weak p] in
            guard let self, let p, self.shownPage === p else { return }
            self.swap(to: p, refitOnly: true)
        }
        swap(to: p) { p.focus() }
    }

    /// Crossfade to another page of this window, the top edge staying where it is (as in the app window)
    private func swap(to view: NSView, refitOnly: Bool = false, then: (() -> Void)? = nil) {
        guard let content = window.contentView else { return }
        let old = shownPage ?? stack!
        if !refitOnly {
            guard view !== old else { return }
            shownPage = view
            old.removeFromSuperview()
            content.subviews.filter { $0 === view }.forEach { $0.removeFromSuperview() }
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: content.topAnchor, constant: AppWindow.topInset),
                view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            ])
            // the old page fades out on a snapshot, so its buttons are gone at once (Return and Escape act on the new page)
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let shot = old.bitmapImageRepForCachingDisplay(in: old.bounds) {
                old.cacheDisplay(in: old.bounds, to: shot)
                let image = NSImageView(frame: old.frame)
                image.image = NSImage(size: old.bounds.size)
                image.image?.addRepresentation(shot)
                image.autoresizingMask = [.minYMargin]
                content.addSubview(image, positioned: .below, relativeTo: view)
                view.alphaValue = 0
                NSAnimationContext.runAnimationGroup({ c in
                    c.duration = 0.22
                    c.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    image.animator().alphaValue = 0
                    view.animator().alphaValue = 1
                }, completionHandler: { image.removeFromSuperview() })
            }
        }
        view.layoutSubtreeIfNeeded()
        let h = AppWindow.topInset + ceil(view.fittingSize.height)
        let frame = window.frame
        var f = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: window.contentRect(forFrameRect: frame).width, height: h))
        f.origin = NSPoint(x: frame.minX, y: frame.maxY - f.height)
        window.setFrame(f, display: true, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        then?()
    }

    @objc private func cancelPressed() {
        if adopted { dismiss() } else { fadeOut() }
    }

    /// Cancel from outside, e.g. ⌘U pressed again
    func cancel() {
        guard !answered, window.attachedSheet == nil else { return }
        cancelPressed()
    }

    /// The window currently in front of the user, to find the dialog ⌘U belongs to
    var isKey: Bool { !adopted && window.isKeyWindow }
    /// Already answered or fading out
    var isClosing: Bool { answered || fading }
    func bringToFront() { Activation.bring(window) }
    var frame: NSRect { window.frame }

    private var handedOver = false
    /// The job of this window starts right away: the window itself shows its progress instead of closing
    /// (only right after "Convert", see `commit`)
    func handOver() -> (window: NSWindow, page: NSView)? {
        guard !adopted, answered, !fading, !handedOver, window.isVisible else { return nil }
        handedOver = true
        window.delegate = nil
        return (window, shownPage ?? stack)
    }

    /// Quick fade instead of vanishing at once; the window is closed when it's gone
    private var fading = false
    private func fadeOut() {
        guard !fading else { return }
        fading = true
        window.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = 0.16
            c.timingFunction = CAMediaTimingFunction(name: .easeIn)
            window.animator().alphaValue = 0
        }, completionHandler: { [self] in
            window.close()
            window.alphaValue = 1
        })
    }

    /// After a right-click Isomer has no Dock icon: it gets one, so the minimized window can be brought back
    func windowWillMiniaturize(_ notification: Notification) {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    }

    /// The close button fades out like Cancel instead of vanishing at once
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if adopted { return true }
        if !answered && !fading && window.attachedSheet == nil { cancelPressed() }
        return false
    }

    func windowWillClose(_ notification: Notification) { dismiss() }
}

extension ConvertDialog: NSTextFieldDelegate {
    func controlTextDidChange(_ obj: Notification) { clearMessage(); update() }
}

/// File preview with name and a gray line below, as at the top of the "Convert" window
final class FileHeader: NSStackView {
    /// Bytes of a file, or of everything inside a folder
    nonisolated static func size(of url: URL) -> Int {
        if (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) == true {
            // apps and other bundles: everything inside them
            var total = 0
            let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey])
            while let f = e?.nextObject() as? URL { total += (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
            return total
        }
        guard Kinds.isFolder(url) else { return (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        return Kinds.expand([url]).reduce(0) { $0 + size(of: $1) }
    }

    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")

    var title: String { get { titleLabel.stringValue } set { titleLabel.stringValue = newValue } }
    var subtitle: String { get { subtitleLabel.stringValue } set { subtitleLabel.stringValue = newValue } }

    /// Finished files that can be dragged from here into Finder or another app
    var dragFiles: [URL] = [] { didSet { toolTip = dragFiles.isEmpty ? nil : L("Zum Weitergeben in eine andere App ziehen", "Drag into another app") } }
    private var dragStart: NSPoint?

    override func mouseDown(with event: NSEvent) {
        if dragFiles.isEmpty { return super.mouseDown(with: event) }
        dragStart = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return super.mouseDragged(with: event) }
        let now = event.locationInWindow
        guard hypot(now.x - start.x, now.y - start.y) > 3 else { return }
        dragStart = nil
        let p = convert(now, from: nil)
        let items = dragFiles.prefix(50).enumerated().map { i, url -> NSDraggingItem in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let o = CGFloat(min(i, 3)) * 4
            item.setDraggingFrame(NSRect(x: p.x - 16 + o, y: p.y - 16 - o, width: 32, height: 32), contents: NSWorkspace.shared.icon(forFile: url.path))
            return item
        }
        beginDraggingSession(with: Array(items), event: event, source: self)
    }

    convenience init(files: [URL], title: String, subtitle: String) {
        let icon: NSView = files.count > 1 ? StackIcon(files: files) : {
            let v = NSImageView(image: NSWorkspace.shared.icon(forFile: files[0].path))
            Thumbnail.load(files[0], size: 44) { v.image = $0 }
            v.imageScaling = .scaleProportionallyUpOrDown
            return v
        }()
        self.init(icon: icon, title: title, subtitle: subtitle)
    }

    /// Lets the gray line wrap, for a reason or a longer status instead of one line of facts
    private func wrapSubtitle() {
        subtitleLabel.cell?.wraps = true
        subtitleLabel.cell?.isScrollable = false
        subtitleLabel.lineBreakMode = .byWordWrapping
        subtitleLabel.maximumNumberOfLines = 10
        subtitleLabel.isSelectable = true
        subtitleLabel.preferredMaxLayoutWidth = 300
    }

    private var facts: String?
    /// What went wrong, in place of the gray line below the name, as Finder and Software Update say it;
    /// nil brings the line back. The triangle on the icon (`warning`) marks a failure.
    var note: String? {
        didSet {
            if let note {
                if facts == nil { facts = subtitleLabel.stringValue }
                wrapSubtitle()
                subtitleLabel.stringValue = note
            } else if let facts {
                subtitleLabel.stringValue = facts
                self.facts = nil
                subtitleLabel.cell?.wraps = false
                subtitleLabel.lineBreakMode = .byTruncatingTail
                subtitleLabel.maximumNumberOfLines = 1
            }
        }
    }

    /// The app icon instead of a file, for the update pages
    convenience init(appTitle title: String, subtitle: String) {
        // macOS icons leave about a tenth of transparent margin on each side; drawn without it,
        // the icon is as large as the logo on the empty page and the window doesn't seem to change
        let icon = NSApp.applicationIconImage ?? NSImage()
        let fitted = NSImage(size: NSSize(width: 48, height: 48), flipped: false) { r in
            icon.draw(in: r.insetBy(dx: -r.width * 0.1, dy: -r.height * 0.1))
            return true
        }
        let v = NSImageView(image: fitted)
        v.imageScaling = .scaleProportionallyUpOrDown
        self.init(icon: v, title: title, subtitle: subtitle)
        // longer lines here ("The new version starts next time"): wrapped instead of cut off
        wrapSubtitle()
    }

    private let icon: NSView
    private var badge: NSImageView?
    private let texts = NSStackView()

    /// The title as a sentence in regular weight ("„Clip.mov“ wird in GIF umgewandelt"), as Finder's copy window sets it
    func plainTitle() { titleLabel.font = .systemFont(ofSize: NSFont.systemFontSize) }

    /// A row between the name and the gray line, e.g. the progress bar, as in Finder's copy window
    func insertRow(_ view: NSView) {
        texts.insertView(view, at: 1, in: .top)
        texts.setCustomSpacing(6, after: titleLabel)
        texts.setCustomSpacing(4, after: view)
        view.widthAnchor.constraint(equalToConstant: 300).isActive = true
    }

    /// Yellow warning triangle on the icon, as macOS puts it on a file that has a problem
    var warning = false {
        didSet {
            guard warning != oldValue else { return }
            badge?.removeFromSuperview()
            badge = nil
            guard warning else { return }
            let b = NSImageView(image: Self.warningImage)
            b.frame = NSRect(x: 48 - 19, y: -2, width: 22, height: 22)
            b.imageScaling = .scaleProportionallyUpOrDown
            b.setAccessibilityLabel(L("Warnung", "Warning"))
            icon.addSubview(b)
            badge = b
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            b.alphaValue = 0
            NSAnimationContext.runAnimationGroup { c in
                c.duration = 0.2
                c.timingFunction = CAMediaTimingFunction(name: .easeOut)
                b.animator().alphaValue = 1
            }
        }
    }

    static let warningImage: NSImage = {
        let config = NSImage.SymbolConfiguration(pointSize: 17, weight: .semibold).applying(.init(paletteColors: [.black, .systemYellow]))
        let img = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: L("Warnung", "Warning"))?.withSymbolConfiguration(config) ?? NSImage()
        // a thin shadow, so the yellow stays visible on light previews
        return NSImage(size: NSSize(width: 22, height: 22), flipped: false) { r in
            let sh = NSShadow()
            sh.shadowColor = NSColor.black.withAlphaComponent(0.35)
            sh.shadowBlurRadius = 1
            sh.shadowOffset = NSSize(width: 0, height: -0.5)
            sh.set()
            let s = img.size
            img.draw(in: NSRect(x: (r.width - s.width) / 2, y: (r.height - s.height) / 2, width: s.width, height: s.height))
            return true
        }
    }()

    init(icon: NSView, title: String, subtitle: String) {
        self.icon = icon
        super.init(frame: .zero)
        icon.widthAnchor.constraint(equalToConstant: 48).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 48).isActive = true

        titleLabel.stringValue = title
        titleLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 300).isActive = true

        subtitleLabel.stringValue = subtitle
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 300).isActive = true

        texts.setViews([titleLabel, subtitleLabel], in: .top)
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 2
        setViews([icon, texts], in: .leading)
        spacing = 12
        alignment = .centerY
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// Multiple files: a small fanned stack of up to three previews, like a stack of photos; the count stands in the title
final class StackIcon: NSView {
    private let side: CGFloat = 38
    private var images: [NSImage]
    private let picture = NSImageView()

    init(files: [URL]) {
        let shown = Array(files.prefix(3))
        images = shown.map { NSWorkspace.shared.icon(forFile: $0.path) }
        super.init(frame: NSRect(x: 0, y: 0, width: 48, height: 48))
        picture.frame = bounds
        picture.imageScaling = .scaleNone
        addSubview(picture)
        for (i, url) in shown.enumerated() {
            Thumbnail.load(url, size: side) { [weak self] img in
                self?.images[i] = img
                self?.redraw()
            }
        }
        redraw()
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(L("\(files.count) Dateien", "\(files.count) files"))
    }

    /// Back previews first, turned a little to each side around a common point below; the front one is straight
    private func redraw() {
        let angles: [CGFloat] = images.count == 2 ? [0, -8] : [0, 8, -8]
        picture.image = NSImage(size: bounds.size, flipped: false) { [images, side] rect in
            for i in images.indices.reversed() {
                let img = images[i]
                var size = img.size
                let scale = side / max(size.width, size.height, 1)
                size = NSSize(width: size.width * scale, height: size.height * scale)
                NSGraphicsContext.saveGraphicsState()
                let t = NSAffineTransform()
                t.translateX(by: rect.midX, yBy: rect.minY + 2)
                t.rotate(byDegrees: angles[i])
                t.concat()
                img.draw(in: NSRect(x: -size.width / 2, y: (rect.height - 4 - size.height) / 2, width: size.width, height: size.height))
                NSGraphicsContext.restoreGraphicsState()
            }
            return true
        }
    }

    required init?(coder: NSCoder) { fatalError() }
}

extension FileHeader: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}

// Reachable with Tab even when "Keyboard navigation" is off in System Settings, so the windows work without a mouse
final class KeyPopUp: NSPopUpButton {
    override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
    override var acceptsFirstResponder: Bool { isEnabled }
}

final class KeyButton: NSButton {
    override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
    override var acceptsFirstResponder: Bool { isEnabled }
}

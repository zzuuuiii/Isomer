import Cocoa
import UniformTypeIdentifiers

final class ConvertDialog: NSObject, NSWindowDelegate {
    /// media = videos and audio mixed (everything becomes audio), merge = images and PDFs mixed
    enum Mode: String { case image, video, audio, media, pdf, document, merge }

    let files: [URL]
    let mode: Mode
    private let done: (String?) -> Void
    private var window: NSWindow!
    private var main: NSPopUpButton!
    private var size: NSPopUpButton?
    private var small: NSButton?
    private var strip: NSButton?
    private var mute: NSButton?
    private var pages: NSTextField?
    private var pagesRow: NSGridRow?
    private var ok: NSButton!
    private var stack: NSStackView!
    private var answered = false
    /// true: lives inside the app window (opened directly), which stays open on Cancel and Convert
    private let adopted: Bool
    private let defaults = UserDefaults.standard
    /// Folder picked on "Convert" when "Ask Where to Save" is on
    private(set) var outputDir: URL?

    /// Why the selection can't be converted: short title, an explanation for alerts and a one-line hint for the app window,
    /// nil if everything fits
    static func problem(_ urls: [URL]) -> (title: String, detail: String, hint: String)? {
        let what = L("Isomer wandelt Bilder, Videos, Audio, PDFs, Dokumente und E-Books um.",
                     "Isomer converts images, videos, audio, PDFs, documents, and e-books.")
        let folders = urls.filter { $0.hasDirectoryPath && !((try? $0.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false) }
        if !folders.isEmpty {
            return (L("Ordner lassen sich nicht umwandeln", "Folders can’t be converted"),
                    L("Zum Packen gibt es im Finder „Komprimieren“.", "To zip them, use “Compress” in Finder."),
                    L("Lege die Dateien aus dem Ordner ab", "Drop the files inside instead"))
        }
        let unknown = urls.filter { Kinds.kind($0) == .other }
        if !unknown.isEmpty {
            let exts = Set(unknown.map { $0.pathExtension.uppercased() })
            let title: String
            if exts.count == 1, let e = exts.first, !e.isEmpty {
                title = L("\(e)-Dateien werden nicht unterstützt", "\(e) files aren’t supported")
            } else {
                title = unknown.count == 1 ? L("Dieses Format wird nicht unterstützt", "This format isn’t supported")
                                           : L("Diese Formate werden nicht unterstützt", "These formats aren’t supported")
            }
            return (title, what, L("Möglich sind Bilder, Videos, Audio, PDFs und Dokumente", "Images, videos, audio, PDFs and documents work"))
        }
        if mode(for: Set(urls.map(Kinds.kind))) == nil {
            return (L("Eine Dateiart nach der anderen", "One Kind at a Time"),
                    L("Diese Dateien lassen sich nicht zusammen umwandeln. Wähle Dateien einer Art aus: Bilder, Videos und Audio, PDFs oder Dokumente.",
                      "These files can’t be converted together. Select files of one kind: images, video and audio, PDFs, or documents."),
                    L("Diese Dateien lassen sich nicht zusammen umwandeln", "These files can’t be converted together"))
        }
        return nil
    }

    private static func mode(for kinds: Set<FileKind>) -> Mode? {
        if kinds.count > 1 {
            if kinds.isSubset(of: [.image, .pdf]) { return .merge }
            if kinds.isSubset(of: [.video, .audio]) { return .media }
            return nil
        }
        switch kinds.first {
        case .image: return .image
        case .video: return .video
        case .audio: return .audio
        case .pdf: return .pdf
        case .document: return .document
        default: return nil
        }
    }

    /// nil if there is nothing to convert for the selection (reason: `problem`)
    init?(files urls: [URL], in host: NSWindow? = nil, done: @escaping (String?) -> Void) {
        guard !urls.isEmpty, Self.problem(urls) == nil, let m = Self.mode(for: Set(urls.map(Kinds.kind))) else { return nil }
        mode = m
        files = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        self.done = done
        adopted = host != nil
        super.init()
        window = host
        build()
    }

    // MARK: Layout

    private var multi: Bool { files.count > 1 }
    private var exts: Set<String> { Set(files.map(Kinds.norm)) }
    private var single: String? { exts.count == 1 ? exts.first : nil }

    private func unchanged() -> (String, String) {
        return ("same", L("Unverändert", "Unchanged"))
    }

    /// Target formats without the format the files already have
    private func targets(_ list: [(String, String)]) -> [(String, String)] {
        list.filter { $0.0 == "-" || $0.0 == "#" || $0.0 != single }
    }

    static let audioTargets = [("mp3", "MP3"), ("m4a", "M4A"), ("wav", "WAV"), ("flac", "FLAC"), ("aiff", "AIFF"), ("opus", "Opus")]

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
            var list = (readOnly ? [] : [unchanged(), ("-", "")]) + targets([("jpg", "JPEG"), ("png", "PNG"), ("heic", "HEIC"), ("webp", "WebP"), ("avif", "AVIF"), ("tiff", "TIFF"), ("gif", "GIF"), ("ico", "ICO")])
            list += [("-", ""), ("pdf", multi ? L("PDF (je Bild eine)", "PDF (one per image)") : "PDF")]
            // animated GIFs are usually wanted as a video
            if exts == ["gif"] { list.append(("mp4", L("Video (MP4)", "Video (MP4)"))) }
            if multi { list.append(("merge", L("PDF (alle in einer)", "PDF (all in one)"))) }
            main = popup(list, fallback: single == "jpg" || readOnly ? "png" : "jpg")
            _ = row("Format:", main)
            let s = popup([("", "Original"), ("-", ""), ("max3840", "4K"), ("max1920", "Full HD"), ("max1280", "1280 px"),
                           ("max640", "640 px"), ("-", ""), ("scale50", L("Halb so groß", "Half size")), ("scale25", L("Ein Viertel", "Quarter size"))], remember: false)
            size = s
            _ = row(L("Größe:", "Size:"), s)
            small = check(L("Dateigröße verringern", "Reduce file size"))
            strip = check(L("Ort und Kameradaten entfernen", "Remove location and camera data"))
            strip?.toolTip = L("Entfernt Aufnahmeort, Kamera und Datum aus der Datei", "Removes where, when and with which camera it was taken")

        case .video:
            let list = [unchanged(), ("-", "")] + targets([("mp4", "MP4"), ("mov", "MOV"), ("mkv", "MKV"), ("webm", "WebM"), ("gif", "GIF")])
                + [("-", ""), ("#", L("Nur Ton", "Audio only"))] + Self.audioTargets
            main = popup(list, fallback: single == "mp4" ? "mov" : "mp4")
            _ = row("Format:", main)
            let s = popup([("", "Original"), ("-", ""), ("1080", "Full HD"), ("720", "720p"), ("480", "480p")], remember: false)
            size = s
            _ = row(L("Größe:", "Size:"), s)
            small = check(L("Dateigröße verringern", "Reduce file size"))
            mute = check(L("Ton entfernen", "Remove sound"))

        case .audio:
            let list = [unchanged(), ("-", "")] + targets(Self.audioTargets)
            main = popup(list, fallback: single == "mp3" ? "m4a" : "mp3")
            _ = row("Format:", main)
            small = check(L("Dateigröße verringern", "Reduce file size"))

        case .media:
            // Videos and audio together: everything becomes audio in the chosen format
            let list = [("#", L("Nur Ton", "Audio only"))] + Self.audioTargets
            main = popup(list, fallback: "mp3")
            _ = row("Format:", main)
            small = check(L("Dateigröße verringern", "Reduce file size"))

        case .pdf:
            var list: [(String, String)] = [("compress", L("Verkleinern", "Make smaller")), ("compress2", L("Stark verkleinern", "Make much smaller")), ("-", ""),
                                            ("split", L("Seiten einzeln speichern", "Save pages separately")), ("halves", L("In zwei Hälften teilen", "Split into two halves")),
                                            ("pick", L("Seiten auswählen", "Choose pages")), ("-", ""),
                                            ("rotateR", L("Nach rechts drehen", "Rotate right")), ("rotateL", L("Nach links drehen", "Rotate left"))]
            if multi { list.append(("merge", L("Zusammenfügen", "Merge"))) }
            list += [("-", ""), ("jpg", L("In JPEG umwandeln", "Convert to JPEG")), ("png", L("In PNG umwandeln", "Convert to PNG")),
                     ("docx", L("In Word umwandeln", "Convert to Word")), ("txt", L("In Text umwandeln", "Convert to Text"))]
            main = popup(list, fallback: "compress")
            _ = row(L("Aktion:", "Action:"), main)
            let f = NSTextField(string: "")
            f.placeholderString = L("z. B. 1-3, 5, 8-", "e.g. 1-3, 5, 8-")
            f.delegate = self
            pages = f
            pagesRow = row(L("Seiten:", "Pages:"), f)

        case .document:
            main = popup(targets([("pdf", "PDF"), ("docx", "Word"), ("odt", "OpenDocument"), ("rtf", "RTF"), ("txt", L("Text", "Plain Text")), ("html", "HTML"),
                                   ("-", ""), ("epub", L("E-Book (EPUB)", "E-Book (EPUB)"))]), fallback: "pdf")
            _ = row("Format:", main)

        case .merge:
            main = popup([("merge", L("Zu einer PDF zusammenfügen", "Merge into one PDF"))], remember: false)
            _ = row(L("Aktion:", "Action:"), main)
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

        stack = NSStackView(views: [header(), grid, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 20
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.widthAnchor.constraint(equalToConstant: 400).isActive = true
        grid.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true

        if !adopted {
            window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.autorecalculatesKeyViewLoop = true
            window.level = Settings.windowLevel
            window.backgroundColor = Settings.windowBackground
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.title = multi ? L("\(files.count) Dateien umwandeln", "Convert \(files.count) Files") : L("Umwandeln", "Convert")
            window.contentView = stack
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
    func discard() { answered = true }

    /// Window closed while the options were showing
    func dismiss() {
        guard !answered else { return }
        answered = true
        done(nil)
    }

    private func header() -> NSView {
        let bytes = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        let sizeText = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        // for multiple files, the contained formats, so it's clear what is selected
        let type = multi ? formats : typeName(files[0])
        return FileHeader(files: files, title: multi ? "\(files.count) \(countNoun)" : files[0].lastPathComponent,
                          subtitle: [type, sizeText].compactMap { $0 }.joined(separator: " – "))
    }

    /// "JPEG, PNG" or "MP4, MP3" in selection order
    private var formats: String {
        var seen: [String] = []
        for f in files { let e = Kinds.norm(f).uppercased(); if !seen.contains(e) { seen.append(e) } }
        return seen.count > 4 ? seen.prefix(3).joined(separator: ", ") + " …" : seen.joined(separator: ", ")
    }

    private var countNoun: String {
        switch mode {
        case .image: L("Bilder", "Images")
        case .video: L("Videos", "Videos")
        case .audio: L("Audiodateien", "Audio Files")
        case .pdf: "PDFs"
        case .document: L("Dokumente", "Documents")
        case .media, .merge: L("Dateien", "Files")
        }
    }

    private func typeName(_ url: URL) -> String? {
        (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)?.localizedDescription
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
        let saved = remember && Settings.rememberChoice ? defaults.string(forKey: "letzte.\(mode.rawValue)") : nil
        for id in [saved, fallback].compactMap({ $0 }) {
            if let i = p.itemArray.firstIndex(where: { $0.representedObject as? String == id }) { p.selectItem(at: i); break }
        }
        if p.selectedItem?.representedObject == nil, let first = p.itemArray.first(where: { $0.representedObject != nil }) { p.select(first) }
        p.target = self
        p.action = #selector(changed)
        return p
    }

    // MARK: State

    private func id(_ p: NSPopUpButton?) -> String { p?.selectedItem?.representedObject as? String ?? "" }
    private func on(_ b: NSButton?) -> Bool { b?.isEnabled == true && b?.state == .on }

    @objc private func changed() { update() }

    private func update() {
        let m = id(main)
        switch mode {
        case .image:
            let pdf = m == "pdf" || m == "merge" || m == "mp4" || m == "ico"   // formats without size and compression choices
            for c in [size as NSControl?, small, strip] { c?.isEnabled = !pdf }
            ok.isEnabled = pdf || m != "same" || !id(size).isEmpty || on(small) || on(strip)
        case .video:
            let other = Self.audioTargets.map(\.0).contains(m) || m == "gif"
            for c in [size as NSControl?, small, mute] { c?.isEnabled = !other }
            ok.isEnabled = other || m != "same" || !id(size).isEmpty || on(small) || on(mute)
        case .audio, .media:
            small?.isEnabled = !["wav", "flac", "aiff"].contains(m)
            ok.isEnabled = m != "same" || on(small)
        case .pdf:
            let pick = m == "pick"
            if pagesRow?.isHidden != !pick {
                pagesRow?.isHidden = !pick
                if pick { window.makeFirstResponder(pages) }
                resize()
            }
            ok.isEnabled = !pick || !(pages?.stringValue.trimmingCharacters(in: .whitespaces).isEmpty ?? true)
        case .document, .merge:
            ok.isEnabled = true
        }
    }

    private func resize() {
        if adopted { onResize?(); return }
        guard let window, window.isVisible else { return }
        stack.layoutSubtreeIfNeeded()
        var f = window.frame
        let content = window.frameRect(forContentRect: NSRect(origin: .zero, size: stack.fittingSize))
        f.origin.y += f.height - content.height
        f.size = content.size
        window.setFrame(f, display: true, animate: true)
    }

    /// The action for the converter
    private func action() -> String {
        let m = id(main)
        func flags(_ pairs: [(String, Bool)]) -> String { pairs.filter { $0.1 }.map { ";\($0.0)=1" }.joined() }
        switch mode {
        case .image:
            if m == "merge" { return "any.merge" }
            if m == "pdf" { return "img.pdf" }
            if m == "mp4" { return "img.mp4" }
            return "img.custom:fmt=\(m);size=\(id(size))" + flags([("small", on(small)), ("strip", on(strip))])
        case .video:
            return "vid.custom:fmt=\(m);size=\(id(size))" + flags([("small", on(small)), ("mute", on(mute))])
        case .audio, .media:
            return "aud.custom:fmt=\(m)" + flags([("small", on(small))])
        case .pdf:
            if m == "merge" { return "any.merge" }
            if m == "pick" { return "pdf.pick:" + (pages?.stringValue ?? "") }
            return "pdf.\(m)"
        case .document: return "doc.\(m)"
        case .merge: return "any.merge"
        }
    }

    // MARK: Showing and replying

    /// `offset`: other open windows, so a new window doesn't sit exactly on top of the old one
    func show(offset: Int = 0) {
        window.layoutIfNeeded()
        window.setContentSize(stack.fittingSize)
        // centered on the screen with the mouse pointer, slightly above center like macOS dialogs
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let v = screen?.visibleFrame {
            let f = window.frame
            let step = CGFloat(offset % 8) * 24
            window.setFrameOrigin(NSPoint(x: v.midX - f.width / 2 + step, y: v.minY + v.height * 0.62 - f.height / 2 - step))
        }
        // Appear only once Isomer is the active app: otherwise the window first shows up inactive
        // and switches a moment later, which looks jumpy compared to Apple's windows
        NSApp.activate(ignoringOtherApps: true)
        whenActive { [self] in
            window.makeKeyAndOrderFront(nil)
            // no blue focus ring on open; only the page field gets the cursor right away
            window.makeFirstResponder(mode == .pdf && id(main) == "pick" ? pages : nil)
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
        guard ok.isEnabled, !answered, window.attachedSheet == nil else { return }
        guard Settings.askWhere else { return commit() }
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
            self.commit()
        }
    }

    private func commit() {
        guard !answered else { return }
        answered = true
        if Settings.rememberChoice, mode != .merge, id(main) != "same" { defaults.set(id(main), forKey: "letzte.\(mode.rawValue)") }
        let a = action()
        if !adopted { window.close() }
        done(a)
    }

    @objc private func cancelPressed() {
        if adopted { dismiss() } else { window.close() }
    }

    func windowWillClose(_ notification: Notification) {
        guard !answered else { return }
        answered = true
        done(nil)
    }
}

extension ConvertDialog: NSTextFieldDelegate {
    func controlTextDidChange(_ obj: Notification) { update() }
}

/// File preview with name and a gray line below, as at the top of the "Convert" window
final class FileHeader: NSStackView {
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

    init(files: [URL], title: String, subtitle: String) {
        super.init(frame: .zero)
        let icon: NSView = files.count > 1 ? StackIcon(files: files) : {
            let v = NSImageView(image: NSWorkspace.shared.icon(forFile: files[0].path))
            Thumbnail.load(files[0], size: 44) { v.image = $0 }
            v.imageScaling = .scaleProportionallyUpOrDown
            return v
        }()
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

        let texts = NSStackView(views: [titleLabel, subtitleLabel])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 2
        setViews([icon, texts], in: .leading)
        spacing = 12
        alignment = .centerY
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// Multiple files: small, slightly rotated stack of up to three thumbnails with the count, as when dragging in Finder
final class StackIcon: NSView {
    private let side: CGFloat = 34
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

        let label = NSTextField(labelWithString: files.count > 99 ? "99+" : "\(files.count)")
        label.font = .systemFont(ofSize: 10, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        label.sizeToFit()
        let w = max(18, label.frame.width + 10)
        let badge = NSView(frame: NSRect(x: 48 - w, y: 0, width: w, height: 18))
        badge.wantsLayer = true
        badge.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        badge.layer?.cornerRadius = 9
        label.frame = NSRect(x: 0, y: (18 - label.frame.height) / 2, width: w, height: label.frame.height)
        badge.addSubview(label)
        addSubview(badge)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(L("\(files.count) Dateien", "\(files.count) files"))
    }

    /// Back image first, each rotated around its own center; the front one is straight
    private func redraw() {
        let angles: [CGFloat] = images.count == 2 ? [-3, 11] : [-2, 13, -14]
        let shift: [CGFloat] = images.count == 2 ? [-2, 3] : [0, 4, -4]
        picture.image = NSImage(size: bounds.size, flipped: false) { [images, side] rect in
            for i in images.indices.reversed() {
                let img = images[i]
                var size = img.size
                let scale = side / max(size.width, size.height, 1)
                size = NSSize(width: size.width * scale, height: size.height * scale)
                NSGraphicsContext.saveGraphicsState()
                let t = NSAffineTransform()
                t.translateX(by: rect.midX + shift[i], yBy: rect.midY + 3 + (i == 0 ? -2 : 2))
                t.rotate(byDegrees: angles[i])
                t.concat()
                img.draw(in: NSRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height))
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

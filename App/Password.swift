import Cocoa
import PDFKit

/// Password of a protected PDF, a new one to protect it with, or the pages to keep, asked inside the window instead of in an alert:
/// the file at the top, the field below it. A wrong password shakes the window, like the login window, and says so in red.
final class PasswordPage: NSStackView, NSTextFieldDelegate {
    enum Ask: Equatable { case unlock, protect, pages(Int) }
    /// nil: cancelled
    var onAnswer: (String?) -> Void = { _ in }
    /// The hint below the field got taller or shorter
    var onResize: () -> Void = {}

    private let file: URL
    private let ask: Ask
    private var new: Bool { ask == .protect }
    private let field: NSTextField
    private let again = NSSecureTextField()
    private let hint = NSTextField(wrappingLabelWithString: "")
    private var ok: NSButton!
    private var tries = 0
    private let normalHint: String

    convenience init(file: URL, new: Bool) { self.init(file: file, ask: new ? .protect : .unlock) }

    init(file: URL, ask: Ask) {
        self.file = file
        self.ask = ask
        switch ask {
        case .protect: normalHint = L("Ohne dieses Passwort lässt sich die PDF nicht mehr öffnen.", "The PDF can’t be opened without this password.")
        case .unlock: normalHint = L("Gib das Passwort ein, um die PDF zu öffnen.", "Enter the password to open the PDF.")
        case .pages: normalHint = L("Zum Beispiel: 1-3, 5, 8-", "For example: 1-3, 5, 8-")
        }
        if case .pages = ask { field = NSTextField(string: "") } else { field = NSSecureTextField() }
        super.init(frame: .zero)

        let kind = (try? file.resourceValues(forKeys: [.localizedTypeDescriptionKey]).localizedTypeDescription) ?? "PDF"
        var parts = [kind]
        if case .pages(let n) = ask { parts.append(n == 1 ? L("1 Seite", "1 Page") : L("\(n) Seiten", "\(n) Pages")) }
        parts.append(ByteCountFormatter.string(fromByteCount: Int64(FileHeader.size(of: file)), countStyle: .file))
        if ask == .unlock { parts.append(L("mit Passwort geschützt", "password protected")) }
        let subtitle = parts.joined(separator: " · ")
        let header = FileHeader(files: [file], title: file.lastPathComponent, subtitle: subtitle)

        let grid = NSGridView()
        grid.rowSpacing = 10
        grid.columnSpacing = 8
        var labels: [NSTextField] = []
        func row(_ label: String, _ f: NSTextField) {
            let l = NSTextField(labelWithString: label)
            l.alignment = .right
            labels.append(l)
            f.delegate = self
            f.setAccessibilityLabel(label.trimmingCharacters(in: CharacterSet(charactersIn: ":")))
            grid.addRow(with: [l, f])
        }
        if case .pages = ask {
            field.placeholderString = "1-3, 5"
            row(L("Seiten:", "Pages:"), field)
        } else {
            row(L("Passwort:", "Password:"), field)
        }
        if new {
            row(L("Wiederholen:", "Verify:"), again)
            field.nextKeyView = again
        }
        hint.stringValue = normalHint
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.textColor = .secondaryLabelColor
        let hintRow = grid.addRow(with: [NSGridCell.emptyContentView, hint])
        hintRow.topPadding = -4
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).xPlacement = .fill
        // the field starts where the file name above starts, as on the options page
        grid.column(at: 0).width = max(52, labels.map { ceil($0.intrinsicContentSize.width) }.max() ?? 0)
        hint.preferredMaxLayoutWidth = AppWindow.width - 40 - grid.column(at: 0).width - grid.columnSpacing
        grid.rowAlignment = .firstBaseline

        let cancel = ActionButton(L("Abbrechen", "Cancel"), self, #selector(cancelPressed))
        cancel.keyEquivalent = "\u{1b}"
        let okTitle = switch ask {
        case .protect: L("Schützen", "Protect")
        case .unlock: L("Öffnen", "Open")
        case .pages: L("Speichern", "Save")
        }
        ok = ActionButton(okTitle, self, #selector(okPressed))
        ok.keyEquivalent = "\r"
        ok.isEnabled = false
        let buttons = NSStackView()
        buttons.addView(cancel, in: .trailing)
        buttons.addView(ok, in: .trailing)
        buttons.spacing = 12
        cancel.widthAnchor.constraint(greaterThanOrEqualToConstant: 92).isActive = true
        ok.widthAnchor.constraint(equalTo: cancel.widthAnchor).isActive = true

        setViews([header, grid, buttons], in: .top)
        orientation = .vertical
        alignment = .leading
        spacing = 20
        edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        widthAnchor.constraint(equalToConstant: AppWindow.width).isActive = true
        grid.widthAnchor.constraint(equalTo: widthAnchor, constant: -40).isActive = true
        buttons.widthAnchor.constraint(equalTo: widthAnchor, constant: -40).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Cursor in the field, once the page is in its window
    func focus() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let w = self.window else { return }
            w.makeFirstResponder(self.field)
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        let a = field.stringValue, b = again.stringValue
        // PDF passwords only hold plain characters: macOS would write the file without any protection
        let writable = !new || a.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value < 0x7F }
        ok.isEnabled = !a.trimmingCharacters(in: .whitespaces).isEmpty && (!new || a == b) && writable
        if case .pages = ask, tries > 0 { tries = 0; say(normalHint, error: false) }
        guard new else { return }
        if !writable {
            say(L("Umlaute, ß und Emoji gehen in PDF-Passwörtern nicht. Nimm Buchstaben ohne Umlaut, Ziffern und Zeichen wie ! oder #.",
                  "PDF passwords can’t hold accented letters or emoji. Use plain letters, digits and characters like ! or #."), error: true)
            return
        }
        // the second one typed to its full length and different: say so right away
        if !b.isEmpty, b.count >= a.count, a != b { say(L("Die Passwörter stimmen nicht überein.", "The passwords don’t match."), error: true) }
        else if tries == 0 { say(normalHint, error: false) }
    }

    @objc private func cancelPressed() { onAnswer(nil) }

    @objc private func okPressed() {
        let given = field.stringValue
        guard !given.isEmpty else { return }
        if case .pages(let n) = ask {
            let t = given.trimmingCharacters(in: .whitespaces)
            do { _ = try Converter.parsePages(t, count: n) } catch {
                // a typing mistake: said in red below the field, no shaking
                tries += 1
                say(error.localizedDescription, error: true)
                return
            }
            return onAnswer(t)
        }
        if new {
            guard given == again.stringValue else { return }
            return onAnswer(given)
        }
        guard let doc = PDFDocument(url: file), doc.isLocked else { return onAnswer(given) }
        if doc.unlock(withPassword: given) { return onAnswer(given) }
        tries += 1
        say(tries >= 3 ? L("Das Passwort stimmt nicht. Frag am besten, wer dir die Datei geschickt hat.", "The password is wrong. Best ask whoever sent you the file.")
                       : L("Falsches Passwort. Versuche es noch einmal.", "Wrong password. Try again."), error: true)
        field.selectText(nil)
        if let w = window {
            // after the window has fitted a taller hint
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { Self.shake(w) }
        }
    }

    private func say(_ text: String, error: Bool) {
        let changed = hint.stringValue != text
        hint.stringValue = text
        hint.textColor = error ? .systemRed : .secondaryLabelColor
        if error {
            NSAccessibility.post(element: hint, notification: .announcementRequested,
                                 userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        if changed { onResize() }
    }

    /// Short shake to the sides, as the login window does after a wrong password; not with Reduce Motion
    static func shake(_ window: NSWindow) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { return }
        let f = window.frame
        let path = CGMutablePath()
        path.move(to: f.origin)
        for dx: CGFloat in [-8, 7, -5, 3, 0] { path.addLine(to: CGPoint(x: f.minX + dx, y: f.minY)) }
        let a = CAKeyframeAnimation()
        a.path = path
        a.duration = 0.4
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        window.animations = ["frameOrigin": a]
        window.animator().setFrameOrigin(f.origin)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { window.animations = [:] }
    }
}

/// After a right-click there is no app window: the password page in a window of its own, built like the app window
final class PasswordWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    private let page: PasswordPage
    private var answered = false
    private let done: (String?) -> Void

    init(file: URL, ask: PasswordPage.Ask, done: @escaping (String?) -> Void) {
        self.done = done
        page = PasswordPage(file: file, ask: ask)
        // not minimizable: after a right-click Isomer may have no Dock icon to bring it back, and every job after it waits
        window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.titleVisibility = .hidden
        window.autorecalculatesKeyViewLoop = true
        window.level = Settings.windowLevel
        window.backgroundColor = Settings.windowBackground
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.title = "Isomer"
        window.isReleasedWhenClosed = false
        window.animationBehavior = .documentWindow
        let content = NSView()
        page.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(page)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: content.topAnchor, constant: AppWindow.topInset),
            page.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            page.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        window.contentView = content
        AppWindow.addTitle(to: window)
        window.delegate = self
        page.onAnswer = { [weak self] answer in self?.finish(answer) }
    }

    func show() {
        window.layoutIfNeeded()
        window.placeOnMouseScreen()
        Activation.bring(window)
        page.focus()
    }

    /// Answered with "Cancel" from outside (the stop button of the progress window)
    func cancel() { finish(nil) }

    /// Again in front, e.g. when another job waits for this answer
    func bringToFront() {
        Activation.bring(window)
        page.focus()
    }

    private func finish(_ answer: String?) {
        guard !answered else { return }
        answered = true
        window.delegate = nil
        // fades out like every other window instead of vanishing at once
        let w = window
        w.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = 0.16
            c.timingFunction = CAMediaTimingFunction(name: .easeIn)
            w.animator().alphaValue = 0
        }, completionHandler: { w.orderOut(nil) })
        done(answer)
    }

    /// The close button fades out like Cancel
    func windowShouldClose(_ sender: NSWindow) -> Bool { finish(nil); return false }

    func windowWillClose(_ notification: Notification) { finish(nil) }
}

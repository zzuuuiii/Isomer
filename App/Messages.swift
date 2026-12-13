import Cocoa

/// What didn't work below a result, indented to the text column of the file name, in gray like the line above it.
/// The file icon gets the warning triangle when something went wrong.
final class MessageView: NSStackView {
    /// Room for the text: page width without margins and without the icon column (48 + 12)
    static let textWidth = AppWindow.width - 40 - 60

    init(text: String) {
        super.init(frame: .zero)
        let x = NSTextField(wrappingLabelWithString: text)
        x.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        x.textColor = .secondaryLabelColor
        x.preferredMaxLayoutWidth = Self.textWidth
        // the reason can be copied, e.g. to ask someone about it
        x.isSelectable = true
        setViews([x], in: .top)
        orientation = .vertical
        alignment = .leading
        edgeInsets = NSEdgeInsets(top: 0, left: 60, bottom: 0, right: 0)
        widthAnchor.constraint(equalToConstant: AppWindow.width - 40).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Read out by VoiceOver, since nothing else announces a message that appears in a page
    static func announce(_ title: String, _ text: String?) {
        let s = [title, text].compactMap { $0 }.joined(separator: ". ")
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: s, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

/// A page with the app icon at the top: searching for updates, its result, an update to install
final class NoticePage: NSStackView {
    struct Choice {
        let title: String
        var isDefault = false
        var isCancel = false
        /// sits on the left, apart from the others ("Skip")
        var onLeft = false
        let action: () -> Void
    }

    private var actions: [() -> Void] = []
    private var bar: NSProgressIndicator?

    convenience init(title: String, subtitle: String, warning: Bool = false, text: String? = nil, busy: Bool = false, choices: [Choice]) {
        let header = FileHeader(appTitle: title, subtitle: subtitle)
        header.warning = warning
        self.init(header: header, text: text, busy: busy, choices: choices)
    }

    /// Any header: the app icon for updates, the files for a message after a right-click
    init(header: FileHeader, text: String? = nil, busy: Bool = false, choices: [Choice]) {
        super.init(frame: .zero)
        var views: [NSView] = [header]
        if let text {
            let m = NSTextField(wrappingLabelWithString: text)
            m.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            m.textColor = .secondaryLabelColor
            m.preferredMaxLayoutWidth = MessageView.textWidth
            let holder = NSStackView(views: [m])
            holder.edgeInsets = NSEdgeInsets(top: 0, left: 60, bottom: 0, right: 0)
            views.append(holder)
        }
        if busy {
            let b = NSProgressIndicator()
            b.style = .bar
            b.isIndeterminate = true
            b.setAccessibilityLabel(L("Fortschritt", "Progress"))
            b.startAnimation(nil)
            bar = b
            views.append(b)
        }
        let buttons = NSStackView()
        buttons.spacing = 12
        var made: [NSButton] = []
        for (i, c) in choices.enumerated() {
            let b = ActionButton(c.title, self, #selector(pressed(_:)))
            b.tag = i
            if c.isDefault { b.keyEquivalent = "\r" }
            if c.isCancel { b.keyEquivalent = "\u{1b}" }
            buttons.addView(b, in: c.onLeft ? .leading : .trailing)
            made.append(b)
            actions.append(c.action)
        }
        if !choices.contains(where: \.isCancel), let d = choices.first(where: \.isDefault) { escapeAction = d.action }
        views.append(buttons)
        setViews(views, in: .top)
        orientation = .vertical
        alignment = .leading
        spacing = 20
        if text != nil { setCustomSpacing(10, after: header) }
        edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        widthAnchor.constraint(equalToConstant: AppWindow.width).isActive = true
        buttons.widthAnchor.constraint(equalTo: widthAnchor, constant: -40).isActive = true
        bar?.widthAnchor.constraint(equalTo: widthAnchor, constant: -40).isActive = true
        // after adding: the buttons need their stack as common ancestor
        for b in made { b.widthAnchor.constraint(greaterThanOrEqualToConstant: 92).isActive = true }
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func pressed(_ sender: NSButton) { actions[sender.tag]() }

    /// Without "Cancel" or "Later", Escape closes it like "OK"
    private var escapeAction: (() -> Void)?

    /// Escape, or ⌘. as everywhere on the Mac
    static func isEscape(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return (event.keyCode == 53 && mods.isEmpty) || (mods == .command && event.charactersIgnoringModifiers == ".")
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if Self.isEscape(event), let escapeAction {
            escapeAction()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

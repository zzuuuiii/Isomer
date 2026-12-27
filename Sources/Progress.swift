import Cocoa
import QuickLookThumbnailing

/// The window of a right-click job. The options window itself turns into it: options, then progress (file, bar, "Stop"),
/// a password or page question, a message when something went wrong. Same pages and transitions as the app window,
/// so it stays one window from the right-click to the end.
final class ProgressPanel: NSObject, NSWindowDelegate {
    private(set) var window: NSWindow
    private var page: NSView?
    private var progressPage: ProgressPage?
    private var shownAt: Date?
    private var shownFiles: [URL] = []
    var onCancel: () -> Void = {}
    /// true while something is running again (then don't hide)
    var stillNeeded: () -> Bool = { false }
    /// Faded out while it was the window in use: the app the files came from gets the focus back
    var onGone: () -> Void = {}

    /// Also while minimized: the job still has its window, in the Dock
    var isVisible: Bool { (window.isVisible || isMinimized) && !fading }
    /// In the Dock (own flag: AppKit's can still say so for a moment after the window was closed from there)
    private(set) var isMinimized = false
    /// The files of the running job, for its progress right after a question was answered
    private var jobFiles: [URL] = []
    private var jobAction = ""
    /// The window shows what went wrong after a right-click and waits for "OK"
    var showsMessage: Bool { messageClose != nil }
    private var messageClose: (() -> Void)?
    /// A password or page question is open in this window
    var asks: Bool { questionDone != nil }
    private var questionDone: ((String?) -> Void)?
    /// Taken over from the options right now: the progress follows quickly, as in the app window
    private(set) var adoptedAt: Date?

    override init() {
        window = Self.makeWindow()
        super.init()
        window.delegate = self
    }

    /// Built like the app window. A normal window, not a panel: one click makes it active, as everywhere else.
    private static func makeWindow() -> NSWindow {
        // minimizable: a long job doesn't have to stay in the way (Isomer gets a Dock icon for it, see windowWillMiniaturize)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: AppWindow.width, height: 120),
                         styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "Isomer"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.titlebarSeparatorStyle = .none
        w.toolbar = NSToolbar()
        w.toolbarStyle = .unified
        w.backgroundColor = Settings.windowBackground
        w.level = Settings.windowLevel
        w.isReleasedWhenClosed = false
        w.autorecalculatesKeyViewLoop = true
        w.animationBehavior = .documentWindow
        w.contentView = NSView()
        AppWindow.addTitle(to: w)
        return w
    }

    func applyLevel() { window.level = Settings.windowLevel }

    /// The options window of the job that starts now becomes this window: no second window appears
    func adopt(_ w: NSWindow, page current: NSView) {
        if w !== window, window.isVisible { window.orderOut(nil) }
        window.delegate = nil
        window = w
        w.delegate = self
        w.isReleasedWhenClosed = false
        // the options couldn't be minimized; the progress can
        w.styleMask.insert(.miniaturizable)
        w.ignoresMouseEvents = false
        w.alphaValue = 1
        fading = false
        // the options stay until the progress replaces them; pinned to the top only, so the window can change its height
        current.removeFromSuperview()
        page = nil
        place(current)
        page = current
        progressPage = nil
        shownFiles = []
        shownAt = Date()
        adoptedAt = Date()
    }

    /// After a right-click Isomer has no Dock icon: it gets one, so the minimized window can be brought back
    func windowWillMiniaturize(_ notification: Notification) {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    }
    func windowDidMiniaturize(_ notification: Notification) { isMinimized = true }
    func windowDidDeminiaturize(_ notification: Notification) { isMinimized = false }

    /// Back from the Dock (clicking Isomer's Dock icon)
    func restore() { if isMinimized { window.deminiaturize(nil) } }

    /// The close button on the message works like "OK", on a question like "Cancel". On the progress it stops the conversion:
    /// with the window gone, nothing would show that something still runs (and unfinished files are removed, as with "Stop").
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if let messageClose { messageClose(); return false }
        if questionDone != nil { cancelQuestion(); return false }
        onCancel()
        fadeOut()
        return false
    }

    private var content: NSView { window.contentView! }

    private func place(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: content.topAnchor, constant: AppWindow.topInset),
            view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            view.widthAnchor.constraint(equalToConstant: AppWindow.width),
        ])
    }

    /// Swaps the page like the app window: the old one fades out, the new one in, the window grows or shrinks with its top edge in place
    private func go(to view: NSView) {
        let old = page
        page = view
        place(view)
        view.layoutSubtreeIfNeeded()
        let h = AppWindow.topInset + ceil(view.fittingSize.height)
        let frame = window.frame
        var f = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: AppWindow.width, height: h))
        f.origin = NSPoint(x: frame.minX, y: frame.maxY - f.height)
        guard window.isVisible, old != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            old?.removeFromSuperview()
            window.setFrame(f, display: true)
            return
        }
        view.alphaValue = 0
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = 0.22
            c.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            old?.animator().alphaValue = 0
            view.animator().alphaValue = 1
            window.animator().setFrame(f, display: true)
        }, completionHandler: { [weak self] in
            if self?.page !== old { old?.removeFromSuperview() }
        })
    }

    /// The right-click window the job came from: this one takes its place, top edge where it was
    private var anchor: NSRect?

    private func placeWindow() {
        if let a = anchor {
            window.setFrameOrigin(NSPoint(x: a.minX, y: a.maxY - window.frame.height))
            return
        }
        window.placeOnMouseScreen()
    }

    /// "HEIF Image – 72 KB", or the size of all files
    private static func describe(_ files: [URL]) -> String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(files.reduce(0) { $0 + FileHeader.size(of: $1) }), countStyle: .file)
        guard files.count == 1, let type = (try? files[0].resourceValues(forKeys: [.contentTypeKey]).contentType)?.localizedDescription else { return size }
        return facts([type, size])
    }

    /// Brings the window up for something that needs an answer, active and in front
    private func present(at frame: NSRect?, wasVisible: Bool) {
        // minimized: back from the Dock when Isomer is in use, otherwise its Dock icon bounces until clicked
        if isMinimized {
            if NSApp.isActive { window.deminiaturize(nil) } else { NSApp.requestUserAttention(.criticalRequest) }
            return
        }
        // already showing while the user works in another app: changes in place, without taking the keyboard
        // (one click on it is enough), as the app window does
        if wasVisible && !NSApp.isActive { window.orderFrontRegardless(); return }
        if !wasVisible {
            anchor = frame
            placeWindow()
            // fades in like the progress, instead of appearing at once
            window.alphaValue = 0
            NSAnimationContext.runAnimationGroup { c in
                c.duration = 0.18
                window.animator().alphaValue = 1
            }
        }
        Activation.bring(window)
        window.makeFirstResponder(nil)
    }

    /// After a right-click there is no app window: this window itself turns into the message, instead of a second pop-up.
    /// It stays until "OK". `openInApp`: shows the files again to try other settings; `back`: in the options window
    /// the job came from ("Back"), otherwise in the app window ("Open in Isomer").
    func showMessage(files: [URL], title text: String, detail: String, warning: Bool, at frame: NSRect? = nil, back: Bool = false,
                     openInApp: (() -> Void)?, done: @escaping () -> Void) {
        let header = FileHeader(files: files, title: fileTitle(files),
                                subtitle: Self.describe(files))
        header.note = detail
        header.warning = warning
        let close: () -> Void = { [weak self] in self?.closeMessage(then: done) }
        var choices: [NoticePage.Choice] = []
        if let openInApp { choices.append(.init(title: back ? L("Zurück", "Back") : L("In Isomer öffnen", "Open in Isomer")) { openInApp(); close() }) }
        choices.append(.init(title: "OK", isDefault: true, action: close))
        let message = NoticePage(header: header, choices: choices)
        messageClose = close
        if fading { finishFade() }
        let wasVisible = window.isVisible || isMinimized
        if !wasVisible { page?.removeFromSuperview(); page = nil }
        progressPage = nil
        shownFiles = []
        go(to: message)
        present(at: frame, wasVisible: wasVisible)
        shownAt = Date()
        MessageView.announce(text, detail)
    }

    private func closeMessage(then: @escaping () -> Void) {
        guard messageClose != nil else { return }
        messageClose = nil
        then()
        // the next job's progress or the next message may already be in this window again
        if !stillNeeded() && messageClose == nil && questionDone == nil { fadeOut() }
    }

    /// Password or pages for the running job, in this window when it is showing; false: not showing, ask elsewhere
    func ask(_ file: URL, _ what: PasswordPage.Ask, done: @escaping (String?) -> Void) -> Bool {
        guard isVisible, messageClose == nil else { return false }
        let p = PasswordPage(file: file, ask: what)
        questionDone = done
        p.onAnswer = { [weak self] answer in self?.answer(answer) }
        p.onResize = { [weak self, weak p] in
            guard let self, let p, self.page === p else { return }
            self.refit(p)
        }
        progressPage = nil
        shownFiles = []
        go(to: p)
        present(at: nil, wasVisible: true)
        p.focus()
        return true
    }

    func cancelQuestion() { answer(nil) }

    /// Again in front, e.g. when another job waits for this answer
    func bringToFront() {
        Activation.bring(window)
        (page as? PasswordPage)?.focus()
    }

    private func answer(_ a: String?) {
        guard let done = questionDone else { return }
        questionDone = nil
        done(a)
        // answered: the progress again right away, not the question with the typed password until the next step
        if a != nil, !jobFiles.isEmpty, messageClose == nil, questionDone == nil { update(files: jobFiles, action: jobAction, progress: nil, started: Date()) }
    }

    private func refit(_ view: NSView) {
        view.layoutSubtreeIfNeeded()
        let h = AppWindow.topInset + ceil(view.fittingSize.height)
        let frame = window.frame
        var f = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: AppWindow.width, height: h))
        f.origin = NSPoint(x: frame.minX, y: frame.maxY - f.height)
        NSAnimationContext.runAnimationGroup { c in
            c.duration = 0.18
            window.animator().setFrame(f, display: true)
        }
    }

    /// File and bar for the current job
    func update(files: [URL], action: String, progress: Double?, started: Date) {
        jobFiles = files
        jobAction = action
        guard messageClose == nil, questionDone == nil else { return }
        if files != shownFiles || progressPage == nil {
            shownFiles = files
            let p = ProgressPage(files: files, title: JobText.title(action, files: files))
            p.onStop = { [weak self] in self?.onCancel() }
            progressPage = p
            go(to: p)
            adoptedAt = nil
        }
        progressPage?.update(progress, started: started)
    }

    /// "42 % – About 2 minutes", as Finder words it. Only three states, so the line doesn't keep changing:
    /// preparing (no percentage yet), the time being worked out, the time left.
    /// `left`: the time left as shown so far (smoothed by the progress page), instead of working it out again
    static func detail(progress: Double?, started: Date, left: Double? = nil) -> String {
        let elapsed = Date().timeIntervalSince(started)
        // "0 %" while it runs reads as stuck
        guard let p = progress, Int(p * 100) > 0 else { return L("Wird vorbereitet …", "Preparing…") }
        let percent = L("\(Int(p * 100)) %", "\(Int(p * 100))%") + " – "
        guard p > 0.03, elapsed > 3 else { return percent + L("Verbleibende Zeit wird berechnet …", "Estimating time remaining…") }
        return percent + remaining(left ?? elapsed * (1 - p) / p)
    }

    static func remaining(_ s: Double) -> String {
        if s < 10 { return L("Gleich fertig", "Almost done") }   // no seconds count under 10 s, it jumps around
        if s < 60 { let n = Int((s / 5).rounded()) * 5; return L("Noch etwa \(n) Sekunden", "About \(n) seconds") }
        let m = Int((s / 60).rounded())
        return m == 1 ? L("Noch etwa 1 Minute", "About 1 minute") : L("Noch etwa \(m) Minuten", "About \(m) minutes")
    }

    /// Shows the progress window of its own (no options window to take over, e.g. the next job in line)
    func show(at frame: NSRect? = nil) {
        guard !isVisible, messageClose == nil else { return }
        if fading { finishFade() }
        page?.removeFromSuperview()
        page = nil
        progressPage = nil
        shownFiles = []
        anchor = frame
        // invisible until the first page gives it its size, then placed and faded in
        window.alphaValue = 0
        window.orderFrontRegardless()
        DispatchQueue.main.async { [self] in
            guard page != nil, !fading else { return }
            placeWindow()
            NSAnimationContext.runAnimationGroup { c in
                c.duration = 0.18
                window.animator().alphaValue = 1
            }
        }
        shownAt = Date()
    }

    private var showsDone = false
    /// The job worked: the bar fills up and says "Done" until the window goes
    func markDone() {
        guard let progressPage, page === progressPage, messageClose == nil, questionDone == nil, isVisible else { return }
        progressPage.done()
        showsDone = true
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: L("Fertig", "Done"), .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    /// Hide, but keep visible for at least about a second (otherwise it looks like flicker)
    func hide(then: @escaping () -> Void = {}) {
        // a message waits for its "OK", which carries on from there
        if messageClose != nil || questionDone != nil { return }
        guard window.isVisible || isMinimized, let shownAt else { then(); return }
        // the options were showing until now: gone right away, a result that quick needs no progress
        var wait = adoptedAt != nil ? 0 : max(0, 0.8 - Date().timeIntervalSince(shownAt))
        // a full bar for a moment, while Finder shows the new file: vanishing before it's there looks like a failure
        if showsDone { wait = max(wait, 0.6) }
        showsDone = false
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [self] in
            if stillNeeded() || messageClose != nil || questionDone != nil { return }
            fadeOut()
            then()
        }
    }

    /// Fades out quickly instead of vanishing at once
    private var fading = false
    private func fadeOut() {
        // minimized: out of the Dock at once, nothing to fade
        if isMinimized, !fading { window.close(); isMinimized = false; return finishFade() }
        guard window.isVisible, !fading else { return }
        fading = true
        let w = window
        let wasInUse = NSApp.isActive && w.isKeyWindow
        w.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = 0.16
            c.timingFunction = CAMediaTimingFunction(name: .easeIn)
            w.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.fading, self.window === w else { return }
            self.finishFade()
            if wasInUse && !self.window.isVisible { self.onGone() }
        })
    }

    private func finishFade() {
        fading = false
        window.orderOut(nil)
        window.alphaValue = 1
        window.ignoresMouseEvents = false
        page?.removeFromSuperview()
        page = nil
        progressPage = nil
        shownFiles = []
        adoptedAt = nil
    }
}

/// Preview image as in Finder (image content, first PDF page, video frame), otherwise the file icon
enum Thumbnail {
    /// Loaded previews, so a window can show them right away instead of swapping the icon after a moment
    private static var cache: [String: NSImage] = [:]

    static func load(_ url: URL, size: CGFloat, _ done: @escaping (NSImage) -> Void) {
        let key = "\(size) \(url.path)"
        if let img = cache[key] { done(img); return }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size), scale: scale, representationTypes: .thumbnail)
        req.iconMode = true
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
            guard let img = rep?.nsImage else { return }
            DispatchQueue.main.async {
                if cache.count > 300 { cache.removeAll() }   // the app window can stay open for days
                cache[key] = img
                done(img)
            }
        }
    }

    /// Loads previews ahead, then calls `then` once (at the latest after `timeout`)
    static func prefetch(_ urls: [URL], size: CGFloat, timeout: TimeInterval = 0.35, then: @escaping () -> Void) {
        var left = urls.count
        var called = false
        func finish() { if !called { called = true; then() } }
        guard left > 0 else { return finish() }
        for url in urls {
            load(url, size: size) { _ in left -= 1; if left == 0 { finish() } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { finish() }
    }
}

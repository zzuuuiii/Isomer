import Cocoa
import SwiftUI
import UniformTypeIdentifiers

final class AppWindow: NSObject, NSWindowDelegate, NSMenuItemValidation {
    enum Page { case empty, options, working, done }

    static let width: CGFloat = 400
    /// Height of the window before its first page is laid out
    static let emptyHeight: CGFloat = 170

    let window: NSWindow
    private(set) var page = Page.empty
    private let stage = Stage()
    private var current: NSView?
    private var dialog: ConvertDialog?

    /// ⌘U again while the options are shown: back to the empty window, like Cancel
    func cancelOptions() -> Bool {
        guard page == .options, window.isKeyWindow, let dialog else { return false }
        dialog.cancel()
        return true
    }
    private var progressPage: ProgressPage?
    private let emptyModel = DropModel()
    private lazy var emptyView: NSView = {
        let v = NSHostingView(rootView: EmptyState(model: emptyModel, choose: { [weak self] in self?.choose() }))
        v.sizingOptions = [.intrinsicContentSize]
        // the page is placed below the window buttons already
        v.safeAreaRegions = []
        return v
    }()
    private var refuseTimer: Timer?
    private var token = UUID()
    private var lastProgress: (Double?, Date)?

    var onConvert: (Job) -> Void = { _ in }
    var onStop: () -> Void = {}
    var onClose: () -> Void = {}

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: Self.emptyHeight),
                          styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        window.title = "Isomer"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        // an empty toolbar moves the window buttons further in, onto the left edge of the content
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.level = Settings.windowLevel
        window.backgroundColor = Settings.windowBackground
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        window.delegate = self
        window.contentView = stage
        Self.addTitle(to: window)
        stage.accepts = { [weak self] files in self?.accepts(files) ?? false }
        stage.refused = { [weak self] files in self?.showRefused(files, hold: true) }
        stage.left = { [weak self] in self?.clearRefused(after: 1.6) }
        stage.dropped = { [weak self] files in self?.open(files) }
        stage.acceptsMore = { [weak self] in self?.page != .working }
        stage.highlight.changed = { [weak self] on in self?.emptyModel.targeted = on }
        go(to: emptyView, .empty, animated: false)
    }

    // MARK: Showing

    func show() {
        if !window.isVisible {
            // centered like the "Convert" window, slightly above the middle
            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
            if let v = screen?.visibleFrame {
                let f = window.frame
                window.setFrameOrigin(NSPoint(x: v.midX - f.width / 2, y: v.minY + v.height * 0.62 - f.height / 2))
            }
        }
        front()
    }

    /// In front and active, also right after a drop from Finder (Finder is still the active app then)
    func front() { Activation.bring(window) }

    /// Title right next to the window buttons and in line with them.
    /// The system title sits too far away from the buttons once the window has a toolbar.
    static func addTitle(to window: NSWindow) {
        guard let content = window.contentView, let close = window.standardWindowButton(.closeButton),
              let zoom = window.standardWindowButton(.zoomButton) else { return }
        let label = TitleLabel(labelWithString: window.title)
        label.font = .titleBarFont(ofSize: 0)
        label.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: zoom.trailingAnchor, constant: 12),
            label.centerYAnchor.constraint(equalTo: close.centerYAnchor),
        ])
    }

    /// Swaps the page: old one fades out, new one fades in, the window grows or shrinks with its top edge in place
    /// Pages start below the window buttons
    /// Lower edge of the window buttons; the pages bring their own margin
    static let topInset: CGFloat = 33
    private var topInset: CGFloat { Self.topInset }

    private func height(of view: NSView) -> CGFloat {
        topInset + fitting(view).height
    }

    private func go(to view: NSView, _ newPage: Page, animated: Bool = true) {
        page = newPage
        guard view !== current else { return }
        let h = height(of: view)
        let own = h - topInset
        let old = current
        current = view
        view.translatesAutoresizingMaskIntoConstraints = true
        view.autoresizingMask = [.minYMargin]
        view.frame = NSRect(x: 0, y: stage.bounds.height - h, width: Self.width, height: own)
        view.alphaValue = animated ? 0 : 1
        stage.addSubview(view, positioned: .below, relativeTo: stage.highlight)

        var f = window.frame
        f.origin.y += f.height - h
        f.size = NSSize(width: Self.width, height: h)

        guard animated, window.isVisible else {
            old?.removeFromSuperview()
            window.setFrame(f, display: true)
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            old?.animator().alphaValue = 0
            view.animator().alphaValue = 1
            window.animator().setFrame(f, display: true)
        }, completionHandler: { [weak self] in
            if self?.current !== old { old?.removeFromSuperview() }
        })
    }

    private func fitting(_ view: NSView) -> NSSize {
        view.layoutSubtreeIfNeeded()
        return NSSize(width: Self.width, height: ceil(view.fittingSize.height))
    }

    /// Options got taller or shorter (page field for "Choose pages")
    private func refit() {
        guard let view = current, page == .options else { return }
        let h = height(of: view)
        var f = window.frame
        f.origin.y += f.height - h
        f.size = NSSize(width: Self.width, height: h)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            window.animator().setFrame(f, display: true)
        }
    }

    // MARK: Files in

    @objc func choose() {
        guard page != .working else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.beginSheetModal(for: window) { [weak self] r in
            if r == .OK { self?.open(panel.urls) }
        }
    }

    /// Edit > Paste: files copied in Finder
    @objc func paste(_ sender: Any?) {
        let files = copiedFiles
        if !files.isEmpty { return open(files) }
        // an image copied in a browser
        Incoming.receive(NSPasteboard.general) { [weak self] got in
            if got.isEmpty { NSSound.beep() } else { self?.open(got) }
        }
    }

    private var copiedFiles: [URL] {
        (NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(paste(_:)) { return page != .working && (!copiedFiles.isEmpty || Incoming.offers(NSPasteboard.general)) }
        return true
    }

    private func accepts(_ files: [URL]) -> Bool {
        page != .working && ConvertDialog.problem(files) == nil
    }

    /// New selection: options for it, or a short hint if the files can't be converted together
    func open(_ dropped: [URL]) {
        guard page != .working, !dropped.isEmpty else { return }
        var files: [URL] = []
        for f in dropped where !files.contains(f) { files.append(f) }
        // more files while the options are showing: added to the selection if they fit together
        if page == .options, let d = dialog {
            let new = files.filter { !d.files.contains($0) }
            if new.isEmpty { front(); return }
            if ConvertDialog.problem(d.files + new) == nil { files = d.files + new }
        }
        if ConvertDialog.problem(files) != nil {
            if page != .empty { reset() }
            showRefused(files, hold: false)
            front()
            return
        }
        dialog?.discard()
        var made: ConvertDialog?
        guard let d = ConvertDialog(files: files, in: window, done: { [weak self] action in
            guard let self, self.dialog === made else { return }
            if let action {
                // what came from a browser has no folder of its own: the result goes to Downloads
                let fromBrowser = files.contains { $0.path.hasPrefix(Incoming.folder.path) }
                let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                self.onConvert(Job(action: action, files: files, inWindow: true, outputDir: made?.outputDir ?? (fromBrowser ? downloads : nil)))
            } else {
                self.reset()
            }
        }) else { return }
        made = d
        dialog = d
        d.onResize = { [weak self] in self?.refit() }
        d.prepare()
        go(to: d.view, .options)
        front()
        d.focus()
    }

    func reset() {
        dialog?.discard()
        dialog = nil
        progressPage = nil
        go(to: emptyView, .empty)
    }

    /// The empty page says why these files can't be converted: as long as they are held over the window,
    /// otherwise for a moment
    private func showRefused(_ files: [URL], hold: Bool) {
        guard page == .empty, let problem = ConvertDialog.problem(files) else { return }
        refuseTimer?.invalidate()
        emptyModel.refused = DropModel.Refusal(title: problem.title, hint: problem.hint)
        emptyModel.refusals += 1
        // felt on the trackpad while the files are still held over the window
        if hold { NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now) }
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: problem.title, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        if !hold { clearRefused(after: 3) }
    }

    private func clearRefused(after delay: TimeInterval) {
        refuseTimer?.invalidate()
        refuseTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in self?.emptyModel.refused = nil }
    }

    // MARK: Converting

    /// Progress appears only if converting takes a moment, so quick jobs go straight to the result
    func started(_ job: Job, title: String) {
        page = .working
        lastProgress = nil
        let t = UUID()
        token = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.token == t, self.page == .working else { return }
            let p = ProgressPage(files: job.files, title: title)
            p.onStop = { [weak self] in self?.onStop() }
            self.progressPage = p
            if let (value, started) = self.lastProgress { p.update(value, started: started) }
            self.go(to: p, .working)
        }
    }

    func progress(_ value: Double?, started: Date) {
        lastProgress = (value, started)
        progressPage?.update(value, started: started)
    }

    /// Job ended: result page, or back to the options with the reason
    func finished(_ job: Job, outputs: [URL], message: String?, isError: Bool, cancelled: Bool) {
        token = UUID()
        progressPage = nil
        let made = outputs.filter { FileManager.default.fileExists(atPath: $0.path) }
        if cancelled || (message != nil && made.isEmpty) {
            reopen(job.files)
            if let message { alert(message, title: Converter.outcomeTitle(job.action, isError: isError, someDone: false), isError: isError) }
            return
        }
        guard !made.isEmpty else { reset(); return }
        // from a folder only part may have been converted: then no comparison
        let comparable = job.action.hasPrefix("arc.pack") || !job.files.contains(where: Kinds.isFolder)
        let done = DonePage(outputs: made, before: comparable ? job.files.reduce(0) { $0 + FileHeader.size(of: $1) } : 0)
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: L("Fertig", "Done"), .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        done.onReveal = { NSWorkspace.shared.activateFileViewerSelecting(made) }
        done.onDone = { [weak self] in self?.reset() }
        go(to: done, .done)
        // don't pull the window to the front while working in another app, or when Finder just showed the result
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
        else if !Settings.revealAfter { front() }
        // part of the files worked: the result stays, the alert says what was left out
        if let message { alert(message, title: Converter.outcomeTitle(job.action, isError: isError, someDone: true), isError: isError) }
    }

    /// Alert on the window; Escape and ⌘U close it like the ones after a right-click
    private func alert(_ text: String, title: String, isError: Bool) {
        let a = NSAlert.leftAligned()
        a.alertStyle = isError ? .warning : .informational
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: "OK")
        let sheet = a.window
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let escape = e.keyCode == 53 && mods.isEmpty
            let commandU = mods == .command && e.charactersIgnoringModifiers?.lowercased() == "u"
            guard escape || commandU, let self, self.window.attachedSheet === sheet else { return e }
            self.window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
            return nil
        }
        a.beginSheetModal(for: window) { _ in if let monitor { NSEvent.removeMonitor(monitor) } }
    }

    private func reopen(_ files: [URL]) {
        page = .empty
        open(files)
    }

    // MARK: Window

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if page == .working { onStop() }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        dialog?.discard()
        onClose()
    }
}

// MARK: - Drop target

/// Whole window accepts drops
final class Stage: NSView {
    var accepts: ([URL]) -> Bool = { _ in false }
    var refused: ([URL]) -> Void = { _ in }
    /// Files that were refused are no longer over the window
    var left: () -> Void = {}
    private var refusing = false
    var dropped: ([URL]) -> Void = { _ in }
    /// false while converting
    var acceptsMore: () -> Bool = { true }
    let highlight = Highlight()

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL] + Incoming.types)
        highlight.frame = bounds
        highlight.autoresizingMask = [.width, .height]
        addSubview(highlight)
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: AppWindow.width, height: AppWindow.emptyHeight)) }

    required init?(coder: NSCoder) { fatalError() }

    private func urls(_ info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        // a result dragged out of this window isn't meant to come back in
        if (sender.draggingSource as? NSView)?.window === window { return [] }
        let files = urls(sender)
        if files.isEmpty {
            // an image dragged straight from a browser
            guard acceptsMore(), Incoming.offers(sender.draggingPasteboard) else { return [] }
            highlight.isOn = true
            return .copy
        }
        if accepts(files) {
            highlight.isOn = true
            return .copy
        }
        refusing = true
        refused(files)
        return []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        highlight.isOn = false
        leave()
    }

    override func draggingEnded(_ sender: NSDraggingInfo) { leave() }

    private func leave() {
        guard refusing else { return }
        refusing = false
        left()
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { highlight.isOn }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        highlight.isOn = false
        let files = urls(sender)
        if files.isEmpty {
            guard Incoming.offers(sender.draggingPasteboard) else { return false }
            Incoming.receive(sender.draggingPasteboard) { [weak self] got in
                if got.isEmpty { NSSound.beep() } else { self?.dropped(got) }
            }
            return true
        }
        guard accepts(files) else { return false }
        // after the drag session has ended, so Finder isn't kept waiting
        DispatchQueue.main.async { [weak self] in self?.dropped(files) }
        return true
    }
}

/// Images and other files dragged or copied from a browser: fetched into a temporary folder, so they can be converted
/// without downloading them first
enum Incoming {
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Isomer-Eingang", isDirectory: true)
    static let types: [NSPasteboard.PasteboardType] = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) } + [.png, .tiff, .URL]

    private static func link(_ pb: NSPasteboard) -> URL? {
        guard let u = NSURL(from: pb) as URL?, let scheme = u.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return nil }
        return u
    }

    static func offers(_ pb: NSPasteboard) -> Bool {
        pb.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil) || pb.availableType(from: [.png, .tiff]) != nil || link(pb) != nil
    }

    /// Calls back on the main thread with the fetched files, empty if there was nothing usable
    static func receive(_ pb: NSPasteboard, then: @escaping ([URL]) -> Void) {
        let fm = FileManager.default
        let dir = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        // 1. the browser hands over the original file
        if let promises = pb.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver], !promises.isEmpty {
            var got: [URL] = []
            let group = DispatchGroup()
            for p in promises {
                let count = max(1, p.fileTypes.count)
                for _ in 0..<count { group.enter() }
                var left = count
                p.receivePromisedFiles(atDestination: dir, options: [:], operationQueue: .main) { url, error in
                    if error == nil { got.append(url) }
                    if left > 0 { left -= 1; group.leave() }
                }
            }
            group.notify(queue: .main) { then(got) }
            return
        }
        let url = link(pb)
        // 2. a link that names a convertible file
        if let url, Kinds.kind(url) != .other, Kinds.kind(url) != .document {
            return download(url, to: dir, then: then)
        }
        // 3. the picture itself
        if let data = pb.data(forType: .png) ?? pb.data(forType: .tiff).flatMap({ NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }) {
            let file = dir.appendingPathComponent(L("Bild", "Image") + ".png")
            if (try? data.write(to: file)) != nil { return then([file]) }
        }
        // 4. any other link: only if it turns out to be an image, a video, audio or a PDF
        if let url { return download(url, to: dir, then: then) }
        then([])
    }

    private static func download(_ url: URL, to dir: URL, then: @escaping ([URL]) -> Void) {
        URLSession.shared.downloadTask(with: URLRequest(url: url, timeoutInterval: 30)) { tmp, response, _ in
            var result: [URL] = []
            if let tmp, (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true {
                var name = response?.suggestedFilename ?? url.lastPathComponent
                if name.isEmpty { name = L("Datei", "File") }
                var file = dir.appendingPathComponent(name)
                // name without a usable ending: take it from what the server says the file is
                if Kinds.kind(file) == .other, let mime = response?.mimeType, let ext = UTType(mimeType: mime)?.preferredFilenameExtension {
                    file = file.deletingPathExtension().appendingPathExtension(ext)
                }
                let kind = Kinds.kind(file)
                if kind != .other, kind != .document, (try? FileManager.default.moveItem(at: tmp, to: file)) != nil { result = [file] }
            }
            DispatchQueue.main.async { then(result) }
        }.resume()
    }
}

/// Tells the empty page while droppable files are over the window (the logo turns blue, no frame around the window)
final class Highlight: NSView {
    var changed: (Bool) -> Void = { _ in }
    var isOn = false { didSet { if isOn != oldValue { changed(isOn) } } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - Pages

final class DropModel: ObservableObject {
    struct Refusal: Hashable {
        var title: String
        var hint: String
    }
    /// Why the dragged files can't be converted, shown in place of the usual two lines
    @Published var refused: Refusal?
    /// Counts refusals, each one shakes the logo once
    @Published var refusals = 0
    /// Files that can be converted are being dragged over the window
    @Published var targeted = false
}

/// Empty window, laid out like the pages that follow: where the file and its name will be, the logo and what to do;
/// "Open" where the other pages have their buttons. The same two lines say why files were refused.
private struct EmptyState: View {
    @ObservedObject var model: DropModel
    let choose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let on = model.targeted
        let refused = model.refused
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 12) {
                ZStack {
                    Logo().foregroundStyle(Logo.gray).opacity(on ? 0 : 1)
                    Logo().foregroundStyle(Color.accentColor).opacity(on ? 1 : 0)
                }
                .frame(width: 48, height: 48)
                .modifier(Shake(phase: reduceMotion ? 0 : CGFloat(model.refusals)))
                .animation(reduceMotion ? nil : .linear(duration: 0.45), value: model.refusals)

                VStack(alignment: .leading, spacing: 2) {
                    Text(refused?.title ?? L("Dateien zum Umwandeln hier ablegen", "Drop Files Here to Convert"))
                        .font(.system(size: NSFont.systemFontSize, weight: .bold))
                    Text(refused?.hint ?? L("Bilder, Videos, Audio, Dokumente, Archive und Ordner", "Images, videos, audio, documents, archives and folders"))
                        .font(.system(size: NSFont.smallSystemFontSize))
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .id(refused)
                .transition(.opacity)
            }
            HStack {
                Spacer()
                Button(action: choose) { Text(L("Öffnen", "Open")).frame(minWidth: 68) }
                    .controlSize(.regular)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: AppWindow.width)
        .animation(.easeOut(duration: 0.15), value: on)
        .animation(.easeInOut(duration: 0.18), value: refused)
    }
}

/// Side-to-side shake that dies down, one per step of `phase`, like the login window on a wrong password
private struct Shake: GeometryEffect {
    var phase: CGFloat
    var animatableData: CGFloat {
        get { phase }
        set { phase = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        let t = phase - phase.rounded(.down)
        return ProjectionTransform(CGAffineTransform(translationX: 8 * (1 - t) * sin(t * .pi * 6), y: 0))
    }
}

/// The app icon's motif (pixel columns and half circle), flat in the current foreground style
private struct Logo: View {
    /// top-to-bottom shading without color for the idle window; while files are dragged over it, the accent color
    static let gray = LinearGradient(colors: [Color.primary.opacity(0.34), Color.primary.opacity(0.2)], startPoint: .top, endPoint: .bottom)
    var body: some View { LogoShape().accessibilityHidden(true) }
}

private struct LogoShape: Shape {
    /// rows used by each of the three columns
    private static let columns = [1...4, 0...5, 0...5]

    func path(in rect: CGRect) -> Path {
        // artwork coordinates of Symbol.icon, cropped to the motif
        let box = CGRect(x: 130, y: 125, width: 780, height: 775)
        let k = min(rect.width / box.width, rect.height / box.height)
        var p = Path()
        for (c, rows) in Self.columns.enumerated() {
            for r in rows {
                let cell = CGRect(x: 139.6 + 126.65 * Double(c), y: 139.6 + 126.65 * Double(r), width: 111.5, height: 111.5)
                p.addRoundedRect(in: cell, cornerSize: CGSize(width: 25.3, height: 25.3), style: .continuous)
            }
        }
        p.move(to: CGPoint(x: 519.6, y: 132))
        p.addArc(center: CGPoint(x: 519.6, y: 512), radius: 380, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
        p.closeSubpath()
        let t = CGAffineTransform(translationX: rect.minX + (rect.width - box.width * k) / 2 - box.minX * k,
                                  y: rect.minY + (rect.height - box.height * k) / 2 - box.minY * k).scaledBy(x: k, y: k)
        return p.applying(t)
    }
}

/// Same layout as the options: file at the top, then the bar, "Stop" at the bottom right
final class ProgressPage: NSStackView {
    var onStop: () -> Void = {}
    private let header: FileHeader
    private let bar = NSProgressIndicator()

    init(files: [URL], title: String) {
        header = FileHeader(files: files, title: title, subtitle: L("Bitte warten …", "Please wait…"))
        super.init(frame: .zero)
        bar.style = .bar
        bar.setAccessibilityLabel(L("Fortschritt", "Progress"))
        bar.minValue = 0
        bar.maxValue = 1
        bar.isIndeterminate = true
        bar.startAnimation(nil)

        let stop = ActionButton(L("Stoppen", "Stop"), self, #selector(stopPressed))
        stop.keyEquivalent = "\u{1b}"
        stop.widthAnchor.constraint(greaterThanOrEqualToConstant: 92).isActive = true
        let buttons = NSStackView()
        buttons.addView(stop, in: .trailing)

        setViews([header, bar, buttons], in: .top)
        orientation = .vertical
        alignment = .leading
        spacing = 20
        edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        widthAnchor.constraint(equalToConstant: AppWindow.width).isActive = true
        bar.widthAnchor.constraint(equalTo: widthAnchor, constant: -40).isActive = true
        buttons.widthAnchor.constraint(equalTo: widthAnchor, constant: -40).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(_ value: Double?, started: Date) {
        if let value {
            if bar.isIndeterminate { bar.stopAnimation(nil); bar.isIndeterminate = false }
            bar.doubleValue = value
        }
        header.subtitle = ProgressPanel.detail(progress: value, started: started)
    }

    @objc private func stopPressed() { onStop() }
}

/// Result: preview of the new file, "Done" with its size, "Show in Finder" and "Done"
final class DonePage: NSStackView {
    var onReveal: () -> Void = {}
    var onDone: () -> Void = {}

    /// `before`: size of the original files, shown as "4.1 MB → 1.2 MB" so it's clear what changed
    init(outputs: [URL], before: Int = 0) {
        let bytes = outputs.reduce(0) { $0 + FileHeader.size(of: $1) }
        var size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        let old = ByteCountFormatter.string(fromByteCount: Int64(before), countStyle: .file)
        if before > 0, old != size { size = old + " → " + size }
        let header = FileHeader(files: outputs,
                                title: outputs.count == 1 ? outputs[0].lastPathComponent : L("\(outputs.count) Dateien", "\(outputs.count) Files"),
                                subtitle: L("Fertig", "Done") + " · " + size)
        super.init(frame: .zero)

        header.dragFiles = outputs
        let reveal = ActionButton(L("Im Finder zeigen", "Show in Finder"), self, #selector(revealPressed))
        reveal.keyEquivalent = "r"
        reveal.keyEquivalentModifierMask = .command
        let done = ActionButton(L("Fertig", "Done"), self, #selector(donePressed))
        done.keyEquivalent = "\r"
        reveal.widthAnchor.constraint(greaterThanOrEqualToConstant: 92).isActive = true
        done.widthAnchor.constraint(greaterThanOrEqualToConstant: 92).isActive = true
        let buttons = NSStackView()
        buttons.addView(reveal, in: .trailing)
        buttons.addView(done, in: .trailing)
        buttons.spacing = 12

        setViews([header, buttons], in: .top)
        orientation = .vertical
        alignment = .leading
        spacing = 20
        edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        widthAnchor.constraint(equalToConstant: AppWindow.width).isActive = true
        buttons.widthAnchor.constraint(equalTo: widthAnchor, constant: -40).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func revealPressed() { onReveal() }
    @objc private func donePressed() { onDone() }
}

/// Buttons at the bottom of a page: regular size like the pop-up menus above them, as in Finder dialogs
func ActionButton(_ title: String, _ target: AnyObject, _ action: Selector) -> NSButton {
    let b = KeyButton(title: title, target: target, action: action)
    b.controlSize = .regular
    return b
}

/// Window title that dims with the window like the system one and lets clicks through to the title bar
final class TitleLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else { return }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: name, object: window)
        }
        refresh()
    }
    @objc private func refresh() { textColor = window?.isKeyWindow == true ? .labelColor : .tertiaryLabelColor }
}

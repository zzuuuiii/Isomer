import Cocoa
import SwiftUI
import UniformTypeIdentifiers

final class AppWindow: NSObject, NSWindowDelegate, NSMenuItemValidation {
    enum Page { case empty, options, working, done, notice }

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
    private var token = UUID()
    private var lastProgress: (Double?, Date)?
    /// Files and title of the running job, for the progress page after a password was asked
    private var running: (files: [URL], title: String)?
    /// Answers the password page when the window closes while it is shown
    private var pendingAnswer: ((String?) -> Void)?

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
        stage.dropped = { [weak self] files in self?.open(files) }
        stage.acceptsMore = { [weak self] in self?.page != .working }
        stage.highlight.changed = { [weak self] on in self?.emptyModel.targeted = on }
        go(to: emptyView, .empty, animated: false)
    }

    // MARK: Showing

    func show() {
        if !window.isVisible {
            window.placeOnMouseScreen()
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

    /// Pages start below the window buttons. Lower edge of the window buttons; the pages bring their own margin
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
        guard let view = current, page != .empty else { return }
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
        guard page != .working, window.attachedSheet == nil else { return }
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

    /// New selection: options for it. `message`: why the last try didn't work, shown in the page
    func open(_ dropped: [URL], message: (title: String, text: String, warning: Bool)? = nil) {
        guard page != .working, !dropped.isEmpty else { return }
        // Videos are looked into first, in the background. Files still waiting for that stay part of the selection;
        // only the latest look opens it.
        let dropped = looking + dropped
        stopLooking()
        looking = dropped
        let this = look
        Kinds.lookAhead(dropped) { [weak self] in
            guard let self, self.look == this else { return }
            self.looking = []
            self.offer(dropped, message: message)
        }
    }

    private var looking: [URL] = []
    private var look = 0
    /// The selection still being looked into is no longer wanted
    private func stopLooking() {
        look += 1
        looking = []
    }

    private func offer(_ dropped: [URL], message: (title: String, text: String, warning: Bool)?) {
        guard page != .working else { return }
        var seen = Set<URL>()
        var files = dropped.filter { seen.insert($0).inserted }
        // more files while the options are showing: added to the selection
        if page == .options, let d = dialog {
            let had = Set(d.files)
            let new = files.filter { !had.contains($0) }
            if new.isEmpty {
                // the same files from a right-click message: its reason in the page that is already open
                if let message { d.showMessage(message.title, message.text, warning: message.warning); refit() }
                front()
                return
            }
            files = d.files + new
        }
        // back after a failure: the same size as before, to change only what didn't work
        let keptSize = message != nil ? dialog?.sizeChoice : nil
        dialog?.discard()
        weak var made: ConvertDialog?   // weak: the dialog holds this closure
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
        if let keptSize { d.sizeChoice = keptSize }
        d.prepare()
        if let message { d.showMessage(message.title, message.text, warning: message.warning) }
        // new files over a search for updates: its answer isn't wanted on top of them anymore
        if page == .notice { Updater.dismiss() }
        noticeReturn = nil
        go(to: d.view, .options)
        front()
        d.focus()
    }

    func reset() {
        stopLooking()
        noticeReturn = nil
        dialog?.discard()
        dialog = nil
        progressPage = nil
        go(to: emptyView, .empty)
    }

    // MARK: Converting

    /// Progress appears only if converting takes a moment, so quick jobs go straight to the result
    func started(_ job: Job, title: String) {
        stopLooking()
        page = .working
        lastProgress = nil
        running = (job.files, title)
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

    /// A protected PDF (or pages to keep) in the middle of the job: a page asking for it instead of the progress, then the progress again
    func ask(_ file: URL, _ what: PasswordPage.Ask, then: @escaping (String?) -> Void) {
        // the progress page that is still to come must not cover this page
        token = UUID()
        var answered = false
        let finish: (String?) -> Void = { [weak self] answer in
            guard !answered else { return }
            answered = true
            self?.pendingAnswer = nil
            then(answer)
            // cancelled: the job ends and the options come back on their own
            guard answer != nil, let self, self.page == .working, let (files, title) = self.running else { return }
            let p = self.progressPage ?? ProgressPage(files: files, title: title)
            p.onStop = { [weak self] in self?.onStop() }
            self.progressPage = p
            if let (value, started) = self.lastProgress { p.update(value, started: started) }
            self.go(to: p, .working)
        }
        pendingAnswer = finish
        let p = PasswordPage(file: file, ask: what)
        p.onAnswer = finish
        p.onResize = { [weak self] in self?.refit() }
        go(to: p, .working)
        front()
        p.focus()
    }

    func progress(_ value: Double?, started: Date) {
        lastProgress = (value, started)
        progressPage?.update(value, started: started)
    }

    /// Job ended: result page, or back to the options with the reason
    func finished(_ job: Job, outputs: [URL], message: String?, isError: Bool, cancelled: Bool) {
        token = UUID()
        progressPage = nil
        running = nil
        let made = outputs.filter { FileManager.default.fileExists(atPath: $0.path) }
        let message = message.map { Converter.withoutName($0, files: job.files) }
        if cancelled || (message != nil && made.isEmpty) {
            // back to the options, the reason in the page; the same choice stays selected to change it
            page = .empty
            open(job.files, message: message.map { (Converter.outcomeTitle(job.action, isError: isError, someDone: false), $0, isError) })
            showDeferredNotice()
            return
        }
        guard !made.isEmpty else { reset(); showDeferredNotice(); return }
        // from a folder only part may have been converted: then no comparison
        let comparable = job.action.hasPrefix("arc.pack") || !job.files.contains(where: Kinds.isFolder)
        // part of the files worked: the result stays, below it what was left out
        let note = message.map { (Converter.outcomeTitle(job.action, isError: isError, someDone: true), $0, isError) }
        let done = DonePage(outputs: made, before: comparable ? job.files.reduce(0) { $0 + FileHeader.size(of: $1) } : 0, message: note)
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: L("Fertig", "Done"), .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        done.onReveal = { NSWorkspace.shared.activateFileViewerSelecting(made) }
        done.onDone = { [weak self] in self?.reset() }
        go(to: done, .done)
        // don't pull the window to the front while working in another app, or when Finder just showed the result
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
        else { front() }
        showDeferredNotice()
    }

    // MARK: Updates

    /// Page that was showing before an update page, to go back to with "Later" or "OK"
    private var noticeReturn: (view: NSView, page: Page)?
    /// Came while converting: shown once the job is done
    private var deferredNotice: NSView?

    /// An update page (searching, up to date, ready, ...) in place of the current page
    func showNotice(_ view: NSView) {
        if page == .working { deferredNotice = view; return }
        if page != .notice, let current { noticeReturn = (current, page) }
        go(to: view, .notice)
        front()
        // no focus ring on open, as on the other pages
        window.makeFirstResponder(nil)
    }

    /// Back to the page before the update pages
    func closeNotice() {
        guard page == .notice else { return }
        if let (view, p) = noticeReturn, view !== current {
            noticeReturn = nil
            go(to: view, p)
        } else {
            reset()
        }
    }

    private func showDeferredNotice() {
        guard let v = deferredNotice else { return }
        deferredNotice = nil
        showNotice(v)
    }

    // MARK: Window

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if page == .working { onStop() }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        // an update search still running shouldn't open the window again for its answer
        if page == .notice { Updater.dismiss() }
        pendingAnswer?(nil)
        dialog?.discard()
        stopLooking()
        onClose()
    }
}

// MARK: - Drop target

/// Whole window accepts drops
final class Stage: NSView {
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
        guard acceptsMore() else { return [] }
        // no files: an image dragged straight from a browser
        if urls(sender).isEmpty, !Incoming.offers(sender.draggingPasteboard) { return [] }
        highlight.isOn = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        highlight.isOn = false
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
        guard acceptsMore() else { return false }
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
        Net.session.downloadTask(with: URLRequest(url: url, timeoutInterval: 30)) { tmp, response, _ in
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

/// Tells the empty page while droppable files are over the window (the logo grows a little, no frame around the window)
final class Highlight: NSView {
    var changed: (Bool) -> Void = { _ in }
    var isOn = false { didSet { if isOn != oldValue { changed(isOn) } } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - Pages

final class DropModel: ObservableObject {
    /// Files that can be converted are being dragged over the window
    @Published var targeted = false
}

/// Empty window, laid out like the pages that follow: where the file and its name will be, the logo and what to do;
/// "Open" where the other pages have their buttons.
private struct EmptyState: View {
    @ObservedObject var model: DropModel
    let choose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let on = model.targeted
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 12) {
                // a document icon of the same 48 pt is only about 31 × 42 pt with its transparent edge:
                // drawn smaller, the logo looks as big as the file that later takes its place
                Logo()
                    .frame(width: 38, height: 38)
                    .frame(width: 48, height: 48)
                    // files over the window: the logo grows a little, as a target does when something is dragged onto it
                    .scaleEffect(on ? 1.12 : 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Dateien hier ablegen", "Drop Files Here"))
                        .font(.system(size: NSFont.systemFontSize, weight: .bold))
                    Text(L("Oder irgendwo ins Fenster klicken", "Or click anywhere in the window"))
                        .font(.system(size: NSFont.smallSystemFontSize))
                        .foregroundStyle(.secondary)
                }
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(action: choose) { Text(L("Öffnen", "Open")).frame(minWidth: 68) }
                    .controlSize(.regular)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: AppWindow.width)
        // a click anywhere in the empty window chooses files, like the "Open" button
        .contentShape(Rectangle())
        .onTapGesture(perform: choose)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.25, bounce: 0.3), value: on)
    }
}

/// The app icon's motif (pixel columns and half circle), flat, in the icon's blues
private struct Logo: View {
    private static let cells = LinearGradient(colors: [Color(red: 0.70, green: 0.83, blue: 1), Color(red: 0.35, green: 0.61, blue: 0.96),
                                                       Color(red: 0.15, green: 0.27, blue: 0.77)], startPoint: .top, endPoint: .bottom)
    private static let half = LinearGradient(colors: [Color(red: 0.53, green: 0.74, blue: 0.97), Color(red: 0.25, green: 0.44, blue: 0.86)],
                                             startPoint: .top, endPoint: .bottom)
    var body: some View {
        ZStack {
            LogoShape(part: .cells).fill(Self.cells)
            LogoShape(part: .half).fill(Self.half)
        }
        .accessibilityHidden(true)
    }
}

private struct LogoShape: Shape {
    enum Part { case cells, half }
    let part: Part
    /// rows used by each of the three columns
    private static let columns = [1...4, 0...5, 0...5]

    func path(in rect: CGRect) -> Path {
        // artwork coordinates of Symbol.icon, cropped to the motif
        let box = CGRect(x: 130, y: 125, width: 780, height: 775)
        let k = min(rect.width / box.width, rect.height / box.height)
        var p = Path()
        switch part {
        case .cells:
            for (c, rows) in Self.columns.enumerated() {
                for r in rows {
                    let cell = CGRect(x: 139.6 + 126.65 * Double(c), y: 139.6 + 126.65 * Double(r), width: 111.5, height: 111.5)
                    p.addRoundedRect(in: cell, cornerSize: CGSize(width: 25.3, height: 25.3), style: .continuous)
                }
            }
        case .half:
            p.move(to: CGPoint(x: 519.6, y: 132))
            p.addArc(center: CGPoint(x: 519.6, y: 512), radius: 380, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
            p.closeSubpath()
        }
        let t = CGAffineTransform(translationX: rect.minX + (rect.width - box.width * k) / 2 - box.minX * k,
                                  y: rect.minY + (rect.height - box.height * k) / 2 - box.minY * k).scaledBy(x: k, y: k)
        return p.applying(t)
    }
}

/// Compact like Finder's copy window: file, bar with the stop button beside it, status below
final class ProgressPage: NSStackView {
    var onStop: () -> Void = {}
    private let header: FileHeader
    private let bar = NSProgressIndicator()
    private var stop: NSButton!
    private var stopping = false

    init(files: [URL], title: String) {
        header = FileHeader(files: files, title: title, subtitle: L("Wird vorbereitet …", "Preparing…"))
        super.init(frame: .zero)
        bar.style = .bar
        bar.setAccessibilityLabel(L("Fortschritt", "Progress"))
        bar.minValue = 0
        bar.maxValue = 1
        bar.isIndeterminate = true
        bar.startAnimation(nil)

        // the round x beside the bar, as Finder and Safari stop a running copy or download
        let x = KeyButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: L("Stoppen", "Stop")) ?? NSImage(),
                          target: self, action: #selector(stopPressed))
        x.isBordered = false
        x.imageScaling = .scaleProportionallyUpOrDown
        x.contentTintColor = .tertiaryLabelColor
        x.toolTip = L("Stoppen", "Stop")
        x.setAccessibilityLabel(L("Stoppen", "Stop"))
        x.keyEquivalent = "\u{1b}"
        x.widthAnchor.constraint(equalToConstant: 16).isActive = true
        x.heightAnchor.constraint(equalToConstant: 16).isActive = true
        stop = x
        let row = NSStackView(views: [bar, x])
        row.spacing = 8
        row.alignment = .centerY
        header.insertRow(row)
        header.plainTitle()

        setViews([header], in: .top)
        orientation = .vertical
        alignment = .leading
        edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 20, right: 20)
        widthAnchor.constraint(equalToConstant: AppWindow.width).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    private var last: (value: Double?, started: Date)?
    private var ticker: Timer?

    func update(_ value: Double?, started: Date) {
        last = (value, started)
        // like Finder: the bar moves on its own while preparing, and fills once there is real progress
        if let value, value > 0 {
            if bar.isIndeterminate { bar.stopAnimation(nil); bar.isIndeterminate = false }
            bar.doubleValue = value
        }
        if !stopping { header.subtitle = status(value, started) }
    }

    private var shownLeft: (seconds: Double, at: Date)?

    /// The time left counts down steadily: a new estimate only replaces it when it is lower or clearly higher,
    /// so "About 2 minutes" doesn't flip back and forth with every report
    private func status(_ value: Double?, _ started: Date) -> String {
        let elapsed = Date().timeIntervalSince(started)
        guard let p = value, p > 0.03, elapsed > 3 else { shownLeft = nil; return ProgressPanel.detail(progress: value, started: started) }
        let estimate = elapsed * (1 - p) / p
        var left = estimate
        if let s = shownLeft {
            let counted = max(0, s.seconds - Date().timeIntervalSince(s.at))
            if estimate > counted && estimate < counted * 1.3 + 5 { left = counted }
        }
        shownLeft = (left, Date())
        return ProgressPanel.detail(progress: p, started: started, left: left)
    }

    /// Once a second: the time left counts on between reports. Like Finder, the bar stays filled once real progress is known
    /// (switching back to the moving bar read as starting over)
    private func tick() {
        guard !stopping, let (value, started) = last, let value, value > 0, value < 1 else { return }
        header.subtitle = status(value, started)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        ticker?.invalidate()
        ticker = nil
        guard window != nil else { return }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    func done() {
        last = nil
        if bar.isIndeterminate { bar.stopAnimation(nil); bar.isIndeterminate = false }
        bar.doubleValue = 1
        header.subtitle = L("Fertig", "Done")
    }

    /// Stopping can take a moment (the tool finishes its current step): said right away, the button can't be pressed twice
    @objc private func stopPressed() {
        guard !stopping else { return }
        stopping = true
        stop.isEnabled = false
        header.subtitle = L("Wird gestoppt …", "Stopping…")
        onStop()
    }
}

/// Result: preview of the new file, "Done" with its size, "Show in Finder" and "Done"
final class DonePage: NSStackView {
    var onReveal: () -> Void = {}
    var onDone: () -> Void = {}

    /// `before`: size of the original files, shown as "4.1 MB → 1.2 MB" so it's clear what changed
    init(outputs: [URL], before: Int = 0, message: (title: String, text: String, warning: Bool)? = nil) {
        let bytes = outputs.reduce(0) { $0 + FileHeader.size(of: $1) }
        var size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        let old = ByteCountFormatter.string(fromByteCount: Int64(before), countStyle: .file)
        if before > 0, old != size { size = old + " → " + size }
        let header = FileHeader(files: outputs,
                                title: fileTitle(outputs),
                                subtitle: L("Fertig", "Done") + " – " + size)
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

        var views: [NSView] = [header]
        if let message {
            header.warning = message.warning
            views.append(MessageView(text: message.text))
            MessageView.announce(message.title, message.text)
        }
        setViews(views + [buttons], in: .top)
        orientation = .vertical
        alignment = .leading
        spacing = 20
        if message != nil { setCustomSpacing(10, after: header) }
        edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        widthAnchor.constraint(equalToConstant: AppWindow.width).isActive = true
        buttons.widthAnchor.constraint(equalTo: widthAnchor, constant: -40).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func revealPressed() { onReveal() }
    @objc private func donePressed() { onDone() }

    /// Escape and ⌘. close it like "Done"
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if NoticePage.isEscape(event) { onDone(); return true }
        return super.performKeyEquivalent(with: event)
    }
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

extension NSWindow {
    /// Centered on the screen with the mouse pointer, slightly above the middle like macOS dialogs.
    /// `step`: moved down and right, so a second window doesn't sit exactly on top of the first.
    func placeOnMouseScreen(step: CGFloat = 0) {
        let mouse = NSEvent.mouseLocation
        guard let v = (NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main)?.visibleFrame else { return }
        let f = frame
        setFrameOrigin(NSPoint(x: v.midX - f.width / 2 + step, y: v.minY + v.height * 0.62 - f.height / 2 - step))
    }
}

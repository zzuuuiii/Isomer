import Cocoa
import QuickLookThumbnailing

final class ProgressPanel: NSObject {
    private let panel: NSPanel
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let bar = NSProgressIndicator()
    private var shownAt: Date?
    private var shownFiles: [URL] = []
    var onCancel: () -> Void = {}
    /// true while something is running again (then don't hide)
    var stillNeeded: () -> Bool = { false }

    var isVisible: Bool { panel.isVisible }

    // Sizes and fonts as in Finder's ProgressStatusView (copy window)
    override init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 404, height: 60),
                        styleMask: [.titled, .closable, .miniaturizable, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.title = "Isomer"
        panel.titlebarAppearsTransparent = true
        panel.titlebarSeparatorStyle = .none
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        // like Finder's copy window: closing only hides it, the conversion goes on (the stop button ends it)
        panel.standardWindowButton(.zoomButton)?.isEnabled = false

        let view = NSView(frame: NSRect(x: 0, y: 0, width: 404, height: 60))
        icon.frame = NSRect(x: 18, y: 15, width: 32, height: 32)
        icon.imageScaling = .scaleProportionallyUpOrDown
        title.frame = NSRect(x: 60, y: 38, width: 313, height: 14)
        title.font = .systemFont(ofSize: 11)
        title.lineBreakMode = .byTruncatingMiddle
        bar.frame = NSRect(x: 62, y: 21, width: 309, height: 20)
        bar.style = .bar
        bar.setAccessibilityLabel(L("Fortschritt", "Progress"))
        bar.controlSize = .regular
        bar.minValue = 0
        bar.maxValue = 1
        detail.frame = NSRect(x: 60, y: 9, width: 313, height: 14)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        let stop = NSButton(frame: NSRect(x: 379, y: 24.5, width: 13, height: 13))
        stop.image = NSImage(named: NSImage.stopProgressFreestandingTemplateName)
        stop.imageScaling = .scaleProportionallyDown
        stop.isBordered = false
        stop.setButtonType(.momentaryChange)
        stop.target = self
        stop.action = #selector(stopPressed)
        stop.toolTip = L("Stoppen", "Stop")
        stop.setAccessibilityLabel(L("Stoppen", "Stop"))
        [icon, title, bar, stop, detail].forEach(view.addSubview)
        panel.contentView = view
    }

    @objc private func stopPressed() { onCancel() }

    /// Text and bar for the current job
    func update(files: [URL], title text: String, progress: Double?, started: Date) {
        if files != shownFiles {
            shownFiles = files
            icon.image = NSWorkspace.shared.icon(forFile: files[0].path)
            Thumbnail.load(files[0], size: 32) { [weak self] img in
                if self?.shownFiles == files { self?.icon.image = img }
            }
        }
        title.stringValue = text

        if let p = progress {
            if bar.isIndeterminate { bar.stopAnimation(nil); bar.isIndeterminate = false }
            bar.doubleValue = p
        } else if !bar.isIndeterminate {
            bar.isIndeterminate = true
        }
        if bar.isIndeterminate { bar.startAnimation(nil) }

        detail.stringValue = Self.detail(progress: progress, started: started)
    }

    /// "42 % · About 2 minutes" / "Please wait…"
    static func detail(progress: Double?, started: Date) -> String {
        let elapsed = Date().timeIntervalSince(started)
        guard let p = progress else { return L("Bitte warten …", "Please wait…") }
        return "\(Int(p * 100)) % · " + (p > 0.03 && elapsed > 3 ? remaining(elapsed * (1 - p) / p) : L("Verbleibende Zeit berechnen …", "Estimating time remaining…"))
    }

    static func remaining(_ s: Double) -> String {
        if s < 10 { return L("Gleich fertig", "Almost done") }   // no seconds count under 10 s, it jumps around
        if s < 60 { let n = Int((s / 5).rounded()) * 5; return L("Noch etwa \(n) Sekunden", "About \(n) seconds") }
        let m = Int((s / 60).rounded())
        return m == 1 ? L("Noch etwa 1 Minute", "About 1 minute") : L("Noch etwa \(m) Minuten", "About \(m) minutes")
    }

    func show() {
        guard !panel.isVisible else { return }
        if let v = (NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main)?.visibleFrame {
            let f = panel.frame
            panel.setFrameOrigin(NSPoint(x: v.midX - f.width / 2, y: v.minY + v.height * 0.7 - f.height / 2))
        }
        panel.orderFrontRegardless()
        shownAt = Date()
    }

    /// Hide, but keep visible for at least about a second (otherwise it looks like flicker)
    func hide(then: @escaping () -> Void = {}) {
        guard panel.isVisible, let shownAt else { then(); return }
        let wait = max(0, 0.8 - Date().timeIntervalSince(shownAt))
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [self] in
            if stillNeeded() { return }
            bar.stopAnimation(nil)
            panel.orderOut(nil)
            shownFiles = []
            then()
        }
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

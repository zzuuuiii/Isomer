import Cocoa
import CryptoKit

/// Installed by Lattice: Lattice installs the updates
let managedByLattice = Bundle.main.bundlePath.contains("/Lattice/Apps.noindex/")

enum Settings {
    private static let d = UserDefaults.standard
    private static func flag(_ key: String, _ fallback: Bool) -> Bool { d.object(forKey: key) as? Bool ?? fallback }

    static var keepInFront: Bool { get { flag("vordergrund", true) } set { d.set(newValue, forKey: "vordergrund") } }
    static var rememberChoice: Bool { get { flag("merken", true) } set { d.set(newValue, forKey: "merken") } }
    static var askWhere: Bool { get { flag("speicherortFragen", false) } set { d.set(newValue, forKey: "speicherortFragen") } }
    static var revealAfter: Bool { get { flag("imFinderZeigen", false) } set { d.set(newValue, forKey: "imFinderZeigen") } }
    static var trashOriginals: Bool { get { flag("originalPapierkorb", false) } set { d.set(newValue, forKey: "originalPapierkorb") } }
    static var checkUpdates: Bool { get { flag("updatesPruefen", true) } set { d.set(newValue, forKey: "updatesPruefen") } }

    static var windowLevel: NSWindow.Level { keepInFront ? .floating : .normal }

    /// The usual window gray, but fixed: macOS tints the system color with the wallpaper,
    /// so the window changed color slightly while being moved.
    static let windowBackground = NSColor(name: nil) { appearance in
        var c = NSColor.windowBackgroundColor
        appearance.performAsCurrentDrawingAppearance {
            c = NSColor.windowBackgroundColor.usingColorSpace(.sRGB) ?? .windowBackgroundColor
        }
        return c
    }
}

// MARK: - Activation

/// Brings a window to the front as the key window of the active app.
/// macOS can turn an activation down (for example right after a drop or a Services call while Finder is still active):
/// then it is asked again a moment later, so the keyboard doesn't stay with the other app.
enum Activation {
    static func bring(_ window: NSWindow) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        attempt(window)
        for delay in [0.15, 0.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard window.isVisible, !window.isMiniaturized, !(NSApp.isActive && window.isKeyWindow) else { return }
                // another window of Isomer is in use (an alert, a sheet): leave it alone
                if NSApp.isActive, NSApp.keyWindow != nil { return }
                attempt(window)
            }
        }
    }

    private static func attempt(_ window: NSWindow) {
        window.orderFrontRegardless()
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Updates

/// Asks GitHub once a day for the latest release. A newer version is downloaded and checked in the background
/// and put in place of the app when Isomer quits: no browser, no disk image to open, nothing moved to the Trash
/// (app cleaners watch the Trash and would offer to remove Isomer's settings).
/// Where Isomer can't replace itself (read-only folder, other user's install) the update is offered instead.
enum Updater {
    static let latest = URL(string: "https://api.github.com/repos/zzuuuiii/Isomer/releases/latest")!
    /// all recent releases, betas included: a beta gets the next beta or the final version, everyone else only final ones
    static let all = URL(string: "https://api.github.com/repos/zzuuuiii/Isomer/releases?per_page=20")!
    static var isBeta: Bool { current.contains("-") }
    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
    private static var running = false
    /// a manual check asked while an automatic one was already running still gets an answer
    private static var answer = false
    /// found while a window was open or something was converting: offered once Isomer is idle (only where it can't install itself)
    private static var waiting: (version: String, url: URL?)?
    /// set by the app: nothing open or running that an alert would get in the way of
    static var idle: () -> Bool = { true }
    /// called when a download has finished or failed, so the app can quit if nothing else is open
    static var settled: () -> Void = {}
    /// a version is downloading: the app shouldn't quit yet
    static var busy: Bool { running }
    private static let lastCheck = "letzteUpdatePruefung"
    private static let skipped = "uebersprungeneVersion"

    /// .noindex: macOS must not register the waiting copy, or "Convert" would show up twice in the right-click menu
    static var stage: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("com.zzuuuiii.isomer/Update.noindex", isDirectory: true)
    }
    private static var staged: URL { stage.appendingPathComponent("Isomer.app") }
    /// version of the app that waits for the next quit, nil if none
    static var ready: String? {
        guard let info = NSDictionary(contentsOf: staged.appendingPathComponent("Contents/Info.plist")),
              let v = info["CFBundleShortVersionString"] as? String, newer(v, than: current) else { return nil }
        return v
    }

    /// Isomer can put the new version where it is: not on a disk image, not translocated, folder writable
    static var canReplaceItself: Bool {
        let app = Bundle.main.bundleURL
        let path = app.path
        if path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/") { return false }
        return FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path)
            && FileManager.default.isWritableFile(atPath: app.appendingPathComponent("Contents").path)
    }

    /// Automatic: at most once a day, quiet unless Isomer can't install the update itself
    static func checkIfDue() {
        guard Settings.checkUpdates else { return }
        let last = UserDefaults.standard.double(forKey: lastCheck)
        guard Date().timeIntervalSince1970 - last > 86_400 else { return }
        check(manual: false)
    }

    static func check(manual: Bool) {
        if manual { answer = true }
        guard !running else { return }
        running = true
        var req = URLRequest(url: isBeta ? all : latest, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: req) { data, response, _ in
            let parsed = data.flatMap { try? JSONSerialization.jsonObject(with: $0) }
            let json = (parsed as? [String: Any]) ?? ((parsed as? [[String: Any]]) ?? [])
                .filter { $0["draft"] as? Bool != true }
                .max { newer(tagVersion($1), than: tagVersion($0)) }
            let ok = (response as? HTTPURLResponse)?.statusCode == 200
            let version = (json?["tag_name"] as? String).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "vV")) }
            let assets = json?["assets"] as? [[String: Any]] ?? []
            let asset = assets.first { ($0["name"] as? String) == "Isomer.dmg" }
            // only from GitHub itself
            let dmg = (asset?["browser_download_url"] as? String).flatMap(URL.init(string:)).flatMap { $0.scheme == "https" && $0.host == "github.com" ? $0 : nil }
            let digest = (asset?["digest"] as? String).flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)).lowercased() : nil }
            let page = (json?["html_url"] as? String).flatMap(URL.init(string:))
            DispatchQueue.main.async {
                let manual = answer
                // also when offline or GitHub refuses: next try tomorrow, not on every window open
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastCheck)
                guard ok, let version else {
                    finish()
                    if manual { tell(L("Keine Verbindung zu GitHub", "Couldn’t reach GitHub"), L("Versuch es später noch einmal.", "Try again later.")) }
                    return
                }
                guard newer(version, than: current) else {
                    finish()
                    if manual { tell(L("Isomer ist aktuell", "Isomer is up to date"), L("Version \(current) ist die neueste.", "Version \(current) is the latest.")) }
                    return
                }
                if ready == version {
                    finish()
                    if manual { offerRestart(version) }
                    return
                }
                guard canReplaceItself, let dmg else {
                    finish()
                    // a version skipped once is only offered again when asked for
                    if !manual, UserDefaults.standard.string(forKey: skipped) == version { return }
                    if manual || idle() { offer(version, page, manual: manual) } else { waiting = (version, page) }
                    return
                }
                download(dmg, version: version, digest: digest) { error in
                    // also after a failed download, so it isn't fetched again on every window open (next try tomorrow)
                    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastCheck)
                    // "Check for Updates" may have been clicked while this download ran quietly
                    let asked = manual || answer
                    finish()
                    guard asked else { return }
                    if let error { tell(L("Update nicht geladen", "Couldn’t download the update"), error) } else { offerRestart(version) }
                }
            }
        }.resume()
    }

    private static func finish() {
        running = false
        answer = false
        settled()
    }

    /// Downloads the disk image, checks it, and copies the app out of it into `stage`. `done` gets an error text or nil, on the main thread.
    private static func download(_ url: URL, version: String, digest: String?, done: @escaping (String?) -> Void) {
        URLSession.shared.downloadTask(with: URLRequest(url: url, timeoutInterval: 60)) { file, response, _ in
            var error: String? = L("Der Download ist abgebrochen.", "The download stopped.")
            if let file, (response as? HTTPURLResponse)?.statusCode == 200 {
                error = unpack(file, version: version, digest: digest)
            }
            DispatchQueue.main.async { done(error) }
        }.resume()
    }

    /// Runs off the main thread. nil when the new app waits in `stage`.
    private static func unpack(_ dmg: URL, version: String, digest: String?) -> String? {
        let fm = FileManager.default
        let damaged = L("Die geladene Datei ist beschädigt.", "The downloaded file is damaged.")
        // without a checksum from GitHub there is no telling whether the file is complete
        guard let digest, sha256(dmg) == digest else { return damaged }
        let mount = fm.temporaryDirectory.appendingPathComponent("Isomer-Update-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: mount, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: mount) }
        // -nobrowse: no Finder window and no icon on the desktop
        guard tool("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-noautoopen", "-noverify", "-mountpoint", mount.path]) else { return damaged }
        defer { _ = tool("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) }
        let app = mount.appendingPathComponent("Isomer.app")
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
              info["CFBundleShortVersionString"] as? String == version else { return damaged }
        try? fm.removeItem(at: stage)
        try? fm.createDirectory(at: stage, withIntermediateDirectories: true)
        // copied and checked under another name first: quitting halfway must not install a half-copied app
        let part = stage.appendingPathComponent("Isomer-part.app")
        guard tool("/usr/bin/ditto", [app.path, part.path]),
              tool("/usr/bin/codesign", ["--verify", "--deep", "--strict", part.path]),
              (try? fm.moveItem(at: part, to: staged)) != nil else {
            try? fm.removeItem(at: stage)
            return damaged
        }
        return nil
    }

    private static func sha256(_ url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var hash = SHA256()
        while let d = try? h.read(upToCount: 1 << 20), !d.isEmpty { hash.update(data: d) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    @discardableResult
    private static func tool(_ path: String, _ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    /// Called when Isomer quits: the waiting version takes the place of this one. `relaunch`: open it right after.
    static func installIfReady(relaunch: Bool = false) {
        guard ready != nil, canReplaceItself else { return }
        let fm = FileManager.default
        let app = Bundle.main.bundleURL
        // swapped in one step and the old version removed directly, not through the Trash
        guard (try? fm.replaceItemAt(app, withItemAt: staged, backupItemName: nil, options: [])) != nil else { return }
        try? fm.removeItem(at: stage)
        let ls = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        tool(ls, ["-f", app.path])
        if relaunch {
            // waits until this process is gone, then opens the new version
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"", app.path]
            try? p.run()
        }
    }

    /// Offers an update found while Isomer was busy
    static func offerWaiting() {
        guard let w = waiting, idle() else { return }
        waiting = nil
        offer(w.version, w.url, manual: false)
    }

    private static func tagVersion(_ release: [String: Any]) -> String {
        (release["tag_name"] as? String ?? "0").trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
    }

    /// "1.10" > "1.9", "1.9" > "1.9-beta.3", "1.9-beta.3" > "1.9-beta.2"
    static func newer(_ a: String, than b: String) -> Bool {
        func parts(_ v: String) -> (release: [Int], beta: Int?) {
            let halves = v.split(separator: "-", maxSplits: 1)
            let release = halves.first.map { $0.split(separator: ".").map { Int($0) ?? 0 } } ?? [0]
            let beta = halves.count > 1 ? Int(halves[1].split(separator: ".").last ?? "") ?? 0 : nil
            return (release, beta)
        }
        let (x, xb) = parts(a), (y, yb) = parts(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        switch (xb, yb) {
        case (nil, nil): return false
        case (nil, _): return true          // the final version after its betas
        case (_, nil): return false
        case let (p?, q?): return p > q
        }
    }

    static var relaunchAfterQuit = false

    private static func tell(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert.leftAligned()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }

    /// Asked for by hand: the new version is ready, restart now or let it start next time
    private static func offerRestart(_ version: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert.leftAligned()
        a.messageText = L("Isomer \(version) ist bereit", "Isomer \(version) is ready")
        a.informativeText = L("Die neue Version ersetzt diese beim Beenden.", "The new version replaces this one when Isomer quits.")
        a.addButton(withTitle: L("Jetzt neu starten", "Restart Now"))
        a.addButton(withTitle: L("Später", "Later"))
        if a.runModal() == .alertFirstButtonReturn {
            relaunchAfterQuit = true
            NSApp.terminate(nil)
        }
    }

    /// Only where Isomer can't replace itself: the release page in the browser
    private static func offer(_ version: String, _ url: URL?, manual: Bool) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert.leftAligned()
        a.messageText = L("Isomer \(version) ist da", "Isomer \(version) is available")
        a.informativeText = L("Du hast Version \(current). Isomer kann sich hier nicht selbst ersetzen, weil es nicht im Ordner „Programme“ liegt oder dir der Ordner nicht gehört.",
                              "You have version \(current). Isomer can’t replace itself here because it isn’t in Applications or the folder isn’t yours.")
        a.addButton(withTitle: L("Auf GitHub laden", "Download on GitHub"))
        a.addButton(withTitle: L("Später", "Later"))
        if !manual { a.addButton(withTitle: L("Diese Version überspringen", "Skip This Version")) }
        switch a.runModal() {
        case .alertFirstButtonReturn: if let url { NSWorkspace.shared.open(url) }
        case .alertThirdButtonReturn: UserDefaults.standard.set(version, forKey: skipped)
        default: break
        }
    }
}

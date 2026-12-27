import Cocoa
import PDFKit
import UniformTypeIdentifiers
import UserNotifications

// Test without Finder: <App>/Contents/MacOS/Isomer --run <action> <files…>  (page selection via UMW_PAGES="1-3")

struct Job {
    let action: String
    let files: [URL]
    /// started from the app window: progress and result appear there
    var inWindow = false
    /// chosen folder ("Ask where to save"), nil = next to the original
    var outputDir: URL? = nil
    /// Where the right-click window was: progress and messages appear in the same place
    var frame: NSRect? = nil
    /// Protecting PDFs: the password, when it was asked before the job started
    var password: String? = nil
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    let converter = Converter()
    var queue: [Job] = []
    var busy = false
    var cli = false
    var current: Job?
    var quitTimer: Timer?
    var lastProgress: Double?
    var gotJob = false
    var appWindow: AppWindow?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // set early: AppKit hands the file arguments of --run to application(_:open:) as well
        cli = CommandLine.arguments.contains("--run")
        NSApp.servicesProvider = self
        // also for the right-click window: copy and paste in the page field need the Edit menu
        NSApp.mainMenu = menu()
    }

    /// Quit by signal (Terminal, logout of a stuck app): stop the helper program and remove unfinished files like a normal quit
    private var signals: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Self.canNotify { UNUserNotificationCenter.current().delegate = self }
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let s = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            s.setEventHandler { [weak self] in self?.converter.shutdown(); IntentRunner.shutdown(); exit(1) }
            s.resume()
            signals.append(s)
        }
        Shortcut.install()
        converter.progress = { [weak self] p in DispatchQueue.main.async { self?.show(progress: p) } }
        converter.askPages = { [weak self] file, count in self?.askPages(file, count) }
        converter.askPassword = { [weak self] file, new in self?.askPassword(file, new: new) }
        // ⌘U opens the window from Finder and closes it again
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  e.charactersIgnoringModifiers?.lowercased() == "u" else { return e }
            if let d = self.dialogs.first(where: \.isKey) { d.cancel(); return nil }
            if self.appWindow?.cancelOptions() == true { return nil }
            return e
        }
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--run"), args.count > i + 2 {
            cli = true
            enqueue(Job(action: args[i + 1], files: args[(i + 2)...].map { URL(fileURLWithPath: $0).absoluteURL }))
            return
        }
        Net.removeOldFiles()
        Updater.present = { [weak self] n in self?.presentUpdate(n) }
        Updater.idle = { [unowned self] in
            dialogs.isEmpty && pending == 0 && !busy && queue.isEmpty && IntentRunner.active == 0 && ![.options, .working].contains(appWindow?.page)
        }
        Updater.working = { [unowned self] in busy || !queue.isEmpty || IntentRunner.active > 0 }
        // also when only used through right-click: downloads quietly, Isomer stays until it's done
        Updater.settled = { [weak self] in
            guard let self, self.gotJob || self.appWindow == nil else { return }
            if self.dialogs.isEmpty, self.pending == 0, !self.busy, self.queue.isEmpty, self.appWindow == nil, IntentRunner.active == 0 { self.finish() }
        }
        Updater.checkIfDue()
        // Double-click: window right away. Launched for the service or for files: they arrive in a moment;
        // if nothing comes, the window appears anyway.
        let plainLaunch = notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? false
        if plainLaunch && !gotJob {
            openWindow()
        } else {
            // Shortcuts and Spotlight also launch the app this way: their actions run without a window
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [self] in
                if !gotJob && !IntentRunner.used && appWindow == nil { openWindow() }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        converter.shutdown()
        IntentRunner.shutdown()
        // a waiting update only if updates are switched on, or the user just chose "Restart Now"
        if !cli, Settings.checkUpdates || Updater.relaunchAfterQuit { Updater.installIfReady(relaunch: Updater.relaunchAfterQuit) }
        try? FileManager.default.removeItem(at: Incoming.folder)
    }

    // MARK: Ways in

    @objc func convertFiles(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = (pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        gotJob = true
        quitTimer?.invalidate()
        // Reply first, then show the menu, so Finder doesn't wait
        DispatchQueue.main.async { [self] in pick(urls) }
    }

    /// Files dropped on the Dock or app icon, or "Open With" → Isomer
    func application(_ application: NSApplication, open urls: [URL]) {
        if cli { return }
        gotJob = true
        quitTimer?.invalidate()
        // the window is busy converting: these files get their own small window, as after a right-click
        if appWindow?.page == .working { pick(urls); return }
        openWindow()
        appWindow?.open(urls)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // the job's window is in the Dock: that one comes back, not a second window
        if progressPanel.isMinimized { progressPanel.restore(); return false }
        if !cli { openWindow() }
        return true
    }

    // MARK: Right-click windows

    /// Open windows; each right-click gets its own, open ones stay
    var dialogs: [ConvertDialog] = []

    /// The app the files came from (Finder, mostly): it gets the focus back when Isomer's window closes
    private var cameFrom: NSRunningApplication?

    /// Back to where the files came from, unless another Isomer window is still in use
    func giveBackFocus() {
        guard !cli, dialogs.isEmpty, appWindow?.window.isVisible != true, NSApp.isActive else { return }
        // the job's window is in use (its progress, a question, a message): it keeps the focus
        if progressPanel.isVisible && progressPanel.window.isKeyWindow { return }
        let target = cameFrom.flatMap { $0.isTerminated ? nil : $0 }
            ?? NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.apple.finder" }
        guard let target else { return }
        NSApp.yieldActivation(to: target)
        target.activate()
    }

    func pick(_ urls: [URL]) {
        if let front = NSWorkspace.shared.frontmostApplication, front != .current { cameFrom = front }
        // the same files again from Finder: their window comes back instead of a second one
        // (⌘U inside Isomer closes it, see the key monitor)
        let chosen = Set(urls.map(\.standardizedFileURL))
        if loading.contains(chosen) { return }   // its window is about to appear
        if let open = dialogs.first(where: { !$0.isClosing && Set($0.files.map(\.standardizedFileURL)) == chosen }) {
            if open.isKey && NSApp.isActive { open.cancel() } else { open.bringToFront() }
            return
        }
        // the app window is open and free: the files go there instead of into a window of their own
        if let w = appWindow, w.window.isVisible, !w.window.isMiniaturized, w.page != .working {
            w.open(urls)
            return
        }
        // preview loaded first, so the header is complete when the window appears and doesn't change right after
        let sorted = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        pending += 1
        loading.append(chosen)
        Thumbnail.prefetch(urls.count > 1 ? Array(sorted.prefix(3)) : urls, size: urls.count > 1 ? 34 : 44) { [weak self] in
            // videos are looked into first (sound only or not), in the background: the window depends on it
            Kinds.lookAhead(urls) {
                guard let self else { return }
                self.pending -= 1
                if let i = self.loading.firstIndex(of: chosen) { self.loading.remove(at: i) }
                self.openDialog(urls)
            }
        }
    }

    /// Right-click windows still loading their preview
    private var pending = 0
    /// Their files, so ⌘U pressed twice quickly doesn't open the same window twice
    private var loading: [Set<URL>] = []

    private func openDialog(_ urls: [URL]) {
        weak var made: ConvertDialog?   // weak: the dialog holds this closure
        guard let d = ConvertDialog(files: urls, done: { [weak self] action in
            guard let self else { return }
            let outputDir = made?.outputDir
            let frame = made?.frame
            // nothing else running: this window stays and becomes the job's progress, without a second window appearing
            var kept = false
            if action != nil, !self.cli, !self.busy, self.queue.isEmpty, !self.progressPanel.showsMessage, !self.progressPanel.asks,
               let (window, page) = made?.handOver() {
                self.progressPanel.adopt(window, page: page)
                kept = true
            }
            self.dialogs.removeAll { $0 === made }
            // The window stays as the job's window: it keeps the focus until it fades out (then Finder gets it back, see onGone).
            // Otherwise (Cancel, Escape, ⌘U, or queued behind a running job) back to Finder right away.
            // Not when the job is about to ask for a password: macOS wouldn't let Isomer take the keyboard back,
            // the question would open behind Finder and hold up every job after it.
            if kept {} else if let action, Self.willAsk(action, urls) {} else { self.giveBackFocus() }
            guard let action else {
                if self.dialogs.isEmpty && self.pending == 0 && !self.busy && self.queue.isEmpty { self.finish() }
                return
            }
            self.enqueue(Job(action: action, files: urls, outputDir: outputDir, frame: frame, password: made?.newPassword))
        }) else {
            // nothing usable came (e.g. an empty selection): don't stay open invisibly
            if dialogs.isEmpty && pending == 0 && !busy && queue.isEmpty && appWindow == nil { finish() }
            return
        }
        made = d
        d.show(offset: dialogs.count)
        dialogs.append(d)
    }

    // MARK: App window

    func openWindow() {
        if appWindow == nil {
            let w = AppWindow()
            w.onConvert = { [weak self] job in self?.enqueue(job) }
            w.onStop = { [weak self] in self?.stopWindowJob() }
            w.onClose = { [weak self] in
                guard let self else { return }
                self.appWindow = nil
                guard self.dialogs.isEmpty && !self.busy && self.queue.isEmpty else { return }
                // a Shortcuts action or an update download still running: quit once it's done
                if self.pending == 0 && IntentRunner.active == 0 && !Updater.busy { NSApp.terminate(nil) } else { self.finish() }
            }
            appWindow = w
        }
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        appWindow?.show()
        Updater.checkIfDue()
    }

    @objc func openDocument(_ sender: Any?) {
        openWindow()
        appWindow?.choose()
    }

    private func stopWindowJob() {
        if current?.inWindow == true { converter.cancel(); return }
        if let waiting = queue.first(where: { $0.inWindow }) {
            queue.removeAll { $0.inWindow }
            appWindow?.finished(waiting, outputs: [], message: nil, isError: false, cancelled: true)
        }
    }

    private func menu() -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem?]) -> NSMenu {
            let m = NSMenu(title: title)
            items.compactMap { $0 }.forEach(m.addItem)
            let holder = NSMenuItem()
            holder.submenu = m
            main.addItem(holder)
            return m
        }
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            return i
        }
        func mine(_ title: String, _ action: Selector, tag: Int = 0) -> NSMenuItem {
            let i = item(title, action)
            i.target = self
            i.tag = tag
            return i
        }
        let services = item(L("Dienste", "Services"), nil)
        services.submenu = NSMenu()
        NSApp.servicesMenu = services.submenu
        _ = submenu("Isomer", [
            // version and update search on one page of the app window, instead of an About window of its own
            mine(L("Über Isomer", "About Isomer"), #selector(showAbout(_:))),
            .separator(),
            mine(L("Fenster im Vordergrund halten", "Keep Window in Front"), #selector(toggleSetting(_:)), tag: 1),
            mine(L("Letzte Auswahl merken", "Remember Last Choice"), #selector(toggleSetting(_:)), tag: 2),
            mine(L("Speicherort jedes Mal fragen", "Ask Where to Save"), #selector(toggleSetting(_:)), tag: 3),
            mine(L("Originale in den Papierkorb legen", "Move Originals to Trash"), #selector(toggleSetting(_:)), tag: 6),
            mine(L("Updates automatisch installieren", "Install Updates Automatically"), #selector(toggleSetting(_:)), tag: 5),
            mine(L("Kurzbefehl im Finder ändern", "Change Finder Shortcut"), #selector(openShortcutSettings(_:))),
            .separator(), services, .separator(),
            item(L("Isomer ausblenden", "Hide Isomer"), #selector(NSApplication.hide(_:)), "h"),
            item(L("Andere ausblenden", "Hide Others"), #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item(L("Alle einblenden", "Show All"), #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item(L("Isomer beenden", "Quit Isomer"), #selector(NSApplication.terminate(_:)), "q"),
        ])
        let open = item(L("Öffnen …", "Open…"), #selector(openDocument(_:)), "o")
        open.target = self
        _ = submenu(L("Ablage", "File"), [open, .separator(), item(L("Schließen", "Close"), #selector(NSWindow.performClose(_:)), "w")])
        _ = submenu(L("Bearbeiten", "Edit"), [
            item(L("Widerrufen", "Undo"), Selector(("undo:")), "z"),
            item(L("Wiederholen", "Redo"), Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item(L("Ausschneiden", "Cut"), #selector(NSText.cut(_:)), "x"),
            item(L("Kopieren", "Copy"), #selector(NSText.copy(_:)), "c"),
            item(L("Einsetzen", "Paste"), #selector(NSText.paste(_:)), "v"),
            item(L("Alles auswählen", "Select All"), #selector(NSText.selectAll(_:)), "a"),
        ])
        let window = submenu(L("Fenster", "Window"), [
            item(L("Im Dock ablegen", "Minimize"), #selector(NSWindow.performMiniaturize(_:)), "m"),
            item(L("Zoomen", "Zoom"), #selector(NSWindow.performZoom(_:))),
            .separator(),
            item(L("Alle nach vorne bringen", "Bring All to Front"), #selector(NSApplication.arrangeInFront(_:))),
        ])
        NSApp.windowsMenu = window
        return main
    }

    // MARK: Settings

    /// "About Isomer": the version in the app window, and right away whether there is a newer one
    @objc func showAbout(_ sender: Any?) {
        Updater.check(manual: true)
    }

    /// Update pages in the app window instead of alerts
    private var noticeSerial = 0
    func presentUpdate(_ notice: Updater.Notice) {
        noticeSerial += 1
        let serial = noticeSerial
        let v = Updater.current
        let back: () -> Void = { [weak self] in self?.appWindow?.closeNotice() }
        let yours = L("Du hast Version \(v)", "You have version \(v)")
        // the same page as "About Isomer": name and version on top, below it what the search found
        let name = "Isomer \(v)"
        let page: NoticePage
        switch notice {
        case .checking:
            page = NoticePage(title: name, subtitle: L("Nach Updates suchen …", "Checking for updates…"), busy: true,
                              choices: [.init(title: L("Abbrechen", "Cancel"), isDefault: true, isCancel: true) { Updater.dismiss(); back() }])
        case .downloading(let new):
            page = NoticePage(title: name, subtitle: L("Version \(new) wird geladen …", "Downloading version \(new)…"), busy: true,
                              choices: [.init(title: L("Abbrechen", "Cancel"), isDefault: true, isCancel: true) { Updater.stopDownload(); back() }])
        case .upToDate:
            page = NoticePage(title: name, subtitle: L("Das ist die neueste Version.", "This is the latest version."),
                              choices: [.init(title: "OK", isDefault: true, action: back)])
        case .failed(let title, let text):
            page = NoticePage(title: name, subtitle: title + ". " + text, warning: true,
                              choices: [.init(title: L("Erneut versuchen", "Try Again")) { Updater.check(manual: true) },
                                        .init(title: "OK", isDefault: true, action: back)])
        case .ready(let new):
            page = NoticePage(title: L("Isomer \(new) ist bereit", "Isomer \(new) Is Ready"),
                              subtitle: L("Du hast \(v). Die neue Version startet beim nächsten Öffnen.", "You have \(v). The new version starts next time."),
                              choices: [.init(title: L("Später", "Later"), isCancel: true) { Updater.dismiss(); back() },
                                        .init(title: L("Jetzt neu starten", "Restart Now"), isDefault: true) { Updater.restartNow() }])
        case .restarting:
            page = NoticePage(title: name, subtitle: L("Isomer startet neu, sobald die laufende Umwandlung fertig ist …", "Isomer restarts as soon as the current conversion is done…"), busy: true,
                              choices: [.init(title: L("Abbrechen", "Cancel"), isDefault: true, isCancel: true) { Updater.dismiss(); back() }])
        case .manual(let new, let url, let skippable):
            var choices: [NoticePage.Choice] = []
            if skippable { choices.append(.init(title: L("Überspringen", "Skip"), onLeft: true) { Updater.skip(new); back() }) }
            choices.append(.init(title: L("Später", "Later"), isCancel: true, action: back))
            choices.append(.init(title: L("Auf GitHub laden", "Download on GitHub"), isDefault: true) {
                if let url { NSWorkspace.shared.open(url) }
                back()
            })
            page = NoticePage(title: L("Isomer \(new) ist da", "Isomer \(new) Is Available"), subtitle: yours,
                              text: L("Isomer kann sich hier nicht selbst aktualisieren, weil es nicht im Ordner „Programme“ liegt oder dir der Ordner nicht gehört. Lade die neue Version und ersetze diese damit.",
                                      "Isomer can’t update itself here because it isn’t in Applications or the folder isn’t yours. Download the new version and replace this one with it."),
                              choices: choices)
        }
        openWindow()
        if case .checking = notice {
            // a quick answer replaces the search right away, without the search page flashing up first
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, self.noticeSerial == serial else { return }
                self.appWindow?.showNotice(page)
            }
            return
        }
        appWindow?.showNotice(page)
    }

    /// The ⌘U shortcut belongs to the Services, which macOS lets you change only in System Settings → Keyboard → Keyboard Shortcuts
    @objc func openShortcutSettings(_ sender: Any?) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") { NSWorkspace.shared.open(url) }
    }

    @objc func toggleSetting(_ sender: NSMenuItem) {
        switch sender.tag {
        case 1:
            Settings.keepInFront.toggle()
            appWindow?.window.level = Settings.windowLevel
            dialogs.forEach { $0.applyLevel() }
            progressPanel.applyLevel()
        case 2: Settings.rememberChoice.toggle()
        case 3: Settings.askWhere.toggle()
        case 5: Settings.checkUpdates.toggle()
        case 6: Settings.trashOriginals.toggle()
        default: break
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let on: Bool? = switch item.tag {
        case 1: Settings.keepInFront
        case 2: Settings.rememberChoice
        case 3: Settings.askWhere
        case 5: Settings.checkUpdates
        case 6: Settings.trashOriginals
        default: nil
        }
        if let on, item.action == #selector(toggleSetting(_:)) { item.state = on ? .on : .off }
        // the window is converting: it can't take other files now
        if item.action == #selector(openDocument(_:)) { return appWindow?.page != .working }
        return true
    }

    // MARK: Jobs

    /// Password or pages will be asked while the job runs
    static func willAsk(_ action: String, _ files: [URL]) -> Bool {
        if ["pdf.unlock", "pdf.pick"].contains(action) { return true }   // pdf.lock: asked in the options window before
        guard action.hasPrefix("pdf.") || action.hasPrefix("mix.") || action == "any.merge" else { return false }
        return Kinds.expand(files, limit: 200).prefix(50).contains { Kinds.kind($0) == .pdf && PDFDocument(url: $0)?.isLocked == true }
    }

    /// The question waiting for an answer after a right-click; jobs after it wait too
    private var waitingQuestion: PasswordWindow?

    func enqueue(_ job: Job) {
        // a question is still open: it comes to the front, since everything after it waits for it
        if let q = waitingQuestion { q.bringToFront() }
        if progressPanel.asks { progressPanel.bringToFront() }
        gotJob = true
        quitTimer?.invalidate()
        queue.append(job)
        if job.inWindow { appWindow?.started(job, title: windowTitle(job)) }
        next()
    }

    func next() {
        guard !busy else { return }
        guard !queue.isEmpty else { return finish() }
        let job = queue.removeFirst()
        busy = true
        current = job
        lastProgress = nil
        started = Date()
        let token = UUID()
        jobToken = token
        if !job.inWindow {
            // Short jobs shouldn't flash: progress only after a moment. In the options window that started the job
            // as quickly as in the app window; a window of its own only after 1.5 seconds.
            let ownWindow = progressPanel.adoptedAt != nil
            if progressPanel.isVisible && !ownWindow { show(progress: nil) }
            DispatchQueue.main.asyncAfter(deadline: .now() + (ownWindow ? 0.35 : 1.5)) { [self] in
                // not next to an open password window: nothing moves while it waits
                if busy, jobToken == token, !cli, waitingQuestion == nil {
                    progressPanel.show(at: job.frame)
                    show(progress: lastProgress)
                }
            }
        } else if progressPanel.isVisible {
            progressPanel.hide()
        }
        converter.watchOriginals = Settings.trashOriginals && !cli
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            var message: (String, Bool)?   // text, is error
            do {
                try converter.perform(job.action, job.files, to: job.outputDir)
            } catch let n as Note {
                message = (n.text, false)
            } catch {
                if !converter.cancelled { message = (error.localizedDescription, true) }
            }
            let outputs = converter.outputs
            let cancelled = converter.cancelled
            // only when everything worked; not for "Choose pages", which leaves pages out
            let untouched = cancelled || message != nil || job.action.hasPrefix("pdf.pick") ? [] : converter.untouched()
            DispatchQueue.main.async { [self] in
                announce(job, outputs: outputs, message: message, cancelled: cancelled, took: Date().timeIntervalSince(started))
                busy = false
                current = nil
                if Settings.trashOriginals, !cli {
                    // a job still waiting needs its files
                    let wanted = queue.flatMap(\.files).map(\.standardizedFileURL.path)
                    let done = untouched.filter { url in
                        let path = url.standardizedFileURL.path
                        return !wanted.contains { $0 == path || $0.hasPrefix(path + "/") || path.hasPrefix($0 + "/") }
                    }
                    if !done.isEmpty { NSWorkspace.shared.recycle(done) }
                }
                // Finder shows the new files right away instead of a moment later
                Set(outputs.map { $0.deletingLastPathComponent().path }).forEach { NSWorkspace.shared.noteFileSystemChanged($0) }
                if !job.inWindow, !cancelled, message == nil, !outputs.isEmpty { progressPanel.markDone() }
                if job.inWindow, let w = appWindow {
                    w.finished(job, outputs: outputs, message: message?.0, isError: message?.1 ?? false, cancelled: cancelled)
                } else if let (text, isError) = message {
                    let someDone = outputs.contains { FileManager.default.fileExists(atPath: $0.path) }
                    report(text, title: Converter.outcomeTitle(job.action, isError: isError, someDone: someDone), isError: isError, files: job.files, frame: job.frame)
                }
                next()
            }
        }
    }

    /// A Shortcuts or Spotlight action is done: quit like after a right-click, unless something else is open
    func intentFinished() {
        gotJob = true
        if IntentRunner.active == 0, dialogs.isEmpty, pending == 0, !busy, queue.isEmpty, appWindow == nil || Updater.restartWaits { finish() }
    }

    func finish() {
        progressPanel.hide { [self] in
            if cli { exit(cliFailed ? 1 : 0) }
            // "Restart Now" waited for the conversion
            if Updater.restartWaits, dialogs.isEmpty, pending == 0 {
                // a moment for what is still on its way: the answer to Shortcuts, the notification, originals to the Trash.
                // If something new has started by then, its end leads here again.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in
                    if Updater.restartWaits, dialogs.isEmpty, pending == 0, !busy, queue.isEmpty, IntentRunner.active == 0 { Updater.restartNow() }
                }
                return
            }
            Updater.offerWaiting()
            quitTimer?.invalidate()
            quitTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
                // only quit when no window is open and nothing is running
                guard let self, self.dialogs.isEmpty, self.pending == 0, !self.busy, self.queue.isEmpty, self.appWindow == nil,
                      IntentRunner.active == 0, !Updater.busy else { return }
                NSApp.terminate(nil)
            }
        }
    }

    // MARK: Progress

    var started = Date()
    var jobToken = UUID()
    lazy var progressPanel: ProgressPanel = {
        let p = ProgressPanel()
        p.onCancel = { [weak self] in self?.cancelAll() }
        p.stillNeeded = { [weak self] in (self?.busy ?? false) && self?.current?.inWindow == false }
        p.onGone = { [weak self] in self?.giveBackFocus() }
        return p
    }()

    func show(progress: Double?) {
        lastProgress = progress
        guard busy, !cli, let job = current else { return }
        if job.inWindow {
            appWindow?.progress(progress, started: started)
        } else if progressPanel.isVisible {
            progressPanel.update(files: job.files, action: job.action, progress: progress, started: started)
        }
    }

    /// Bold line while converting: what happens to which file, "„Clip.mov“ wird in GIF umgewandelt"
    func windowTitle(_ job: Job) -> String {
        JobText.title(job.action, files: job.files)
    }

    @objc func cancelAll() {
        queue.removeAll { !$0.inWindow }
        // a question still open would keep the job waiting
        if current?.inWindow == false { waitingQuestion?.cancel(); progressPanel.cancelQuestion() }
        if current?.inWindow == false { converter.cancel() }
    }

    // MARK: Messages and questions

    /// After a right-click: the progress window turns into the message (no alert); it stays until "OK"
    /// --run: something failed, the exit code says so (for scripts)
    private var cliFailed = false

    /// Messages after a right-click that wait for the one showing to be closed
    private var laterReports: [(text: String, title: String, isError: Bool, files: [URL], frame: NSRect?)] = []

    func report(_ text: String, title: String, isError: Bool, files: [URL], frame: NSRect? = nil) {
        if cli { print((isError ? "FEHLER: " : "HINWEIS: ") + text); if isError { cliFailed = true }; return }
        // one at a time: a second failure doesn't replace the first unread
        if progressPanel.showsMessage { laterReports.append((text, title, isError, files, frame)); return }
        let text = Converter.withoutName(text, files: files)
        // the app window busy with its own job can't take these files now
        // From a right-click window: "Back" opens it again for these files, to pick other settings ("Make Much Smaller").
        // Otherwise (Shortcuts) the files go to the app window, unless that is busy with its own job.
        let back = frame != nil
        let canOpen = back || appWindow?.page != .working
        progressPanel.showMessage(files: files, title: title, detail: text, warning: isError, at: frame, back: back, openInApp: canOpen ? { [weak self] in
            guard let self else { return }
            if back { return self.openDialog(files) }
            self.openWindow()
            self.appWindow?.open(files, message: (title, text, isError))
        } : nil, done: { [weak self] in
            guard let self else { return }
            if !self.laterReports.isEmpty {
                let r = self.laterReports.removeFirst()
                self.report(r.text, title: r.title, isError: r.isError, files: r.files, frame: r.frame)
                return
            }
            // another right-click job is running: its progress again
            if self.busy, self.current?.inWindow == false {
                self.progressPanel.show(at: self.current?.frame)
                self.show(progress: self.lastProgress)
                return
            }
            // the window fades out now; Finder gets the focus back once it's gone (onGone)
            if self.dialogs.isEmpty, self.pending == 0, !self.busy, self.queue.isEmpty { self.finish() }
        })
    }

    /// Pages to keep, when the action didn't say (Shortcuts): asked like the password
    func askPages(_ file: URL, _ count: Int) -> String? {
        if cli { return ProcessInfo.processInfo.environment["UMW_PAGES"] }
        return ask(file, .pages(count))
    }

    /// Password of a protected PDF, or a new one (typed twice) to protect it with.
    func askPassword(_ file: URL, new: Bool) -> String? {
        if cli { return ProcessInfo.processInfo.environment["UMW_PASSWORD"] }
        if new, let given = DispatchQueue.main.sync(execute: { current?.password }) { return given }
        return ask(file, new ? .protect : .unlock)
    }

    /// Asked in the app window when the job came from there, otherwise in a window of the same kind; never in an alert.
    /// Called on the converting thread, which waits for the answer.
    private func ask(_ file: URL, _ what: PasswordPage.Ask) -> String? {
        guard !Thread.isMainThread else { return nil }
        let answered = DispatchSemaphore(value: 0)
        var answer: String?
        var shown: PasswordWindow?
        DispatchQueue.main.async { [self] in
            let done: (String?) -> Void = { [weak self] a in
                answer = a
                shown = nil
                self?.waitingQuestion = nil
                answered.signal()
            }
            if current?.inWindow == true, let w = appWindow {
                w.ask(file, what, then: done)
            } else if progressPanel.ask(file, what, done: done) {
                // in the job's own window, where its options were
            } else {
                NSApp.activate(ignoringOtherApps: true)
                shown = PasswordWindow(file: file, ask: what, done: done)
                waitingQuestion = shown
                shown?.show()
            }
        }
        answered.wait()
        // asked in the middle of a right-click job: Finder again once answered
        // (not while the job's window carries on with its progress: it keeps the focus until it fades out)
        DispatchQueue.main.sync { if current?.inWindow != true, !progressPanel.isVisible { giveBackFocus() } }
        return answer
    }
}

/// The ⌘U shortcut for "Convert". macOS doesn't switch on the shortcut an app suggests for its service,
/// so it is entered as if set in System Settings → Keyboard → Keyboard Shortcuts → Services, once.
/// A shortcut the user changed or removed there stays as it is.
enum Shortcut {
    static let entry = "com.zzuuuiii.isomer - Convert - convertFiles"

    static func install() {
        let done = "kuerzelEingetragen"
        guard !UserDefaults.standard.bool(forKey: done) else { return }
        UserDefaults.standard.set(true, forKey: done)
        guard let pbs = UserDefaults(suiteName: "pbs") else { return }
        var status = pbs.dictionary(forKey: "NSServicesStatus") ?? [:]
        guard status[entry] == nil else { return }
        status[entry] = ["key_equivalent": "@u", "enabled_context_menu": true, "enabled_services_menu": true]
        pbs.set(status, forKey: "NSServicesStatus")
        pbs.synchronize()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/System/Library/CoreServices/pbs")
        p.arguments = ["-update"]
        try? p.run()
    }
}

// MARK: - Done notice

/// After a longer job, a notification like other Mac apps send when background work is done (Final Cut, Compressor):
/// with the sound set for Isomer in System Settings → Notifications, where it can be switched off like for any app.
/// Short jobs stay quiet; their result is right there.
extension AppDelegate: UNUserNotificationCenterDelegate {
    /// Only inside the app bundle (the command line and tests have none)
    static var canNotify: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }

    func announce(_ job: Job, outputs: [URL], message: (String, Bool)?, cancelled: Bool, took: TimeInterval) {
        guard !cli, Self.canNotify, !cancelled, took >= 5 else { return }
        let made = outputs.filter { FileManager.default.fileExists(atPath: $0.path) }
        if let (text, isError) = message {
            Self.notify(Converter.outcomeTitle(job.action, isError: isError, someDone: !made.isEmpty), text, files: made)
        } else if !made.isEmpty {
            Self.notify(L("Fertig", "Done"), fileTitle(made), files: made)
        }
    }

    static func notify(_ title: String, _ text: String, files: [URL], sound: Bool = true) {
        let n = UNMutableNotificationContent()
        n.title = title
        n.body = text
        if sound { n.sound = .default }
        n.userInfo = ["files": files.map(\.path)]
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: n, trigger: nil))
        }
    }

    /// Isomer in front with the result in view: only the sound, the window already shows it
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        await MainActor.run {
            let inView = NSApp.isActive && NSApp.windows.contains { $0.isVisible && $0.isKeyWindow }
            return inView ? [.sound] : [.banner, .list, .sound]
        }
    }

    /// Clicked: the new files in Finder, as Safari does with a finished download
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let paths = response.notification.request.content.userInfo["files"] as? [String] ?? []
        let urls = paths.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else { return }
        await MainActor.run { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }
}

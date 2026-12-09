import Cocoa
import UniformTypeIdentifiers

// Test without Finder: <App>/Contents/MacOS/Isomer --run <action> <files…>  (page selection via UMW_PAGES="1-3")

struct Job {
    let action: String
    let files: [URL]
    /// started from the app window: progress and result appear there
    var inWindow = false
    /// chosen folder ("Ask where to save"), nil = next to the original
    var outputDir: URL? = nil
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

    func applicationDidFinishLaunching(_ notification: Notification) {
        converter.progress = { [weak self] p in DispatchQueue.main.async { self?.show(progress: p) } }
        converter.askPages = { [weak self] file, count in self?.askPages(file, count) }
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--run"), args.count > i + 2 {
            cli = true
            enqueue(Job(action: args[i + 1], files: args[(i + 2)...].map { URL(fileURLWithPath: $0).absoluteURL }))
            return
        }
        // Double-click: window right away. Launched for the service or for files: they arrive in a moment;
        // if nothing comes, the window appears anyway.
        let plainLaunch = notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? false
        if plainLaunch && !gotJob {
            openWindow()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in
                if !gotJob && appWindow == nil { openWindow() }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        converter.shutdown()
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
        openWindow()
        appWindow?.open(urls)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !cli { openWindow() }
        return true
    }

    // MARK: Right-click windows

    /// Open windows; each right-click gets its own, open ones stay
    var dialogs: [ConvertDialog] = []

    func pick(_ urls: [URL]) {
        if let problem = ConvertDialog.problem(urls) {
            notice(problem.title, problem.detail)
            if dialogs.isEmpty && pending == 0 && !busy && queue.isEmpty { finish() }
            return
        }
        // preview loaded first, so the header is complete when the window appears and doesn't change right after
        let sorted = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        pending += 1
        Thumbnail.prefetch(urls.count > 1 ? Array(sorted.prefix(3)) : urls, size: urls.count > 1 ? 34 : 44) { [weak self] in
            guard let self else { return }
            self.pending -= 1
            self.openDialog(urls)
        }
    }

    /// Right-click windows still loading their preview
    private var pending = 0

    private func openDialog(_ urls: [URL]) {
        var made: ConvertDialog?
        guard let d = ConvertDialog(files: urls, done: { [weak self] action in
            guard let self else { return }
            self.dialogs.removeAll { $0 === made }
            guard let action else {
                if self.dialogs.isEmpty && self.pending == 0 && !self.busy && self.queue.isEmpty { self.finish() }
                return
            }
            // back to Finder, progress appears in its own window if needed
            NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.apple.finder" }?.activate()
            self.enqueue(Job(action: action, files: urls, outputDir: made?.outputDir))
        }) else { return }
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
                if self.dialogs.isEmpty && !self.busy && self.queue.isEmpty { NSApp.terminate(nil) }
            }
            appWindow = w
        }
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        appWindow?.show()
        if !managedByLattice { Updater.checkIfDue() }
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
            item(L("Über Isomer", "About Isomer"), #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            managedByLattice ? nil : mine(L("Nach Updates suchen", "Check for Updates"), #selector(checkForUpdates(_:))),
            .separator(),
            mine(L("Fenster im Vordergrund halten", "Keep Window in Front"), #selector(toggleSetting(_:)), tag: 1),
            mine(L("Letzte Auswahl merken", "Remember Last Choice"), #selector(toggleSetting(_:)), tag: 2),
            mine(L("Speicherort jedes Mal fragen", "Ask Where to Save"), #selector(toggleSetting(_:)), tag: 3),
            mine(L("Ergebnis im Finder zeigen", "Show Result in Finder"), #selector(toggleSetting(_:)), tag: 4),
            mine(L("Originale in den Papierkorb legen", "Move Originals to Trash"), #selector(toggleSetting(_:)), tag: 6),
            managedByLattice ? nil : mine(L("Automatisch nach Updates suchen", "Check for Updates Automatically"), #selector(toggleSetting(_:)), tag: 5),
            .separator(), services, .separator(),
            item(L("Isomer ausblenden", "Hide Isomer"), #selector(NSApplication.hide(_:)), "h"),
            item(L("Andere ausblenden", "Hide Others"), #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item(L("Alle einblenden", "Show All"), #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item(L("Isomer beenden", "Quit Isomer"), #selector(NSApplication.terminate(_:)), "q"),
        ])
        let open = item(L("Öffnen", "Open"), #selector(openDocument(_:)), "o")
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

    @objc func checkForUpdates(_ sender: Any?) { Updater.check(manual: true) }

    @objc func toggleSetting(_ sender: NSMenuItem) {
        switch sender.tag {
        case 1:
            Settings.keepInFront.toggle()
            appWindow?.window.level = Settings.windowLevel
            dialogs.forEach { $0.applyLevel() }
        case 2: Settings.rememberChoice.toggle()
        case 3: Settings.askWhere.toggle()
        case 4: Settings.revealAfter.toggle()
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
        case 4: Settings.revealAfter
        case 5: Settings.checkUpdates
        case 6: Settings.trashOriginals
        default: nil
        }
        if let on, item.action == #selector(toggleSetting(_:)) { item.state = on ? .on : .off }
        return true
    }

    // MARK: Jobs

    func enqueue(_ job: Job) {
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
            // Short jobs shouldn't flash: progress window only after 1.5 seconds
            if progressPanel.isVisible { show(progress: nil) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in
                if busy, jobToken == token, !cli {
                    progressPanel.show()
                    show(progress: lastProgress)
                }
            }
        } else if progressPanel.isVisible {
            progressPanel.hide()
        }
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
            let converted = converter.converted
            let cancelled = converter.cancelled
            DispatchQueue.main.async { [self] in
                busy = false
                current = nil
                if Settings.revealAfter, !cli, !cancelled, message == nil {
                    let made = outputs.filter { FileManager.default.fileExists(atPath: $0.path) }
                    if !made.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(made) }
                }
                // only when everything worked; not for "Choose pages", which leaves pages out
                if Settings.trashOriginals, !cli, !cancelled, message == nil, !job.action.hasPrefix("pdf.pick"), !converted.isEmpty {
                    NSWorkspace.shared.recycle(converted.filter { !outputs.contains($0) })
                }
                if job.inWindow, let w = appWindow {
                    w.finished(job, outputs: outputs, message: message?.0, isError: message?.1 ?? false, cancelled: cancelled)
                } else if let (text, isError) = message {
                    report(text, isError: isError)
                }
                next()
            }
        }
    }

    func finish() {
        progressPanel.hide { [self] in
            if cli { exit(0) }
            quitTimer?.invalidate()
            quitTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
                // only quit when no window is open and nothing is running
                guard let self, self.dialogs.isEmpty, self.pending == 0, !self.busy, self.queue.isEmpty, self.appWindow == nil else { return }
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
        return p
    }()

    func show(progress: Double?) {
        lastProgress = progress
        guard busy, !cli, let job = current else { return }
        if job.inWindow {
            appWindow?.progress(progress, started: started)
        } else if progressPanel.isVisible {
            progressPanel.update(files: job.files, title: title(job), progress: progress, started: started)
        }
    }

    /// Bold line in the app window while converting: file name, or "3 Files"
    func windowTitle(_ job: Job) -> String {
        job.files.count == 1 ? job.files[0].lastPathComponent : L("\(job.files.count) Dateien", "\(job.files.count) Files")
    }

    /// „„Film.mov“ wird umgewandelt.“ / “Converting “Film.mov”…”
    func title(_ job: Job) -> String {
        let a = job.action
        enum Kind { case merge, split, shrink, convert }
        var kind = Kind.convert
        if a == "any.merge" { kind = .merge }
        else if ["pdf.split", "pdf.halves"].contains(a) || a.hasPrefix("pdf.pick") { kind = .split }
        else if a.hasPrefix("pdf.compress") { kind = .shrink }
        else if a.contains("custom:") {
            let changesFormat = a.range(of: "fmt=same", options: .literal) == nil
            let shrinks = a.contains("small=1") || a.range(of: "size=[^;]", options: .regularExpression) != nil
            if !changesFormat && shrinks { kind = .shrink }
        }
        let one = job.files.count == 1
        let name = job.files[0].lastPathComponent
        if german {
            let verb = switch kind { case .merge: "zusammengefügt"; case .split: "aufgeteilt"; case .shrink: "verkleinert"; case .convert: "umgewandelt" }
            return one ? "„\(name)“ wird \(verb)." : "\(job.files.count) Dateien werden \(verb)."
        }
        let verb = switch kind { case .merge: "Merging"; case .split: "Splitting"; case .shrink: "Compressing"; case .convert: "Converting" }
        return one ? "\(verb) “\(name)”…" : "\(verb) \(job.files.count) files…"
    }

    @objc func cancelAll() {
        queue.removeAll { !$0.inWindow }
        if current?.inWindow == false { converter.cancel() }
    }

    // MARK: Dialogs

    func notice(_ title: String, _ detail: String) {
        if cli { print("HINWEIS: \(title). \(detail)"); return }
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.alertStyle = .informational
        a.messageText = title
        a.informativeText = detail
        a.runModal()
    }

    func report(_ text: String, isError: Bool) {
        if cli { print((isError ? "FEHLER: " : "HINWEIS: ") + text); return }
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.alertStyle = isError ? .warning : .informational
        a.messageText = isError ? L("Umwandeln hat nicht geklappt", "Couldn’t convert") : L("Nichts zu tun", "Nothing to do")
        a.informativeText = text
        a.runModal()
    }

    func askPages(_ file: URL, _ count: Int) -> String? {
        if cli { return ProcessInfo.processInfo.environment["UMW_PAGES"] }
        var answer: String?
        DispatchQueue.main.sync {
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert()
            a.messageText = L("Welche Seiten?", "Which pages?")
            a.informativeText = L("\(file.lastPathComponent) hat \(count) Seiten. Zum Beispiel: 1-3, 5, 8-", "\(file.lastPathComponent) has \(count) pages. For example: 1-3, 5, 8-")
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
            field.placeholderString = "1-3, 5"
            a.accessoryView = field
            a.addButton(withTitle: L("Speichern", "Save"))
            a.addButton(withTitle: L("Abbrechen", "Cancel"))
            a.window.initialFirstResponder = field
            if a.runModal() == .alertFirstButtonReturn {
                let t = field.stringValue.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty { answer = t }
            }
        }
        return answer
    }
}

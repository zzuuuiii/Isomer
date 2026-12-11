import Cocoa

// `isomer` on the command line: no window, no Dock icon, back to the shell when done
if CommandLine.arguments.dropFirst().first == "--cli" {
    NSApplication.shared.setActivationPolicy(.prohibited)
    exit(CLI.main(Array(CommandLine.arguments.dropFirst(2))))
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

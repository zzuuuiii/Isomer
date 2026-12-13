import Foundation

// App language: German if the system (or app setting) prefers German, otherwise English.
// Inside the app bundle, macOS decides via the de.lproj and en.lproj folders.

let german: Bool = {
    let b = Bundle.main
    if b.localizations.contains("de") { return b.preferredLocalizations.first == "de" }
    return Locale.preferredLanguages.first?.hasPrefix("de") ?? false
}()

func L(_ de: String, _ en: String) -> String { german ? de : en }

/// "Photo.heic", or "3 Files" for several
func fileTitle(_ files: [URL]) -> String {
    files.count == 1 ? files[0].lastPathComponent : L("\(files.count) Dateien", "\(files.count) Files")
}

import AppKit

// App language: German if the system (or app setting) prefers German, otherwise English.
// Inside the app bundle, macOS decides via the de.lproj and en.lproj folders.

let german: Bool = {
    let b = Bundle.main
    if b.localizations.contains("de") { return b.preferredLocalizations.first == "de" }
    return Locale.preferredLanguages.first?.hasPrefix("de") ?? false
}()

func L(_ de: String, _ en: String) -> String { german ? de : en }

/// "PDF Document – 256 KB", "Folder – 23 Images, 40 MB": a dash after the first fact, as Finder's preview does
func facts(_ parts: [String]) -> String {
    guard let first = parts.first else { return "" }
    let rest = parts.dropFirst()
    return rest.isEmpty ? first : first + " – " + rest.joined(separator: ", ")
}

/// "Photo.heic", or "3 Files" for several
func fileTitle(_ files: [URL]) -> String {
    files.count == 1 ? files[0].lastPathComponent : L("\(files.count) Dateien", "\(files.count) Files")
}

/// What a running job does, as the first line of its progress, worded like Finder's copy window
/// ("„Clip.mov“ wird in GIF umgewandelt" / "Converting “Clip.mov” to GIF")
enum JobText {
    static let formatNames: [String: String] = [
        "jpg": "JPEG", "png": "PNG", "heic": "HEIC", "webp": "WebP", "avif": "AVIF", "tiff": "TIFF", "gif": "GIF", "ico": "ICO",
        "pdf": "PDF", "mp4": "MP4", "mov": "MOV", "mkv": "MKV", "webm": "WebM", "mp3": "MP3", "m4a": "M4A", "wav": "WAV",
        "flac": "FLAC", "aiff": "AIFF", "opus": "Opus", "alac": "Apple Lossless", "m4r": L("iPhone-Klingelton (M4R)", "iPhone Ringtone (M4R)"),
        "docx": "Word", "txt": "Text", "odt": "OpenDocument", "rtf": "RTF", "html": "HTML", "md": "Markdown", "epub": "EPUB",
        "mobi": "MOBI", "fb2": "FB2", "pages": "Pages", "xlsx": "Excel", "csv": "CSV", "numbers": "Numbers", "pptx": "PowerPoint",
        "key": "Keynote", "zip": "ZIP", "7z": "7z", "tgz": "TAR.GZ", "tar": "TAR", "txz": "TAR.XZ", "tbz2": "TAR.BZ2",
        "jpgs": L("JPEG-Bilder", "JPEG Images"), "pngs": L("PNG-Bilder", "PNG Images"), "compat": L("JPEG und MP4", "JPEG and MP4"),
    ]

    /// One line, as in Finder's copy window: a long file name is shortened in its middle (start and extension stay,
    /// as Finder shortens names), the rest of the sentence stays whole
    static func title(_ action: String, files: [URL], width: CGFloat = 300,
                      font: NSFont = .systemFont(ofSize: NSFont.systemFontSize)) -> String {
        let one = files.count == 1
        let make = sentence(action, one: one)
        guard one else { return make(L("\(files.count) Dateien", "\(files.count) files")) }
        let quoted = { (n: String) in L("„\(n)“", "“\(n)”") }
        // measured with a label like the one that shows it, so the cut matches what fits on screen
        let probe = NSTextField(labelWithString: "")
        probe.font = font
        func fits(_ s: String) -> Bool { probe.stringValue = s; return probe.fittingSize.width <= width }
        let name = files[0].lastPathComponent
        if fits(make(quoted(name))) { return make(quoted(name)) }
        let ext = (name as NSString).pathExtension
        let stem = Array(ext.isEmpty ? name : (name as NSString).deletingPathExtension)
        let tail = ext.isEmpty ? "" : "." + ext
        // largest middle cut that still fits: about half the kept characters from the start, half from the end
        var keep = stem.count - 1
        while keep > 1 {
            let head = String(stem[..<((keep + 1) / 2)]), end = String(stem[(stem.count - keep / 2)...])
            let short = head + "…" + end + tail
            if fits(make(quoted(short))) { return make(quoted(short)) }
            keep -= 1
        }
        // very long sentence: the label shortens the rest in its middle
        return make(quoted("…" + tail))
    }

    private static func sentence(_ action: String, one: Bool) -> (String) -> String {
        let parts = action.split(separator: ".", maxSplits: 1).map(String.init)
        let kind = parts.first ?? "", rawOp = parts.count > 1 ? parts[1] : ""
        let op = String(rawOp.split(separator: ":").first ?? "")
        var target: String?
        if op == "custom" || op.hasPrefix("custom") {
            var o: [String: String] = [:]
            for p in rawOp.dropFirst("custom:".count).split(separator: ";") {
                let kv = p.split(separator: "=", maxSplits: 1).map(String.init)
                o[kv[0]] = kv.count > 1 ? kv[1] : ""
            }
            let fmt = o["fmt"] ?? "same"
            if fmt != "same" { target = fmt }
            else if !(o["size"] ?? "").isEmpty || o["small"] == "1" { return passive(one, "verkleinert", en: "Making", "smaller") }
            else if o["mute"] == "1" { return passive(one, "ohne Ton gespeichert", en: "Saving", "without sound") }
            else if o["strip"] == "1" { return passive(one, "ohne Ortsdaten gespeichert", en: "Removing location data from", "") }
        }
        switch (kind, op) {
        case (_, "compress"): return passive(one, "verkleinert", en: "Making", "smaller")
        case (_, "compress2"): return passive(one, "stark verkleinert", en: "Making", "much smaller")
        case ("any", "merge"), ("mix", "mergepdf"), ("pdf", "merge"):
            // the result is always one PDF; the short form fits on one line
            return { s in L("\(s) \(one ? "wird" : "werden") zusammengefügt", "Merging \(s)") }
        case ("pdf", "split"): return passive(one, "in Seiten aufgeteilt", en: "Splitting", "into pages")
        case ("pdf", "halves"): return passive(one, "in zwei Teile geteilt", en: "Splitting", "in two")
        case ("pdf", "pick"): return { s in L("Seiten aus \(s) werden gespeichert", "Saving pages from \(s)") }
        case ("pdf", "rotateR"), ("pdf", "rotateL"): return passive(one, "gedreht", en: "Rotating", "")
        case ("pdf", "lock"): return passive(one, "mit Passwort geschützt", en: "Protecting", "with a password")
        case ("pdf", "unlock"): return passive(one, "entsperrt", en: "Unlocking", "")
        case ("pdf", "jpg"): target = "jpgs"
        case ("pdf", "png"): target = "pngs"
        case ("arc", "unpack"): return passive(one, "entpackt", en: "Unpacking", "")
        case ("arc", let p) where p.hasPrefix("pack"):
            let fmt = formatNames[String(rawOp.split(separator: ":").last ?? "")] ?? "ZIP"
            return { s in L("\(s) \(one ? "wird" : "werden") als \(fmt) gepackt", "Archiving \(s) as \(fmt)") }
        case ("mix", "pdf"): target = "pdf"
        case ("mix", "compat"): target = "compat"
        default: if target == nil, !op.isEmpty, formatNames[op] != nil { target = op }
        }
        guard let target else { return passive(one, "umgewandelt", en: "Converting", "") }
        let name = formatNames[target] ?? target.uppercased()
        return { s in L("\(s) \(one ? "wird" : "werden") in \(name) umgewandelt", "Converting \(s) to \(name)") }
    }

    /// "„a.pdf“ wird verkleinert" / "Making “a.pdf” smaller"
    private static func passive(_ one: Bool, _ de: String, en verb: String, _ rest: String) -> (String) -> String {
        { s in L("\(s) \(one ? "wird" : "werden") \(de)", "\(verb) \(s)" + (rest.isEmpty ? "" : " " + rest)) }
    }
}

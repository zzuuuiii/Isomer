import Foundation

enum FileKind { case image, video, audio, pdf, document, sheet, slides, archive, folder, other }

enum Kinds {
    static let image: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "gif", "bmp", "webp", "avif",
                                     "jp2", "psd", "tga", "ico", "icns", "jxl", "exr", "jfif", "mpo", "heics",
                                     "svg", "eps", "ai", "dng", "cr2", "cr3", "nef", "nrw", "arw", "raf", "orf", "rw2", "pef", "srw"]
    static let video: Set<String> = ["mov", "mp4", "m4v", "mkv", "avi", "webm", "wmv", "flv", "mpg", "mpeg", "3gp", "mts", "m2ts", "ogv",
                                     "mxf", "vob", "f4v", "asf", "divx", "ts", "dv", "rm", "rmvb"]
    static let audio: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "ogg", "opus", "wma", "caf", "m4b", "amr",
                                     "aifc", "ac3", "eac3", "dts", "mka", "oga", "m4r", "mp2", "au", "qta"]
    static let document: Set<String> = Set(["docx", "doc", "rtf", "rtfd", "odt", "txt", "text", "html", "htm", "webarchive", "md", "markdown", "pages"]).union(book)
    /// E-books: chapters and a cover
    static let book: Set<String> = ["epub", "mobi", "azw", "azw3", "prc", "fb2"]
    /// Converted with Numbers (and Keynote below with Keynote), if installed
    static let sheet: Set<String> = ["numbers", "xlsx", "xls", "csv"]
    static let slides: Set<String> = ["key", "pptx", "ppt"]
    /// Read with the archive tool built into macOS; .gz, .bz2 and .xz only as packed tar archives
    static let archive: Set<String> = ["zip", "rar", "7z", "tar", "tgz", "tbz", "tbz2", "txz", "cab", "iso"]

    static func kind(_ url: URL) -> FileKind {
        if isFolder(url) { return .folder }
        let e = norm(url)
        if e == "pdf" { return .pdf }
        if image.contains(e) { return .image }
        if e == "ts" { return isTransportStream(url) ? .video : .other }   // .ts is also TypeScript
        if video.contains(e) { return .video }
        if audio.contains(e) { return .audio }
        if document.contains(e) { return .document }
        if sheet.contains(e) { return .sheet }
        if slides.contains(e) { return .slides }
        if archive.contains(e) { return .archive }
        return .other
    }

    /// A real folder, not a package such as an app or a .pages document
    static func isFolder(_ url: URL) -> Bool {
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return v?.isDirectory == true && v?.isPackage != true
    }

    /// Files inside the folders (including subfolders), without hidden files; other files stay as they are
    static func expand(_ urls: [URL], limit: Int = 5000) -> [URL] {
        var out: [URL] = []
        for u in urls {
            guard isFolder(u) else { out.append(u); continue }
            let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                                                   options: [.skipsHiddenFiles, .skipsPackageDescendants])
            while let f = e?.nextObject() as? URL, out.count < limit {
                if !isFolder(f) { out.append(f) }
            }
        }
        return out
    }

    /// Image formats that can only be read: no "Unchanged" choice
    static let readOnly: Set<String> = ["svg", "eps", "ai"]

    /// MPEG transport streams start with the sync byte 0x47
    static func isTransportStream(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        return (try? h.read(upToCount: 1))?.first == 0x47
    }

    /// Normalized extension (jpeg -> jpg, tif -> tiff, heif -> heic, aif -> aiff, htm -> html, .tar.gz -> tgz)
    static func norm(_ url: URL) -> String {
        let e = url.pathExtension.lowercased()
        switch e {
        case "jpeg", "jfif": return "jpg"
        case "tif": return "tiff"
        case "heif": return "heic"
        case "aif": return "aiff"
        case "htm": return "html"
        case "gz", "bz2", "xz":
            guard url.deletingPathExtension().pathExtension.lowercased() == "tar" else { return e }
            return ["gz": "tgz", "bz2": "tbz2", "xz": "txz"][e]!
        default: return e
        }
    }

    /// Name without its ending, also without ".tar" of "Name.tar.gz"
    static func stem(_ url: URL) -> String {
        let b = url.deletingPathExtension()
        return ["tgz", "tbz2", "txz"].contains(norm(url)) && b.pathExtension.lowercased() == "tar" ? b.deletingPathExtension().lastPathComponent : b.lastPathComponent
    }
}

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
    /// Sound formats Isomer writes (ALAC as .m4a, iPhone ringtone as .m4r)
    static let audioTargets = ["mp3", "m4a", "wav", "flac", "aiff", "opus", "alac", "m4r"]
    /// Read with the archive tool built into macOS; .gz, .bz2 and .xz only as packed tar archives
    static let archive: Set<String> = ["zip", "rar", "7z", "tar", "tgz", "tbz", "tbz2", "txz", "cab", "iso"]

    /// `look`: open video files to see whether they only hold sound (an .mp4 that is a song, a podcast);
    /// off for very many files, where conversion sorts that out per file
    static func kind(_ url: URL, look: Bool = true) -> FileKind {
        if isFolder(url) { return .folder }
        let e = norm(url)
        if e == "pdf" { return .pdf }
        if image.contains(e) { return .image }
        if e == "ts" { return !isTransportStream(url) ? .other : look && soundOnly(url) ? .audio : .video }   // .ts is also TypeScript
        if video.contains(e) { return look && soundOnly(url) ? .audio : .video }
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

    private static var looked: [String: Bool] = [:]
    private static let lookLock = NSLock()

    /// Looks into many video files at once (in parallel), so kind() answers from memory afterwards;
    /// false if there are too many to look into without a noticeable wait
    @discardableResult
    static func prefetch(_ urls: [URL], limit: Int = 100) -> Bool {
        let videos = urls.filter { video.contains(norm($0)) }
        guard videos.count <= limit else { return false }
        DispatchQueue.concurrentPerform(iterations: videos.count) { _ = soundOnly(videos[$0]) }
        return true
    }

    private static let lookQueue = DispatchQueue(label: "isomer.look", qos: .userInitiated)

    /// prefetch() off the main thread, folders included; `then` follows on the main thread, at once when nothing
    /// has to be opened. One selection at a time, so quick changes don't pile up processes.
    static func lookAhead(_ urls: [URL], limit: Int = 100, then: @escaping () -> Void) {
        let all = expand(urls)
        let videos = all.filter { video.contains(norm($0)) }
        lookLock.lock()
        let new = videos.count <= limit && videos.contains { looked[key($0)] == nil }
        lookLock.unlock()
        guard new else { return then() }
        lookQueue.async {
            prefetch(all, limit: limit)
            DispatchQueue.main.async(execute: then)
        }
    }

    private static func key(_ url: URL) -> String {
        // a new URL, so the date isn't the one remembered by the old one
        let fresh = URL(fileURLWithPath: url.path)
        let date = (try? fresh.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0
        return "\(url.path)|\(date)"
    }

    /// A video file with sound but no picture; a cover image doesn't count as a picture
    static func soundOnly(_ url: URL) -> Bool {
        let key = key(url)
        lookLock.lock(); let known = looked[key]; lookLock.unlock()
        if let known { return known }
        let found = streams(url)
        let result = !found.isEmpty && !found.contains("video") && found.contains("audio")
        lookLock.lock(); looked[key] = result; lookLock.unlock()
        return result
    }

    /// Stream types in the file ("video", "audio", ...), pictures marked as cover left out; empty if unreadable
    static func streams(_ url: URL) -> [String] {
        guard let tool = try? Converter.tool("ffprobe") else { return [] }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = ["-v", "quiet", "-show_entries", "stream=codec_type:stream_disposition=attached_pic", "-of", "csv=p=0", url.path]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return text.split(separator: "\n").compactMap { line in
            let f = line.split(separator: ",")
            return f.count > 1 && f[1] == "1" ? nil : f.first.map(String.init)
        }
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
        case "markdown": return "md"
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

import AppKit

// MARK: - Preferences

nonisolated enum ModKey: Int, CaseIterable, Identifiable {
    case shift, command, control, option
    var id: Int { rawValue }
    var flag: NSEvent.ModifierFlags { [.shift, .command, .control, .option][rawValue] }
    var glyph: String { ["⇧", "⌘", "⌃", "⌥"][rawValue] }
    var name: String { ["Shift", "Command", "Control", "Option"][rawValue] }
}

nonisolated enum OutputMode: Int { case beside, downloads, custom }

nonisolated enum Prefs {
    static var d: UserDefaults { .standard }

    static func registerDefaults() {
        d.register(defaults: [
            "convertKey": 0, "toolsKey": 1, "actionsKey": 2,
            "outputMode": 0, "customFolder": "",
            "quality": 0.85, "pdfDPI": 300.0,
            "revealAfter": false, "playSound": true, "enabled": true,
            "ffmpegPath": "", "showWelcome": false, "autoUpdate": false,
        ])
    }

    static func key(for kind: WheelKind) -> ModKey {
        ModKey(rawValue: d.integer(forKey: ["convertKey", "toolsKey", "actionsKey"][kind.rawValue])) ?? .shift
    }
    static var outputMode: OutputMode { OutputMode(rawValue: d.integer(forKey: "outputMode")) ?? .beside }
    static var customFolder: String { d.string(forKey: "customFolder") ?? "" }
    static var quality: Double { d.double(forKey: "quality") }
    static var pdfDPI: Double { max(72, d.double(forKey: "pdfDPI")) }
    static var revealAfter: Bool { d.bool(forKey: "revealAfter") }
    static var playSound: Bool { d.bool(forKey: "playSound") }
    static var enabled: Bool {
        get { d.bool(forKey: "enabled") }
        set { d.set(newValue, forKey: "enabled") }
    }
    static var ffmpegPath: String { d.string(forKey: "ffmpegPath") ?? "" }
}

// MARK: - File classification

nonisolated enum FileCategory { case image, audio, video, pdf, document, table, spreadsheet, xml, subtitle, archive, folder, other }

nonisolated enum FileKinds {
    static let image: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "bmp", "gif", "webp", "avif",
                                     "svg", "ico", "icns", "jp2", "psd", "dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "tga"]
    static let audio: Set<String> = ["mp3", "m4a", "wav", "flac", "ogg", "oga", "opus", "aiff", "aif", "aifc", "wma", "aac", "caf", "amr"]
    static let video: Set<String> = ["mp4", "mov", "m4v", "mkv", "webm", "avi", "wmv", "flv", "mpg", "mpeg", "3gp", "ts", "mts", "m2ts", "ogv"]
    static let document: Set<String> = ["docx", "doc", "rtf", "rtfd", "odt", "html", "htm", "txt", "text", "md", "markdown", "webarchive"]
    static let table: Set<String> = ["csv", "tsv"]
    static let spreadsheet: Set<String> = SpreadsheetFormat.extensions
    static let xml: Set<String> = ["xml", "rss", "atom", "gpx", "kml", "xlf", "xliff"]
    static let subtitle: Set<String> = ["srt", "vtt"]
    static let archive: Set<String> = ["zip", "tar", "gz", "tgz", "bz2", "tbz", "xz", "txz", "rar", "7z"]

    static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    static func category(_ url: URL) -> FileCategory {
        let e = url.pathExtension.lowercased()
        if isDirectory(url) { return e == "rtfd" ? .document : .folder }
        if e == "pdf" { return .pdf }
        if image.contains(e) { return .image }
        if audio.contains(e) { return .audio }
        if video.contains(e) { return .video }
        if document.contains(e) { return .document }
        if table.contains(e) { return .table }
        if spreadsheet.contains(e) { return .spreadsheet }
        if xml.contains(e) { return .xml }
        if subtitle.contains(e) { return .subtitle }
        if archive.contains(e) { return .archive }
        return .other
    }

    static func commonCategory(_ urls: [URL]) -> FileCategory? {
        let s = Set(urls.map(category))
        return s.count == 1 ? s.first : nil
    }
}

// MARK: - Output paths

nonisolated enum Engine {
    static func outputDirectory(for src: URL) -> URL {
        switch Prefs.outputMode {
        case .beside:
            return src.deletingLastPathComponent()
        case .downloads:
            return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        case .custom:
            let p = Prefs.customFolder
            if p.isEmpty { return src.deletingLastPathComponent() }
            let u = URL(fileURLWithPath: p)
            try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
            return u
        }
    }

    static func unique(in dir: URL, base: String, ext: String) -> URL {
        func make(_ b: String) -> URL { ext.isEmpty ? dir.appendingPathComponent(b) : dir.appendingPathComponent(b + "." + ext) }
        var u = make(base)
        var n = 2
        while FileManager.default.fileExists(atPath: u.path) {
            u = make("\(base) \(n)")
            n += 1
        }
        return u
    }

    static func baseName(_ src: URL, suffix: String?) -> String {
        var base = FileKinds.isDirectory(src) ? src.lastPathComponent : src.deletingPathExtension().lastPathComponent
        if let s = suffix { base += " (\(s))" }
        return base
    }

    /// New unique file next to the source (or in the configured output folder).
    static func output(for src: URL, ext: String, suffix: String? = nil) -> URL {
        unique(in: outputDirectory(for: src), base: baseName(src, suffix: suffix), ext: ext)
    }

    /// New unique, already-created folder.
    static func newFolder(for src: URL, name: String? = nil, suffix: String? = nil) throws -> URL {
        let u = unique(in: outputDirectory(for: src), base: name ?? baseName(src, suffix: suffix), ext: "")
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static func tempDir() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("WinLife-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    // MARK: Running a wheel item

    @MainActor static func execute(_ item: WheelItem, urls: [URL]) {
        if item.quiet {
            do {
                let outs = try item.runNow(urls)
                if let m = item.doneMessage { HUD.shared.success(m, urls: outs) }
            } catch {
                HUD.shared.failure(error.localizedDescription)
            }
            return
        }

        let job = Jobs.shared.start(item.title, urls: urls)
        HUD.shared.working("\(item.title)…")
        Task {
            let result: Result<[URL], any Error>
            switch item.work {
            case .main(let f):
                try? await Task.sleep(for: .milliseconds(50)) // let the HUD appear first
                result = Result { try f(urls) }
            case .background(let f):
                result = await runBlocking(job: job) { try f(urls) }
            }
            Jobs.shared.finish(job)
            switch result {
            case .success(let outs):
                finish(item, outs)
                NotificationCenter.default.post(name: .rondoJobFinished, object: nil, userInfo: ["inputs": urls, "outputs": outs])
            case .failure(let error):
                HUD.shared.failure(error.localizedDescription)
            }
        }
    }

    /// Runs blocking work (Process.waitUntilExit, large file I/O) on a GCD thread, never on Swift's
    /// cooperative pool, which must not be blocked. The job is reachable from that thread for progress reports.
    static func runBlocking(job: Jobs.Job, _ work: @escaping @Sendable () throws -> [URL]) async -> Result<[URL], any Error> {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                Thread.current.threadDictionary[Jobs.key] = job
                defer { Thread.current.threadDictionary.removeObject(forKey: Jobs.key) }
                cont.resume(returning: Result { try work() })
            }
        }
    }

    @MainActor private static func finish(_ item: WheelItem, _ outs: [URL]) {
        if Prefs.playSound { NSSound(named: "Glass")?.play() }
        let msg: String
        if let m = item.doneMessage { msg = m }
        else if outs.count == 1 { msg = L("Salvato: %@", outs[0].lastPathComponent) }
        else if outs.isEmpty { msg = L("Fatto") }
        else { msg = L("%d file creati", outs.count) }
        HUD.shared.success(msg, urls: outs)
        if Prefs.revealAfter, !outs.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(outs) }
    }
}


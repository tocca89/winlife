import AppKit
import os

// MARK: - Errors

nonisolated struct OpError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// MARK: - Shell

nonisolated enum Shell {
    @discardableResult
    static func run(_ exe: String, _ args: [String], cwd: URL? = nil, env: [String: String]? = nil,
                    onLine: ((String) -> Void)? = nil) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        if let cwd { p.currentDirectoryURL = cwd }
        if let env { p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 } }
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        try p.run()
        // stderr is drained on another thread so a chatty tool can't fill the pipe and deadlock.
        let errBox = OSAllocatedUnfairLock(initialState: Data())
        let g = DispatchGroup()
        g.enter()
        DispatchQueue.global().async {
            let d = err.fileHandleForReading.readDataToEndOfFile()
            errBox.withLock { $0 = d }
            g.leave()
        }
        var outData = Data()
        if let onLine {
            // Stream stdout line by line (used for ffmpeg progress)
            var buffer: [UInt8] = []
            let h = out.fileHandleForReading
            while true {
                let chunk = h.availableData
                if chunk.isEmpty { break }
                outData.append(chunk)
                buffer.append(contentsOf: chunk)
                while let nl = buffer.firstIndex(of: 10) {
                    onLine(String(decoding: buffer[..<nl], as: UTF8.self))
                    buffer.removeSubrange(...nl)
                }
            }
        } else {
            outData = out.fileHandleForReading.readDataToEndOfFile()
        }
        g.wait()
        let errData = errBox.withLock { $0 }
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let msg = (String(data: errData, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let tool = (exe as NSString).lastPathComponent
            throw OpError(L("%@ ha restituito un errore: %@", tool, String(msg.suffix(280))))
        }
        return String(data: outData, encoding: .utf8) ?? ""
    }

    static var ffmpeg: String? {
        if ProcessInfo.processInfo.environment["RONDO_NO_FFMPEG"] == "1" { return nil } // testing
        return [Prefs.ffmpegPath, "/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", FFmpegInstaller.localBinary.path, "/usr/bin/ffmpeg"]
            .first { !$0.isEmpty && FileManager.default.isExecutableFile(atPath: $0) }
    }
}

// MARK: - Running jobs & progress

@MainActor final class Jobs {
    static let shared = Jobs()
    nonisolated static let key = "rondo.job"
    static let changed = Notification.Name("rondoJobsChanged")

    /// `title` and `urls` are immutable; `fraction` is only touched on the main thread
    /// (written via `DispatchQueue.main` in `report`), so sharing the reference across threads is safe.
    final class Job: @unchecked Sendable {
        let title: String
        let urls: [URL]
        var fraction: Double?
        init(title: String, urls: [URL]) { self.title = title; self.urls = urls }
    }

    private(set) var active: [Job] = []

    /// Overall progress of the running jobs (nil = indeterminate).
    var fraction: Double? {
        let known = active.compactMap(\.fraction)
        guard !active.isEmpty, known.count == active.count else { return nil }
        return known.reduce(0, +) / Double(known.count)
    }

    func start(_ title: String, urls: [URL]) -> Job {
        let j = Job(title: title, urls: urls)
        active.append(j)
        NotificationCenter.default.post(name: Jobs.changed, object: nil)
        return j
    }

    func finish(_ job: Job) {
        active.removeAll { $0 === job }
        NotificationCenter.default.post(name: Jobs.changed, object: nil)
    }

    /// Called from worker threads. `input` tells which of the job's files is being processed.
    nonisolated static func report(input: String?, fraction: Double) {
        guard let job = Thread.current.threadDictionary[key] as? Job else { return }
        let idx = Double(job.urls.firstIndex { $0.path == input } ?? 0)
        let overall = min(1, (idx + max(0, min(1, fraction))) / Double(max(1, job.urls.count)))
        DispatchQueue.main.async {
            job.fraction = overall
            NotificationCenter.default.post(name: Jobs.changed, object: nil)
        }
    }
}

// MARK: - Main-actor helpers (see CONCURRENCY.md)

extension NotificationCenter {
    /// Observer delivered on the main thread, as a main-actor closure the compiler can check.
    @discardableResult
    func addMainObserver(forName name: Notification.Name, object: Any? = nil,
                         using block: @escaping @MainActor (Notification) -> Void) -> NSObjectProtocol {
        addObserver(forName: name, object: object, queue: .main) { n in
            // queue: .main guarantees we are on the main thread.
            nonisolated(unsafe) let n = n
            MainActor.assumeIsolated { block(n) }
        }
    }
}

extension Timer {
    /// Repeating timer on the main run loop (common modes, so it also fires during menu tracking and drags).
    static func mainRepeating(every interval: TimeInterval, tolerance: TimeInterval = 0,
                              _ block: @escaping @MainActor () -> Void) -> Timer {
        let t = Timer(timeInterval: interval, repeats: true) { _ in
            // Scheduled on RunLoop.main below, so the block always runs on the main thread.
            MainActor.assumeIsolated { block() }
        }
        t.tolerance = tolerance
        RunLoop.main.add(t, forMode: .common)
        return t
    }
}

import AppKit

/// Hang reports for bug reports (owner 2026-12-12: a user's FFWD stayed alive after Quit and then bounced in the Dock at
/// launch, with nothing to send). A watchdog thread pings the main thread; when it hasn't answered for 2 s, `/usr/bin/sample`
/// records what every thread is doing to ~/Library/Logs/FFWD/hang-<time>.txt (once per hang, the newest 5 kept). Quitting
/// that hasn't finished after 5 s is sampled the same way and then ends the process. Nothing leaves the Mac: Help › Submit
/// Bug Report… gathers these into one file the user can look at and attach themselves.
enum Diagnostics {
    static let folder = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/FFWD")
    private static let pongs = Locked(CACurrentMediaTime())
    private static let runningFlag = "diagnosticsRunning"

    /// From main.swift, before the app runs, so a hang at launch is caught too. Harnesses (no bundle ID) skip it.
    static func start() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let d = UserDefaults.standard
        if d.bool(forKey: runningFlag) { note("The previous run did not quit normally (crash, force quit or power loss).") }
        d.set(true, forKey: runningFlag)
        let t = Thread {
            var reported = false
            while true {
                Thread.sleep(forTimeInterval: 0.5)
                DispatchQueue.main.async { pongs.value = CACurrentMediaTime() }
                let late = CACurrentMediaTime() - pongs.value
                if late > 2, !reported { reported = true; sample("hang", why: String(format: "The main thread did not answer for %.1f s.", late)) }
                if late < 1 { reported = false }
            }
        }
        t.name = "ffwd.watchdog"; t.qualityOfService = .utility; t.start()
    }

    /// From applicationWillTerminate: a clean quit clears the flag; one still running 5 s later is sampled and ended.
    static func quitting() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UserDefaults.standard.set(false, forKey: runningFlag)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) {
            UserDefaults.standard.set(true, forKey: runningFlag)       // it did not quit normally
            sample("quit", why: "FFWD was still running 5 s after Quit; it was ended.")
            exit(0)
        }
    }

    private static func stamp() -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd-HHmmss"; return f.string(from: Date())
    }

    private static func note(_ s: String) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? (header() + s + "\n").write(to: folder.appendingPathComponent("note-\(stamp()).txt"), atomically: true, encoding: .utf8)
        prune()
    }

    /// Runs /usr/bin/sample on this process for 2 s (blocks the calling thread, never main).
    static func sample(_ kind: String, why: String) {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let out = folder.appendingPathComponent("\(kind)-\(stamp()).txt")
        try? (header() + why + "\n\n").write(to: out, atomically: true, encoding: .utf8)
        let tmp = fm.temporaryDirectory.appendingPathComponent("ffwd-sample-\(getpid()).txt")
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        p.arguments = ["\(getpid())", "2", "-mayDie", "-file", tmp.path]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        if (try? p.run()) != nil { p.waitUntilExit() }
        if let s = try? String(contentsOf: tmp, encoding: .utf8), let h = try? FileHandle(forWritingTo: out) {
            h.seekToEndOfFile(); h.write(s.data(using: .utf8)!); try? h.close()
        }
        try? fm.removeItem(at: tmp)
        prune()
    }

    /// The newest 5 of each kind stay.
    private static func prune() {
        let fm = FileManager.default
        guard let all = try? fm.contentsOfDirectory(atPath: folder.path) else { return }
        for kind in ["hang-", "quit-", "note-", "report-"] {
            let mine = all.filter { $0.hasPrefix(kind) }.sorted(by: >)
            for old in mine.dropFirst(5) { try? fm.removeItem(at: folder.appendingPathComponent(old)) }
        }
    }

    static func versions() -> (app: String, os: String, model: String) {
        let info = Bundle.main.infoDictionary, v = info?["CFBundleShortVersionString"] as? String ?? "?", b = info?["CFBundleVersion"] as? String ?? "?"
        let o = ProcessInfo.processInfo.operatingSystemVersion
        var size = 0; sysctlbyname("hw.model", nil, &size, nil, 0)
        var m = [CChar](repeating: 0, count: max(size, 1)); sysctlbyname("hw.model", &m, &size, nil, 0)
        return ("FFWD \(v) (\(b))", "macOS \(o.majorVersion).\(o.minorVersion).\(o.patchVersion)", String(cString: m))
    }
    private static func header() -> String { let v = versions(); return "\(v.app), \(v.os), \(v.model)\n\(Date())\n\n" }

    /// One file with the versions, FFWD's hang and quit records, macOS's crash and hang reports for FFWD (last 30 days),
    /// and the trace log if one is switched on. Only FFWD's own records: no file names beyond what those records hold.
    static func makeReport() -> URL? {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var text = header()
        func add(_ title: String, _ url: URL, limit: Int = 200_000) {
            guard let d = try? Data(contentsOf: url) else { return }
            text += "\n===== \(title): \(url.lastPathComponent) =====\n" + String(decoding: d.suffix(limit), as: UTF8.self) + "\n"
        }
        let own = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix("report-") }.sorted(by: >)
        own.forEach { add("FFWD record", folder.appendingPathComponent($0)) }
        let since = Date().addingTimeInterval(-30 * 86400)
        let reports = fm.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/DiagnosticReports")
        let theirs = ((try? fm.contentsOfDirectory(at: reports, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("FFWD") || $0.lastPathComponent.hasPrefix("Flick") }
            .filter { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > since }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }.prefix(5)
        theirs.forEach { add("macOS report", $0) }
        if let t = UserDefaults.standard.string(forKey: "trace") { add("Trace log", URL(fileURLWithPath: t), limit: 500_000) }
        if own.isEmpty && theirs.isEmpty { text += "\nNo hangs, quit problems or crashes recorded.\n" }
        let out = folder.appendingPathComponent("report-\(stamp()).txt")
        guard (try? text.write(to: out, atomically: true, encoding: .utf8)) != nil else { return nil }
        prune()
        return out
    }
}

import AVFoundation
import CryptoKit
import Foundation

/// Web videos (YouTube and other pages yt-dlp reads) kept on disk, so they play through FFWD's own player.
/// Apple's player stalls several times a second above 2× on these streams however much is buffered (measured
/// 2026-12-13: 0 waits at 2×, about 10 a second at 3× and 4×), so while a page streams FFWD downloads it in the
/// background and switches to the file at the same spot when it is ready. The next time the page opens it plays
/// from the file at once. Settings › General sets how long files are kept and how much room they may take.
enum WebCache {
    // MARK: settings

    static let enabledKey = "webCacheEnabled", keepKey = "webCacheKeepDays", limitKey = "webCacheLimitGB"
    /// Download web videos while they play. On by default.
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }
    /// Days a file is kept after it was last played: 0 = only while its window is open, -1 = until cleared.
    static let keepChoices = [0, 1, 7, 30, -1]
    static var keepDays: Int {
        get { UserDefaults.standard.object(forKey: keepKey) as? Int ?? 7 }
        set { UserDefaults.standard.set(newValue, forKey: keepKey); prune() }
    }
    /// Most the cache may hold, in GB: 0 = no limit (a single video still stops at 4 GB, and nothing downloads with under 3 GB free).
    static let limitChoices = [1, 2, 5, 10, 0]
    static var limitGB: Int {
        get { UserDefaults.standard.object(forKey: limitKey) as? Int ?? 2 }
        set { UserDefaults.standard.set(newValue, forKey: limitKey); prune() }
    }
    static func keepName(_ d: Int) -> String {
        switch d { case 0: L("While the window is open"); case 1: L("1 day"); case -1: L("Until cleared"); default: String(format: L("%d days"), d) }
    }
    static func limitName(_ g: Int) -> String { g == 0 ? L("No limit") : "\(g) GB" }
    /// Posted on the main thread whenever files are added or removed (Settings shows the total).
    static let changed = Notification.Name("FFWDWebCacheChanged")

    // MARK: where

    /// Harnesses point this elsewhere (HOME alone doesn't move ~/Library/Caches).
    static var rootOverride: URL?
    static var root: URL {
        rootOverride ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "FFWD").appendingPathComponent("Web Videos")
    }
    static func folder(_ page: URL) -> URL {
        let h = SHA256.hash(data: Data(key(page).utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(h)
    }
    /// The same video under any address form: YouTube's watch, short and embed links all mean one video id.
    static func key(_ page: URL) -> String {
        let host = (page.host ?? "").lowercased().replacingOccurrences(of: "www.", with: "").replacingOccurrences(of: "m.", with: "")
        if host == "youtu.be" { return "yt:" + page.lastPathComponent }
        if host.hasSuffix("youtube.com") {
            if let v = URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "v" })?.value { return "yt:" + v }
            let p = page.pathComponents
            if p.count >= 3, ["shorts", "embed", "live"].contains(p[1]) { return "yt:" + p[2] }
        }
        var c = URLComponents(url: page, resolvingAgainstBaseURL: false); c?.fragment = nil
        return c?.string ?? page.absoluteString
    }

    struct Entry: Codable { var page: String; var title: String; var bytes: Int64; var added: Date; var used: Date }
    static func entry(_ dir: URL) -> Entry? {
        (try? Data(contentsOf: dir.appendingPathComponent("info.json"))).flatMap { try? JSONDecoder().decode(Entry.self, from: $0) }
    }
    private static func write(_ e: Entry, _ dir: URL) {
        if let d = try? JSONEncoder().encode(e) { try? d.write(to: dir.appendingPathComponent("info.json"), options: .atomic) }
    }

    /// Every finished video, newest use first.
    static func entries() -> [(dir: URL, entry: Entry)] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { d in entry(d).flatMap { e in FileManager.default.fileExists(atPath: d.appendingPathComponent("video.mp4").path) ? (d, e) : nil } }
            .sorted { $0.entry.used > $1.entry.used }
    }
    static var totalBytes: Int64 { entries().reduce(0) { $0 + $1.entry.bytes } }

    /// The file for a page, if it is cached; notes it as just used.
    static func hit(_ page: URL) -> (file: URL, title: String)? {
        guard enabled || keepDays != 0 else { return nil }
        let dir = folder(page), f = dir.appendingPathComponent("video.mp4")
        guard var e = entry(dir), FileManager.default.fileExists(atPath: f.path) else { return nil }
        e.used = Date(); write(e, dir)
        return (f, e.title)
    }

    // MARK: removing

    static func remove(_ dir: URL) {
        try? FileManager.default.removeItem(at: dir)            // FFWD's own cache files; the Trash would only fill with them
        DispatchQueue.main.async { NotificationCenter.default.post(name: changed, object: nil) }
    }
    static func clear() {
        cancelAll()
        try? FileManager.default.removeItem(at: root)
        DispatchQueue.main.async { NotificationCenter.default.post(name: changed, object: nil) }
    }
    /// Old files go, then the least recently played until the total fits the limit. `keeping` (a video that is playing) stays.
    static func prune(keeping: URL? = nil) {
        let all = entries()
        var total = all.reduce(0) { $0 + $1.entry.bytes }
        let limit = Int64(limitGB) * 1_000_000_000
        let now = Date()
        for (dir, e) in all.reversed() where dir != keeping {
            let old = keepDays > 0 && now.timeIntervalSince(e.used) > Double(keepDays) * 86400
            if old || (limit > 0 && total > limit) { remove(dir); total -= e.bytes }
        }
        // half-finished downloads from a run that ended (no info.json, not downloading now)
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        let busy = running { Set($0.keys.compactMap { URL(string: $0.hasPrefix("yt:") ? "https://youtu.be/" + $0.dropFirst(3) : $0).map(folder) }) }
        for d in dirs where entry(d) == nil && !busy.contains(d) { try? FileManager.default.removeItem(at: d) }
    }
    /// A window that played this page closed: with "While the window is open", its file goes.
    static func windowClosed(_ page: URL) {
        cancel(page)
        if keepDays == 0 { remove(folder(page)) }
    }

    // MARK: downloading

    /// Downloads in progress, by page key.
    private static var runningTable = [String: Process]()
    private static let lock = NSLock()
    private static func running<R>(_ f: (inout [String: Process]) -> R) -> R { lock.withLock { f(&runningTable) } }
    private static func stop(_ p: Process?) { if let p, p.isRunning { p.terminate() } }
    private static var waiters = [String: [(URL?) -> Void]]()       // main thread only

    static func isDownloading(_ page: URL) -> Bool { running { $0[key(page)] != nil } }
    static func cancel(_ page: URL) {
        let k = key(page)
        DispatchQueue.main.async { waiters[k] = nil }
        stop(running { $0.removeValue(forKey: k) })
    }
    static func cancelAll() { running { d in let ps = Array(d.values); d.removeAll(); return ps }.forEach(stop) }

    /// Starts downloading a page that is playing as a stream (once per page, however many windows ask); `done` gets the file, or nil.
    @MainActor static func fetch(_ page: URL, title: String, done: @escaping (URL?) -> Void) {
        guard enabled, let exe = YTDLP.executable else { Trace.log("webcache: off or no yt-dlp"); done(nil); return }
        let k = key(page)
        if waiters[k] != nil { waiters[k]!.append(done); return }
        let free = (try? root.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0
        guard free == 0 || free > 3_000_000_000 else { Trace.log("webcache: under 3 GB free"); done(nil); return }
        Trace.log("webcache: fetch \(k)")     // under 3 GB free: stream only
        waiters[k] = [done]
        running { $0[k] = Process() }                                   // a place holder until yt-dlp starts: cancel() removes it
        let dir = folder(page), parts = dir.appendingPathComponent("parts")
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: parts, withIntermediateDirectories: true)
        let cap = StreamQuality.height == 0 ? 1080 : min(StreamQuality.height, 2160)
        let maxBytes = limitGB == 0 ? 4_000_000_000 : min(4_000_000_000, Int64(limitGB) * 1_000_000_000)
        Task.detached(priority: .utility) {
            // H.264 picture and AAC sound as two files, joined here without re-encoding (yt-dlp needs ffmpeg to join them);
            // where a site has no separate streams, one MP4 with both
            var ok = run(exe, k, ["-f", "bv*[ext=mp4][vcodec^=avc1][height<=\(cap)],ba[ext=m4a]"], parts, maxBytes)
            var files = ok ? ((try? FileManager.default.contentsOfDirectory(at: parts, includingPropertiesForKeys: nil)) ?? []) : []
            if files.count != 2, running({ $0[k] != nil }) {
                files.forEach { try? FileManager.default.removeItem(at: $0) }
                ok = run(exe, k, ["-f", "b[ext=mp4][height<=\(cap)]/b[ext=mp4]"], parts, maxBytes)
                files = ok ? ((try? FileManager.default.contentsOfDirectory(at: parts, includingPropertiesForKeys: nil)) ?? []) : []
            }
            Trace.log("webcache: download ok \(ok), files \(files.map(\.lastPathComponent))")
            let out = dir.appendingPathComponent("video.mp4")
            var made = false
            if ok, running({ $0[k] != nil }) {
                if files.count == 1 { made = (try? FileManager.default.moveItem(at: files[0], to: out)) != nil }
                else if files.count == 2 { made = await join(files, to: out) }
            }
            try? FileManager.default.removeItem(at: parts)
            let stillWanted = running { $0.removeValue(forKey: k) } != nil
            if made, stillWanted, let size = (try? out.resourceValues(forKeys: [.fileSizeKey]).fileSize) {
                write(Entry(page: page.absoluteString, title: title, bytes: Int64(size), added: Date(), used: Date()), dir)
                prune(keeping: dir)
            } else { try? FileManager.default.removeItem(at: dir) }
            Trace.log("webcache: made \(made) wanted \(stillWanted)")
            let result = made && stillWanted && FileManager.default.fileExists(atPath: out.path) ? out : nil
            await MainActor.run {
                let ws = waiters.removeValue(forKey: k) ?? []
                ws.forEach { $0(result) }
                NotificationCenter.default.post(name: changed, object: nil)
            }
        }
    }

    /// One yt-dlp run into `dir`; true when it ended cleanly. Registered in `running` so it can be stopped.
    private static func run(_ exe: String, _ k: String, _ format: [String], _ dir: URL, _ maxBytes: Int64) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = ["--no-playlist", "--no-warnings", "--no-progress", "--no-part", "--no-mtime", "--max-filesize", "\(maxBytes)"]
            + format + ["-P", dir.path, "-o", "%(format_id)s.%(ext)s", "--", URL(string: k.hasPrefix("yt:") ? "https://www.youtube.com/watch?v=" + k.dropFirst(3) : k)!.absoluteString]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
        p.environment = env
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        let alive: Bool = running { d in guard d[k] != nil else { return false }; d[k] = p; return true }    // cancelled meanwhile: don't start
        guard alive, (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationReason == .exit && p.terminationStatus == 0
    }

    /// Picture and sound files into one MP4, copied as they are.
    private static func join(_ files: [URL], to out: URL) async -> Bool {
        let comp = AVMutableComposition()
        for f in files {
            let a = AVURLAsset(url: f)
            guard let d = try? await a.load(.duration) else { return false }
            for t in (try? await a.load(.tracks)) ?? [] where t.mediaType == .video || t.mediaType == .audio {
                guard let ct = comp.addMutableTrack(withMediaType: t.mediaType, preferredTrackID: kCMPersistentTrackID_Invalid) else { return false }
                do { try ct.insertTimeRange(CMTimeRange(start: .zero, duration: d), of: t, at: .zero) } catch { return false }
                if t.mediaType == .video, let tf = try? await t.load(.preferredTransform) { ct.preferredTransform = tf }
            }
        }
        guard let s = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetPassthrough) else { return false }
        if #available(macOS 15, *) {
            do { try await s.export(to: out, as: .mp4) } catch { return false }
            return true
        } else {
            s.outputURL = out; s.outputFileType = .mp4
            await s.export()
            return s.status == .completed
        }
    }
}

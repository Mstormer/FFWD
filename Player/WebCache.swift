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

    struct Entry: Codable {
        var page: String; var title: String; var bytes: Int64; var added: Date; var used: Date
        var file: String? = nil          // nil: video.mp4; a direct MKV/AVI streamed by FFmpeg keeps its own extension
        var partial: Bool? = nil         // a stream only partly fetched (RemoteStore): pruned like the rest, never played from
    }
    static func video(_ d: URL, _ e: Entry) -> URL { d.appendingPathComponent(e.file ?? "video.mp4") }
    static func save(_ e: Entry, _ dir: URL) { write(e, dir) }
    static func entry(_ dir: URL) -> Entry? {
        (try? Data(contentsOf: dir.appendingPathComponent("info.json"))).flatMap { try? JSONDecoder().decode(Entry.self, from: $0) }
    }
    private static func write(_ e: Entry, _ dir: URL) {
        if let d = try? JSONEncoder().encode(e) { try? d.write(to: dir.appendingPathComponent("info.json"), options: .atomic) }
    }

    /// Every finished video, newest use first.
    static func entries() -> [(dir: URL, entry: Entry)] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { d in entry(d).flatMap { e in FileManager.default.fileExists(atPath: video(d, e).path) ? (d, e) : nil } }
            .sorted { $0.entry.used > $1.entry.used }
    }
    static var totalBytes: Int64 { entries().reduce(0) { $0 + $1.entry.bytes } }

    /// The file for a page, if it is cached; notes it as just used.
    static func hit(_ page: URL) -> (file: URL, title: String)? {
        guard enabled || keepDays != 0 else { return nil }
        let dir = folder(page)
        guard var e = entry(dir), e.partial != true, case let f = video(dir, e), FileManager.default.fileExists(atPath: f.path) else { return nil }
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
        let streaming = RemoteStore.busyFolders()
        for (dir, e) in all.reversed() where dir != keeping && !streaming.contains(dir) {
            let old = keepDays > 0 && now.timeIntervalSince(e.used) > Double(keepDays) * 86400
            if old || (limit > 0 && total > limit) { remove(dir); total -= e.bytes }
        }
        // half-finished downloads from a run that ended (no info.json, not downloading now)
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        let busy = running { d in Set((Array(d.keys) + directTasks.keys).compactMap { URL(string: $0.hasPrefix("yt:") ? "https://youtu.be/" + $0.dropFirst(3) : $0).map(folder) }) }
        for d in dirs where entry(d) == nil && !busy.contains(d) && !streaming.contains(d) { try? FileManager.default.removeItem(at: d) }
    }
    /// A window that played this page closed: with "While the window is open", its file goes.
    static func windowClosed(_ page: URL) {
        cancel(page)
        let saved = movedOut.remove(key(page)) != nil
        if keepDays == 0 || saved { remove(folder(page)) }
    }

    // MARK: Save Video As…

    /// Pages whose file the user saved elsewhere while a window still played the cached one: it goes when that window closes.
    private static var movedOut = Set<String>()                     // main thread only
    /// The saved file of a page and its title, without counting as a play.
    static func saved(_ page: URL) -> (file: URL, title: String)? {
        let dir = folder(page)
        guard let e = entry(dir), e.partial != true, case let f = video(dir, e), FileManager.default.fileExists(atPath: f.path) else { return nil }
        return (f, e.title)
    }
    /// A file name from a video's title: no slashes or colons, no leading dot, 120 characters at most.
    static func fileName(_ title: String) -> String {
        var t = title.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.newlines)).joined(separator: " ")
        t = t.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
        return t.isEmpty ? "Video" : String(t.prefix(120))
    }
    /// A whole copy at `dest`, made beside it first (on one APFS disk it shares the original's storage until either changes).
    static func copy(_ src: URL, to dest: URL) throws {
        let fm = FileManager.default, tmp = dest.deletingLastPathComponent().appendingPathComponent(".ffwd-\(UUID().uuidString).\(dest.pathExtension)")
        TempFiles.note(tmp); defer { TempFiles.done(tmp) }
        do {
            try fm.copyItem(at: src, to: tmp)
            if fm.fileExists(atPath: dest.path) { _ = try fm.replaceItemAt(dest, withItemAt: tmp) } else { try fm.moveItem(at: tmp, to: dest) }
        } catch { try? fm.removeItem(at: tmp); throw error }
    }
    /// Moves a page's saved video out of the cache to `dest` (replacing what the Save panel was allowed to replace). A window still
    /// playing it keeps its copy until it closes: on one disk that copy shares its storage with the new file, so nothing is doubled.
    @MainActor static func moveOut(_ page: URL, to dest: URL, playing: Bool) throws {
        guard let s = saved(page) else { throw CocoaError(.fileNoSuchFile) }
        try copy(s.file, to: dest)                              // complete beside the destination first: a failed copy never costs the cached file
        if playing { movedOut.insert(key(page)) } else { remove(folder(page)) }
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
        DispatchQueue.main.async {                                      // every waiter hears "no file", so a pending Save Video As never hangs
            let ws = waiters.removeValue(forKey: k) ?? []
            ws.forEach { $0(nil) }
        }
        stop(running { $0.removeValue(forKey: k) })
        lock.withLock { directTasks.removeValue(forKey: k) }?.cancel()
    }
    static func cancelAll() {
        running { d in let ps = Array(d.values); d.removeAll(); return ps }.forEach(stop)
        lock.withLock { let ts = Array(directTasks.values); directTasks.removeAll(); return ts }.forEach { $0.cancel() }
    }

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

    // MARK: servers that ignore Range (2026-12-18)

    /// AVFoundation streams an MP4 only from a server that answers byte ranges. One that sends the whole file instead (Cloudflare's
    /// static assets, python's http.server) fails after about 19 s (-11850, "byte range length mismatch"), so FFWD asks first,
    /// with a two-byte ranged GET: `.ranged` streams as before, `.whole` (200 and no Content-Range) is downloaded if it is a file.
    enum Probe: Equatable { case ranged, whole(type: String, length: Int64), other }
    /// URLSession may fetch it: https, or plain http to this Mac. The app's ATS exception covers media loads only (AVFoundation),
    /// so a plain-http host elsewhere keeps the old way (streamed, or "Can't open").
    static func canFetch(_ u: URL) -> Bool {
        u.scheme?.lowercased() == "https" || (u.scheme?.lowercased() == "http" && ["127.0.0.1", "localhost", "::1"].contains(u.host?.lowercased() ?? ""))
    }
    static func probe(_ u: URL) async -> Probe {
        guard canFetch(u) else { return .other }
        var r = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        r.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        r.setValue("identity", forHTTPHeaderField: "Accept-Encoding")     // some servers drop ranges only when they compress
        var answer: HTTPURLResponse?
        for again in 0..<4 {                                                // a server busy just now (429, 5xx) is asked again: its film isn't a web page
            guard let (bytes, resp) = try? await URLSession.shared.bytes(for: r) else { return .other }
            bytes.task.cancel()                                             // the headers only: a 200 would bring the whole file
            answer = resp as? HTTPURLResponse
            guard let code = answer?.statusCode, code == 429 || [500, 502, 503, 504].contains(code), again < 3 else { break }
            try? await Task.sleep(nanoseconds: 300_000_000 << UInt64(again))
        }
        guard let h = answer else { return .other }
        if h.statusCode == 206 || h.value(forHTTPHeaderField: "Content-Range") != nil { return .ranged }
        return h.statusCode == 200 ? .whole(type: (h.mimeType ?? "").lowercased(), length: h.expectedContentLength) : .other
    }
    /// A whole-file answer FFWD can keep and play from disk: an MP4 or QuickTime file (the cache keeps `video.mp4`). Never a
    /// page (yt-dlp reads those) or an HLS playlist (always fetched whole; AVFoundation streams it as before).
    static func keepable(_ p: Probe, _ u: URL) -> Bool {
        guard case .whole(let t, _) = p else { return false }
        let ext = u.pathExtension.lowercased()
        if t.contains("mpegurl") || ext == "m3u8" || t.hasPrefix("text/") || t.contains("html") { return false }
        if ["video/mp4", "video/quicktime", "video/x-m4v", "video/3gpp", "audio/mp4", "audio/x-m4a", "application/mp4"].contains(t) { return true }
        return ["mp4", "m4v", "mov", "m4a", "3gp"].contains(ext) && (t.isEmpty || t.contains("octet-stream") || t.hasPrefix("video/") || t.hasPrefix("audio/"))
    }

    private static var directTasks = [String: URLSessionTask]()     // under `lock`
    /// Why the last direct download of a page gave no file (main thread), for the window that asked.
    private(set) static var failure = [String: String]()
    /// Downloads a file whose server ignores Range into the page's folder as `video.mp4`, without yt-dlp and whatever the
    /// Settings switch says (it is the only way to play it). `progress` gets bytes so far and the total (-1 unknown) on the main
    /// thread; `done` the file, or nil with `failure[key]` saying why. Same caps as `fetch`: the size limit (4 GB at most) and 3 GB free.
    @MainActor static func download(_ src: URL, page: URL, title: String, expected: Int64, progress: @escaping (Int64, Int64) -> Void, done: @escaping (URL?) -> Void) {
        let k = key(page)
        if waiters[k] != nil { waiters[k]!.append(done); return }         // another window is fetching it already
        failure[k] = nil
        let maxBytes = limitGB == 0 ? 4_000_000_000 : min(4_000_000_000, Int64(limitGB) * 1_000_000_000)
        let free = (try? root.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0
        func fail(_ why: String) { Trace.log("webcache: direct \(why)"); failure[k] = why; done(nil) }
        if expected > maxBytes { fail(String(format: L("This video is too big to download (%@; the limit is %@)"), size(expected), size(maxBytes))); return }
        if free != 0, free < 3_000_000_000 + max(0, expected) { fail(L("Not enough free space to download this video")); return }
        Trace.log("webcache: direct \(k)")
        waiters[k] = [done]
        let dir = folder(page), out = dir.appendingPathComponent("video.mp4")
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let d = Direct(dest: out, max: maxBytes, progress: progress) { file, err, tooBig in
            Task.detached(priority: .utility) {
                let stillWanted = lock.withLock { directTasks.removeValue(forKey: k) } != nil
                // a file AVFoundation sees nothing in (an error page sent as 200) is not kept
                let tracks = file != nil && stillWanted ? ((try? await AVURLAsset(url: out).load(.tracks)) ?? []) : []
                let made = !tracks.isEmpty
                if made, let size = (try? out.resourceValues(forKeys: [.fileSizeKey]).fileSize) {
                    write(Entry(page: page.absoluteString, title: title, bytes: Int64(size), added: Date(), used: Date()), dir)
                    prune(keeping: dir)
                } else { try? FileManager.default.removeItem(at: dir) }
                Trace.log("webcache: direct made \(made) wanted \(stillWanted) error \(err.map { "\($0)" } ?? "none")")
                await MainActor.run {
                    if !made, stillWanted {
                        failure[k] = tooBig ? String(format: L("This video is too big to download (the limit is %@)"), size(maxBytes))
                            : file == nil ? L("Couldn't download this video") : L("Can't open this address")
                    }
                    if made, !enabled { movedOut.insert(k) }                // caching is off: the file goes when its window closes
                    let ws = waiters.removeValue(forKey: k) ?? []
                    ws.forEach { $0(made ? out : nil) }
                    NotificationCenter.default.post(name: changed, object: nil)
                }
            }
        }
        let s = URLSession(configuration: .ephemeral, delegate: d, delegateQueue: nil)
        let t = s.downloadTask(with: URLRequest(url: src, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30))
        lock.withLock { directTasks[k] = t }
        t.resume()
    }
    private static func size(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
    private final class Direct: NSObject, URLSessionDownloadDelegate {
        let dest: URL, max: Int64, progress: (Int64, Int64) -> Void, finish: (URL?, Error?, Bool) -> Void
        private var last = 0.0, tooBig = false, moved: URL?
        init(dest: URL, max: Int64, progress: @escaping (Int64, Int64) -> Void, finish: @escaping (URL?, Error?, Bool) -> Void) {
            self.dest = dest; self.max = max; self.progress = progress; self.finish = finish
        }
        func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten n: Int64, totalBytesExpectedToWrite e: Int64) {
            if n > max || e > max { tooBig = true; t.cancel(); return }       // also a server that gave no length up front
            let now = CACurrentMediaTime(); guard now - last > 0.25 else { return }; last = now
            DispatchQueue.main.async { [progress] in progress(n, e) }
        }
        func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo loc: URL) {
            guard let h = t.response as? HTTPURLResponse, (200..<300).contains(h.statusCode) else { return }
            try? FileManager.default.removeItem(at: dest)                   // `loc` is removed when this returns: move it now
            if (try? FileManager.default.moveItem(at: loc, to: dest)) != nil { moved = dest }
        }
        func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) {
            s.finishTasksAndInvalidate()                                    // the session held this delegate until now
            finish(moved, e, tooBig)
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

    /// Where a video track's pictures really end: the latest of its last few frames' times (B-frames come out of order) plus
    /// one frame. nil if the track can't say.
    private static func lastFrameEnd(_ t: AVAssetTrack) async -> CMTime? {
        guard t.canProvideSampleCursors, let c = t.makeSampleCursorAtLastSampleInDecodeOrder() else { return nil }
        var last = c.presentationTimeStamp
        for _ in 0..<32 { guard c.stepInDecodeOrder(byCount: -1) == -1 else { break }; last = max(last, c.presentationTimeStamp) }
        let fps = (try? await t.load(.nominalFrameRate)) ?? 0
        guard last.isNumeric, fps > 0 else { return nil }
        return last + CMTime(seconds: 1 / Double(fps), preferredTimescale: last.timescale)
    }

    /// Picture and sound files into one MP4, copied as they are.
    private static func join(_ files: [URL], to out: URL) async -> Bool {
        let comp = AVMutableComposition()
        for f in files {
            let a = AVURLAsset(url: f)
            guard let d = try? await a.load(.duration) else { return false }
            for t in (try? await a.load(.tracks)) ?? [] where t.mediaType == .video || t.mediaType == .audio {
                guard let ct = comp.addMutableTrack(withMediaType: t.mediaType, preferredTrackID: kCMPersistentTrackID_Invalid) else { return false }
                // the picture only as far as its last frame: a header can claim more (owner 2026-12-21: a YouTube video of 3:28 was
                // saved as 6:57, sound ending halfway; FFWD played 3:28, Quick Look and other apps showed the header's length)
                let len = t.mediaType == .video ? min(d, await lastFrameEnd(t) ?? d) : d
                do { try ct.insertTimeRange(CMTimeRange(start: .zero, duration: len), of: t, at: .zero) } catch { return false }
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

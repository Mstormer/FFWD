import Foundation
import CFFmpeg

/// Every FFmpeg open goes through here. A file is opened by path as before; an http(s) address is read through
/// `HTTPReader` (ranged GETs over URLSession), because the bundled FFmpeg is built without network support: its only
/// TLS on macOS is the deprecated SecureTransport. This is how a direct MKV link (Real-Debrid and the like) plays.
enum FFOpen {
    private static let lock = NSLock()
    private static var readers: [UnsafeMutableRawPointer: HTTPReader] = [:]   // keyed by the format context

    static func isRemote(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased() ?? "") }

    /// The same address, read only from what playback has already fetched (`RemoteStore`): hover pictures of a streaming
    /// file show wherever the bytes are on disk (played, or fetched ahead) and nothing elsewhere, with no request.
    static func cachedOnly(_ url: URL) -> URL {
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false); c?.fragment = offlineMark; return c?.url ?? url
    }
    static let offlineMark = "ffwd-cached-only"

    /// `avformat_open_input` for a path or an address; close with `close(_:)`.
    static func open(_ c: inout UnsafeMutablePointer<AVFormatContext>?, _ url: URL) -> Int32 {
        guard isRemote(url) else { return avformat_open_input(&c, url.path, nil, nil) }
        guard let reader = HTTPReader(url: url), let fc = avformat_alloc_context() else { return -1 }
        // (an address marked by `cachedOnly` makes a reader that never goes to the network)
        let size: Int32 = 64 * 1024
        guard let buf = av_malloc(Int(size)) else { avformat_free_context(fc); return -1 }
        let opaque = Unmanaged.passUnretained(reader).toOpaque()
        guard let pb = avio_alloc_context(buf.assumingMemoryBound(to: UInt8.self), size, 0, opaque, { o, b, n in
            Unmanaged<HTTPReader>.fromOpaque(o!).takeUnretainedValue().read(b!, Int(n))
        }, nil, { o, off, whence in
            Unmanaged<HTTPReader>.fromOpaque(o!).takeUnretainedValue().seek(off, whence)
        }) else { av_free(buf); avformat_free_context(fc); return -1 }
        fc.pointee.pb = pb
        fc.pointee.flags |= AVFMT_FLAG_CUSTOM_IO
        lock.lock(); readers[UnsafeMutableRawPointer(fc)] = reader; lock.unlock()
        c = fc
        // the extension helps the probe (a Real-Debrid link ends in the file's own name)
        let r = avformat_open_input(&c, url.lastPathComponent, nil, nil)
        if r < 0 { release(fc, pb) }      // a failed open frees the context itself, not our I/O
        return r
    }

    static func close(_ c: inout UnsafeMutablePointer<AVFormatContext>?) {
        guard let fc = c else { return }
        lock.lock(); let custom = readers[UnsafeMutableRawPointer(fc)] != nil; lock.unlock()
        let pb = custom ? fc.pointee.pb : nil
        avformat_close_input(&c)
        if custom { release(fc, pb) }
    }

    private static func release(_ fc: UnsafeMutablePointer<AVFormatContext>, _ pb: UnsafeMutablePointer<AVIOContext>?) {
        lock.lock(); let r = readers.removeValue(forKey: UnsafeMutableRawPointer(fc)); lock.unlock()
        r?.stop()
        if var p = pb { av_freep(&p.pointee.buffer); var q: UnsafeMutablePointer<AVIOContext>? = p; avio_context_free(&q) }
    }

    /// Whether FFmpeg finds any stream at the address (a page or a broken link: no).
    static func probes(_ url: URL) -> Bool {
        var c: UnsafeMutablePointer<AVFormatContext>?
        guard open(&c, url) >= 0, let fc = c else { return false }
        defer { close(&c) }
        return avformat_find_stream_info(fc, nil) >= 0 && fc.pointee.nb_streams > 0
    }
}

/// Reads an address by byte ranges: a window grows while reading goes forward (up to 4 MB a request) and the next
/// window is fetched in the background once half the current one is used, so steady playback doesn't wait on requests.
/// A seek starts over with a small window. Called on one FFmpeg thread at a time.
final class HTTPReader {
    let url: URL
    private(set) var size: Int64 = -1
    private var pos: Int64 = 0
    private var buf = Data(), bufStart: Int64 = 0
    private var chunk = 256 * 1024
    private var ahead: (start: Int64, task: URLSessionDataTask, done: DispatchSemaphore, box: Box)?
    private let session: URLSession
    private var stopped = false
    final class Box { var data: Data?; var total: Int64 = -1 }

    private let store: RemoteStore
    private let offline: Bool

    init?(url u: URL) {
        offline = u.fragment == FFOpen.offlineMark
        var c = URLComponents(url: u, resolvingAgainstBaseURL: false); c?.fragment = nil
        url = c?.url ?? u
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.httpAdditionalHeaders = ["Accept-Encoding": "identity"]
        session = URLSession(configuration: cfg)
        guard let st = offline ? RemoteStore.existing(url) : RemoteStore.open(url) else { session.invalidateAndCancel(); return nil }
        store = st
        if offline { size = st.size; guard size > 0 else { st.release(); return nil }; return }
        // the first window also tells the size; a server that doesn't answer ranges can't be read this way
        guard fill(at: 0) else { session.invalidateAndCancel(); st.release(); return nil }
    }

    func stop() { stopped = true; ahead?.task.cancel(); session.invalidateAndCancel(); store.release() }

    private func request(_ start: Int64, _ len: Int) -> (URLSessionDataTask, DispatchSemaphore, Box) {
        var r = URLRequest(url: url)
        r.setValue("bytes=\(start)-\(start + Int64(len) - 1)", forHTTPHeaderField: "Range")
        let done = DispatchSemaphore(value: 0), box = Box()
        let t = session.dataTask(with: r) { d, resp, _ in
            if let h = resp as? HTTPURLResponse, h.statusCode == 206 {
                box.data = d
                if let cr = h.value(forHTTPHeaderField: "Content-Range"), let tot = cr.split(separator: "/").last.flatMap({ Int64($0) }) { box.total = tot }
            }
            done.signal()
        }
        t.resume()
        return (t, done, box)
    }

    /// Makes `buf` start at `at`, from the prefetched window if it is that one.
    private func fill(at: Int64) -> Bool {
        if stopped { return false }
        if size >= 0, at >= size { return false }
        let box: Box
        if let a = ahead, a.start == at {
            a.done.wait(); box = a.box; ahead = nil
            chunk = min(chunk * 2, 4 << 20)
        } else {
            ahead?.task.cancel(); ahead = nil
            if at != bufStart + Int64(buf.count) { chunk = 256 * 1024 }       // a seek: start small
            let (_, done, b) = request(at, chunk); done.wait(); box = b
        }
        guard let d = box.data, !d.isEmpty else { return false }
        if box.total >= 0 { size = box.total; store.size = size }
        buf = d; bufStart = at
        store.write(d, at: at)
        return true
    }

    func read(_ out: UnsafeMutablePointer<UInt8>, _ n: Int) -> Int32 {
        if size >= 0, pos >= size { return AVERROR_EOF_VALUE }
        if pos < bufStart || pos >= bufStart + Int64(buf.count) {
            // fetched before (played, or a seek back): from disk, no request
            let k = store.loaded(from: pos, max: n)
            if k > 0, store.read(out, at: pos, count: k) { pos += Int64(k); return Int32(k) }
            guard !offline, fill(at: pos) else { return AVERROR_EOF_VALUE }
        }
        let off = Int(pos - bufStart), k = min(n, buf.count - off)
        buf.withUnsafeBytes { p in out.update(from: p.baseAddress!.assumingMemoryBound(to: UInt8.self) + off, count: k) }
        pos += Int64(k)
        // past half the window, reading forward: fetch the next one now
        let end = bufStart + Int64(buf.count)
        if ahead == nil, !stopped, !offline, off + k > buf.count / 2, size < 0 || end < size {
            let len = min(chunk * 2, 4 << 20)
            let (t, d, b) = request(end, len); ahead = (end, t, d, b)
        }
        return Int32(k)
    }

    func seek(_ off: Int64, _ whence: Int32) -> Int64 {
        if whence & 0x10000 != 0 { return size }               // AVSEEK_SIZE
        let base: Int64
        switch whence & 3 { case 0: base = 0; case 1: base = pos; case 2: guard size >= 0 else { return -1 }; base = size; default: return -1 }
        let p = base + off
        guard p >= 0 else { return -1 }
        pos = p
        return p
    }
}

/// The bytes of one address fetched so far: `stream.part` (sparse) in the address's web-video folder, with the loaded
/// ranges in its `info.json` (`WebCache.Entry`, `partial`). Shared by every reader of that address (sound and picture
/// demuxers, hover pictures). It follows the Web videos settings like any saved video: kept for "Keep downloads" (gone
/// when the window closes with "While the window is open" or with downloading off), counted against "Up to" and pruned
/// oldest first; once every byte is in, it becomes a whole saved video (`video.<ext>`) that opens from disk next time.
/// While it streams, at most the limit is held: past it the range farthest from the newest write is let go (F_PUNCHHOLE).
final class RemoteStore {
    private static let lock = NSLock()
    private static var open: [URL: RemoteStore] = [:]
    static var cap: Int64 { WebCache.limitGB > 0 ? Int64(WebCache.limitGB) * 1_000_000_000 : .max }
    struct Saved: Codable { var size: Int64; var ranges: [[Int64]] }

    let url: URL
    private let dir: URL, file: URL
    private let fd: Int32
    private let lk = NSLock()
    private var users = 0
    private var ranges: [(Int64, Int64)] = []      // sorted, merged, [start, end)
    private var _size: Int64 = -1
    private var added = Date()
    var size: Int64 {
        get { lk.lock(); defer { lk.unlock() }; return _size }
        // pieces kept from an earlier time are of another file if the server's size changed: start over
        set { lk.lock(); if _size > 0, newValue != _size { ranges = []; ftruncate(fd, 0) }; _size = newValue; lk.unlock() }
    }
    /// Folders of streams playing now: pruning leaves them alone.
    static func busyFolders() -> Set<URL> { lock.lock(); defer { lock.unlock() }; return Set(open.values.map(\.dir)) }

    private init?(url: URL) {
        dir = WebCache.folder(url)
        // never over a whole saved video: a YouTube page and its saved copy share a folder, and reading the page's address here
        // (the info panel did) put the page's bytes in place of the copy and then removed the folder while it played (owner 2026-12-21)
        if let e = WebCache.entry(dir), e.partial != true { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appendingPathComponent("stream.part")
        // pieces from an earlier time, if the folder holds a partial stream of this address
        let e = WebCache.entry(dir)
        let resumed = e?.partial == true ? (try? Data(contentsOf: dir.appendingPathComponent("ranges.json"))).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } : nil
        fd = Darwin.open(file.path, O_RDWR | O_CREAT | (resumed == nil ? O_TRUNC : 0), 0o600)
        guard fd >= 0 else { return nil }
        self.url = url
        if let r = resumed { _size = r.size; ranges = r.ranges.compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil }; added = e?.added ?? Date() }
    }

    static func open(_ url: URL) -> RemoteStore? {
        lock.lock(); defer { lock.unlock() }
        let s = open[url] ?? RemoteStore(url: url)
        open[url] = s; s?.users += 1
        return s
    }
    static func existing(_ url: URL) -> RemoteStore? {
        lock.lock(); defer { lock.unlock() }
        let s = open[url]; s?.users += 1; return s
    }
    /// The last reader closed: the pieces are kept as the settings say, or the folder goes.
    func release() {
        Self.lock.lock(); users -= 1; let last = users <= 0; if last { Self.open[url] = nil }; Self.lock.unlock()
        guard last else { return }
        Darwin.close(fd)
        lk.lock(); let r = ranges, n = _size; lk.unlock()
        let loaded = r.reduce(0) { $0 + $1.1 - $1.0 }
        guard WebCache.enabled, WebCache.keepDays != 0, loaded > 0 else { WebCache.remove(dir); return }
        let name = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        var e = WebCache.Entry(page: WebCache.key(url), title: name, bytes: loaded, added: added, used: Date())
        if n > 0, r.count == 1, r[0].0 == 0, r[0].1 >= n {
            // every byte is in: a whole saved video, played from disk next time
            let ext = url.pathExtension.isEmpty ? "mkv" : url.pathExtension.lowercased()
            let out = dir.appendingPathComponent("video." + ext)
            try? FileManager.default.removeItem(at: out)
            guard (try? FileManager.default.moveItem(at: file, to: out)) != nil else { WebCache.remove(dir); return }
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("ranges.json"))
            e.file = out.lastPathComponent
        } else {
            e.file = "stream.part"; e.partial = true
            if let d = try? JSONEncoder().encode(Saved(size: n, ranges: r.map { [$0.0, $0.1] })) { try? d.write(to: dir.appendingPathComponent("ranges.json"), options: .atomic) }
        }
        WebCache.save(e, dir)
        WebCache.prune()
        DispatchQueue.main.async { NotificationCenter.default.post(name: WebCache.changed, object: nil) }
    }

    func write(_ d: Data, at: Int64) {
        lk.lock(); defer { lk.unlock() }
        let ok = d.withUnsafeBytes { pwrite(fd, $0.baseAddress, d.count, off_t(at)) } == d.count
        guard ok else { return }
        add(at, at + Int64(d.count))
        var total = ranges.reduce(0) { $0 + $1.1 - $1.0 }
        let cap = Self.cap
        func lowDisk() -> Bool { var f = statfs(); return fstatfs(fd, &f) == 0 && Int64(f.f_bavail) * Int64(f.f_bsize) < 3_000_000_000 }
        while ranges.count > 1, total > cap || lowDisk() {
            let i = ranges.indices.max { abs(mid(ranges[$0]) - at) < abs(mid(ranges[$1]) - at) }!
            let r = ranges.remove(at: i); total -= r.1 - r.0
            var p = fpunchhole_t(fp_flags: 0, reserved: 0, fp_offset: off_t(r.0), fp_length: off_t(r.1 - r.0))
            _ = fcntl(fd, F_PUNCHHOLE, &p)
        }
    }
    private func mid(_ r: (Int64, Int64)) -> Int64 { (r.0 + r.1) / 2 }
    private func add(_ a: Int64, _ b: Int64) {
        var out: [(Int64, Int64)] = [], s = a, e = b, placed = false
        for r in ranges {
            if r.1 < s { out.append(r) }
            else if r.0 > e { if !placed { out.append((s, e)); placed = true }; out.append(r) }
            else { s = min(s, r.0); e = max(e, r.1) }
        }
        if !placed { out.append((s, e)) }
        ranges = out
    }
    func loaded(from pos: Int64, max n: Int) -> Int {
        lk.lock(); defer { lk.unlock() }
        guard let r = ranges.first(where: { $0.0 <= pos && pos < $0.1 }) else { return 0 }
        return Int(min(Int64(n), r.1 - pos))
    }
    func read(_ out: UnsafeMutablePointer<UInt8>, at: Int64, count: Int) -> Bool {
        lk.lock(); defer { lk.unlock() }
        return pread(fd, out, count, off_t(at)) == count
    }
}

/// AVERROR_EOF, which the C macro can't hand to Swift.
let AVERROR_EOF_VALUE: Int32 = -Int32(bitPattern: UInt32(UInt8(ascii: "E")) | UInt32(UInt8(ascii: "O")) << 8 | UInt32(UInt8(ascii: "F")) << 16 | UInt32(UInt8(ascii: " ")) << 24)

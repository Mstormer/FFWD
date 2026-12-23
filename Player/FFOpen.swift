import Foundation
import QuartzCore
import CFFmpeg

/// Every FFmpeg open goes through here. A file is opened by path as before; an http(s) address is read through
/// `HTTPReader` (ranged GETs over URLSession), because the bundled FFmpeg is built without network support: its only
/// TLS on macOS is the deprecated SecureTransport. This is how a direct MKV link (Real-Debrid and the like) plays.
/// Every reader of one address (picture, sound, probes, hover pictures) shares one `RemoteSource`, so its bytes come once.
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

    // MARK: stopping (any thread, never waits)

    /// Closing: every read of this context, the one waiting for the network now and all later ones, fails at once. The context
    /// must still be open (its FFDemux alive). A no-op for a file on disk.
    static func abort(_ c: UnsafeMutablePointer<AVFormatContext>) { reader(c)?.abort() }
    /// Seeking: as `abort`, until `resume` is called on the thread that reads. A picture or sound queue waiting for the old
    /// place comes free for the new one.
    static func interrupt(_ c: UnsafeMutablePointer<AVFormatContext>) { reader(c)?.interrupt(true) }
    static func resume(_ c: UnsafeMutablePointer<AVFormatContext>) {
        guard let r = reader(c) else { return }
        r.interrupt(false)
        if let pb = c.pointee.pb { pb.pointee.error = 0; pb.pointee.eof_reached = 0 }     // the failed read's marks
    }
    /// Its reads fail because of `interrupt` or `abort`: nothing more coming is not the end of the film. Ask on the thread that reads.
    static func stopped(_ c: UnsafeMutablePointer<AVFormatContext>) -> Bool { reader(c)?.halted ?? false }
    /// Around the demuxer's own seek (`av_seek_frame`). The first one of a Matroska file reads its index, and FFmpeg tries that only
    /// once: cut short by `interrupt`, every later seek would have to read its way there. So the first runs to its end; `abort` still stops it.
    static func seeking<T>(_ c: UnsafeMutablePointer<AVFormatContext>, _ f: () -> T) -> T {
        guard let r = reader(c) else { return f() }
        return r.whole(f)
    }
    /// Everything reading this address, an open still under way included (it has no context to name yet). Two windows on one
    /// address are both stopped: when a window closes with its player made, abort its contexts instead.
    static func abort(_ url: URL) { RemoteSource.abort(HTTPReader.plain(url)) }
    /// Quitting.
    static func abortAll() { RemoteSource.abort(nil) }

    private static func reader(_ c: UnsafeMutablePointer<AVFormatContext>) -> HTTPReader? { lock.withLock { readers[UnsafeMutableRawPointer(c)] } }

    // MARK: opening

    /// `avformat_open_input` for a path or an address; close with `close(_:)`.
    static func open(_ c: inout UnsafeMutablePointer<AVFormatContext>?, _ url: URL) -> Int32 {
        guard isRemote(url) else { return avformat_open_input(&c, url.path, nil, nil) }
        guard let reader = HTTPReader(url: url) else { return -1 }
        // (an address marked by `cachedOnly` makes a reader that never goes to the network)
        guard let fc = avformat_alloc_context() else { reader.stop(); return -1 }
        let size: Int32 = 64 * 1024
        guard let buf = av_malloc(Int(size)) else { avformat_free_context(fc); reader.stop(); return -1 }
        let opaque = Unmanaged.passUnretained(reader).toOpaque()
        guard let pb = avio_alloc_context(buf.assumingMemoryBound(to: UInt8.self), size, 0, opaque, { o, b, n in
            Unmanaged<HTTPReader>.fromOpaque(o!).takeUnretainedValue().read(b!, Int(n))
        }, nil, { o, off, whence in
            Unmanaged<HTTPReader>.fromOpaque(o!).takeUnretainedValue().seek(off, whence)
        }) else { av_free(buf); avformat_free_context(fc); reader.stop(); return -1 }
        fc.pointee.pb = pb
        fc.pointee.flags |= AVFMT_FLAG_CUSTOM_IO
        // FFmpeg's own loops (probing, resyncing) stop too, not only the read they are in
        fc.pointee.interrupt_callback = AVIOInterruptCB(callback: { o in Unmanaged<HTTPReader>.fromOpaque(o!).takeUnretainedValue().halted ? 1 : 0 }, opaque: opaque)
        lock.lock(); readers[UnsafeMutableRawPointer(fc)] = reader; lock.unlock()
        c = fc
        // the extension helps the probe (a Real-Debrid link ends in the file's own name)
        let r = avformat_open_input(&c, url.lastPathComponent, nil, nil)
        if r < 0 { release(fc, reader, pb) }      // a failed open frees the context itself, not our I/O
        else { reader.context = fc }
        return r
    }

    /// `avformat_find_stream_info`. A transport stream can list a track whose first packet comes well past where FFmpeg
    /// stops looking (DTS that starts 9 s in), and it stays unknown: with one, it reads on until the track says what it is.
    static func streamInfo(_ fc: UnsafeMutablePointer<AVFormatContext>) -> Int32 {
        if String(cString: fc.pointee.iformat.pointee.name) == "mpegts",
           (0..<Int(fc.pointee.nb_streams)).contains(where: { fc.pointee.streams[$0]!.pointee.codecpar.pointee.codec_type == AVMEDIA_TYPE_UNKNOWN }) {
            fc.pointee.probesize = 100 << 20                 // bytes
            fc.pointee.max_analyze_duration = 60 * 1_000_000   // microseconds
        }
        return avformat_find_stream_info(fc, nil)
    }

    static func close(_ c: inout UnsafeMutablePointer<AVFormatContext>?) {
        guard let fc = c else { return }
        guard let r = reader(fc) else { avformat_close_input(&c); return }
        let pb = fc.pointee.pb
        avformat_close_input(&c)
        release(fc, r, pb)
    }

    /// (The context is gone by now and another thread may have been given its memory for a new one: only our own entry goes.)
    private static func release(_ fc: UnsafeMutablePointer<AVFormatContext>, _ r: HTTPReader, _ pb: UnsafeMutablePointer<AVIOContext>?) {
        let k = UnsafeMutableRawPointer(fc)
        lock.withLock { if readers[k] === r { readers[k] = nil } }
        r.stop()
        if let p = pb { av_freep(&p.pointee.buffer); var q: UnsafeMutablePointer<AVIOContext>? = p; avio_context_free(&q) }
    }

    /// Whether FFmpeg finds any stream at the address (a page or a broken link: no). What it read stays at hand for a few
    /// seconds: the player opens the same address next, and asks for none of it again.
    static func probes(_ url: URL) -> Bool {
        var c: UnsafeMutablePointer<AVFormatContext>?
        guard open(&c, url) >= 0, let fc = c else { return false }
        defer { close(&c) }
        let ok = FFOpen.streamInfo(fc) >= 0 && fc.pointee.nb_streams > 0
        if ok { reader(fc)?.linger() }
        return ok
    }
}

/// One FFmpeg context's place in a `RemoteSource`. Read and moved on one FFmpeg thread at a time; stopped from any.
final class HTTPReader {
    let url: URL
    let offline: Bool
    fileprivate let source: RemoteSource
    /// Set once open, for the film's bytes a second (some containers tell their length only after probing). Used on the reading thread.
    fileprivate var context: UnsafeMutablePointer<AVFormatContext>?
    private var pos: Int64 = 0
    // under the source's lock
    fileprivate var at: Int64 = 0                  // where the last read was, and
    fileprivate var next: Int64 = 0                // where one that goes on from it starts
    fileprivate var run: Int64 = 0                 // bytes read since the last jump: how far ahead is worth fetching
    fileprivate var waiting = false, full = false
    fileprivate var pumped: Int64 = 0
    fileprivate var meter = (bytes: Int64(0), since: 0.0), eats = 0.0      // bytes a second it reads
    private let stops = Locked((aborted: false, interrupted: false, whole: false))
    fileprivate var halted: Bool { let s = stops.value; return s.aborted || s.interrupted && !s.whole }
    private var indexed = false                    // the first seek is done (the reading thread's own)

    /// The address without its fragment: one source, whoever asks.
    static func plain(_ u: URL) -> URL { var c = URLComponents(url: u, resolvingAgainstBaseURL: false); c?.fragment = nil; return c?.url ?? u }

    init?(url u: URL) {
        offline = u.fragment == FFOpen.offlineMark
        url = Self.plain(u)
        let began = CACurrentMediaTime()
        guard let s = RemoteSource.source(url, make: !offline) else { return nil }
        source = s
        guard s.attach(self, began) else { s.settle(); return nil }
        if offline ? s.size <= 0 : !s.ready(self) { stop(); return nil }
    }

    func stop() { abort(); source.detach(self) }
    func abort() { stops.mutate { $0.aborted = true }; source.wake() }
    func interrupt(_ on: Bool) { stops.mutate { $0.interrupted = on }; source.wake() }
    fileprivate func whole<T>(_ f: () -> T) -> T {
        if indexed { return f() }
        indexed = true; stops.mutate { $0.whole = true }; defer { stops.mutate { $0.whole = false } }
        return f()
    }
    fileprivate func linger() { source.linger() }
    /// Harnesses.
    func setRateForTest(_ r: Double) { source.byteRate = r }
    var statsForTest: String { let s = source.stats; return String(format: "link %.1f MB/s, first byte after %.0f ms, %d requests under way", s.speed / 1e6, s.trip * 1000, s.jobs) }

    func read(_ out: UnsafeMutablePointer<UInt8>, _ n: Int) -> Int32 {
        guard n > 0 else { return 0 }
        if let c = context, source.byteRate == 0, c.pointee.duration > 0, source.size > 0 {
            source.byteRate = Double(source.size) / (Double(c.pointee.duration) / Double(AV_TIME_BASE))
        }
        let r = source.read(self, out, at: pos, n)
        if r > 0 { pos += Int64(r) }
        return r
    }

    func seek(_ off: Int64, _ whence: Int32) -> Int64 {
        let size = source.size
        if whence & 0x10000 != 0 { return size }               // AVSEEK_SIZE
        let base: Int64
        switch whence & 3 { case 0: base = 0; case 1: base = pos; case 2: guard size >= 0 else { return -1 }; base = size; default: return -1 }
        let (p, over) = base.addingReportingOverflow(off)      // offsets come from the file
        guard !over, p >= 0 else { return -1 }
        pos = p
        return p
    }
}

/// The one fetcher of an address. Its readers say where they are; it keeps a stretch ahead of each on its way in, over a few
/// ranged requests at once (so a link with a long round trip still fills), and every byte goes to the `RemoteStore`, from where all
/// readers take it. A byte is asked for once: a request covers only what is neither there nor on its way.
/// After a jump the stretch starts small and grows with what is read, and requests for the place left behind are dropped, so the
/// new place has the link to itself; steadily read, it is 20 to 40 seconds of the film.
/// Drops, time-outs and 5xx answers are asked again with growing pauses; a reader fails only after `patience` without a byte.
final class RemoteSource: NSObject, URLSessionDataDelegate {
    private static let table = NSLock()
    private static var live: [URL: RemoteSource] = [:]
    private static var aborted: [URL: Double] = [:]            // when: an open begun before then fails
    private static var abortedAll = 0.0

    private final class Job {
        let task: URLSessionDataTask, start: Int64, asked: Int64, began: Double
        var end: Int64, got: Int64                              // what is still wanted of it, what is in
        init(_ t: URLSessionDataTask, _ a: Int64, _ b: Int64, _ now: Double) { task = t; start = a; got = a; end = b; asked = b; began = now }
    }

    let url: URL
    private let store: RemoteStore
    private let c = NSCondition()
    // under `c`
    private var session: URLSession!
    private var readers: [HTTPReader] = []
    private var jobs: [Job] = []
    private var closed = false, verified = false, broken = false
    private var _size: Int64 = -1, _byteRate = 0.0
    private weak var focus: HTTPReader?                         // the reader that jumped last has the link to itself for a moment
    private var focusUntil = 0.0
    private var lastByte = 0.0, fails = 0, strikes = 0, retryAt = 0.0, gentleUntil = 0.0
    private var speed = 0.0, trip = 0.05, meter = (bytes: 0, since: 0.0), extra = 0, late = 0.0, lateFrom = 0.0
    private var holds = 0
    /// Seconds a read waits with nothing coming in before it fails: while playing, and for the first answer.
    static var patience = 75.0, firstPatience = 20.0
    private static let farthest: Int64 = 1 << 50

    var size: Int64 { c.withLock { _size } }
    /// The film's bytes a second, once known.
    var byteRate: Double { get { c.withLock { _byteRate } } set { c.withLock { if newValue.isFinite, newValue > 0 { _byteRate = newValue } } } }
    /// Harnesses: bytes in, link speed, requests under way.
    var stats: (speed: Double, trip: Double, jobs: Int) { c.withLock { (speed, trip, jobs.count) } }

    // MARK: who reads

    /// The address's source, held until `attach`.
    fileprivate static func source(_ url: URL, make: Bool) -> RemoteSource? {
        func found() -> RemoteSource? {
            guard let s = live[url] else { return nil }
            return s.c.withLock { if s.broken || s.closed { return nil }; s.holds += 1; return s }
        }
        if let s = table.withLock(found) { return s }
        guard make, let st = RemoteStore.open(url) else { return nil }
        let new = RemoteSource(url, st)                         // outside the table's lock: it touches the disk, and abort() is called on the main thread
        let s = table.withLock { () -> RemoteSource in
            if let s = found() { return s }
            new.holds = 1; live[url] = new; return new
        }
        if s !== new { new.shut() }
        return s
    }

    private init(_ u: URL, _ st: RemoteStore) {
        url = u; store = st
        super.init()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15                      // without a byte; then it is asked again
        cfg.httpMaximumConnectionsPerHost = 6
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData; cfg.urlCache = nil
        cfg.httpAdditionalHeaders = ["Accept-Encoding": "identity"]
        let q = OperationQueue(); q.maxConcurrentOperationCount = 1; q.qualityOfService = .userInitiated
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: q)
    }

    fileprivate func attach(_ r: HTTPReader, _ began: Double) -> Bool {
        Self.table.lock(); defer { Self.table.unlock() }
        let late = Self.abortedAll > began || (Self.aborted[url] ?? 0) > began
        return c.withLock { holds = max(0, holds - 1); if closed || late { return false }; readers.append(r); return true }
    }

    fileprivate func detach(_ r: HTTPReader) {
        c.withLock {
            readers.removeAll { $0 === r }
            if !readers.contains(where: { !$0.offline }) { cancelJobs { _ in true } }     // nobody to read what they bring
        }
        settle()
    }
    /// Closes with the last reader.
    fileprivate func settle() {
        Self.table.lock()
        let last = c.withLock { readers.isEmpty && holds == 0 }
        if last, Self.live[url] === self { Self.live[url] = nil }
        Self.table.unlock()
        if last { shut() }
    }

    /// Stays for a few seconds with no reader.
    fileprivate func linger() {
        c.withLock { holds += 1 }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 8) { [self] in c.withLock { holds = max(0, holds - 1) }; settle() }
    }

    private func shut() {
        let first = c.withLock { () -> Bool in if closed { return false }; closed = true; cancelJobs { _ in true }; c.broadcast(); return true }
        guard first else { return }
        session.invalidateAndCancel()                           // lets go of this object, its delegate
        store.release()
    }

    fileprivate func wake() { c.withLock { c.broadcast() } }

    static func abort(_ url: URL?) {
        let now = CACurrentMediaTime()
        table.lock()
        if let url { aborted = aborted.filter { now - $0.value < 60 }; aborted[url] = now } else { abortedAll = now }
        let hit = live.values.filter { url == nil || $0.url == url }
        table.unlock()
        for s in hit { for r in s.c.withLock({ s.readers }) { r.abort() }; s.c.withLock { s.holds = 0 }; s.settle() }
    }

    // MARK: reading

    /// The first answer: it tells the size, and whether the server answers ranges at all. Asked for even when an earlier time's
    /// pieces hold the start: they are of another file if the size has changed.
    fileprivate func ready(_ r: HTTPReader) -> Bool {
        c.lock(); defer { c.unlock() }
        let began = CACurrentMediaTime()
        while true {
            if verified { return !broken }
            let now = CACurrentMediaTime()
            if broken || closed || r.halted || fails >= 4 || now - began > Self.firstPatience { return false }
            if jobs.isEmpty, now >= retryAt { start(0, store.gap(0, 1) == nil ? 1 : 512 << 10) }
            c.wait(until: Date(timeIntervalSinceNow: 0.1))
        }
    }

    fileprivate func read(_ r: HTTPReader, _ out: UnsafeMutablePointer<UInt8>, at pos: Int64, _ n: Int) -> Int32 {
        var since = 0.0
        while true {
            if r.halted { return AVERROR_EXIT_VALUE }
            if case let s = size, pos >= (s >= 0 ? s : Self.farthest) { return AVERROR_EOF_VALUE }
            let k = store.read(out, at: pos, max: n)
            if k > 0 { if !r.offline { took(r, pos, k, waited: since) }; return Int32(k) }
            if r.offline { return AVERROR_EOF_VALUE }           // hover pictures: only what is here
            c.lock()
            if broken || closed { c.unlock(); return AVERROR_IO_VALUE }
            let now = CACurrentMediaTime()
            if since == 0 { since = now; place(r, pos); r.waiting = true; pump() }
            // (a byte may have come between the look above and the lock: look again before waiting)
            if !r.halted, store.gap(pos, pos + 1) != nil { c.wait(until: Date(timeIntervalSinceNow: 0.5)) }
            let gone = CACurrentMediaTime() - max(since, lastByte) > Self.patience
            if r.halted || gone || broken { r.waiting = false } else { pump() }
            c.unlock()
            if gone { return AVERROR_IO_VALUE }
        }
    }

    /// `r` reads at `pos` now. A place nothing covers yet is a jump: the link is cleared for it.
    private func place(_ r: HTTPReader, _ pos: Int64) {
        defer { r.at = pos }
        guard pos != r.next else { return }
        r.next = pos; r.full = false
        if store.gap(pos, pos + 1) == nil || jobs.contains(where: { $0.start <= pos && pos < $0.end && pos - $0.got < near }) { return }
        r.run = 0; r.pumped = 0; r.meter = (0, 0)
        focus = r; focusUntil = CACurrentMediaTime() + 3
        let keep = readers.filter { !$0.offline && !$0.halted }.map { q -> (Int64, Int64) in let a = q === r ? pos : q.at; return (a, a + max(near, window(q))) }
        cancelJobs { j in j.end - j.got > self.near / 4 && !keep.contains { j.got < $0.1 && j.end > $0.0 } }
    }

    private func took(_ r: HTTPReader, _ pos: Int64, _ k: Int, waited since: Double) {
        c.lock(); defer { c.unlock() }
        let now = CACurrentMediaTime()
        place(r, pos)
        r.waiting = false
        r.next = pos + Int64(k); r.at = r.next; r.run += Int64(k)
        // read well past the start and still caught up with the network: the requests under way don't bring enough, one more (a server
        // can limit each connection; many short waits within a few seconds count as one long one does)
        if since > 0, r.run > 8 << 20 {
            if now - lateFrom > 5 { late = 0; lateFrom = now }
            late += now - since
            if late > 0.5 { extra = min(4, extra + 1); late = 0; lateFrom = now }
        }
        r.meter.bytes += Int64(k)
        if r.meter.since == 0 { r.meter = (0, now) } else if now - r.meter.since > 5 { r.eats = Double(r.meter.bytes) / (now - r.meter.since); r.meter = (0, now) }
        if r.run - r.pumped >= 256 << 10 || r.run < 1 << 20 { r.pumped = r.run; pump() }
    }

    // MARK: fetching (`c` held)

    /// What the link brings in about a tenth of a second: near enough to wait for rather than ask again.
    private var near: Int64 { min(2 << 20, max(512 << 10, Int64(min(speed, 1e10) * 0.1))) }
    private var block: Int64 { CACurrentMediaTime() < gentleUntil ? 4 << 20 : min(4 << 20, max(1 << 20, Int64(min(speed, 1e10) * 0.5))) }

    /// How far ahead of `r` to fetch.
    private func window(_ r: HTTPReader) -> Int64 {
        if let f = focus, f !== r, CACurrentMediaTime() < focusUntil, abs(f.at - r.at) > 64 << 20 { return r.waiting ? near / 2 : 0 }
        return min(goal(r), near + 4 * r.run)
    }
    private func goal(_ r: HTTPReader) -> Int64 {
        let film = _byteRate > 0 ? _byteRate : 2e6
        let rate = min(max(film, r.eats), film * 4)            // played faster, more
        return Int64(min(min(512e6, Double(store.room) / 2), max(8e6, rate * (speed > rate * 4 ? 30 : 40))))
    }
    private var most: Int {
        if CACurrentMediaTime() < gentleUntil { return 1 }
        return min(6, max(2, Int((min(1e9, speed * min(trip, 2)) * 2 / Double(block)).rounded(.up)) + 1) + extra)
    }

    private func pump() {
        let now = CACurrentMediaTime()
        guard !closed, !broken, verified, now >= retryAt else { return }
        let on = readers.filter { !$0.offline && !$0.halted }.sorted { ($0.waiting ? 0 : 1, $0 === focus ? 0 : 1) < ($1.waiting ? 0 : 1, $1 === focus ? 0 : 1) }
        store.near = on.map { ($0.at, goal($0)) }
        for r in on {
            let w = window(r), whole = w >= goal(r)
            let end = min(r.at + w, _size >= 0 ? _size : .max)
            var p = r.at, room = most
            if r.waiting, store.gap(p, p + 1) != nil {
                // the reader stands here with nothing: a request that will reach it only much later is cut short before it
                for j in jobs where j.start < p && p < j.end && p - j.got >= near { j.end = p }
                // no free request: the farthest gives way, never one another reader is waiting on (they would take turns cancelling); then one more
                if !jobs.contains(where: { $0.start <= p && p < $0.end }), jobs.count >= room {
                    let idle = jobs.filter { j in !on.contains { $0.waiting && j.start <= $0.at && $0.at < j.end } }
                    if let far = idle.max(by: { abs($0.got - p) < abs($1.got - p) }) { cancelJobs { $0 === far } } else { room = jobs.count + 1 }
                }
            }
            while p < end {
                if let j = jobs.first(where: { $0.start <= p && p < $0.end }) { p = j.end; continue }
                guard let g = store.gap(p, end) else { p = end; break }
                if g.0 > p { p = g.0; continue }
                var b = min(g.1, p + block)
                for j in jobs where j.start > p { b = min(b, j.start) }
                // the window's moving edge: worth a request only once it has moved a good piece, or read right to it
                if b == end, end != _size, !(r.waiting && p == r.at) {
                    if b - p < min(block / 2, w / 4) { break }
                }
                // filled once, it is topped up in one go when a third is used, so the network can rest in between
                if whole, r.full { if p - r.at > w / 3 * 2 { break }; r.full = false }
                guard jobs.count < room else { break }
                start(p, b); p = b
            }
            if whole, p >= end - block / 2 { r.full = true }
        }
    }

    private func start(_ a: Int64, _ b: Int64) {
        var q = URLRequest(url: url)
        q.setValue("bytes=\(a)-\(b - 1)", forHTTPHeaderField: "Range")
        let t = session.dataTask(with: q), now = CACurrentMediaTime()
        if jobs.isEmpty { meter = (0, now) }
        jobs.append(Job(t, a, b, now))
        t.resume()
    }
    private func cancelJobs(_ which: (Job) -> Bool) { jobs.removeAll { j in if which(j) { j.task.cancel(); return true }; return false } }
    private func job(_ t: URLSessionTask) -> Job? { jobs.first { $0.task === t } }

    /// A request that brought nothing: a pause, twice as long each time (several failing together count once).
    private func failed(_ why: String, after: Double = 0) {
        let now = CACurrentMediaTime()
        Trace.log("remote: \(why)")
        if now >= retryAt { fails += 1; retryAt = now + max(after, min(5, 0.25 * pow(2, Double(min(fails, 8) - 1)))) }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + (retryAt - now) + 0.005) { [weak self] in
            guard let self else { return }; c.withLock { self.pump(); self.c.broadcast() }
        }
    }
    private func give(up why: String) { Trace.log("remote: gave up, \(why)"); broken = true; cancelJobs { _ in true }; c.broadcast() }

    func urlSession(_ s: URLSession, dataTask t: URLSessionDataTask, didReceive resp: URLResponse, completionHandler go: @escaping (URLSession.ResponseDisposition) -> Void) {
        c.lock(); defer { c.unlock() }
        guard let j = job(t), let h = resp as? HTTPURLResponse else { go(.cancel); return }
        let now = CACurrentMediaTime()
        trip = trip * 0.7 + min(5, now - j.began) * 0.3
        // "bytes 0-524287/643304453"; the total can be "*"
        let range = h.value(forHTTPHeaderField: "Content-Range")?.split(whereSeparator: { " -/".contains($0) }) ?? []
        let total = range.count >= 2 ? range.last.flatMap { Int64($0) } : nil       // (a made-up one near Int64.max would overflow the sums)
        if let total, total > Self.farthest { go(.cancel); give(up: "an absurd size"); return }
        func no(_ why: String, hard: Bool) {
            go(.cancel); jobs.removeAll { $0 === j }
            strikes += 1
            if hard || !verified || strikes >= 4 { give(up: why) } else { failed(why) }
        }
        switch h.statusCode {
        case 206:
            if range.count == 4, let a = Int64(range[1]), a != j.start { no("another range than asked for", hard: false); return }
            if let total, total > 0 {
                if _size >= 0, total != _size, verified { store.size = total; no("the file changed size", hard: true); return }
                _size = total; store.size = total
            }
            verified = true; c.broadcast(); go(.allow)
        case 408, 429, 500...599:
            // busy: one request at a time for a while
            go(.cancel); jobs.removeAll { $0 === j }
            gentleUntil = now + 10
            failed("status \(h.statusCode)", after: min(10, max(0, h.value(forHTTPHeaderField: "Retry-After").flatMap { Double($0) } ?? 0)))
        case 416 where verified && _size < 0:                   // a server that never told the size: this is the end
            go(.cancel); jobs.removeAll { $0 === j }; _size = j.start; c.broadcast()
        default: no("status \(h.statusCode)", hard: false)     // 200: ranges ignored, the whole file would come
        }
    }

    func urlSession(_ s: URLSession, dataTask t: URLSessionDataTask, didReceive d: Data) {
        c.lock(); guard let j = job(t) else { c.unlock(); return }
        let at = j.got, n = Int(max(0, min(Int64(d.count), j.end - at)))      // never more than asked for, whatever comes
        c.unlock()
        if n > 0 { store.write(n == d.count ? d : d.prefix(n), at: at) }       // (this queue alone moves `got`)
        c.lock(); defer { c.unlock() }
        let now = CACurrentMediaTime()
        j.got = at + Int64(n); lastByte = now; fails = 0; strikes = 0
        meter.bytes += n
        if case let dt = now - meter.since, dt > 0.25 { let v = Double(meter.bytes) / dt; speed = speed == 0 ? v : speed * 0.6 + v * 0.4; meter = (0, now) }
        if j.got >= j.end {
            if j.end < j.asked { t.cancel() }                   // cut short; a whole one ends itself and its connection is used again
            jobs.removeAll { $0 === j }
            pump()
        }
        c.broadcast()
    }

    func urlSession(_ s: URLSession, task t: URLSessionTask, didCompleteWithError e: Error?) {
        c.lock(); defer { c.unlock() }
        guard let j = job(t) else { return }
        jobs.removeAll { $0 === j }
        if j.got - j.start >= min(64 << 10, j.asked - j.start) { Trace.log("remote: cut off after \(j.got - j.start) of \(j.end - j.start) bytes"); pump() }    // it did bring some: the rest at once; next to nothing, after a pause
        else { failed(e.map { "\(($0 as NSError).code)" } ?? "an empty answer") }
        c.broadcast()
    }
}

/// The bytes of one address fetched so far: `stream.part` (sparse) in the address's web-video folder, with the loaded
/// ranges in its `info.json` (`WebCache.Entry`, `partial`). Shared by every reader of that address (sound and picture
/// demuxers, hover pictures). It follows the Web videos settings like any saved video: kept for "Keep downloads" (gone
/// when the window closes with "While the window is open" or with downloading off), counted against "Up to" and pruned
/// oldest first; once every byte is in, it becomes a whole saved video (`video.<ext>`) that opens from disk next time.
/// While it streams, at most the limit is held: past it the stretch farthest from where it is read is let go (F_PUNCHHOLE), never one
/// about to be read. A disk that takes no more: the newest bytes are held in memory instead, so the film goes on.
final class RemoteStore {
    private static let lock = NSLock()
    private static var open: [URL: RemoteStore] = [:]
    private static var closing: [URL: URL] = [:]            // being put away (address: folder)
    private static let putAway = DispatchQueue(label: "ffwd.remote.store", qos: .utility)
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
        set { lk.lock(); if _size > 0, newValue != _size { ranges = []; ram = []; if !shut { ftruncate(fd, 0) } }; _size = newValue; lk.unlock() }
    }
    /// Folders of streams playing now: pruning leaves them alone.
    static func busyFolders() -> Set<URL> { lock.lock(); defer { lock.unlock() }; return Set(open.values.map(\.dir)).union(closing.values) }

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
        if let r = resumed {
            // only what the file can really hold: the list is read from disk
            _size = r.size; added = e?.added ?? Date()
            for p in r.ranges where p.count == 2 && p[0] >= 0 && p[0] < p[1] && p[1] <= r.size { add(p[0], p[1]) }
        }
        look()
    }

    static func open(_ url: URL) -> RemoteStore? {
        lock.lock()
        while closing[url] != nil { lock.unlock(); putAway.sync {}; lock.lock() }        // the last one is still writing its list
        defer { lock.unlock() }
        let s = open[url] ?? RemoteStore(url: url)
        open[url] = s; s?.users += 1
        return s
    }
    /// The last reader closed: the pieces are kept as the settings say, or the folder goes. Never on the main thread: a window
    /// closing must not wait for the disk.
    func release() {
        Self.lock.lock(); users -= 1; let last = users <= 0
        if last {
            Self.open[url] = nil; Self.closing[url] = dir
            Self.putAway.async { [self] in finish(); Self.lock.withLock { Self.closing[url] = nil }; WebCache.prune() }
        }
        Self.lock.unlock()
        if last, !Thread.isMainThread { Self.putAway.sync {} }
    }
    private func finish() {
        lk.lock(); shut = true; Darwin.close(fd); let r = ranges, n = _size; lk.unlock()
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
        DispatchQueue.main.async { NotificationCenter.default.post(name: WebCache.changed, object: nil) }
    }

    // MARK: bytes

    /// Where it is being read and how far ahead of that is wanted: what may not be let go.
    var near: [(Int64, Int64)] { get { lk.withLock { _near } } set { lk.withLock { _near = newValue } } }
    private var _near: [(Int64, Int64)] = []
    private var limit = Int64.max, sinceLook: Int64 = 0
    private var ram: [(at: Int64, d: Data)] = []                 // only while the disk takes nothing
    private var disk = true
    private var shut = false                                     // the file is closed: bytes still coming in must not go to whatever has its number next
    private static let ramLimit = 128 << 20
    /// Harnesses: as if the disk were full.
    static var diskFull = false
    /// How much can be held now.
    var room: Int64 { lk.withLock { disk ? limit : Int64(Self.ramLimit) } }

    /// The limit now: the setting, or far less with under 3 GB free (looked up every 16 MB, not at each write).
    private func look() {
        sinceLook = 0
        var f = statfs(); let low = fstatfs(fd, &f) == 0 && Double(f.f_bavail) * Double(f.f_bsize) < 3e9
        limit = low ? min(Self.cap, 300_000_000) : Self.cap
        disk = !Self.diskFull
    }

    func write(_ d: Data, at: Int64) {
        lk.lock(); defer { lk.unlock() }
        guard !shut else { return }
        sinceLook += Int64(d.count); if sinceLook > 16 << 20 { look() }
        if disk, d.withUnsafeBytes({ pwrite(fd, $0.baseAddress, d.count, off_t(at)) }) == d.count {
            add(at, at + Int64(d.count))
            trim(at)
        } else {
            disk = false                                        // tried again at the next look
            ram.append((at, d.withUnsafeBytes { Data(bytes: $0.baseAddress!, count: $0.count) }))     // a copy: the network's own buffers are far bigger
            var held = ram.reduce(0) { $0 + $1.d.count }
            while held > Self.ramLimit, let i = ram.indices.max(by: { far(ram[$0].at, at) < far(ram[$1].at, at) }) { held -= ram.remove(at: i).d.count }
        }
    }

    /// How far a place is from the nearest reader's stretch (0: in it).
    private func far(_ p: Int64, _ fallback: Int64) -> Int64 {
        (_near.isEmpty ? [(fallback, Int64(0))] : _near).map { p < $0.0 - 4 << 20 ? $0.0 - p : p > $0.0 + $0.1 ? p - $0.0 - $0.1 : 0 }.min() ?? 0
    }

    /// Past the limit the farthest stretches go, 16 MB at a time from a range's ends. The file's first 4 MB and short pieces (its index at
    /// the end) go last: hover pictures and the next open need them.
    private func trim(_ at: Int64) {
        var total = ranges.reduce(0) { $0 + $1.1 - $1.0 }
        let piece: Int64 = 16 << 20, head: Int64 = 4 << 20
        while total > limit {
            var best: (a: Int64, b: Int64, score: Int64)?
            for r in ranges {
                let lo = r.0 == 0 && r.1 > head ? head : r.0
                for (a, b) in [(lo, min(r.1, lo + piece)), (max(lo, r.1 - piece), r.1)] {
                    let d = min(far(a, at), far(b, at)); guard d > 0 else { continue }
                    let score = b - a < piece / 2 ? 1 : d + 1
                    if score > best?.score ?? 0 { best = (a, b, score) }
                }
            }
            guard let x = best else { return }                  // all of it is about to be read
            cut(x.a, x.b); total -= x.b - x.a
            // whole disk blocks only: anything else is refused and frees nothing
            let a = (x.a + 4095) / 4096 * 4096, b = x.b / 4096 * 4096
            guard b > a else { continue }
            var p = fpunchhole_t(fp_flags: 0, reserved: 0, fp_offset: off_t(a), fp_length: off_t(b - a))
            _ = fcntl(fd, F_PUNCHHOLE, &p)
        }
    }
    private func cut(_ a: Int64, _ b: Int64) {
        ranges = ranges.flatMap { r in r.1 <= a || r.0 >= b ? [r] : [(r.0, min(r.1, a)), (max(r.0, b), r.1)].filter { $0.0 < $0.1 } }
    }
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

    /// The first stretch of [a, b) that isn't here, or nil.
    func gap(_ a: Int64, _ b: Int64) -> (Int64, Int64)? {
        lk.lock(); defer { lk.unlock() }
        var p = a
        while p < b {
            if let r = ranges.first(where: { $0.0 <= p && p < $0.1 }) { p = r.1; continue }
            if let r = ram.first(where: { $0.at <= p && p < $0.at + Int64($0.d.count) }) { p = r.at + Int64(r.d.count); continue }
            var e = b
            for r in ranges where r.0 > p { e = min(e, r.0) }
            for r in ram where r.at > p { e = min(e, r.at) }
            return (p, e)
        }
        return nil
    }
    /// Up to `n` bytes from `pos` on, 0 when that byte isn't here.
    func read(_ out: UnsafeMutablePointer<UInt8>, at pos: Int64, max n: Int) -> Int {
        lk.lock(); defer { lk.unlock() }
        guard !shut else { return 0 }
        if let r = ranges.first(where: { $0.0 <= pos && pos < $0.1 }) {
            let k = Int(min(Int64(n), r.1 - pos)), got = pread(fd, out, k, off_t(pos))
            if got > 0 { return got }
            cut(pos, pos + Int64(k))                            // listed but gone from the disk: fetched again
        }
        guard let r = ram.first(where: { $0.at <= pos && pos < $0.at + Int64($0.d.count) }) else { return 0 }
        let off = Int(pos - r.at), k = min(n, r.d.count - off)
        r.d.withUnsafeBytes { p in out.update(from: p.baseAddress!.assumingMemoryBound(to: UInt8.self) + off, count: k) }
        return k
    }
}

/// AVERROR_EOF and AVERROR_EXIT, which the C macros can't hand to Swift, and AVERROR(EIO).
let AVERROR_EOF_VALUE = averror("E", "O", "F", " "), AVERROR_EXIT_VALUE = averror("E", "X", "I", "T"), AVERROR_IO_VALUE: Int32 = -EIO
private func averror(_ a: Unicode.Scalar, _ b: Unicode.Scalar, _ c: Unicode.Scalar, _ d: Unicode.Scalar) -> Int32 {
    -Int32(bitPattern: a.value | b.value << 8 | c.value << 16 | d.value << 24)
}

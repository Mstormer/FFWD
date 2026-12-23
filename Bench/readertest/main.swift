// The shared reader of a remote file (FFOpen.swift) against its local copy, on servers made by flaky.py.
//   readertest check url file scratch     every byte the same: two readers in step, jumps, the tail, then all of it from a third
//   readertest pace url MBps secs scratch  reads at a film's rate, a picture and a sound reader; longest wait, seconds ahead, memory
//   readertest abort url stall-file scratch abort, interrupt and resume, abort(url) while opening, all against a stalled server
//   readertest fails url scratch           an address that must fail: how long it takes, at the open or while reading
//   readertest index url stall-file scratch an interrupt during the first seek: the index is still there for the next
//   readertest disk url file scratch       the disk full (kept in memory), then a small limit (1 GB) with a film over it
import AppKit
import AVFoundation
import CFFmpeg
setvbuf(stdout, nil, _IOLBF, 0)
let A = CommandLine.arguments, url = URL(string: A[2])!
WebCache.rootOverride = URL(fileURLWithPath: A.last!); WebCache.enabled = true; WebCache.keepDays = 0; WebCache.limitGB = 10
var fails = 0
func check(_ ok: Bool, _ s: String) { print((ok ? "ok   " : "FAIL ") + s); if !ok { fails += 1 } }
func now() -> Double { CACurrentMediaTime() }
func done() -> Never { print(fails == 0 ? "ALL OK" : "failures: \(fails)"); exit(fails == 0 ? 0 : 1) }
func footprint() -> Double {
    var i = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
    _ = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
    return Double(i.phys_footprint) / 1e6
}
func stats() -> (Int64, Int) {
    let s = (try? String(contentsOf: URL(string: "/stats", relativeTo: url)!, encoding: .utf8)) ?? "0 0", p = s.split(separator: " "); return (Int64(p[0]) ?? 0, Int(p[1]) ?? 0)
}
/// `n` bytes from `at`, compared with the file; false on a difference or a short read.
func same(_ r: HTTPReader, _ fd: Int32, _ at: Int64, _ n: Int) -> Bool {
    guard r.seek(at, 0) == at else { return false }
    let a = UnsafeMutablePointer<UInt8>.allocate(capacity: 65536), b = UnsafeMutablePointer<UInt8>.allocate(capacity: 65536); defer { a.deallocate(); b.deallocate() }
    var p = at; let end = at + Int64(n)
    while p < end { let k = r.read(a, Int(min(65536, end - p))); if k <= 0 { print("read \(k) at \(p)"); return false }; if pread(fd, b, Int(k), p) != Int(k) || memcmp(a, b, Int(k)) != 0 { print("differs at \(p)"); return false }; p += Int64(k) }
    return true
}
switch A[1] {
case "check":
    let fd = open(A[3], O_RDONLY), size = lseek(fd, 0, SEEK_END); var t = now()
    guard let v = HTTPReader(url: url), let s = HTTPReader(url: url) else { check(false, "open"); done() }
    check(v.seek(0, 0x10000) == size, "size")
    print(String(format: "opened in %.2f s", now() - t))
    check(same(v, fd, size - 9000, 9000), "the tail"); var x = [UInt8](repeating: 0, count: 10); check(v.read(&x, 10) == AVERROR_EOF_VALUE, "then the end")
    check(v.seek(.max, 1) == -1 && v.seek(-5, 0) == -1, "absurd offsets refused")
    var ok = true; let g = DispatchGroup()
    DispatchQueue.global().async(group: g) { for i in 0..<20 where !same(s, fd, Int64(i) << 20, 1 << 20) { ok = false } }
    check(same(v, fd, 0, 20 << 20), "read in step"); g.wait(); check(ok, "and the other")
    var worst = 0.0, sum = 0.0
    for i in 0..<12 { let at = Int64((i * 7919 + 13) % 97) * (size - 4 << 20) / 97 + 17; t = now(); if !same(v, fd, at, 65536) { check(false, "jump \(i)") }; let d = now() - t; worst = max(worst, d); sum += d; _ = same(v, fd, at, 2 << 20) }
    print(String(format: "12 jumps: first 64 KB after %.0f ms on average, %.0f ms at most", sum / 12 * 1000, worst * 1000))
    let b0 = stats(); let third = HTTPReader(url: url)!; t = now()
    check(same(third, fd, 0, Int(size)), "all of it from a third reader"); let b1 = stats()
    print(String(format: "read %.0f MB in %.1f s; the server sent %.0f MB in all for a file of %.0f MB, %d requests", Double(size) / 1e6, now() - t, Double(b1.0) / 1e6, Double(size) / 1e6, b1.1)); _ = b0
    v.stop(); s.stop(); third.stop()
case "pace":
    let rate = Double(A[3])! * 1e6, secs = Double(A[4])!
    guard let v = HTTPReader(url: url), let s = HTTPReader(url: url) else { check(false, "open"); done() }
    v.setRateForTest(rate)
    let t0 = now(), m0 = footprint(); var peak = m0; let g = DispatchGroup(); let waits = Locked([0.0, 0.0]), behind = Locked([0.0, 0.0])
    for (i, r) in [v, s].enumerated() {
        DispatchQueue.global().async(group: g) {
            let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 65536); var got = 0.0
            while now() - t0 < secs {                              // a second of the film in hand, as a player has; the sound half a second behind
                let due = (now() - t0 + (i == 0 ? 1 : 0.5)) * rate
                if got >= due { usleep(4000); continue }
                let t = now(); let k = r.read(buf, 65536); if k <= 0 { waits.mutate { $0[i] = 999 }; return }; got += Double(k)
                if t - t0 > 3 { let w = now() - t; waits.mutate { $0[i] = max($0[i], w) } }
                behind.value[i] = (due - got) / rate
            }
        }
    }
    while g.wait(timeout: .now() + 0.5) == .timedOut { peak = max(peak, footprint()) }
    let b = stats(), played = rate * (secs + 1)
    print(String(format: "longest wait after 3 s: %.0f and %.0f ms; footprint %.0f → at most %.0f MB; server sent %.0f MB for %.0f read: %.1f s ahead; %d requests; %@", waits.value[0] * 1000, waits.value[1] * 1000, m0, peak, Double(b.0) / 1e6, played / 1e6, (Double(b.0) - played) / rate, b.1, v.statsForTest))
    check(waits.value.max()! < 0.9 && behind.value.max()! < 0.9, String(format: "never short of film (%.1f s behind at the end)", max(0, behind.value.max()!))); v.stop(); s.stop()
case "abort":
    let stall = A[3]; try? FileManager.default.removeItem(atPath: stall)
    func demux(_ t: CFFmpeg.AVMediaType) -> FFDemux { FFDemux(url: url, type: t)! }
    let v = demux(AVMEDIA_TYPE_VIDEO), a = demux(AVMEDIA_TYPE_AUDIO); v.reset(at: 0)      // (the index is read at the first seek)
    func reading(_ d: FFDemux) -> (DispatchSemaphore, Locked<Double>) {                  // reads on until it fails
        let done = DispatchSemaphore(value: 0), at = Locked(0.0)
        Thread { var p = av_packet_alloc(); while d.next(p!) { av_packet_unref(p) }; at.value = now(); av_packet_free(&p); done.signal() }.start()
        return (done, at)
    }
    FileManager.default.createFile(atPath: stall, contents: nil); usleep(300_000)
    var (d1, t1) = reading(v); let (d2, t2) = reading(a); sleep(2)
    var t = now(); FFOpen.interrupt(v.ctx); check(now() - t < 0.01, "interrupt returns at once")
    check(d1.wait(timeout: .now() + 2) == .success, String(format: "the picture's read came back after %.1f ms", (t1.value - t) * 1000))
    check(d2.wait(timeout: .now() + 0.5) == .timedOut, "the sound's still waits")
    try? FileManager.default.removeItem(atPath: stall)
    FFOpen.resume(v.ctx); t = now(); v.reset(at: 90); var p = av_packet_alloc()
    check(v.next(p!) && abs(Double(p!.pointee.pts) / 1000 - 90) < 11, String(format: "resumed: at 90 s after %.2f s", now() - t)); av_packet_unref(p)
    FileManager.default.createFile(atPath: stall, contents: nil); v.reset(at: 0); (d1, t1) = reading(v); usleep(1_500_000)
    t = now(); FFOpen.abort(v.ctx); FFOpen.abort(a.ctx); let took = now() - t
    check(d1.wait(timeout: .now() + 2) == .success, String(format: "abort: call %.2f ms, picture back after %.1f ms", took * 1000, (t1.value - t) * 1000)); _ = d2.wait(timeout: .now() + 2); check(t2.value > 0, "sound back too")
    check(!v.next(p!), "and reads nothing after"); av_packet_free(&p)
    let other = URL(string: A[2] + "?2")!, d3 = DispatchSemaphore(value: 0); let t3 = Locked(0.0)
    Thread { let r = FFOpen.probes(other); t3.value = r ? -1 : now(); d3.signal() }.start(); sleep(1)
    t = now(); FFOpen.abort(other); check(d3.wait(timeout: .now() + 2) == .success && t3.value > 0, String(format: "an open under way gives up %.1f ms after abort(url)", (t3.value - t) * 1000))
    try? FileManager.default.removeItem(atPath: stall)
case "index":                                                  // an interrupt while the first seek reads the Matroska index, without and with FFOpen.seeking
    let stall = A[3]
    for guarded in [false, true] {
        try? FileManager.default.removeItem(atPath: stall)
        let u = URL(string: A[2] + "?\(guarded)")!; var c: UnsafeMutablePointer<AVFormatContext>?
        guard FFOpen.open(&c, u) >= 0, let fc = c else { check(false, "open"); done() }
        func seek(_ t: Double) -> Int32 { let f = { av_seek_frame(fc, 0, Int64(t * 1000), AVSEEK_FLAG_BACKWARD) }; return guarded ? FFOpen.seeking(fc, f) : f() }
        FileManager.default.createFile(atPath: stall, contents: nil); usleep(300_000)
        let d = DispatchSemaphore(value: 0); Thread { _ = seek(60); d.signal() }.start(); usleep(700_000)
        FFOpen.interrupt(fc); let early = d.wait(timeout: .now() + 0.5) == .success; try? FileManager.default.removeItem(atPath: stall); if !early { d.wait() }
        FFOpen.resume(fc); let b0 = stats().0, t = now(); let r = seek(160); var p = av_packet_alloc(); let k = av_read_frame(fc, p!); let at = Double(p!.pointee.pts) / 1000; av_packet_free(&p)
        let s = String(format: "%@: later seek %d, read %d at %.1f s after %.2f s, %.0f MB", guarded ? "guarded" : "plain", r, k, at, now() - t, Double(stats().0 - b0) / 1e6)
        if guarded { check(r >= 0 && k >= 0 && abs(at - 160) < 2 && now() - t < 2, s) } else { print("     " + s) }
        FFOpen.close(&c)
    }
case "fails":
    var t = now()
    if let r = HTTPReader(url: url) {
        print(String(format: "opened in %.2f s", now() - t)); let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 65536); var n: Int64 = 0, k: Int32 = 0; t = now()
        repeat { k = r.read(buf, 65536); n += Int64(max(0, k)) } while k > 0
        check(k == AVERROR_IO_VALUE, String(format: "read %.0f MB, then error %d after %.1f s", Double(n) / 1e6, k, now() - t)); r.stop()
    } else { check(true, String(format: "refused after %.2f s", now() - t)) }
    print("server sent \(stats().0) bytes, \(stats().1) requests")
case "disk":
    let fd = open(A[3], O_RDONLY), size = lseek(fd, 0, SEEK_END)
    RemoteStore.diskFull = true
    var r = HTTPReader(url: url)!; let m = footprint()
    check(same(r, fd, 0, 400 << 20), "400 MB with the disk full"); print(String(format: "footprint %.0f → %.0f MB", m, footprint())); check(same(r, fd, 1 << 20, 8 << 20), "and back at the start"); r.stop()
    RemoteStore.diskFull = false; WebCache.limitGB = 1; WebCache.keepDays = 7
    r = HTTPReader(url: url)!; check(same(r, fd, 0, Int(size)), "all \(size >> 20) MB with a 1 GB limit")
    let part = WebCache.folder(url).appendingPathComponent("stream.part"); var st = stat(); stat(part.path, &st)
    check(st.st_blocks * 512 < 1_050_000_000, "the disk holds \(st.st_blocks * 512 / 1_000_000) MB"); check(same(r, fd, 100, 1 << 20), "the start is still right"); r.stop(); usleep(300_000)
    let e = WebCache.entry(WebCache.folder(url)); check(e?.partial == true && e!.bytes <= 1_000_000_000, "kept as partial, \((e?.bytes ?? 0) / 1_000_000) MB")
    try? FileManager.default.removeItem(at: WebCache.root)
case "dry":                                                    // readertest dry file:///film scratch : a read that takes 2.5 s while playing
    final class Slow: AudioSource {
        let s: AudioSource, at: Double; var did = false; init(_ s: AudioSource, _ at: Double) { self.s = s; self.at = at }
        var format: CMAudioFormatDescription { s.format }; var codecDelay: Double { s.codecDelay }
        func reset(at t: Double) { s.reset(at: t) }
        func next() -> CMSampleBuffer? { let b = s.next(); if !did, let b, CMSampleBufferGetPresentationTimeStamp(b).seconds > at { did = true; usleep(2_500_000) }; return b }
    }
    let (d, f) = FFAudioPlayback.open(url)!, q = DispatchQueue(label: "aq"), o = AudioOut(source: Slow(f, 4), queue: q)!; _ = d
    o.isMuted = true; var t0 = 0.0
    o.rejoinTime = { now() - t0 + o.latency }
    q.sync { o.reset(at: 0); t0 = now(); o.play() }
    var line = ""; while now() - t0 < 10 { usleep(500_000); line += o.heard.map { String(format: "%+.2f ", $0 - (now() - t0)) } ?? "- " }
    print("heard less the clock, every 0.5 s: " + line)
    let end = o.heard.map { $0 - (now() - t0) }; check(end.map { abs($0) < 0.35 } == true, "in step after running dry"); q.sync { o.stop() }
default: print("?")
}
done()

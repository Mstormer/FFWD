import AppKit
import AVFoundation
import VideoToolbox
// The converter (AirConvert): every picture once, at its time, whatever order the pieces are asked for.
//   zsh Bench/airconverttest/clips.sh DIR            makes the clips
//   zsh Bench/build-harness.sh airconverttest
//   airconverttest grid                              PieceGrid alone
//   airconverttest files CLIP…                       in order and shuffled against the source's own pictures; joins; colours
//   airconverttest storm CLIP                        a hundred seeks, then nothing left running
//   airconverttest manners CLIP                      stop, joined requests, close, small
//   airconverttest slow CLIP                         over 1080p and of 10 s or more, on a Mac that is too slow for it
//   airconverttest past CLIP                         one that says it is longer than it is
//   airconverttest app CLIP…                         chosen and made by AirPlaySession
//   airconverttest play CLIP…                        AVPlayer over the server: exact seeks beside joins
NSApplication.shared.setActivationPolicy(.prohibited)
setvbuf(stdout, nil, _IONBF, 0)
PlayerView.startMuted = true
AirPlaySession.loopbackOnly = true
var bad = 0
func check(_ ok: Bool, _ s: String) { if !ok { bad += 1 }; print(ok ? "  ok   " : "  FAIL ", s) }
func footprint() -> Int {
    var i = task_vm_info_data_t(), c = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
    _ = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(c)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &c) } }
    return Int(i.phys_footprint)
}
let peak = Locked(0)
Thread.detachNewThread { while true { let f = footprint(); peak.mutate { $0 = max($0, f) }; if f > 6 << 30 { print("MEMORY \(f >> 20) MB"); _exit(9) }; usleep(20_000) } }
func cpu() -> Double { var r = rusage(); getrusage(RUSAGE_SELF, &r); return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6 }
var seed: UInt64 = 0x9E3779B97F4A7C15
func rnd(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) % n }

/// What a picture is recognised by: a 32 x 18 grid of mean brightness (8-bit scale), and the number in its bars.
struct Look { var grid: [Float]; var bars: Int }
func look(_ px: CVPixelBuffer) -> Look {
    CVPixelBufferLockBaseAddress(px, .readOnly); defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
    let w = CVPixelBufferGetWidth(px), h = CVPixelBufferGetHeight(px), s = CVPixelBufferGetBytesPerRowOfPlane(px, 0), y = CVPixelBufferGetBaseAddressOfPlane(px, 0)!
    let t = CVPixelBufferGetPixelFormatType(px), two = [kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange].contains(t)
    let full = [kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange].contains(t)
    func mean(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> Float {
        let a = Int(x0 * Double(w)), b = max(a + 1, Int(x1 * Double(w))), c = Int(y0 * Double(h)), d = max(c + 1, Int(y1 * Double(h)))
        var sum = 0.0, n = 0.0
        for r in stride(from: c, to: d, by: max(1, (d - c) / 24)) { let row = y + r * s
            for x in stride(from: a, to: b, by: max(1, (b - a) / 24)) { sum += two ? Double(row.load(fromByteOffset: 2 * x, as: UInt16.self)) / 256 : Double(row.load(fromByteOffset: x, as: UInt8.self)); n += 1 } }
        let v = sum / n
        return Float(full ? 16 + v * 219 / 255 : v)
    }
    var g: [Float] = []
    for r in 0..<18 { for c in 0..<32 { g.append(mean(Double(c) / 32, Double(r) / 18, Double(c + 1) / 32, Double(r + 1) / 18)) } }
    var b = 0
    for k in 0..<12 { let x = Double(k + 2) / 16; if mean(x + 0.015, 0.52, x + 0.045, 0.605) > 120 { b |= 1 << k } }
    return Look(grid: g, bars: b)
}
func apart(_ a: Look, _ b: Look) -> Float { zip(a.grid, b.grid).reduce(0) { $0 + abs($1.0 - $1.1) } / Float(a.grid.count) }
func psnr(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> Double? {
    let w = CVPixelBufferGetWidth(a), h = CVPixelBufferGetHeight(a)
    guard w == CVPixelBufferGetWidth(b), h == CVPixelBufferGetHeight(b), CVPixelBufferGetPixelFormatType(a) == CVPixelBufferGetPixelFormatType(b), CVPixelBufferGetPixelFormatType(a) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange else { return nil }
    CVPixelBufferLockBaseAddress(a, .readOnly); CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(a, .readOnly); CVPixelBufferUnlockBaseAddress(b, .readOnly) }
    let p = CVPixelBufferGetBaseAddressOfPlane(a, 0)!.assumingMemoryBound(to: UInt8.self), q = CVPixelBufferGetBaseAddressOfPlane(b, 0)!.assumingMemoryBound(to: UInt8.self)
    let ps = CVPixelBufferGetBytesPerRowOfPlane(a, 0), qs = CVPixelBufferGetBytesPerRowOfPlane(b, 0)
    var e = 0
    for r in 0..<h { for x in 0..<w { let d = Int(p[r * ps + x]) - Int(q[r * qs + x]); e += d * d } }
    return e == 0 ? 99 : 10 * log10(255 * 255 * Double(w * h) / Double(e))
}

/// A source of the harness's own: only what the converter asks of one.
final class Film: AirSource {
    let url: URL, video: AirVideo, zero: Double, first: Double, duration: Double
    let copy: AirCopyTable? = nil, sounds: [AirSoundTrack] = [], chapters: [Chapter] = [], mkv: MKVFile? = nil, index: MediaIndex? = nil
    let times: [Double], looks: [Look], barred: Bool              // barred: its pictures carry their numbers
    var tags: [String?] = []
    init?(_ u: URL) {
        guard let v = FFVideo(url: u, forTV: true) else { return nil }
        var t: [Double] = [], l: [Look] = [], last = 0.0
        while let p = v.next() {
            guard t.last.map({ $0 < p.pts }) ?? true else { continue }
            if t.isEmpty { tags = colours(p.0) }
            t.append(p.pts); l.append(look(p.0)); last = p.dur }
        guard let a = t.first else { return nil }
        url = u; zero = v.demux.startSeconds; first = a; times = t; looks = l; barred = zip(l, l.dropFirst()).filter { $0.bars < $1.bars }.count > l.count * 9 / 10; duration = t[t.count - 1] - a + last
        video = AirVideo(codec: .other("test"), format: nil, coded: .init(width: Int32(v.width), height: Int32(v.height)), display: v.displaySize, fps: AirVideo.rate(1 / v.frameDuration), interlaced: false, rotated: false, doviProfile: nil)
    }
    func packets(track: Int) -> AirPackets? { nil }
    func close() {}
}
func colours(_ px: CVPixelBuffer) -> [String?] {
    [kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey, kCVImageBufferYCbCrMatrixKey].map { CVBufferCopyAttachment(px, $0, nil) as? String }
        + [kCVImageBufferMasteringDisplayColorVolumeKey, kCVImageBufferContentLightLevelInfoKey].map { (CVBufferCopyAttachment(px, $0, nil) as? Data).map { $0.map { String(format: "%02x", $0) }.joined() } }
}
let never = Locked(false)
func fetch(_ c: AirConvert, _ n: Int, _ stop: Locked<Bool> = never) -> Data? {
    var d = Data()
    if case .success = c.piece(n, stop: stop, { d.append($0) }) { return d }
    return nil
}
struct Shown { var pts: Int64; var look: Look; var px: CVPixelBuffer? }
let work = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("airconverttest-\(getpid())")
try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
/// Through AVAssetReader, each piece behind the init segment (put together, it stops after the first). `keep`: which pictures to hold on to.
func decode(_ c: AirConvert, _ pieces: [Data], keep: Set<Int64> = []) -> (pictures: [Shown], tags: [String?], size: CGSize)? {
    let each = pieces.map { one(c, $0, keep: keep) }
    guard let first = each.first ?? nil, each.allSatisfy({ $0 != nil }) else { return nil }
    return (each.flatMap { $0!.pictures }, first.tags, first.size)
}
func one(_ c: AirConvert, _ piece: Data, keep: Set<Int64>) -> (pictures: [Shown], tags: [String?], size: CGSize)? {
    let f = work.appendingPathComponent("\(rnd(1 << 30)).mp4"); try! (c.initSegment + piece).write(to: f)
    defer { try? FileManager.default.trashItem(at: f, resultingItemURL: nil) }
    let a = AVURLAsset(url: f)
    guard let t = a.tracks(withMediaType: .video).first, let r = try? AVAssetReader(asset: a) else { return nil }
    let deep = c.codecs.hasPrefix("hvc1.2")
    let o = AVAssetReaderTrackOutput(track: t, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: deep ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
    o.alwaysCopiesSampleData = false; r.add(o); r.startReading()
    // the reader counts from the file's first picture, which is where the piece's first fragment says it is
    var out: [Shown] = [], tags: [String?] = [], base: Int64?; let start = joins(piece).start
    while let s = o.copyNextSampleBuffer() { autoreleasepool {
        guard let px = CMSampleBufferGetImageBuffer(s) else { return }
        if out.isEmpty { tags = colours(px) }
        let q = CMTimeConvertScale(CMSampleBufferGetPresentationTimeStamp(s), timescale: 90000, method: .roundHalfAwayFromZero).value
        if base == nil { base = q }
        let p = q - base! + start
        out.append(Shown(pts: p, look: look(px), px: keep.contains(p) ? px : nil))
    } }
    guard r.status == .completed else { print("reader", r.error ?? "?"); return nil }
    return (out, tags, t.naturalSize)
}
/// moof decode times and lengths: every piece must start where the one before it ended.
func joins(_ d: Data) -> (start: Int64, end: Int64, parts: Int) {
    let b = [UInt8](d); var o = 0, first: Int64?, end: Int64 = 0, parts = 0
    func u32(_ i: Int) -> Int { Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3]) }
    while o + 8 <= b.count { let n = u32(o), t = String(bytes: b[(o + 4)..<(o + 8)], encoding: .ascii)!
        if t == "moof" { parts += 1
            var i = o + 8 + 16 + 8                                // mfhd, traf header
            while i < o + n { let m = u32(i), k = String(bytes: b[(i + 4)..<(i + 8)], encoding: .ascii)!
                if k == "tfdt" { let v = Int64(u32(i + 12)) << 32 | Int64(u32(i + 16)); if first == nil { first = v } else if v != end { return (-1, -1, parts) }; end = v }
                if k == "trun" { let c = u32(i + 12); for q in 0..<c { end += Int64(u32(i + 20 + 16 * q)) } }
                i += m }
        }
        o += n }
    return (first ?? -1, end, parts)
}

func gridTest() {
    for fps in [24000.0 / 1001, 30000.0 / 1001, 60000.0 / 1001, 60, 25, 23.976, 12.5, 0.2, 1000] {
        let dur = 7200.4, g = PieceGrid(fps: fps, seconds: 2, duration: dur, timescale: 90000), n = g.starts.count - 1
        check(g.starts[0] == 0 && zip(g.starts, g.starts.dropFirst()).allSatisfy { $0 < $1 } && g.starts[n] == Int64((dur * 90000).rounded()), String(format: "%.3f fps: %d pieces, rising, to the end", fps, n))
        guard fps < 61, fps > 1 else { continue }
        let pts = (0..<Int(dur * fps)).map { Int64((Double($0) / fps * 1000).rounded()) * 90 }          // as MKV rounds them, to a millisecond
        var all: [Int] = [], ok = true, k = 0
        for p in 0..<n {
            while k + 1 < pts.count, pts[k + 1] <= g.starts[p] { k += 1 }
            let l = g.lay(Array(pts[k..<min(pts.count, k + 200)]), piece: p)
            if l.first?.pts != g.starts[p] || l.last.map({ $0.pts + $0.dur }) != g.starts[p + 1] || zip(l, l.dropFirst()).contains(where: { $0.pts + $0.dur != $1.pts }) || l.contains(where: { $0.dur < 1 }) { ok = false }
            all += l.map { $0.picture + k }
        }
        check(ok && all == Array(pts.indices), "  every picture once, pieces join (\(all.count) of \(pts.count))")
    }
    // a variable rate with a 9 s hole
    var pts: [Int64] = [], t = 0.0
    while t < 30 { if !(6...15).contains(t) { pts.append(Int64(t * 90000)) }; t += Double(rnd(90) + 5) / 1000 }
    let g = PieceGrid(fps: 30, seconds: 2, duration: 30, timescale: 90000)
    var seen: Set<Int> = [], ok = true, still = 0
    for p in 0..<(g.starts.count - 1) {
        let k = pts.lastIndex { $0 <= g.starts[p] } ?? 0, l = g.lay(Array(pts[k...]), piece: p)
        ok = ok && l.first!.pts == g.starts[p] && l.last!.pts + l.last!.dur == g.starts[p + 1] && l.allSatisfy { $0.dur > 0 }
        for x in l.dropFirst() { ok = ok && pts[k + x.picture] == x.pts }
        if abs(pts[k + l[0].picture] - l[0].pts) > 1500 { still += 1 }
        seen.formUnion(l.map { $0.picture + k })
    }
    check(ok && still >= 4, "variable rate with a hole: own times kept, \(still) pieces start with the picture still up")
    check(pts.count - seen.count <= 2, "  \(pts.count - seen.count) of \(pts.count) pictures left out (within half a frame of a start)")
    let f = PieceGrid(fps: 120, seconds: 2, duration: 4, timescale: 90000), l = f.lay((0..<600).map { Int64($0) * 750 }, piece: 0)
    check(l.count == 120 && l.allSatisfy { $0.dur == 1500 }, "120 fps goes out as 60 (\(l.count) in two seconds)")
    check(PieceGrid(fps: .nan, seconds: 2, duration: .nan, timescale: 90000).starts.isEmpty && PieceGrid(fps: 30, seconds: 2, duration: 1e12, timescale: 90000).starts.isEmpty && PieceGrid(fps: 30, seconds: 2, duration: -1, timescale: 90000).starts.isEmpty, "impossible lengths give no grid")
}

func made(_ s: AirSource, _ from: Double = 0, small: Bool = false) -> AirConvert? {
    switch AirConvert.make(s, from: from, small: small, stop: never) {
    case .success(let c): return c
    case .failure(let e): print("  make:", e); return nil }
}

func filesTest(_ paths: [String]) {
    for p in paths { autoreleasepool {
        let url = URL(fileURLWithPath: p), name = url.lastPathComponent
        guard let s = Film(url) else { check(false, "\(name) opens"); return }
        let t0 = CACurrentMediaTime()
        guard let c = made(s) else { check(false, "\(name) converts"); return }
        let wait = CACurrentMediaTime() - t0, count = c.starts.count - 1
        let t1 = CACurrentMediaTime(); var order: [Data] = []
        for n in 0..<count { guard let d = fetch(c, n) else { check(false, "\(name) piece \(n)"); return }; order.append(d) }
        let spent = CACurrentMediaTime() - t1
        print(String(format: "%@ %.0fx%.0f %@ %@ %.2f fps, %d pieces, ready in %.2f s, then %.1fx, %.1f Mb/s of %d", name, c.size.width, c.size.height, c.codecs, c.range, c.fps, count, wait,
                     (c.starts[count] - (count > 1 ? c.starts[1] : 0)) / spent, Double(order.reduce(0) { $0 + $1.count }) * 8 / c.starts[count] / 1e6, c.rate.peak / 1_000_000))
        // shuffled, each cold or nearly: a converter started somewhere else, asked in random order
        guard let b = made(s, Double(rnd(100)) / 100 * c.starts[count]) else { check(false, "\(name) starts elsewhere"); return }
        if b.size == c.size { check(b.initSegment == c.initSegment, "one init segment wherever it starts") } else { print("       this time at \(Int(b.size.width))x\(Int(b.size.height))") }
        var mixed = [Data?](repeating: nil, count: count)
        for n in (0..<count).map({ ($0, rnd(1 << 20)) }).sorted(by: { $0.1 < $1.1 }).map(\.0) { mixed[n] = fetch(b, n) }
        b.close()
        guard mixed.allSatisfy({ $0 != nil }) else { check(false, "every piece in shuffled order"); return }
        let ends = order.map(joins), ends2 = mixed.map { joins($0!) }
        check(ends[0].start == 90000 && zip(ends, ends.dropFirst()).allSatisfy { $0.end == $1.start } && ends.map(\.end) == ends2.map(\.end) && ends.map(\.start) == ends2.map(\.start), "pieces join to the tick, in either order (\(ends.map { String($0.parts) }.joined(separator: " ")) fragments)")
        // what should be shown, from the source's own pictures
        let grid = PieceGrid(fps: s.video.fps, seconds: 2, duration: s.duration, timescale: 90000), ticks = s.times.map { Int64((($0 - s.first) * 90000).rounded()) }
        var want: [(Int, Int64)] = []
        for n in 0..<count { let k = ticks.lastIndex { $0 <= grid.starts[n] } ?? 0; want += grid.lay(Array(ticks[k...]), piece: n).map { ($0.picture + k, $0.pts + 90000) } }
        let heads = Set(want.indices.filter { grid.starts.contains(want[$0].1 - 90000) }.flatMap { [$0, $0 - 1] }.filter { $0 >= 0 }.map { want[$0].1 })
        guard let x = decode(c, order, keep: heads), let y = decode(b, mixed.map { $0! }) else { check(false, "\(name) decodes"); return }
        check(x.pictures.map(\.pts) == want.map(\.1), "\(x.pictures.count) pictures at the times they should have (\(want.count))")
        if let i = zip(x.pictures, want).enumerated().first(where: { $1.0.pts != $1.1.1 })?.offset { print("       first at \(i):", x.pictures[i].pts, "not", want[i].1) }
        check(y.pictures.map(\.pts) == x.pictures.map(\.pts), "the same times shuffled")
        if y.pictures.map(\.pts) != x.pictures.map(\.pts) || s.barred && zip(x.pictures, y.pictures).contains(where: { $0.look.bars != $1.look.bars }) { for n in 0..<count { let a = one(c, order[n], keep: [])?.pictures ?? [], d = one(b, mixed[n]!, keep: [])?.pictures ?? []
            if a.map(\.pts) != d.map(\.pts) || s.barred && zip(a, d).contains(where: { $0.look.bars != $1.look.bars }) {
                print("       piece \(n):", a.prefix(3).map { "\($0.look.bars)@\($0.pts - 90000)" }, a.count, "in order,", d.prefix(3).map { "\($0.look.bars)@\($0.pts - 90000)" }, d.count, "shuffled") } } }
        guard x.pictures.count == want.count, y.pictures.count == want.count else { return }
        let off = zip(x.pictures, want).map { apart($0.look, s.looks[$1.0]) }, off2 = zip(y.pictures, x.pictures).map { apart($0.look, $1.look) }
        let wrong = zip(x.pictures, want).filter { $0.look.bars != s.looks[$1.0].bars }.count, wrong2 = zip(y.pictures, x.pictures).filter { $0.look.bars != $1.look.bars }.count
        check((wrong == 0 || !s.barred) && off.max()! < (min(s.video.display.width, s.video.display.height) < 144 ? 6 : 3), String(format: "the source's own pictures: %d wrong bars, brightness off by %.2f at most", wrong, off.max()!))
        check((wrong2 == 0 || !s.barred) && off2.max()! < (order.contains { Double($0.count) > Double(c.rate.peak) / 5 } ? 3 : 1), String(format: "the same pictures shuffled: %d wrong bars, %.2f at most", wrong2, off2.max()!))
        let used = Set(want.map(\.0)).count
        if used != s.times.count { print("       \(used) of \(s.times.count) source pictures are sent") }
        print("       colours", s.tags.map { $0 ?? "-" }, "\n            to", x.tags.map { $0 ?? "-" })
        check(zip(s.tags, x.tags).enumerated().allSatisfy { $1.0 == nil || $1.0 == $1.1 || $0 == 1 && $1.1 == "ITU_R_709_2" }, "colour tags kept")
        // quality either side of a join
        let v = FFVideo(url: url, forTV: true)!; var step = 0.0, low = 99.0, k = 0, before: Double?
        let need = Dictionary(want.enumerated().filter { heads.contains($0.element.1) }.map { ($0.element.0, $0.offset) }, uniquingKeysWith: { a, _ in a })
        while let q = v.next() {
            guard k < s.times.count, abs(q.pts - s.times[k]) < 1e-9 else { continue }
            if let i = need[k], let px = x.pictures[i].px, let d = psnr(px, q.0) { low = min(low, d); if want[i].1 - 90000 > 0, grid.starts.contains(want[i].1 - 90000), let before { step = max(step, before - d) }; before = d }
            k += 1
        }
        if before != nil { check(step < 1 || low > 42, String(format: "at joins the picture drops %.2f dB at most (the worst is %.1f dB)", step, low)) }
        c.close()
    } }
    print("peak memory \(peak.value >> 20) MB")
}

func stormTest(_ p: String) {
    let s = Film(URL(fileURLWithPath: p))!, c = made(s)!, n = c.starts.count - 1
    let base = peak.value, group = DispatchGroup(), done = Locked((ok: 0, stopped: 0, failed: 0)); var old: Locked<Bool>?
    for i in 0..<100 {
        old?.value = i % 3 != 0 ? true : old!.value              // now and then the TV leaves the old one open
        let stop = Locked(false), k = rnd(n); old = stop
        DispatchQueue.global().async(group: group) {
            var bytes = 0
            let r = c.piece(k, stop: stop) { bytes += $0.count }
            done.mutate { d in if case .success = r { d.ok += 1 } else if case .failure(.cancelled) = r { d.stopped += 1 } else { d.failed += 1 } }
        }
        usleep(UInt32(rnd(60)) * 1000)
    }
    let r = group.wait(timeout: .now() + 20)
    check(r == .success && done.value.failed == 0, "a hundred seeks: \(done.value)")
    let t = CACurrentMediaTime(); check(fetch(c, 1) != nil, String(format: "then a piece in %.2f s", CACurrentMediaTime() - t))
    Thread.sleep(forTimeInterval: 2.5)
    let a = cpu(); Thread.sleep(forTimeInterval: 1); let idle = cpu() - a
    check(idle < 0.08, String(format: "nothing runs afterwards (%.0f%% of a core)", idle * 100))
    print("  memory: \(base >> 20) MB before, peak \(peak.value >> 20), now \(footprint() >> 20)")
}

func manners(_ p: String) {
    let s = Film(URL(fileURLWithPath: p))!; var c: AirConvert! = made(s), n = c.starts.count - 1
    // two ask for the same piece: made once, both get all of it
    let g = DispatchGroup(), got = Locked<[Data]>([])
    for _ in 0..<2 { DispatchQueue.global().async(group: g) { if let d = fetch(c, n - 1) { got.mutate { $0.append(d) } } } }
    g.wait(); check(got.value.count == 2 && got.value[0] == got.value[1], "two requests share one piece")
    // stop in the middle
    let stop = Locked(false); var parts = 0; let t = Locked(0.0)
    let r = c.piece(max(0, n - 3), stop: stop) { _ in parts += 1; t.value = CACurrentMediaTime(); stop.value = true }
    let took = CACurrentMediaTime() - t.value
    if case .failure(.cancelled) = r { check(took < 0.1, String(format: "a stopped piece returns in %.0f ms after %d fragment", took * 1000, parts)) } else { check(false, "a stopped piece") }
    // close while one waits
    let q = Locked(0.0); let w = DispatchGroup()
    w.enter(); DispatchQueue.global().async { _ = fetch(c, 0); q.value = CACurrentMediaTime(); w.leave() }
    usleep(5000); let t2 = CACurrentMediaTime(); c.close(); w.wait()
    check(q.value - t2 < 0.1, String(format: "close frees a waiting request in %.0f ms", max(0, q.value - t2) * 1000)); check(fetch(c, 0) == nil, "closed gives nothing")
    weak var gone = c; c = nil; let until = Date(timeIntervalSinceNow: 3); while gone != nil, Date() < until { usleep(20000) }
    check(gone == nil, "nothing keeps a closed converter")
    let small = made(s, small: true); check(small.map { max($0.size.width, $0.size.height) <= 1920 } ?? false, "small is \(small?.size ?? .zero)")
    let halt = Locked(true); if case .failure(.cancelled) = AirConvert.make(s, from: 0, small: false, stop: halt) { check(true, "make stops") } else { check(false, "make stops") }
    let other = made(s); check(other != nil && other!.piece(1, stop: never, { _ in }).isOK && small!.piece(1, stop: never, { _ in }).isOK, "two converters share the lane")
    n = 0
}
extension Result { var isOK: Bool { if case .success = self { return true }; return false } }

/// The source the app would use.
func real(_ u: URL) -> AirSource? {
    if let m = AirMKVTable(url: u) { return m }
    switch AirFFSource.open(u, copying: false, stop: never) {
    case .success(let f): return f
    case .failure(let e): print("  source:", e); return nil }
}
func playTest(_ paths: [String]) {
    for p in paths { autoreleasepool {
        let s = Film(URL(fileURLWithPath: p))!
        print(URL(fileURLWithPath: p).lastPathComponent)
        guard let own = real(s.url) else { check(false, "opens"); return }
        check(abs(own.first - s.first) < 0.001 && abs(own.duration - s.duration) < 3.5 / s.video.fps, String(format: "its source agrees: first %.4f (%.4f), %.3f s (%.3f), %.3f fps (%.3f)", own.first, s.first, own.duration, s.duration, own.video.fps, s.video.fps))
        guard let c = made(own), let st = AirStream(source: own, maker: c, audio: nil, texts: []), let v = AirPlayServer(loopbackOnly: true, respond: { [weak st] in st?.respond($0) }) else { check(false, "served"); return }
        let item = AVPlayerItem(url: v.address.appendingPathComponent("master.m3u8")), o = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: c.codecs.hasPrefix("hvc1.2") ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        item.add(o); let pl = AVPlayer(playerItem: item); pl.isMuted = true; pl.volume = 0
        func wait(_ s: Double, _ f: () -> Bool) -> Bool { let e = Date(timeIntervalSinceNow: s); while Date() < e { if f() { return true }; RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005)) }; return f() }
        guard wait(15, { item.status != .unknown }), item.status == .readyToPlay else { for q in ["master.m3u8", "v.m3u8", "a0.m3u8"] { if case .whole(let d)? = st.respond(AirRequest(path: q, fromHere: true, stop: never))?.body { print(String(decoding: d, as: UTF8.self)) } }; check(false, "ready: \(String(describing: item.error))"); v.stop(); st.close(); return }
        check(abs(item.duration.seconds - st.duration) < 0.05, String(format: "%.3f s long", item.duration.seconds))
        var right = 0, all = 0; let count = c.starts.count - 1, half = 0.5 / s.video.fps
        var targets: [Double] = (1..<max(2, count)).flatMap { [c.starts[$0] + half * 0.6, c.starts[$0] - half] }
        for _ in 0..<8 { targets.append(Double(rnd(1000)) / 1000 * st.duration * 0.98) }
        for i in targets.indices.reversed() { targets.swapAt(i, rnd(i + 1)) }
        for t in targets where t >= 0 && t < st.duration - half {
            all += 1
            // the picture on screen at t: the last one that starts at or before it
            let k = s.times.lastIndex { $0 - own.first <= t + 1e-4 } ?? 0
            var done = false; pl.seek(to: CMTime(seconds: t, preferredTimescale: 90000), toleranceBefore: .zero, toleranceAfter: .zero) { _ in done = true }
            guard wait(10, { done }) else { print("       seek to \(t) never ended"); continue }
            var seen = -1
            _ = wait(3) { if let px = o.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil) { seen = look(px).bars }; return seen == s.looks[k].bars }
            if seen == s.looks[k].bars || s.video.fps > 61 && seen + 1 == s.looks[k].bars { right += 1 } else { print(String(format: "       at %.4f: picture %d, not %d", t, seen, s.looks[k].bars)) }
        }
        check(right == all, "\(right) of \(all) exact seeks show the right picture")
        var back = false; pl.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { _ in back = true }; _ = wait(5) { back }
        let t0 = CACurrentMediaTime(); pl.play(); let whole = wait(st.duration + 8) { item.currentTime().seconds >= st.duration - 0.1 }
        check(whole && CACurrentMediaTime() - t0 < st.duration + 2.5, String(format: "plays through in %.1f s of %.1f", CACurrentMediaTime() - t0, st.duration))
        check((item.errorLog()?.events ?? []).isEmpty, "no errors logged \(item.errorLog()?.events.map { "\($0.errorStatusCode) \($0.errorComment ?? "")" } ?? [])")
        pl.replaceCurrentItem(with: nil); v.stop(); st.close()
    } }
}

/// A Mac that can't keep up, played by a delay on every picture.
func slowMac(_ p: String) {
    let s = Film(URL(fileURLWithPath: p))!, one = 1 / min(60, s.video.fps)
    AirKitchen.burden = { _ in one * 1.2 }
    var r = AirConvert.make(s, from: 0, small: false, stop: never)
    if case .failure(.tooSlow(let x)) = r { check(x < 1.5, String(format: "too slow at any size: %.2f times", x)) } else { check(false, "too slow at any size: \(r)") }
    AirKitchen.burden = { max($0.width, $0.height) > 1920 ? one : 0 }
    r = AirConvert.make(s, from: 0, small: false, stop: never)
    guard case .success(let c) = r else { check(false, "steps down: \(r)"); return }
    check(c.size.width == 1920, "steps down to \(c.size)")
    AirKitchen.burden = { _ in 0 }
    r = AirConvert.make(s, from: 0, small: false, stop: never)
    guard case .success(let d) = r, d.size.width > 1920 else { check(false, "goes out large: \(r)"); return }
    let calls = Locked(0); d.onSlow = { calls.mutate { $0 += 1 } }
    AirKitchen.burden = { _ in one * 1.1 }
    for n in 0..<min(6, d.starts.count - 1) { _ = fetch(d, n) }
    check(calls.value == 1, "falling behind while it plays is told once (\(calls.value))")
    AirKitchen.burden = { _ in 0 }; c.close(); d.close()
}

/// Pieces past the last picture of a file that says it is longer.
func pastEnd(_ p: String) {
    guard let s = real(URL(fileURLWithPath: p)), let c = made(s) else { check(false, "opens"); return }
    let n = c.starts.count - 1
    for k in [n - 1, n / 2, n - 2, n - 1] { let t = CACurrentMediaTime(); check(fetch(c, k) != nil, String(format: "piece %d of %d in %.2f s", k, n, CACurrentMediaTime() - t)) }
    c.close()
}

/// The app's own way in: plan, source and maker chosen by AirPlaySession.
func appTest(_ paths: [String]) {
    AirPlaySession.converter = AirPlaySession.conversion
    for p in paths {
        let u = URL(fileURLWithPath: p), t = CACurrentMediaTime()
        switch AirPlaySession.stream(u, AirOptions(from: 3), stop: never) {
        case .success(let st):
            let m = st.respond(AirRequest(path: "master.m3u8", fromHere: true, stop: never)).flatMap { a -> String? in if case .whole(let d) = a.body { return String(decoding: d, as: UTF8.self) }; return nil } ?? ""
            var d = Data(), live = false
            if case .live(let f)? = st.respond(AirRequest(path: "v1.m4s", fromHere: true, stop: never))?.body { live = true; _ = f { d.append($0) } }
            check(live && d.count > 1000 && m.contains("hvc1"), String(format: "%@ is converted, up in %.2f s", u.lastPathComponent, CACurrentMediaTime() - t))
            st.close()
        case .failure(let e): check(false, "\(u.lastPathComponent): \(e)") }
    }
}

let a = Array(CommandLine.arguments.dropFirst())
switch a.first {
case "grid": gridTest()
case "files": filesTest(Array(a.dropFirst()))
case "storm": stormTest(a[1])
case "manners": manners(a[1])
case "slow": slowMac(a[1])
case "past": pastEnd(a[1])
case "app": appTest(Array(a.dropFirst()))
case "play": playTest(Array(a.dropFirst()))
default: print("grid | files CLIP… | storm CLIP | slow CLIP | play CLIP…"); exit(2)
}
try? FileManager.default.trashItem(at: work, resultingItemURL: nil)
print(bad == 0 ? "all passed" : "\(bad) FAILED"); exit(bad == 0 ? 0 : 1)

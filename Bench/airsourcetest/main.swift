import AppKit
import AVFoundation
import CFFmpeg
import CryptoKit
// AirFFSource (files FFmpeg reads, for AirPlay), through the real AirCopy, AirStream and AirPlayServer, on this Mac only.
//   zsh Bench/airsourcetest/clips.sh SOURCES DIR            makes the clips
//   zsh Bench/airstream/build.sh Bench/airsourcetest/airsourcetest Bench/airsourcetest/main.swift
//   airsourcetest pieces FILE|URL [skip N]        every piece in order and shuffled: same bytes, joins, sizes; every picture as in the file (by ffmpeg and by macOS)
//   airsourcetest play FILE|URL LOOP              AVPlayer, muted: 24 exact seeks by the burnt-in number (LOOP: the count starts again; 0: none, by the picture itself)
//   airsourcetest sound FILE|URL                  every track's packets against ffprobe's, and again from random places
//   airsourcetest expect FILE|URL none|noindex|broken|unreadable [interlaced|progressive]      what isn't copied, and why
//   airsourcetest net URL                         one byte once; close and stop during a wait (server.py, which can stall)
//   airsourcetest evil FILE [SEED]                60 damaged copies
// The bit readers alone, under the address sanitizer: nal/main.swift
NSApplication.shared.setActivationPolicy(.prohibited)
setvbuf(stdout, nil, _IOLBF, 0)
av_log_set_level(AV_LOG_QUIET)
Library.testFile = FileManager.default.temporaryDirectory.appendingPathComponent("libtest-\(getpid()).json")
AirPlaySession.loopbackOnly = true
let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "source test")
let args = CommandLine.arguments
guard args.count > 1 else { print("usage: airsourcetest pieces|play|sound|expect|net …"); exit(2) }
let mode = args[1]; var file: URL = args.count > 2 ? args[2].hasPrefix("http") ? URL(string: args[2])! : URL(fileURLWithPath: args[2]) : URL(fileURLWithPath: "/")
let temp = FileManager.default.temporaryDirectory.appendingPathComponent("airsourcetest-\(getpid())")
try! FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
var failures = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok   " : "FAIL ", what); if !ok { failures += 1 } }
func finish() -> Never {
    try? FileManager.default.trashItem(at: temp, resultingItemURL: nil)
    print(failures == 0 ? "ALL OK" : "\(failures) FAILED", mode, file.lastPathComponent); exit(failures == 0 ? 0 : 1)
}
func now() -> Double { CACurrentMediaTime() }
func footprint() -> Double {
    var i = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
    _ = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
    return Double(i.phys_footprint) / 1e6
}
Thread.detachNewThread { while true { if footprint() > 4000 { print("FAIL  over 4 GB"); exit(9) }; usleep(50_000) } }
func run(_ tool: String, _ a: [String]) -> String {
    let p = Process(), o = Pipe()
    p.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/" + tool)
    p.arguments = a; p.standardOutput = o; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
    try! p.run()
    let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return String(decoding: d, as: UTF8.self)
}
func be(_ d: Data, _ o: Int, _ n: Int) -> Int { d[d.startIndex + o..<d.startIndex + o + n].reduce(0) { $0 << 8 | Int($1) } }
/// First decode time, and every sample's (length, offset to its show time, size).
func fragment(_ d: Data) -> (tfdt: Int, list: [(dur: Int, cts: Int, size: Int)]) {
    let t = d.range(of: Data("tfdt".utf8))!.upperBound - d.startIndex, r = d.range(of: Data("trun".utf8))!.upperBound - d.startIndex, n = be(d, r + 4, 4)
    return (be(d, t + 4, 8), (0..<n).map { i in let o = r + 12 + i * 16; return (be(d, o, 4), Int(Int32(truncatingIfNeeded: be(d, o + 12, 4))), be(d, o + 4, 4)) })
}
func openSource() -> AirFFSource {
    let t = now()
    switch AirFFSource.open(file, copying: true, stop: Locked(false)) {
    case .failure(let f): print("FAIL  open:", f); failures += 1; finish()
    case .success(let s):
        print(String(format: "      %@: opened in %.0f ms; first %.4f, zero %.4f, %.3f s, %.3f fps, %dx%d%@, %d sounds, %@", s.container, (now() - t) * 1000, s.first, s.zero, s.duration, s.video.fps, s.video.coded.width, s.video.coded.height, s.video.interlaced ? " interlaced" : "", s.sounds.count, s.copy == nil ? "NOT copied" : "\(s.copy!.cuts.count) pieces"))
        return s
    }
}
/// md5 of every picture's luma as ffmpeg decodes it.
func lumas(_ path: String) -> [String] {
    run("ffmpeg", ["-v", "error", "-i", path, "-map", "0:v:0", "-vf", "extractplanes=y", "-fps_mode", "passthrough", "-f", "framemd5", "-"]).split(separator: "\n").filter { !$0.hasPrefix("#") }.map { String($0.split(separator: ",").last!.trimmingCharacters(in: .whitespaces)) }
}
/// The same as macOS decodes it, 8-bit only.
func systemLumas(_ u: URL) -> (list: [String], times: [Double], error: String) {
    let a = AVURLAsset(url: u), t = a.tracks(withMediaType: .video)[0], r = try! AVAssetReader(asset: a)
    let o = AVAssetReaderTrackOutput(track: t, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]); r.add(o); r.startReading()
    var out: [String] = [], times: [Double] = []
    while let s = o.copyNextSampleBuffer() {
        guard let px = CMSampleBufferGetImageBuffer(s) else { continue }
        times.append(CMSampleBufferGetPresentationTimeStamp(s).seconds)
        out.append(luma(px))
    }
    return (out, times, r.error.map { "\($0)" } ?? "")
}
func luma(_ px: CVPixelBuffer) -> String {
    CVPixelBufferLockBaseAddress(px, .readOnly); defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
    let w = CVPixelBufferGetWidth(px), h = CVPixelBufferGetHeight(px), row = CVPixelBufferGetBytesPerRowOfPlane(px, 0), b = CVPixelBufferGetBaseAddressOfPlane(px, 0)!
    var m = Insecure.MD5(); for y in 0..<h { m.update(bufferPointer: UnsafeRawBufferPointer(start: b + y * row, count: w)) }
    return m.finalize().map { String(format: "%02x", $0) }.joined()
}
/// The burnt-in picture number (see Bench/airspike).
func barcode(_ px: CVPixelBuffer) -> Int {
    CVPixelBufferLockBaseAddress(px, .readOnly); defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
    let sx = Double(CVPixelBufferGetWidthOfPlane(px, 0)) / 3840, row = CVPixelBufferGetBytesPerRowOfPlane(px, 0), base = CVPixelBufferGetBaseAddressOfPlane(px, 0)!
    func y(_ x: Double, _ yy: Double) -> UInt8 { base.load(fromByteOffset: Int(yy * sx) * row + Int(x * sx), as: UInt8.self) }
    return (0..<16).reduce(0) { let x = 1968 + Double($1) * 96; return y(x, 624) > y(x, 672) ? $0 | 1 << $1 : $0 }
}

switch mode {
case "pieces":
    let s = openSource()
    guard let table = s.copy, let m = AirCopy(s) else { check(false, "copied"); finish() }
    // the first picture as FFWD's own player shows it
    if !FFOpen.isRemote(file), let v = FFVideo(url: file, threads: false), let p = v.next() { check(abs(p.pts - s.first) < 0.6 / s.video.fps, String(format: "FFWD shows its first picture at %.4f, the source says %.4f", p.pts, s.first)) }
    let n = m.starts.count - 1, stop = Locked(false)
    func piece(_ i: Int) -> Data? { var d: Data?; let r = m.piece(i, stop: stop) { d = $0 }; if case .failure(let f) = r { print("      piece", i, f) }; return d }
    var all: [Data] = [], slow = 0.0, spent = 0.0
    for i in 0..<n { let t = now(); guard let d = piece(i) else { check(false, "piece \(i) of \(n)"); finish() }; slow = max(slow, now() - t); spent += now() - t; all.append(d) }
    print(String(format: "      %d pieces, %.0f ms each, slowest %.0f; lengths %.2f to %.2f s; lead %d; %@ %@; cuts at \(m.starts.prefix(9).map { ($0 * 100).rounded() / 100 })", n, spent / Double(n) * 1000, slow * 1000, zip(m.starts.dropFirst(), m.starts).map { $0 - $1 }.min()!, zip(m.starts.dropFirst(), m.starts).map { $0 - $1 }.max()!, m.lead, m.codecs, m.range))
    let order = Array(0..<n).shuffled(), differ = Locked(0)
    DispatchQueue.concurrentPerform(iterations: n) { k in if piece(order[k]) != all[order[k]] { differ.mutate { $0 += 1 } } }
    check(differ.value == 0, "asked for shuffled and at once: \(differ.value) differ")
    let f = all.map(fragment), ts = Int(table.timescale)
    check(zip(f, f.dropFirst()).allSatisfy { a, b in a.tfdt + a.list.reduce(0) { $0 + $1.dur } == b.tfdt }, "every piece begins where the one before ends")
    let over = f.reduce(0) { $0 + $1.list.filter { $0.cts < 0 }.count }
    print("      pictures decoded after they are due: \(over); shortest \(f.flatMap { $0.list.map(\.dur) }.min()!), longest \(f.flatMap { $0.list.map(\.dur) }.max()!) of \(ts)")
    var shown: [Int] = []; for x in f { var t = x.tfdt; for p in x.list { shown.append(t + p.cts); t += p.dur } }
    check(shown.min()! == m.lead * ts, "the first picture is at \(m.lead) s: \(Double(shown.min()!) / Double(ts))")
    let said = (0..<n).map { table.bytes(ofPiece: $0) }
    check(zip(said, all).allSatisfy { $0 >= $1.count }, String(format: "stated sizes hold every piece (%.2f to %.2f times)", zip(said, all).map { Double($0) / Double($1.count) }.min()!, zip(said, all).map { Double($0) / Double($1.count) }.max()!))
    let u = temp.appendingPathComponent("whole.mp4"); try! all.reduce(into: m.initSegment) { $0.append($1) }.write(to: u)
    if all.reduce(0, { $0 + $1.count }) < 40_000_000 {
        let local = args.count > 4 && args[3] == "as" ? args[4] : file.path
        let want = lumas(local), got = lumas(u.path)
        let drop = want.count - got.count
        check(drop >= 0 && Array(want.dropFirst(drop)) == got, "ffmpeg: \(got.count) pictures, each as in the file (\(want.count), \(drop) left out at the start)")
        if s.video.codec == .h264 || m.codecs.hasPrefix("hvc1.1.") {
            let mac = systemLumas(u)
            check(mac.list == got, "macOS decodes them the same: \(mac.list.count), \(zip(mac.list, got).filter { $0 != $1 }.count) differ \(mac.error)")
        }
    }
    if args.contains("alone") {
        // each piece from its first picture with nothing before it: what a seek shows
        let want = lumas(file.path), skip = want.count - f.reduce(0) { $0 + $1.list.count }; var at = skip, off = [0, 0], none = 0
        for i in 0..<n {
            let u = temp.appendingPathComponent("alone.mp4"); try! (m.initSegment + all[i]).write(to: u)
            var t = f[i].tfdt; let pts = f[i].list.map { p -> Int in defer { t += p.dur }; return t + p.cts }, lead = pts.filter { $0 < pts[0] }.count
            let must = Array(want[at + lead..<at + pts.count]); at += pts.count
            for (k, got) in [lumas(u.path), systemLumas(u).list].enumerated() { let g = Array(got.suffix(must.count)); if g.count < must.count { none += 1; print("      piece \(i): \(g.count) of \(must.count), \(lead) before its key, by \(k == 0 ? "ffmpeg" : "macOS")") }; off[k] += zip(g, must).filter { $0 != $1 }.count }
        }
        check(off == [0, 0] && none == 0, "each piece on its own: \(off[0]) pictures wrong by ffmpeg, \(off[1]) by macOS, \(none) pieces short")
    }
    print(String(format: "      memory %.0f MB", footprint()))
    s.close(); check(piece(0) == nil, "nothing after close")
case "play":
    let loop = Int(args[3])!, s: AirSource = args.contains("disk") ? AirMKVTable(url: file)! : openSource()
    guard let m = AirCopy(s), let st = AirStream(source: s, maker: m, audio: nil, texts: []) else { check(false, "stream"); finish() }
    // without a burnt-in number, a picture is known by its luma as ffmpeg decodes it from the file
    let want = loop == 0 ? lumas(args.count > 5 && args[4] == "as" ? args[5] : file.path) : []
    let server = AirPlayServer(loopbackOnly: true, respond: { st.respond($0) })!
    print("     ", String(decoding: { () -> Data in if case .whole(let d)? = st.respond(AirRequest(path: "master.m3u8", fromHere: true, stop: Locked(false)))?.body { return d }; return Data() }(), as: UTF8.self).split(separator: "\n").suffix(2).joined(separator: " "))
    let item = AVPlayerItem(url: server.address.appendingPathComponent("master.m3u8"))
    let vo = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]); item.add(vo)
    let p = AVPlayer(playerItem: item); p.isMuted = true
    var z = 0; while item.status == .unknown, z < 400 { spin(0.05); z += 1 }
    if item.status != .readyToPlay, args.contains("dump") { for q in ["master.m3u8", "v.m3u8", "a0.m3u8"] { if case .whole(let d)? = st.respond(AirRequest(path: q, fromHere: true, stop: Locked(false)))?.body { print(String(decoding: d.prefix(900), as: UTF8.self)) } }; print(item.errorLog()?.events ?? []) }
    check(item.status == .readyToPlay, "ready \(item.error.map { "\($0)" } ?? "")")
    guard item.status == .readyToPlay else { finish() }
    check(abs(item.duration.seconds - st.duration) < 0.05, String(format: "duration %.3f, the film's %.3f", item.duration.seconds, st.duration))
    srand48(3); var bad = 0, slow = 0.0
    let count = Int((st.duration * s.video.fps).rounded())
    for q in 0..<24 {
        let k = q == 0 ? 0 : Int(drand48() * Double(count - 5)), t = (Double(k) + 0.5) / s.video.fps; var done = false; let a = now()
        p.seek(to: CMTime(seconds: t, preferredTimescale: 90000), toleranceBefore: .zero, toleranceAfter: .zero) { _ in done = true }
        while !done, now() - a < 15 { spin(0.01) }
        slow = max(slow, now() - a)
        var px: CVPixelBuffer?, g = 0; while px == nil, g < 100 { px = vo.copyPixelBuffer(forItemTime: p.currentTime(), itemTimeForDisplay: nil); spin(0.02); g += 1 }
        if loop == 0 { let ok = px.map(luma) == want[k + want.count - count]; if !ok { bad += 1; print("BAD   picture", k, "is", px.flatMap { p in want.firstIndex(of: luma(p)) } ?? -1) }; continue }
        let got = px.map(barcode) ?? -1
        if got != k % loop { bad += 1; print("BAD   picture", k, "want", k % loop, "got", got) }
    }
    check(bad == 0, String(format: "24 exact seeks, %d wrong, slowest %.2f s", bad, slow))
    let join = st.starts[2], from = join - 2; var there = false
    p.seek(to: CMTime(seconds: from, preferredTimescale: 90000), toleranceBefore: .zero, toleranceAfter: .zero) { _ in there = true }
    while !there { spin(0.01) }
    var stalls = 0; let o = NotificationCenter.default.addObserver(forName: AVPlayerItem.playbackStalledNotification, object: item, queue: nil) { _ in stalls += 1 }
    p.play(); while p.currentTime().seconds < from + 0.3 { spin(0.01) }
    let t0 = p.currentTime().seconds, w0 = now(); spin(5); let went = p.currentTime().seconds - t0, wall = now() - w0
    NotificationCenter.default.removeObserver(o)
    check(abs(went - wall) < 0.15 && stalls == 0, String(format: "played %.2f s in %.2f s over the join at %.1f s, %d stalls", went, wall, join, stalls))
    check(item.errorLog() == nil, "error log \(item.errorLog()?.events.map { "\($0.errorStatusCode) \($0.errorComment ?? "")" } ?? [])")
    p.replaceCurrentItem(with: nil); server.stop(); st.close()
case "sound":
    let s = openSource(), path = args.count > 4 && args[3] == "as" ? args[4] : file.path
    for (i, t) in s.sounds.enumerated() {
        print("     ", i, String(cString: avcodec_get_name(t.codec)), t.hz, "Hz", t.channels, "ch", t.language, t.name, "extra", t.extra.map { $0.prefix(5).map { String(format: "%02x", $0) }.joined() } ?? "-", "delay", t.delay)
        func all(_ r: AirPackets, _ most: Int = .max) -> [(t: Double, d: Data)] { var o: [(Double, Data)] = []; while o.count < most, r.next({ o.append(($0, Data($1))) }) {}; return o }
        guard let r = s.packets(track: i) else { check(false, "a reader"); continue }
        let a = now(); r.seek(-1e9); let whole = all(r), took = now() - a
        let lines = run("ffprobe", ["-v", "error", "-select_streams", "a:\(i)", "-show_entries", "packet=pts_time,size", "-of", "csv=p=0", path]).split(separator: "\n").map { $0.split(separator: ",") }
        let head = t.codec == AV_CODEC_ID_AAC && s.container == "mpegts" ? 7 : 0
        let want = lines.map { (t: (Double($0[0]) ?? .nan) - s.first, size: Int($0[1])! - head) }.filter { !($0.t < -0.05) }
        let near = s.container.hasPrefix("mpeg") ? 0.0003 : 0
        // ffprobe reads from the very start, so the count and every size and time must agree
        var apart: Int?
        for (k, (x, y)) in zip(want, whole).enumerated() where apart == nil { let off: Double = abs(x.t - y.t); if off >= 0.0011 || x.size != y.d.count { apart = k } }
        let same = want.count == whole.count && apart == nil
        let what: String = apart.map { "; first apart at \($0): \(want[$0]), here \(whole[$0].t) \(whole[$0].d.count)" } ?? ""
        check(same, "track \(i): \(whole.count) packets, ffprobe's \(want.count)" + what + ", read in \(Int(took * 1000)) ms")
        guard !whole.isEmpty else { continue }
        srand48(7); var bad = 0
        for _ in 0..<40 {
            let at = drand48() * s.duration; r.seek(at); let got = all(r, 30)
            let k = whole.lastIndex { $0.t <= at + near } ?? 0
            // (a long hole: only the stretch it lies in and the one before are looked through, so the next one after it is right too)
            guard let g = got.first else { if k < whole.count - 1 { bad += 1; print("      nothing after", at, "expected", whole[k].t) }; continue }
            let start = abs(g.t - whole[k].t) < 0.0003 ? k : k + 1
            if start >= whole.count || !zip(got, whole[start...]).allSatisfy({ abs($0.t - $1.t) < 0.0003 && $0.d == $1.d }) || got.count < min(30, whole.count - start) { bad += 1; print("      from", at, "got", g.t, "expected", whole[k].t) }
        }
        check(bad == 0, "track \(i): from 40 random places the same packets, \(bad) wrong")
        r.until = 10; r.seek(5); let part = all(r); check(part.allSatisfy { $0.t < 10 }, "track \(i): stops before 10 s (\(part.count) packets)")
    }
    s.close(); check(s.sounds.isEmpty || s.packets(track: 0)!.next { _, _ in } == false, "nothing after close")
case "expect":
    let t = now(), r = AirFFSource.open(file, copying: true, stop: Locked(false)), took = String(format: "%.0f ms", (now() - t) * 1000)
    switch (args[3], r) {
    case ("none", .success(let s)):
        check(s.copy == nil, "not copied, \(took): \(s.video.codec), \(s.duration) s, first \(s.first), zero \(s.zero), \(s.sounds.count) sounds")
        if args.count > 4 { check(s.video.interlaced == (args[4] == "interlaced"), "interlaced: \(s.video.interlaced)") }
        let d = AirFFSource.describe(file); check(d?.interlaced == s.video.interlaced && d?.codec == s.video.codec, "described the same")
        s.close()
    case ("copy", .success(let s)): check(s.copy != nil, "copied, \(took)"); if args.count > 4 { check(s.video.interlaced == (args[4] == "interlaced"), "interlaced: \(s.video.interlaced)") }; s.close()
    case ("changed", .success(let s)):
        guard let m = AirCopy(s) else { check(false, "copied at first"); finish() }
        var hit = false; for n in 0..<m.starts.count - 1 { if case .failure(.changed) = m.piece(n, stop: Locked(false), { _ in }) { hit = true } }
        check(hit, "a piece finds the change")
    case ("noindex", .failure(.noSeekIndex)), ("broken", .failure(.brokenTiming)), ("unreadable", .failure(.unreadable)): check(true, "\(args[3]), \(took)")
    default: check(false, "expected \(args[3]), got \(r)")
    }
case "net":
    func tell(_ w: String) { var r = URLRequest(url: URL(string: "/" + w, relativeTo: file)!); r.httpMethod = "GET"; let g = DispatchSemaphore(value: 0); URLSession.shared.dataTask(with: r) { d, _, _ in answer = d.map { String(decoding: $0, as: UTF8.self) } ?? ""; g.signal() }.resume(); g.wait() }
    var answer = ""
    tell("reset")
    let s = openSource(); tell("count"); print("      after opening:", answer)
    guard let m = AirCopy(s) else { check(false, "copied"); finish() }
    let n = m.starts.count - 1
    // picture and sound together, as a player asks
    DispatchQueue.concurrentPerform(iterations: 1 + s.sounds.count) { k in
        if k == 0 { for i in 0..<n { _ = m.piece(i, stop: Locked(false)) { _ in } } } else { let r = s.packets(track: k - 1)!; while r.next({ _, _ in }) {} }
    }
    tell("count"); print("      after reading it all:", answer)
    let v = answer.split(separator: " ").compactMap { Double($0) }
    check(v.count == 3 && v[0] < v[2] * 1.02 + 2e6, "bytes sent \(v.first ?? 0), the file's \(v.last ?? 0): each once")
    s.close()
    // a server that has stopped answering: a stop, then a close
    file = URL(string: "/other\(getpid())/" + file.lastPathComponent, relativeTo: file)!.absoluteURL       // another address for the same file: nothing of it is here yet
    let q = openSource(); guard let w = AirCopy(q) else { check(false, "copied"); finish() }
    tell("stall")
    let stop = Locked(false), done = Locked(0.0), said = Locked("")
    DispatchQueue.global().async { let r = w.piece(w.starts.count / 2, stop: stop) { _ in }; said.value = "\(r)"; done.value = now() }
    spin(1.5); check(done.value == 0, "waiting \(said.value)"); let a = now(); stop.value = true; while done.value == 0, now() - a < 5 { usleep(2000) }
    check(done.value > 0 && done.value - a < 0.25, String(format: "stopped after %.0f ms: ", (done.value - a) * 1000) + said.value)
    done.value = 0; stop.value = false
    let heard = Locked(0.0)
    DispatchQueue.global().async { let r = w.piece(w.starts.count / 2, stop: stop) { _ in }; said.value = "\(r)"; done.value = now() }
    DispatchQueue.global().async { let r = q.packets(track: 0)!; r.seek(q.duration * 0.7); _ = r.next { _, _ in }; heard.value = now() }
    spin(1.5); check(done.value == 0 && heard.value == 0, "both waiting"); let b = now(); q.close(); while done.value == 0 || heard.value == 0, now() - b < 5 { usleep(2000) }
    check(done.value > 0 && done.value - b < 0.1 && heard.value > 0 && heard.value - b < 0.1, String(format: "closed: picture after %.0f ms, sound %.0f ms", (done.value - b) * 1000, (heard.value - b) * 1000))
    file = URL(string: "/third\(getpid())/" + file.lastPathComponent, relativeTo: file)!.absoluteURL
    let gone = Locked(false); let c = now(); DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { gone.value = true }
    let late = AirFFSource.open(file, copying: true, stop: gone); if case .failure(.cancelled) = late { check(now() - c < 0.8, String(format: "opening given up after %.0f ms", (now() - c - 0.5) * 1000)) } else { check(false, "opening given up: \(late)") }
    tell("go")
case "evil":
    // damaged copies of a file: opened, a few pieces and packets asked for; no crash, no hang, no runaway memory
    let d = try! Data(contentsOf: file); srand48(args.count > 3 ? Int(args[3])! : 1); var said: [String: Int] = [:], slow = 0.0
    for k in 0..<60 {
        var e = d; func at() -> Int { Int(drand48() * Double(e.count)) }
        switch k % 5 {
        case 0: e = Data(d.prefix(at()))
        case 1: for _ in 0..<3000 { e[at()] = UInt8(drand48() * 256) }
        case 2: let a = at(), b = at(); e.removeSubrange(min(a, b)..<max(a, b)); e = Data(e)
        case 3: let end = min(e.count, 65536); for _ in 0..<40 { e[Int(drand48() * Double(end))] = UInt8(drand48() * 256) }        // the headers
        default: let from = max(0, e.count - 65536); for _ in 0..<400 { e[from + Int(drand48() * Double(e.count - from))] = [0, 0xFF, 0x7F, 0x80][Int(drand48() * 4)] }    // the index of an AVI or MKV
        }
        let u = temp.appendingPathComponent("evil-\(k)." + file.pathExtension); try! e.write(to: u); let t = now()
        switch AirFFSource.open(u, copying: true, stop: Locked(false)) {
        case .failure(let f): said["\(f)", default: 0] += 1
        case .success(let s):
            if let c = s.copy, let m = AirCopy(s) {
                var bad = 0; for n in Set([0, c.cuts.count / 2, c.cuts.count - 1]) {
                    var got: Data?; if case .failure = m.piece(n, stop: Locked(false), { got = $0 }) { bad += 1 }
                    if let got, got.count > c.bytes(ofPiece: n) { said["a piece over its stated size", default: 0] += 1 }
                }
                said["copied, \(bad) of 3 pieces refused", default: 0] += 1
            } else { said["not copied", default: 0] += 1 }
            for i in s.sounds.indices { let r = s.packets(track: i)!; for q in [0, s.duration / 2, 1e9] { r.seek(q); var c = 0; while c < 50, r.next({ _, _ in c += 1 }) {} } }
            s.close()
        }
        slow = max(slow, now() - t)
        try? FileManager.default.trashItem(at: u, resultingItemURL: nil)
    }
    check(slow < 20, String(format: "60 damaged copies, slowest %.1f s, memory %.0f MB: ", slow, footprint()) + said.sorted { $0.key < $1.key }.map { "\($0.key) ×\($0.value)" }.joined(separator: ", "))
default: print("unknown mode"); exit(2)
}
finish()

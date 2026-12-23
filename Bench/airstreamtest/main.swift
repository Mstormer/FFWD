import AppKit
import AVFoundation
// AirStream (a Matroska file as HLS): pictures, sound and playlists, through a loopback server of its own.
//   zsh Bench/airstream/build.sh Bench/airstreamtest/airstreamtest Bench/airstreamtest/main.swift Bench/airstream/{AirStream,FragmentedMP4}.swift
//   zsh Bench/airstreamtest/clips.sh DIR          makes the small clips (flash and beep, sine, late, gap…)
//   airstreamtest play FILE [LOOP]                AVPlayer, muted: 24 exact seeks by the burnt-in number (LOOP: the count starts again), then playing over a join
//   airstreamtest probe FILE                      ffmpeg reads every rendition: no errors, no times going back
//   airstreamtest sync FILE [A-B]                  a flash and a beep every 4.004 s: how far apart they come out
//   airstreamtest joins FILE                      a 440 Hz sine asked for in order, at random and after jumps: no clicks at joins, right length
//   airstreamtest order FILE                      copied pieces the same bytes in any order, all at once; close() during calls
//   airstreamtest big FILE                        time to the first playlist, a far piece, memory
//   airstreamtest live FILE [SECONDS]             a piece that takes SECONDS to come, through the app's own server
//   airstreamtest session FILE                    AirPlaySession: made, ended, refused, cancelled (FILE: 3 pieces or more)
//   airstreamtest dump FILE                       the playlists
NSApplication.shared.setActivationPolicy(.prohibited)
let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "stream test")
let args = CommandLine.arguments
guard args.count > 2 else { print("usage: airstreamtest play|probe|sync|joins|order|big|dump FILE"); exit(2) }
let mode = args[1], file = args[2].hasPrefix("http://127.0.0.1") ? URL(string: args[2])! : URL(fileURLWithPath: args[2])
let temp = FileManager.default.temporaryDirectory.appendingPathComponent("airstreamtest-\(getpid())")
try! FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
var failures = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok   " : "FAIL ", what); if !ok { failures += 1 } }
func finish() -> Never {
    try? FileManager.default.trashItem(at: temp, resultingItemURL: nil)
    print(failures == 0 ? "ALL OK" : "\(failures) FAILED", mode, file.lastPathComponent); exit(failures == 0 ? 0 : 1)
}
func footprint() -> Double {
    var i = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
    _ = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
    return Double(i.phys_footprint) / 1e6
}

/// Loopback only, a thread a connection.
final class TestServer {
    let port: UInt16
    let asked = Locked<[String]>([])
    private let gate = NSLock(), answer: (String) -> (type: String, data: Data)?
    init(_ answer: @escaping (String) -> (type: String, data: Data)?) {
        self.answer = answer
        let s = socket(AF_INET, SOCK_STREAM, 0)
        var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = inet_addr("127.0.0.1"); a.sin_port = 0
        var n = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = bind(s, $0, n); _ = getsockname(s, $0, &n) } }
        port = a.sin_port.bigEndian
        listen(s, 32); signal(SIGPIPE, SIG_IGN)
        Thread.detachNewThread { while true { let c = accept(s, nil, nil); if c < 0 { return }; Thread.detachNewThread { [self] in serve(c) } } }
    }
    private func serve(_ c: Int32) {
        defer { Darwin.close(c) }
        var text = Data(), b = [UInt8](repeating: 0, count: 8192)
        while true {
            while text.range(of: Data("\r\n\r\n".utf8)) == nil { let n = read(c, &b, b.count); if n <= 0 { return }; text.append(contentsOf: b[..<n]) }
            let r = text.range(of: Data("\r\n\r\n".utf8))!, head = String(decoding: text[..<r.lowerBound], as: UTF8.self)
            text = Data(text[r.upperBound...])
            let path = String(head.split(separator: " ")[1].dropFirst())
            gate.withLock { asked.value.append(path) }
            let a = answer(path)
            var out = Data("HTTP/1.1 \(a == nil ? "404 Not Found" : "200 OK")\r\nContent-Type: \(a?.type ?? "text/plain")\r\nContent-Length: \(a?.data.count ?? 0)\r\n\r\n".utf8)
            if let a { out.append(a.data) }
            let sent = out.withUnsafeBytes { p -> Bool in var o = 0; while o < p.count { let n = write(c, p.baseAddress! + o, p.count - o); if n <= 0 { return false }; o += n }; return true }
            if !sent { return }
        }
    }
}
func run(_ tool: String, _ a: [String]) -> (out: Data, err: String) {
    let p = Process(), o = Pipe(), e = temp.appendingPathComponent("err-\(UUID().uuidString)")
    FileManager.default.createFile(atPath: e.path, contents: nil)
    p.executableURL = URL(fileURLWithPath: ["/opt/homebrew/bin/", "/usr/local/bin/"].first { FileManager.default.fileExists(atPath: $0 + tool) }! + tool)
    p.arguments = a; p.standardOutput = o; p.standardError = try! FileHandle(forWritingTo: e); p.standardInput = FileHandle.nullDevice
    try! p.run()
    let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return (d, (try? String(contentsOf: e, encoding: .utf8)) ?? "")
}

/// The body whole, however it is made.
extension AirStream {
    func respond(to path: String) -> (type: String, data: Data)? {
        guard let a = respond(AirRequest(path: path, fromHere: true, stop: Locked(false))) else { return nil }
        switch a.body {
        case .whole(let d): return (a.type, d)
        case .live(let make): var d = Data(); return make({ d.append($0) }) ? (a.type, d) : nil
        }
    }
}
let began = CACurrentMediaTime()
/// Matroska copied, as ever; anything else as the app opens it. AIR_CONVERT=1: converted, whatever it is.
func open() -> AirStream? {
    let convert = ProcessInfo.processInfo.environment["AIR_CONVERT"] != nil
    if convert { AirPlaySession.converter = AirPlaySession.conversion } else if file.isFileURL, let s = AirStream(url: file, audio: nil) { return s }
    switch AirPlaySession.stream(file, AirOptions(convert: convert), stop: Locked(false)) {
    case .success(let s): return s
    case .failure(let f): print("      refused:", f); return nil
    }
}
guard let stream = open() else { print("FAIL  no stream"); failures = 1; finish() }
let opened = CACurrentMediaTime() - began
func text(_ p: String) -> String { stream.respond(to: p).map { String(decoding: $0.data, as: UTF8.self) } ?? "" }
let master = text("master.m3u8")
/// Samples a second, from the init segment's 'mdhd'.
func rate(_ r: String) -> Double { let d = stream.respond(to: r + ".mp4")!.data, i = d.range(of: Data("mdhd".utf8))!.upperBound + 12; return Double(d[i..<i + 4].reduce(0) { $0 << 8 | Int($1) }) }
/// Every rendition's name: "v", "a0", "s0"…
let renditions = ["v"] + master.components(separatedBy: "URI=\"").dropFirst().map { String($0.prefix { $0 != "." }) }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
let sounds = Array(renditions.dropFirst())
func lengths(_ r: String) -> [Double] { text(r + ".m3u8").split(separator: "\n").filter { $0.hasPrefix("#EXTINF:") }.map { Double($0.dropFirst(8).dropLast())! } }
func name(_ r: String, _ n: Int) -> String { r == "v" ? "v\(n).m4s" : "\(r)-\(n).m4s" }
/// The master, and "only-a0.m3u8": the same with one sound alone.
func reply(_ path: String) -> (type: String, data: Data)? {
    guard path.hasPrefix("only-") else { return stream.respond(to: path) }
    let r = path.dropFirst(5).prefix { $0 != "." }, group = r.hasPrefix("s") ? "surround" : "aac"
    var keep = true
    let lines = master.split(separator: "\n").filter { l in
        if l.hasPrefix("#EXT-X-MEDIA:") { return l.contains("GROUP-ID=\"\(group)\"") && l.contains("URI=\"\(r).m3u8\"") }
        if l.hasPrefix("#EXT-X-STREAM-INF") { keep = l.contains("AUDIO=\"\(group)\""); return keep }
        return l == "v.m3u8" ? keep : true
    }.map { $0.replacingOccurrences(of: "DEFAULT=NO,AUTOSELECT=NO", with: "DEFAULT=YES,AUTOSELECT=YES") }
    return ("application/vnd.apple.mpegurl", Data((lines.joined(separator: "\n") + "\n").utf8))
}
/// A rendition as one file, its pieces asked for in `order`.
func whole(_ s: AirStream, _ r: String, order: [Int]) -> URL {
    var d = [Data?](repeating: nil, count: order.count)
    for n in order { d[n] = s.respond(to: name(r, n))?.data }
    let u = temp.appendingPathComponent("\(r)-\(UUID().uuidString.prefix(6)).mp4")
    try! d.reduce(into: s.respond(to: r + ".mp4")!.data) { $0.append($1!) }.write(to: u)
    return u
}
/// The burnt-in picture number (see Bench/airspike).
func barcode(_ px: CVPixelBuffer) -> Int {
    CVPixelBufferLockBaseAddress(px, .readOnly); defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
    let sx = Double(CVPixelBufferGetWidthOfPlane(px, 0)) / 3840, row = CVPixelBufferGetBytesPerRowOfPlane(px, 0), base = CVPixelBufferGetBaseAddressOfPlane(px, 0)!
    func y(_ x: Double, _ yy: Double) -> UInt8 { base.load(fromByteOffset: Int(yy * sx) * row + Int(x * sx), as: UInt8.self) }
    return (0..<16).reduce(0) { let x = 1968 + Double($1) * 96; return y(x, 624) > y(x, 672) ? $0 | 1 << $1 : $0 }
}

switch mode {
case "dump":
    print(master); for r in renditions { let l = lengths(r); print(r, l.count, "pieces", l.reduce(0, +), "s, longest", l.max()!); print(text(r + ".m3u8").split(separator: "\n").prefix(12).joined(separator: "\n")) }
case "play":
    let loop = args.count > 3 ? Int(args[3])! : 0
    let server = TestServer(reply)
    let i = (file.isFileURL ? MKVFile(url: file) : nil).flatMap { MediaIndex(mkv: $0) }, pieces = lengths("v")
    // without a table: evenly spaced pictures
    let fps = stream.source.video.fps, count = i?.samples.count ?? Int((stream.duration * fps).rounded())
    func middle(_ k: Int) -> Double { i.map { $0.middle(Int($0.byPTS[k])) } ?? (Double(k) + 0.5) / fps }
    for entry in ["master"] + (sounds.count > 1 ? sounds.map { "only-" + $0 } : []) {
        let item = AVPlayerItem(url: URL(string: "http://127.0.0.1:\(server.port)/\(entry).m3u8")!)
        let vo = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]); item.add(vo)
        let p = AVPlayer(playerItem: item); p.isMuted = true
        var z = 0; while item.status == .unknown, z < 400 { spin(0.05); z += 1 }
        check(item.status == .readyToPlay, "\(entry): ready after \(String(format: "%.2f", Double(z) * 0.05)) s \(item.error.map { "\($0)" } ?? "")")
        guard item.status == .readyToPlay else { continue }
        check(abs(item.duration.seconds - stream.duration) < 0.05, String(format: "duration %.3f, the film's %.3f", item.duration.seconds, stream.duration))
        srand48(3); var bad = 0, slow = 0.0
        for q in 0..<(loop > 0 ? 24 : 6) {
            let k = q == 0 ? 0 : Int(drand48() * Double(count - 5)), t = middle(k); var done = false; let a = CACurrentMediaTime()
            p.seek(to: CMTime(seconds: t, preferredTimescale: 90000), toleranceBefore: .zero, toleranceAfter: .zero) { _ in done = true }
            while !done, CACurrentMediaTime() - a < 15 { spin(0.01) }
            slow = max(slow, CACurrentMediaTime() - a)
            var px: CVPixelBuffer?, g = 0; while px == nil, g < 100 { px = vo.copyPixelBuffer(forItemTime: p.currentTime(), itemTimeForDisplay: nil); spin(0.02); g += 1 }
            let got = px.map(barcode) ?? -1
            if px == nil || (loop > 0 && got != k % loop) { bad += 1; print("BAD   picture", k, "want", k % max(1, loop), "got", got) }
        }
        check(bad == 0, String(format: "%@: exact seeks (%d wrong%@), slowest %.2f s", entry, bad, loop > 0 ? "" : "; picture numbers not checked", slow))
        // from 2 s before a join, for 5 s
        let join = pieces.count > 2 ? pieces.prefix(2).reduce(0, +) : min(2, stream.duration / 2), from = max(0, join - 2); var there = false
        p.seek(to: CMTime(seconds: from, preferredTimescale: 90000), toleranceBefore: .zero, toleranceAfter: .zero) { _ in there = true }
        while !there { spin(0.01) }
        var stalls = 0; let o = NotificationCenter.default.addObserver(forName: AVPlayerItem.playbackStalledNotification, object: item, queue: nil) { _ in stalls += 1 }
        p.play(); let a = CACurrentMediaTime(); while p.currentTime().seconds < from + 0.3, CACurrentMediaTime() - a < 5 { spin(0.01) }       // the sound device takes 0.2 s to start; from there on the clock must not slip
        let t0 = p.currentTime().seconds, w0 = CACurrentMediaTime(); print(String(format: "      moving %.2f s after play()", CACurrentMediaTime() - a - (t0 - from))); let span = min(5, stream.duration - t0 - 0.5); spin(span)
        let went = p.currentTime().seconds - t0, wall = CACurrentMediaTime() - w0
        NotificationCenter.default.removeObserver(o)
        check(abs(went - wall) < 0.15 && stalls == 0, String(format: "%@: played %.2f s in %.2f s over the join at %.1f s, %d stalls", entry, went, wall, join, stalls))
        let errors = item.errorLog()?.events.map { "\($0.errorStatusCode) \($0.errorComment ?? "") \($0.uri ?? "")" } ?? []
        check(errors.isEmpty, "\(entry): error log \(errors)")
        if let g = try? item.asset.mediaSelectionGroup(forMediaCharacteristic: .audible) { print("      sounds:", g.options.map(\.displayName), "chosen:", item.currentMediaSelection.selectedMediaOption(in: g)?.displayName ?? "none") }
        let sound = Set(server.asked.value.filter { $0.contains("-") && $0.hasSuffix(".m4s") }.map { String($0.prefix { $0 != "-" }) })
        print("      sound pieces fetched from:", sound.sorted()); server.asked.value = []
        p.replaceCurrentItem(with: nil)
    }
case "probe":
    let targets = Set((["v"] + sounds).map { text($0 + ".m3u8").split(separator: "\n").first { $0.hasPrefix("#EXT-X-TARGETDURATION") } ?? "none" })
    check(targets.count == 1, "one target duration for every playlist: \(targets)")
    let server = TestServer(reply)
    for r in renditions {
        let a = run("ffmpeg", ["-v", "warning", "-i", "http://127.0.0.1:\(server.port)/\(r).m3u8", "-map", "0", "-f", "null", "-"])
        let lines = a.err.split(separator: "\n").filter { !$0.contains("not divisible") }
        check(lines.isEmpty, "\(r): ffmpeg decodes it all without a word \(lines.prefix(4))")
        let q = run("ffprobe", ["-v", "error", "-show_entries", "packet=dts_time,duration_time", "-of", "csv=p=0", "http://127.0.0.1:\(server.port)/\(r).m3u8"])
        let t = String(decoding: q.out, as: UTF8.self).split(separator: "\n").compactMap { l -> Double? in Double(l.split(separator: ",")[0]) }
        let steps = zip(t.dropFirst(), t).map { $0 - $1 }
        check(!t.isEmpty && !steps.contains { $0 < 0 }, "\(r): \(t.count) packets, decode times never go back")
        if r != "v" { check(steps.max()! - steps.min()! < 0.002, String(format: "%@: packets %.3f to %.3f ms apart: no gap, no overlap", r, steps.min()! * 1000, steps.max()! * 1000)) }
        // the stated rate holds for every piece
        let l = lengths(r), rates = l.indices.map { Double(stream.respond(to: name(r, $0))!.data.count) * 8 / l[$0] }
        print(String(format: "      %@: largest piece %.0f bits/s, average %.0f", r, rates.max()!, zip(rates, l).map { $0 * $1 }.reduce(0, +) / l.reduce(0, +)))
    }
    let v = lengths("v"), peak = { (r: String, l: [Double]) in l.indices.map { Double(stream.respond(to: name(r, $0))!.data.count) * 8 / l[$0] }.max()! }
    for line in master.split(separator: "\n") where line.hasPrefix("#EXT-X-STREAM-INF") {
        let said = Double(line.components(separatedBy: ":BANDWIDTH=")[1].prefix { $0 != "," })!
        let group = line.contains("AUDIO=\"surround\"") ? "surround" : "aac"
        let list = master.split(separator: "\n").filter { $0.contains("GROUP-ID=\"\(group)\"") }.map { $0.components(separatedBy: "URI=\"")[1].prefix { $0 != "." } }.map(String.init)
        let real = peak("v", v) + (list.map { peak($0, lengths($0)) }.max() ?? 0)
        check(said >= real && (stream.source.mkv == nil || said < real * 1.25 + 100_000),      // without a table it is only an upper bound
              String(format: "%@: BANDWIDTH %.0f, really %.0f", group, said, real))
    }
    for r in sounds { check(abs(lengths(r).reduce(0, +) - stream.duration) < 0.04 && lengths(r).count == v.count, "\(r): as many pieces as the picture, as long as the film") }
case "sync":
    let server = TestServer(reply), at = "http://127.0.0.1:\(server.port)/"
    let f = run("ffmpeg", ["-v", "error", "-copyts", "-i", at + "v.m3u8", "-vf", "scale=16:16,format=gray,signalstats,metadata=print:key=lavfi.signalstats.YAVG:file=-", "-fps_mode", "passthrough", "-f", "null", "-"])
    var flashes: [Double] = [], t = 0.0, lit = false
    for l in String(decoding: f.out, as: UTF8.self).split(separator: "\n") {
        if let r = l.range(of: "pts_time:") { t = Double(l[r.upperBound...].trimmingCharacters(in: .whitespaces))! }
        if let r = l.range(of: "YAVG=") { let on = Double(l[r.upperBound...])! > 120; if on, !lit { flashes.append(t) }; lit = on }
    }
    let quiet = args.count > 3 ? args[3].split(separator: ",").map { $0.split(separator: "-").map { Double($0)! } } : []        // "0-9,41-60": seconds with no sound in the file, so no beep
    /// Where a sound of the file starts as FFWD's own player gives it to the speakers, film time.
    func own(_ i: Int) -> [Float] {
        guard file.isFileURL, let m = MKVFile(url: file) else { return [] }
        guard let (src, n) = MKVCodecs.audioChoice(m, index: i), n == i, let d = AudioDecoder(src) else { return [] }
        let start = Double(MediaIndex(mkv: m)!.startPTS) * Double(m.timecodeScale) / 1e9, rate = d.output.sampleRate
        d.reset(at: start)
        var x: [Float] = []
        while x.count < Int(3 * rate), let b = d.read(4096) { for n in 0..<Int(b.frameLength) { x.append((0..<Int(b.format.channelCount)).reduce(0) { $0 + b.floatChannelData![$1][n] }) } }
        return stride(from: 0.0, to: Double(x.count) - 1, by: rate / 48000).map { x[Int($0)] }
    }
    // every clip for this has sound: a track the stream lost would pass unheard
    check(!sounds.isEmpty, "\(sounds.count) sound renditions")
    for r in sounds {
        if quiet.isEmpty, let k = own(Int(r.dropFirst())!).firstIndex(where: { abs($0) > 0.03 }) { print(String(format: "      %@: FFWD itself plays the first beep %.2f ms after the flash", r, (Double(k) / 48000 + 1 - flashes[0]) * 1000)) }
        /// Beep starts in media time: ffmpeg's decoder, then CoreMedia's.
        func onsets(_ x: [Float], _ from: Double) -> [Double] {
            var out: [Double] = [], still = 0
            for (n, v) in x.enumerated() { if abs(v) > 0.03 { if still > 24000 || (out.isEmpty && n > 480) { out.append(from + Double(n) / 48000) }; still = 0 } else { still += 1 } }
            return out
        }
        let a = run("ffmpeg", ["-v", "error", "-copyts", "-i", at + r + ".m3u8", "-af", "aresample=48000:async=1:first_pts=0,pan=mono|c0=FC+0.5*FL", "-f", "f32le", "-"]).out
        let one = onsets(a.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }, 0)
        let u = whole(stream, r, order: Array(lengths(r).indices)), asset = AVURLAsset(url: u), reader = try! AVAssetReader(asset: asset), track = asset.tracks(withMediaType: .audio)[0]
        let o = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1])
        reader.add(o); reader.startReading()
        var x: [Float] = [], first = Double.nan
        while let b = o.copyNextSampleBuffer() {
            if first.isNaN { first = CMSampleBufferGetPresentationTimeStamp(b).seconds + 1 + (r.hasPrefix("a") ? 2112 / rate(r) : 0) }     // a file of its own starts at 0, and CoreMedia takes an AAC encoder's usual run-up off a file (not off HLS)
            guard let d = CMSampleBufferGetDataBuffer(b) else { continue }
            var v = [Float](repeating: 0, count: CMBlockBufferGetDataLength(d) / 4); CMBlockBufferCopyDataBytes(d, atOffset: 0, dataLength: v.count * 4, destination: &v); x += v
        }
        check(reader.status == .completed, "\(r): CoreMedia reads it to the end, from \(first) s \(reader.error.map { "\($0)" } ?? "")")
        let two = onsets(x, first)
        let want = flashes.filter { f in !quiet.contains { f - 1 >= $0[0] && f - 1 < $0[1] } }
        for (who, got) in [("ffmpeg", one), ("CoreMedia", two)] {
            let off = zip(got, want).map { ($0 - $1) * 1000 }
            check(got.count == want.count && !off.isEmpty && off.allSatisfy { abs($0) < 25 }, "\(r) by \(who): \(got.count) beeps for \(want.count) flashes, sound later by " + String(format: "%.2f to %.2f ms", off.min() ?? .nan, off.max() ?? .nan))
        }
    }
case "joins":
    for r in sounds {
        let l = lengths(r), all = Array(l.indices)
        srand48(5)
        let random = all.sorted { _, _ in drand48() < 0.5 }
        var orders: [(String, [Int])] = [("in order", all), ("at random", random), ("every second, then the rest", all.filter { $0 % 2 == 0 } + all.filter { $0 % 2 == 1 }), ("backwards", all.reversed())]
        if !r.hasPrefix("a") { orders = [orders[0]] }
        for (what, order) in orders {
            let s = open()!, u = whole(s, r, order: order)
            let d = run("ffmpeg", ["-v", "error", "-i", u.path, "-ac", "1", "-f", "f32le", "-"]).out
            let x = d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            let rate = rate(r)
            check(abs(Double(x.count) - l.reduce(0, +) * rate) < 1, "\(r) \(what): \(x.count) samples, the playlist's \(l.reduce(0, +) * rate)")
            // a sine is its own prediction from the two samples before: what is left over is noise, and clicks
            let c = Float(2 * cos(2 * .pi * 440 / rate)), res = (0..<x.count).map { n in n < 2 ? 0 : abs(x[n] - c * x[n - 1] + x[n - 2]) }
            var joins: [Int] = [], t = 0.0; for v in l.dropLast() { t += v; joins.append(Int((t * rate).rounded())) }
            let skip = Int(rate / 5)                                 // the sine's own start and end
            var near = Set<Int>(); for j in joins { near.formUnion(j - 1100...j + 1100) }
            let at = joins.map { j in res[max(0, j - 1100)...min(res.count - 1, j + 1100)].max()! }, el = (skip..<res.count - skip).filter { !near.contains($0) }.map { res[$0] }
            let worst = at.max() ?? 0, usual = el.max()!, p = x[Int(rate)..<x.count - Int(rate)].map(abs).max()!
            // the phase, too: a slip of a few samples would show as a step in it
            func phase(_ from: Int) -> Double { var a = 0.0, b = 0.0; for n in from..<from + Int(rate / 10) { let w = 2 * .pi * 440 * Double(n) / rate; a += Double(x[n]) * cos(w); b += Double(x[n]) * sin(w) }; return atan2(a, b) }
            let ph = joins.map { j -> Double in let d = phase(j + 1200) - phase(j - 1200 - Int(rate / 10)); return abs(atan2(sin(d), cos(d))) / (2 * .pi * 440) * rate }.max() ?? 0
            check(worst < usual * 1.6 + 1e-4 && usual < 0.01 && ph < 0.5 && p > 0.05, String(format: "%@ %@: left over at %d joins %.5f, elsewhere %.5f; largest slip %.3f samples; level %.2f", r, what, joins.count, worst, usual, ph, p))
        }
    }
case "live":                                                   // the app's server; every piece dribbles out over SECONDS: AVPlayer must wait for it
    let over = args.count > 3 ? Double(args[3])! : 7
    let gave = Locked(0), cut = Locked(0), server = AirPlayServer(loopbackOnly: true, respond: { r in
        guard let a = stream.respond(r), r.path.hasPrefix("v"), r.path.hasSuffix(".m4s"), case .whole(let d) = a.body else { return stream.respond(r) }
        return AirAnswer(type: a.type, body: .live { out in
            for k in 0..<14 {
                // the first is the slow one: a stream slower than the film never plays, rightly
                let until = CACurrentMediaTime() + (r.path == "v0.m4s" ? over : 1.5) / 14
                while CACurrentMediaTime() < until { if r.stop.value { cut.mutate { $0 += 1 }; return false }; usleep(5000) }
                out(d[d.count * k / 14..<d.count * (k + 1) / 14])
            }
            gave.mutate { $0 += 1 }
            return true
        })
    })!
    let item = AVPlayerItem(url: server.address.appendingPathComponent("master.m3u8")), p = AVPlayer(playerItem: item); p.isMuted = true
    p.play()
    let t0 = CACurrentMediaTime()
    while p.currentTime().seconds < 6, CACurrentMediaTime() - t0 < 60, item.status != .failed { spin(0.05) }
    check(p.currentTime().seconds >= 6, String(format: "a piece let out over %.0f s plays: at %.1f s after %.1f s %@", over, p.currentTime().seconds, CACurrentMediaTime() - t0, item.error.map { "\($0)" } ?? ""))
    let before = cut.value
    p.seek(to: CMTime(seconds: stream.duration * 0.6, preferredTimescale: 600)); spin(1)
    p.replaceCurrentItem(with: nil); let u = CACurrentMediaTime(); while cut.value == before, CACurrentMediaTime() - u < 3 { spin(0.02) }
    check(cut.value > before, "a seek and leaving end the pieces under way (\(cut.value) cut, \(gave.value) whole)")
case "session":                                                // as the app does it: made, asked, ended, refused, cancelled; and what a stream says when it can't go on
    AirPlaySession.loopbackOnly = true
    func make(_ u: URL, _ o: AirOptions = AirOptions(), stop: Locked<Bool> = Locked(false)) -> Result<AirPlaySession, AirPlaySession.Failure> {
        var r: Result<AirPlaySession, AirPlaySession.Failure>?
        Task { @MainActor in r = await AirPlaySession.make(u, o, stop: stop) }
        while r == nil { spin(0.01) }
        return r!
    }
    if case .success(let s) = make(file) {
        check(AirPlaySession.live.value == 1 && s.master.host == "127.0.0.1", "one session, on loopback")
        let got = (try? Data(contentsOf: s.master)) ?? Data()
        check(got == Data(master.utf8), "its master is the stream's")
        s.end(); s.end()
        check(AirPlaySession.live.value == 0 && (try? Data(contentsOf: s.master)) == nil, "ended: nothing listens")
    } else { check(false, "a session for the file") }
    if case .failure(.cancelled) = make(file, stop: Locked(true)) { check(true, "cancelled before it began") } else { check(false, "cancelled") }
    for t in [0.002, 0.01, 0.03, 0.1] {
        let stop = Locked(false); DispatchQueue.global().asyncAfter(deadline: .now() + t) { stop.value = true }
        switch make(file, stop: stop) { case .success(let s): s.end(); case .failure(.cancelled): break; case .failure(let f): check(false, "cancelled after \(t) s: \(f)") }
    }
    check(AirPlaySession.live.value == 0, "cancelled on the way: nothing left")
    AirPlaySession.converter = nil
    if case .failure(.message(let why)) = make(file, AirOptions(convert: true)) { check(!why.isEmpty, "to be converted, with no converter: \(why)") } else { check(false, "convert without a converter") }
    let junk = temp.appendingPathComponent("junk.ts"); try! Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 7919 >> 3) }).write(to: junk)
    if case .success = make(junk) { check(false, "junk") } else { check(true, "junk is refused") }
    if case .success = make(temp.appendingPathComponent("none.avi")) { check(false, "no file") } else { check(true, "a missing file is refused") }
    /// The file's own maker, except that nothing after its first piece can be copied.
    final class Broken: AirMaker {
        let m: AirMaker; init(_ m: AirMaker) { self.m = m }
        var codecs: String { m.codecs }; var range: String { m.range }; var size: CGSize { m.size }; var fps: Double { m.fps }; var starts: [Double] { m.starts }
        var lead: Int { m.lead }; var rate: AirStream.Rate { m.rate }; var live: Bool { false }; var initSegment: Data { m.initSegment }
        func piece(_ n: Int, stop: Locked<Bool>, _ out: (Data) -> Void) -> Result<Void, AirFault> { n == 0 ? m.piece(n, stop: stop, out) : .failure(n == 1 ? .unreadable : .changed) }
        func close() { m.close() }
    }
    for on in [false, true] {
        AirPlaySession.converter = on ? AirPlaySession.conversion : nil
        let s = AirStream(source: stream.source, maker: Broken(AirCopy(stream.source)!), audio: nil, texts: [])!, told = Locked<[AirStream.Remedy]>([])
        s.onTrouble = { r in told.mutate { $0.append(r) } }
        _ = s.respond(to: "v0.m4s"); _ = s.respond(to: "v1.m4s"); let none = told.value.count
        for _ in 0..<3 { _ = s.respond(to: "v2.m4s") }; s.slow()
        var right = false
        switch told.value.first { case .convert?: right = on; case .fail(let why)?: right = !on && !why.isEmpty; default: break }
        check(none == 0 && told.value.count == 1 && right, "a copy that can't go on says so once: \(told.value)")
    }
case "write":                                                  // each rendition as one file, to look into
    for r in renditions { let u = whole(stream, r, order: Array(lengths(r).indices)); let to = URL(fileURLWithPath: args[3]).appendingPathComponent(r + ".mp4"); try? FileManager.default.removeItem(at: to); try! FileManager.default.moveItem(at: u, to: to) }
case "order":
    let copied = renditions.filter { $0 == "v" || args.dropFirst(3).contains($0) }
    for r in copied {
        let n = lengths(r).count, some = n > 40 ? Array(0..<20) + Array(n - 20..<n) : Array(0..<n), again = open()!
        let one = some.map { stream.respond(to: name(r, $0))!.data }, two = some.reversed().map { again.respond(to: name(r, $0))!.data }
        check(one == Array(two.reversed()), "\(r): \(some.count) pieces, the same bytes backwards")
    }
    let jobs = renditions.flatMap { r in (0..<min(30, lengths(r).count)).map { name(r, $0) } }.shuffled(), got = Locked(0), gate = NSLock()
    let a = CACurrentMediaTime()
    DispatchQueue.concurrentPerform(iterations: jobs.count) { i in if let d = stream.respond(to: jobs[i])?.data, d.count > 100 { gate.withLock { got.value += 1 } } }
    check(got.value == jobs.count, String(format: "%d pieces of everything at once, in %.2f s", jobs.count, CACurrentMediaTime() - a))
    for p in ["", "v", "v.m4s", "v-1.m4s", "v+1.m4s", "v99999.m4s", "v99999999999999999999999.m4s", "a0-99999.m4s", "a9.m3u8", "a0-.m4s", "a0-1-2.m4s", "../x", ".", "s", "a0.m4s"] { if stream.respond(to: p) != nil { check(false, "answers \(p)") } }
    let late = Locked(0), q = DispatchQueue(label: "calls", attributes: .concurrent), group = DispatchGroup()
    for j in jobs + jobs { q.async(group: group) { _ = stream.respond(to: j) } }
    usleep(20_000); stream.close()
    for j in jobs { if stream.respond(to: j) != nil { late.value += 1 } }
    let b = CACurrentMediaTime(); group.wait()
    check(late.value == 0 && stream.respond(to: "master.m3u8") == nil, String(format: "nothing after close(), the calls under way over in %.2f s", CACurrentMediaTime() - b))
case "big":
    print(String(format: "      first playlist %.2f s after opening, footprint %.0f MB", opened, footprint()))
    let n = lengths("v").count
    for r in renditions { for k in [0, n / 2, n / 2 + 1, n - 1] {
        let a = CACurrentMediaTime(), d = stream.respond(to: name(r, k))?.data
        check(d != nil, String(format: "%@: %.2f MB in %.3f s", name(r, k), Double(d?.count ?? 0) / 1e6, CACurrentMediaTime() - a))
    } }
    print(String(format: "      footprint %.0f MB", footprint()))
    var peaks: [Double] = [], largest = 0
    for _ in 0..<2 {
        var peak = 0.0
        for k in 0..<min(n, 60) { for r in renditions { autoreleasepool { largest = max(largest, stream.respond(to: name(r, k))?.data.count ?? 0) } }; peak = max(peak, footprint()) }
        peaks.append(peak)
    }
    // Matroska's bytes are the file's own mapping; anything else is read into memory, piece and answer, with the last stretches of sound
    let most = max(400, stream.source.mkv == nil ? 9 * Double(largest) / 1e6 : 0)
    check(peaks[1] < most && peaks[1] < peaks[0] * 1.15 + 30, String(format: "%d pieces in a row, twice: footprint at most %.0f and %.0f MB (%.0f allowed)", min(n, 60), peaks[0], peaks[1], most))
default: print("unknown mode"); failures = 1
}
_ = awake
finish()

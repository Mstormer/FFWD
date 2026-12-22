import AppKit
import AVFoundation
import ScreenCaptureKit
// Save Video As…'s conversions, on real clips:   Bench/build-harness.sh converttest && Bench/converttest/converttest out-dir clip…
// Per clip: the Mac's encoder at two qualities and with a height limit, HandBrake with the default settings when it is installed,
// a cancelled run of each (no file left), then pictures of the Save panel's strip and the progress window. Check the files with ffprobe.
NSApplication.shared.setActivationPolicy(.prohibited)
let out = URL(fileURLWithPath: CommandLine.arguments[1]); try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
var bad = 0
func check(_ ok: Bool, _ what: String) { print("\(ok ? "ok  " : "FAIL") \(what)"); if !ok { bad += 1 } }
func size(_ u: URL) -> Int { (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
func run(_ src: URL, _ name: String, _ o: ConvertJob.Options, cancelAfter: Double? = nil) -> (URL, Error?, Double, Int) {
    let dest = out.appendingPathComponent(name), job = ConvertJob(source: src, destination: dest, options: o)
    try? FileManager.default.removeItem(at: dest)
    var done = false, failure: Error?, steps = 0, last = 0.0
    let t = Date()
    job.start(progress: { p in steps += 1; last = p }, done: { e in failure = e; done = true })
    if let c = cancelAfter { spin(c); job.cancel() }
    while !done { spin(0.05) }
    _ = last
    return (dest, failure, Date().timeIntervalSince(t), steps)
}
func leftovers() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: out.path)) ?? []).filter { $0.hasPrefix(".ffwd-") } }

// the default HandBrake command is the owner's workflow, argument for argument
let a = HandBrake.arguments(from: URL(fileURLWithPath: "/a/in.mkv"), to: URL(fileURLWithPath: "/a/out.mp4"), quality: 22, preset: "medium", maxHeight: 0)
check(a == ["-i", "/a/in.mkv", "-o", "/a/out.mp4", "-f", "av_mp4", "--crop", "0:0:0:0", "-e", "x265", "-q", "22", "-a", "1", "-E", "copy"], "default HandBrake arguments: \(a.joined(separator: " "))")
check(HandBrake.progress(in: "Encoding: task 1 of 1, 12.34 % (55.10 fps, avg 60.02 fps, ETA 00h01m02s)") == 0.1234 && HandBrake.progress(in: "Muxing: this may take awhile...") == nil, "progress read from HandBrake's line")
UserDefaults.standard.removePersistentDomain(forName: "converttest")
check(ConvertPrefs.kind == .original && ConvertPrefs.handBrakeQuality == 22 && ConvertPrefs.handBrakePreset == "medium" && ConvertPrefs.fastQuality == 68 && ConvertPrefs.maxHeight == 0, "defaults: same as original, x265 22, medium, own size")

// CONVERT_NEW=1: only H.264 and sound only, with what each file then holds (AVFoundation reads it back)
func facts(_ u: URL) -> String {
    var text = "", done = false
    Task { @MainActor in
        let a = AVURLAsset(url: u), d = (try? await a.load(.duration).seconds) ?? 0
        text = String(format: "%.2f s", d)
        for t in (try? await a.load(.tracks)) ?? [] {
            guard let f = try? await t.load(.formatDescriptions).first else { continue }
            let c = CMFormatDescriptionGetMediaSubType(f), n = String([24, 16, 8, 0].map { Character(UnicodeScalar(UInt8(c >> $0 & 255))) })
            if t.mediaType == .video {
                let z = (try? await t.load(.naturalSize)) ?? .zero, tf = (try? await t.load(.preferredTransform)) ?? .identity
                text += " \(n) \(Int(z.width))x\(Int(z.height)) turn \(Int(tf.b)) " + (CMFormatDescriptionGetExtension(f, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String ?? "-")
            } else if let b = CMAudioFormatDescriptionGetStreamBasicDescription(f)?.pointee { text += " \(n) \(b.mChannelsPerFrame)ch \(Int(b.mSampleRate))" }
        }
        done = true
    }
    while !done { spin(0.02) }
    return text
}
/// The sound alone: an M4A's mdat (AVAudioFile leaves some 57 kB of free space in each file), an MP3 whole.
func soundBytes(_ u: URL) -> Int {
    guard u.pathExtension == "m4a", let d = try? Data(contentsOf: u) else { return size(u) }
    var o = 0
    while o + 8 <= d.count {
        let n = d[o..<o + 4].reduce(0) { $0 << 8 | Int($1) }
        if String(decoding: d[o + 4..<o + 8], as: UTF8.self) == "mdat" { return n > 8 ? n : d.count - o }
        if n < 8 { break }; o += n
    }
    return 0
}
if ProcessInfo.processInfo.environment["CONVERT_NEW"] != nil {
    for path in CommandLine.arguments.dropFirst(2) {
        let src = URL(fileURLWithPath: path), stem = src.lastPathComponent
        for k in [ConvertPrefs.Kind.h264, .m4a, .mp3] {
            let r = run(src, "\(stem)-\(k).\(k.ext("mp4"))", ConvertJob.Options(kind: k, handBrakeQuality: 22, handBrakePreset: "medium", fastQuality: 68, maxHeight: 0))
            print("\(r.1 == nil ? "made" : "none") \(stem) \(k): \(r.1?.localizedDescription ?? "\(size(r.0) / 1000) kB in \(String(format: "%.1f", r.2)) s, \(facts(r.0))")")
            if r.1 != nil { check(!FileManager.default.fileExists(atPath: r.0.path), "no file after a failure") }
        }
    }
    let src = URL(fileURLWithPath: CommandLine.arguments[2])
    for k in [ConvertPrefs.Kind.h264, .mp3] {
        let c = run(src, "cancel.\(k.ext("mp4"))", ConvertJob.Options(kind: k, handBrakeQuality: 22, handBrakePreset: "medium", fastQuality: 68, maxHeight: 0), cancelAfter: 0.1)
        check(c.1 != nil && !FileManager.default.fileExists(atPath: c.0.path), "\(k) cancelled: no file")
    }
    // the second sound track of a file with two (ffprobe or ear: 880 Hz), when one is given
    if let two = CommandLine.arguments.dropFirst(3).first {
        for k in [ConvertPrefs.Kind.m4a, .mp3] {
            var o = ConvertJob.Options(kind: k, handBrakeQuality: 22, handBrakePreset: "medium", fastQuality: 68, maxHeight: 0); o.audioIndex = 1
            check(run(URL(fileURLWithPath: two), "second.\(k.ext("mp4"))", o).1 == nil, "\(k) from the second track")
        }
    }
    // CONVERT_NOISE=file: the bitrate asked for is the one written (noise uses all of it)
    if let nf = ProcessInfo.processInfo.environment["CONVERT_NOISE"] {
        for k in [ConvertPrefs.Kind.m4a, .mp3] { for r in (k == .m4a ? [0] : []) + ConvertPrefs.soundRates {
            var o = ConvertJob.Options(kind: k, handBrakeQuality: 22, handBrakePreset: "medium", fastQuality: 68, maxHeight: 0); o.soundRate = r
            let f = run(URL(fileURLWithPath: nf), "rate-\(r).\(k.ext("mp4"))", o), got = Double(soundBytes(f.0)) * 8 / 1000 / 20
            check(f.1 == nil && (r == 0 || abs(got - Double(r)) < Double(r) * 0.12), "\(k) at \(r) kbps: wrote \(Int(got)) kbps")
        } }
    }
    check(leftovers().isEmpty, "nothing left behind")
    UserDefaults.standard.set(true, forKey: "saveVideoMoreOptions")
    let strip = SaveFormatView(); strip.appearance = NSAppearance(named: .darkAqua)
    let w = NSWindow(contentRect: strip.frame, styleMask: [.titled], backing: .buffered, defer: false); w.appearance = strip.appearance; w.contentView = strip; _ = adopt(w); spin(0.2)
    for k in [ConvertPrefs.Kind.h264, .m4a, .mp3] {
        strip.choose(k); spin(0.2); check(strip.kind == k && ConvertPrefs.kind == k, "\(k) can be chosen")
        if let r = strip.bitmapImageRepForCachingDisplay(in: strip.bounds) { strip.cacheDisplay(in: strip.bounds, to: r); try? r.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("strip-\(k).png")) }
    }
    strip.choose(.mp3); strip.chooseRate(320); strip.choose(.m4a); strip.chooseRate(128); strip.choose(.h264); strip.choose(.mp3)
    check(strip.chosen.soundRate == 320 && ConvertPrefs.soundRate(.m4a) == 128 && ConvertPrefs.fastQuality == 68, "each format remembers its own bitrate")
    strip.hasSound = false; check(strip.kind == .original, "a video with no sound: sound only is greyed and not chosen")
    print(bad == 0 ? "ALL OK" : "\(bad) FAILED"); exit(bad == 0 ? 0 : 1)
}

for path in CommandLine.arguments.dropFirst(2) {
    let src = URL(fileURLWithPath: path), stem = src.deletingPathExtension().lastPathComponent
    print("--- \(src.lastPathComponent) (\(size(src) / 1000) kB) ---")
    var o = ConvertJob.Options(kind: .fast, handBrakeQuality: 22, handBrakePreset: "medium", fastQuality: 68, maxHeight: 0)
    let mid = run(src, stem + "-fast68.mp4", o); o.fastQuality = 30
    let low = run(src, stem + "-fast30.mp4", o); o.fastQuality = 90
    let high = run(src, stem + "-fast90.mp4", o); o.fastQuality = 68; o.maxHeight = 480
    let small = run(src, stem + "-fast68-480.mp4", o); o.maxHeight = 0
    for (n, r) in [("68", mid), ("30", low), ("90", high), ("68 up to 480p", small)] {
        check(r.1 == nil && size(r.0) > 1000, "this Mac's encoder, quality \(n): \(size(r.0) / 1000) kB in \(String(format: "%.1f", r.2)) s, \(r.3) progress steps\(r.1.map { " — \($0.localizedDescription)" } ?? "")")
    }
    check(size(low.0) < size(mid.0) && size(mid.0) < size(high.0), "the quality figure changes the file: 30 < 68 < 90")
    let c1 = run(src, stem + "-fast-cancelled.mp4", o, cancelAfter: 0.3)
    check(c1.1 != nil && !FileManager.default.fileExists(atPath: c1.0.path) && leftovers().isEmpty, "this Mac's encoder cancelled: no file, nothing left behind (\(c1.1?.localizedDescription ?? "no error"))")
    if HandBrake.executable != nil {
        o.kind = .handBrake
        let hb = run(src, stem + "-handbrake22.mp4", o)
        check(hb.1 == nil && size(hb.0) > 1000, "HandBrake x265 22: \(size(hb.0) / 1000) kB in \(String(format: "%.1f", hb.2)) s, \(hb.3) progress steps\(hb.1.map { " — \($0.localizedDescription)" } ?? "")")
        let c2 = run(src, stem + "-hb-cancelled.mp4", o, cancelAfter: 1.0)
        check(c2.1 != nil && !FileManager.default.fileExists(atPath: c2.0.path) && leftovers().isEmpty, "HandBrake cancelled: no file, nothing left behind")
    } else { print("     HandBrake not installed: skipped") }
}
// a file the Mac's encoder can't read fails with words, and leaves nothing
let junk = out.appendingPathComponent("junk.avi"); try? Data(repeating: 3, count: 4000).write(to: junk)
let j = run(junk, "junk-out.mp4", ConvertJob.Options(kind: .fast, handBrakeQuality: 22, handBrakePreset: "medium", fastQuality: 68, maxHeight: 0))
check(j.1 != nil && !FileManager.default.fileExists(atPath: j.0.path) && leftovers().isEmpty, "unreadable file: \"\(j.1?.localizedDescription ?? "no error")\", nothing left behind")

// pictures: the Save panel's strip in each state, and the progress window
func save(_ w: NSWindow, _ name: String) {
    let cfg = SCStreamConfiguration(); cfg.width = Int(w.frame.width * 2); cfg.height = Int(w.frame.height * 2)
    guard let img = capture(w, cfg) else { print("FAIL no capture \(name)"); bad += 1; return }
    try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(name + ".png"))
}
UserDefaults.standard.set(true, forKey: "saveVideoMoreOptions")
let strip = SaveFormatView()
let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
w.appearance = NSAppearance(named: .darkAqua); w.contentView = strip; _ = adopt(w); w.orderFront(nil); spin(0.3)
for (k, n) in [(ConvertPrefs.Kind.original, "strip-original"), (.fast, "strip-fast"), (.handBrake, "strip-handbrake")] { strip.choose(k); spin(0.3); save(w, n) }
strip.fastPossible = false; spin(0.2); check(strip.kind != .fast, "a file the Mac's encoder can't read: its choice is greyed and not chosen")
if let first = CommandLine.arguments.dropFirst(2).first {
    let job = ConvertJob(source: URL(fileURLWithPath: first), destination: out.appendingPathComponent("window-test.mp4"), options: ConvertJob.Options(kind: HandBrake.executable != nil ? .handBrake : .fast, handBrakeQuality: 22, handBrakePreset: "medium", fastQuality: 68, maxHeight: 0))
    let c = ConvertWindowController(job: job); c.window!.appearance = NSAppearance(named: .darkAqua)
    var finished = false; c.onDone = { _ in finished = true }
    _ = adopt(c.window!); c.run(); _ = adopt(c.window!); spin(1.2); save(c.window!, "window-running")
    var waited = 0.0; while !finished && waited < 120 { spin(0.1); waited += 0.1 }
    spin(0.3); save(c.window!, "window-done"); check(finished, "the progress window reaches its end")
}
exit(bad == 0 ? 0 : 1)

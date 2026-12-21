// Black-box player benchmark.
// Launches a player on a barcoded test video, drives it with real HID events (keys / mouse),
// records the screen with ScreenCaptureKit at the display's refresh rate, and reads the frame
// number burned into every video frame. Output: one JSON file with every input event and every
// picture the player put on screen, both on the host clock.
//
// usage: bench <player> <video> <scenario> <out.json> [--bar x0,x1,yFromBottom]
//   player:   FFWD | Leah | IINA | VLC | mpv   ("Flick", the old name, still means FFWD)
//   scenario: hold | drag | click | play4x

import AppKit
import ApplicationServices
import CoreMedia
import CoreImage
import ScreenCaptureKit
import AVFoundation

setvbuf(stdout, nil, _IONBF, 0)
_ = NSApplication.shared

let args = CommandLine.arguments
guard args.count >= 5 else { print("usage: bench <player> <video> <scenario> <out.json> [--bar x0,x1,yb]"); exit(2) }
let playerName = args[1] == "Flick" ? "FFWD" : args[1], videoPath = args[2], scenario = args[3], outPath = args[4]
var barSpec: (Double, Double, Double)?
let noBar = ProcessInfo.processInfo.environment["BENCH_NOBAR"] != nil
if let i = args.firstIndex(of: "--bar"), i + 1 < args.count {
    let p = args[i + 1].split(separator: ",").compactMap { Double($0) }
    if p.count == 3 { barSpec = (p[0], p[1], p[2]) }
}

func now() -> Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }
func sleep(_ s: Double) { Thread.sleep(forTimeInterval: s) }

// MARK: - Launching and placing the player

struct Launch { let ownerName: String; let bundleID: String? }
let launch: Launch = {
    switch playerName {
    case "mpv": return Launch(ownerName: "mpv", bundleID: nil)
    case "IINA": return Launch(ownerName: "IINA", bundleID: "com.colliderli.iina")
    case "VLC": return Launch(ownerName: "VLC", bundleID: "org.videolan.vlc")
    case "Leah": return Launch(ownerName: "Leah", bundleID: nil)
    case "Movist": return Launch(ownerName: "Movist Pro", bundleID: "com.movist.MovistPro")
    default: let e = ProcessInfo.processInfo.environment; return Launch(ownerName: e["FFWD_OWNER"] ?? e["FLICK_OWNER"] ?? "FFWD", bundleID: e["FFWD_BUNDLE"] ?? e["FLICK_BUNDLE"] ?? "com.amplifyinteractions.ffwd")
    }
}()

func appPath() -> String {
    switch playerName {
    case "FFWD": let e = ProcessInfo.processInfo.environment; if let a = e["FFWD_APP"] ?? e["FLICK_APP"] { return a }; return URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/../build/FFWD.app").standardizedFileURL.path
    case "Movist": return "/Applications/Movist Pro.app"
    default: return "/Applications/\(playerName).app"
    }
}

var proc: Process?
func startPlayer() {
    if playerName == "mpv" {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/mpv")
        p.arguments = ["--no-config", "--pause", "--keep-open=yes", "--hwdec=auto", "--geometry=1600x900+0+40", videoPath]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try! p.run()
        proc = p
    } else {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        // play2/play4 in IINA and VLC: started at that speed from the command line (their speed keys step differently)
        let r = scenario.hasPrefix("play") ? Int(scenario.dropFirst(4)) ?? 1 : 1
        if playerName == "IINA" && scenario.hasPrefix("play") {
            killIINACli()   // IINA keeps the last speed: always start at this one
            p.executableURL = URL(fileURLWithPath: "/Applications/IINA.app/Contents/MacOS/iina-cli")
            p.arguments = ["--no-stdin", videoPath, "--mpv-speed=\(r)", "--mpv-resume-playback=no", "--mpv-save-position-on-quit=no"]   // IINA resumes by the real file behind the symlink, speed included; p.standardInput = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try! p.run(); return
        }
        // VLC resizes its window to the video unless told not to; every player gets the same 1600x900 window
        p.arguments = playerName == "VLC" ? ["-a", appPath(), "--args", "--no-macosx-video-autoresize", "--no-osd"] + (r != 1 ? ["--rate=\(r)"] : []) + [videoPath]
                                          : ["-a", appPath(), videoPath]
        try! p.run(); p.waitUntilExit()
    }
}

func runningApp() -> NSRunningApplication? {
    // CGWindowList is always current (NSWorkspace's list goes stale in a CLI process)
    let l = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in l where (w[kCGWindowOwnerName as String] as? String) == launch.ownerName {
        if let pid = w[kCGWindowOwnerPID as String] as? Int32, let a = NSRunningApplication(processIdentifier: pid), !a.isTerminated { return a }
    }
    return nil
}

func killIINACli() {   // a waiting iina-cli from an earlier run re-sends its file and speed to the next IINA
    let k = Process(); k.executableURL = URL(fileURLWithPath: "/usr/bin/pkill"); k.arguments = ["-f", "iina-cli"]
    try? k.run(); k.waitUntilExit()
}
func quitPlayer() {
    if playerName == "IINA" { killIINACli() }
    if let p = proc { p.terminate(); p.waitUntilExit(); return }
    runningApp()?.terminate()
    for _ in 0..<50 where runningApp() != nil { sleep(0.1) }
    runningApp()?.forceTerminate()
}

/// The drag's pointer path. hand: like a hand, short bursts of movement (150–300 ms) with holds (80–200 ms) between
/// them, from a fixed seed, so every player and run gets the same path; otherwise one steady sweep.
struct HandPath {
    let hand: Bool
    var seed: UInt64 = 0x5EED_F00D
    mutating func rnd(_ lo: Double, _ hi: Double) -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return lo + (hi - lo) * Double(seed >> 11) / Double(1 << 53) }
    mutating func sweep(_ from: CGFloat, _ to: CGFloat, _ dur: Double, y: CGFloat) {
        // a schedule of (start, end, moving) stretches covering dur; the pointer advances only while moving
        var plan: [(Double, Double, Bool)] = [], t = 0.0, moving = true
        while t < dur { let d = hand ? (moving ? rnd(0.15, 0.30) : rnd(0.08, 0.20)) : dur; plan.append((t, min(dur, t + d), moving)); t += d; moving.toggle() }
        let total = plan.filter { $0.2 }.reduce(0.0) { $0 + $1.1 - $1.0 }
        func progress(_ at: Double) -> Double {
            var done = 0.0
            for (a, b, m) in plan where m { if at >= b { done += b - a } else if at > a { done += at - a } }
            return min(1, done / total)
        }
        let t0 = now()
        while true {
            let e = now() - t0; if e >= dur { break }
            if plan.contains(where: { !$0.2 && $0.0 <= e && e < $0.1 }) { sleep(0.008); continue }   // holding still: no events
            mouse(.leftMouseDragged, CGPoint(x: from + (to - from) * progress(e), y: y)); sleep(0.008)
        }
        mouse(.leftMouseDragged, CGPoint(x: to, y: y))
    }
}

/// Place the player's main window at the same spot and size for every player.
// global points, top-left origin, main display. BENCH_X shifts the window sideways (e.g. to keep the barcode
// clear of a system prompt sitting mid-screen); every player in a run gets the same position.
let target = CGRect(x: Double(ProcessInfo.processInfo.environment["BENCH_X"] ?? "") ?? 0, y: Double(ProcessInfo.processInfo.environment["BENCH_Y"] ?? "") ?? 40, width: 1600, height: 900)
func placeWindow(_ pid: pid_t) -> Bool {
    let app = AXUIElementCreateApplication(pid)
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &v) == .success,
          let wins = v as? [AXUIElement], let w = wins.first else { return false }
    var pos = target.origin, size = target.size
    AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &pos)!)
    AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
    return true
}

// MARK: - Input

let src = CGEventSource(stateID: .hidSystemState)
var inputs: [[String: Any]] = []
func log(_ kind: String, _ extra: [String: Any] = [:]) {
    var e = extra; e["t"] = now(); e["kind"] = kind
    inputs.append(e)
}

func key(_ code: CGKeyCode, down: Bool, repeat r: Bool = false) {
    let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)!
    if r { e.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
    if (123...126).contains(code) { e.flags = [.maskSecondaryFn, .maskNumericPad] }   // what a real arrow key carries
    log(down ? (r ? "keyRepeat" : "keyDown") : "keyUp", ["code": Int(code)])
    e.post(tap: .cghidEventTap)
}

func tap(_ code: CGKeyCode) { key(code, down: true); sleep(0.03); key(code, down: false) }

func mouse(_ type: CGEventType, _ p: CGPoint) {
    let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: .left)!
    let kind: String
    switch type {
    case .leftMouseDown: kind = "down"
    case .leftMouseUp: kind = "up"
    case .leftMouseDragged: kind = "drag"
    default: kind = "move"
    }
    log(kind, ["x": p.x, "y": p.y])
    e.post(tap: .cghidEventTap)
}

// MARK: - Capture + barcode

final class Recorder: NSObject, SCStreamOutput {
    var frames: [(Double, Int)] = []
    var latest: CVPixelBuffer?
    var video: CGRect?            // video rect inside the captured image, in pixels
    var lastDump = 0.0
    var misses = 0
    var recalibrating = false
    var recalibrations = 0
    static let calQ = DispatchQueue(label: "cal", qos: .utility)
    static let dumpDir = ProcessInfo.processInfo.environment["BENCH_DUMP"]
    static let ciContext = CIContext()
    let lock = NSLock()
    // race: every captured frame also goes to a movie (RACE_OUT), with its host time, for the promo's side-by-side
    var writer: AVAssetWriter?; var wInput: AVAssetWriterInput?; var wStarted = false; var wFirst = 0.0

    func stream(_ s: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let px = CMSampleBufferGetImageBuffer(sb) else { return }
        let t = CMSampleBufferGetPresentationTimeStamp(sb).seconds
        lock.lock(); defer { lock.unlock() }
        latest = px
        if let w = writer, let i = wInput {
            if !wStarted { w.startWriting(); w.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sb)); wFirst = t; wStarted = true }
            if i.isReadyForMoreMediaData { i.append(sb) }
        }
        if let d = Recorder.dumpDir, t - lastDump > 0.25 {
            lastDump = t
            let ci = CIImage(cvPixelBuffer: px)
            if let cg = Recorder.ciContext.createCGImage(ci, from: ci.extent) {
                let n = String(format: "%@/%.3f.png", d, t)
                try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: n))
            }
        }
        if let v = video {
            let n = noBar ? pictureID(px, v, at: t) : Recorder.decode(px, v)
            frames.append((t, n))
            // A player that re-lays out its window mid-run (IINA does) moves the strip: find it again.
            misses = n < 0 ? misses + 1 : 0
            if misses >= 24 && !recalibrating {
                recalibrating = true
                Recorder.calQ.async { [weak self] in
                    let r = calibrate(px)
                    self?.lock.lock()
                    if let r { self?.video = r; self?.recalibrations += 1 }
                    self?.misses = 0; self?.recalibrating = false
                    self?.lock.unlock()
                }
            }
        }
    }

    // BENCH_NOBAR: the clip carries no frame barcode (the owner's own footage, read in place). Each new picture
    // gets the next number: a 32x18 grey thumbnail of the middle of the video, clear of every player's
    // controls, differing from the last one by more than noise.
    // Each capture: a 16x9 grey thumbnail of the whole video (blocks averaged over 8x8 samples), kept with its time so
    // the analysis can match it to the clip's own frames. Rows 1-5 are clear of every player's controls; picture
    // numbers count changes there (dithering and control animations are small, so the analysis decides by matching).
    var lastThumb: [Double]?
    var pictureCount = 0
    var diffs: [(Double, Double)] = []
    var thumbs: [(Double, [Int])] = []
    func pictureID(_ px: CVPixelBuffer, _ v: CGRect, at t: Double = 0) -> Int {
        CVPixelBufferLockBaseAddress(px, .readOnly); defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
        let w = CVPixelBufferGetWidth(px), h = CVPixelBufferGetHeight(px), bpr = CVPixelBufferGetBytesPerRow(px)
        let base = CVPixelBufferGetBaseAddress(px)!.assumingMemoryBound(to: UInt8.self)
        var th = [Double](repeating: 0, count: 16 * 9)
        for gy in 0..<9 { for gx in 0..<16 {
            var sum = 0
            for sy in 0..<8 { for sx in 0..<8 {
                let x = max(0, min(w - 1, Int(v.minX + v.width * (Double(gx) + (Double(sx) + 0.5) / 8) / 16)))
                let y = max(0, min(h - 1, Int(v.minY + v.height * (Double(gy) + (Double(sy) + 0.5) / 8) / 9)))
                let o = y * bpr + x * 4
                sum += (Int(base[o]) + 2 * Int(base[o + 1]) + Int(base[o + 2])) / 4
            } }
            th[gy * 16 + gx] = Double(sum) / 64
        } }
        thumbs.append((t, th.map { Int($0.rounded()) }))
        if let l = lastThumb {
            var d = 0.0
            for i in 16..<(6 * 16) { d += abs(l[i] - th[i]) }
            d /= 80
            diffs.append((t, d))
            if d > 0.05 { pictureCount += 1 }
        }
        lastThumb = th
        return pictureCount
    }
    func noBarData() -> ([[Double]], [[Any]]) { lock.lock(); defer { lock.unlock() }; return (diffs.map { [$0.0, $0.1] }, thumbs.map { [$0.0, $0.1] }) }
    func thumbNow() -> [Double]? { lock.lock(); defer { lock.unlock() }; return lastThumb }

    func snapshot() -> CVPixelBuffer? { lock.lock(); defer { lock.unlock() }; return latest }
    func setVideo(_ r: CGRect) { lock.lock(); video = r; lock.unlock() }
    func take() -> [(Double, Int)] { lock.lock(); defer { lock.unlock() }; return frames }

    /// Read the 16-bit frame number. -1 if the strip isn't cleanly visible (overlay, transition, mid-blend).
    static func decode(_ px: CVPixelBuffer, _ v: CGRect) -> Int {
        CVPixelBufferLockBaseAddress(px, .readOnly); defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
        let w = CVPixelBufferGetWidth(px), h = CVPixelBufferGetHeight(px)
        let bpr = CVPixelBufferGetBytesPerRow(px)
        let base = CVPixelBufferGetBaseAddress(px)!.assumingMemoryBound(to: UInt8.self)
        func luma(_ fx: Double, _ fy: Double) -> Int {
            let cx = Int(v.minX + v.width * fx), cy = Int(v.minY + v.height * fy)
            var sum = 0
            for dy in -1...1 { for dx in -1...1 {
                let x = max(0, min(w - 1, cx + dx * 2)), y = max(0, min(h - 1, cy + dy * 2))
                sum += Int(base[y * bpr + x * 4 + 1])
            } }
            return sum / 9
        }
        var n = 0
        for b in 0..<16 {
            let fx = (1920 + 48 + Double(b) * 96) / 3840
            let top = luma(fx, 624 / 2160), bot = luma(fx, 672 / 2160)
            // the two rows are exact complements: one near black, one near white
            if min(top, bot) > 70 || max(top, bot) < 170 { return -1 }
            if top > bot { n |= 1 << b }
        }
        return n
    }

    /// Alignment quality: how cleanly every bit's rows hit black and white. Higher is better.
    static func score(_ px: CVPixelBuffer, _ v: CGRect) -> Int {
        var total = 0
        for dy in [-4.0, 0, 4] {
            for dx in [-4.0, 0, 4] {
                if decode(px, v.offsetBy(dx: dx, dy: dy)) < 0 { return -1 }
                total += 1
            }
        }
        return total
    }
}

/// Find where the 16:9 video sits inside the captured window (titlebars and toolbars differ per player).
func calibrate(_ px: CVPixelBuffer) -> CGRect? {
    if noBar {   // the whole 16:9 video at the top of the window (VLC's control strip sits below it)
        let W = Double(CVPixelBufferGetWidth(px)), H = Double(CVPixelBufferGetHeight(px))
        return CGRect(x: 0, y: 0, width: W, height: min(H, W * 9 / 16))
    }
    let W = Double(CVPixelBufferGetWidth(px)), H = Double(CVPixelBufferGetHeight(px))
    // Gather every aspect-fit candidate whose barcode reads robustly (survives ±4 px jitter), then take the
    // centre of that region so we sit in the middle of the strip rows, not on an edge.
    var ok: [CGRect] = []
    for top in stride(from: 0.0, through: 140, by: 1) {
        for bottom in stride(from: 0.0, through: 200, by: 2) {
            let ah = H - top - bottom
            var vw = W, vh = W * 9 / 16
            if vh > ah { vh = ah; vw = ah * 16 / 9 }
            let r = CGRect(x: (W - vw) / 2, y: top + (ah - vh) / 2, width: vw, height: vh)
            if Recorder.score(px, r) > 0 { ok.append(r) }
        }
    }
    guard !ok.isEmpty else { return nil }
    // Several near-miss rects decode a still frame. Take the one deepest inside the valid region:
    // the most offsets in a ±8 px grid that still decode; ties go to the larger rect.
    func depth(_ r: CGRect) -> Int {
        var n = 0
        for dy in stride(from: -8.0, through: 8, by: 2) { for dx in stride(from: -8.0, through: 8, by: 2) {
            if Recorder.decode(px, r.offsetBy(dx: dx, dy: dy)) >= 0 { n += 1 }
        } }
        return n
    }
    let step = max(1, ok.count / 400)
    let scored = stride(from: 0, to: ok.count, by: step).map { (ok[$0], depth(ok[$0])) }
    return scored.max { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0.width < $1.0.width }?.0
}

// MARK: - Run

/// Every video decoder service on the Mac (VideoToolbox runs one per client process).
func decoderPIDs() -> [Int32] {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep"); p.arguments = ["-f", "VTDecoderXPCService"]
    let pipe = Pipe(); p.standardOutput = pipe; try? p.run(); p.waitUntilExit()
    return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").compactMap { Int32($0) }
}
/// Decoders that existed before the player started belong to other apps (photo analysis, a browser, the last player):
/// the playback CPU counts only decoders started after it (owner, 2026-12-10: mediaanalysisd's decoding was counted
/// as FFWD's and tripled its figure). Ones another app starts during the run can't be told apart; they are reported
/// as `otherDecoders` (started before) so a busy run shows.
var preexistingDecoders = Set<Int32>()

let rec = Recorder()
var result: [String: Any] = ["player": playerName, "video": videoPath, "scenario": scenario]
let done = DispatchSemaphore(value: 0)

Task.detached {
    quitPlayer()
    sleep(1.0)                                                  // let the last player's decoder exit
    preexistingDecoders = Set(decoderPIDs())
    startPlayer()
    var app: NSRunningApplication?
    var placed = false
    for _ in 0..<60 {
        sleep(0.25)
        guard let a = runningApp(), !a.isTerminated else { continue }
        app = a
        if placeWindow(a.processIdentifier) { placed = true; break }
    }
    guard let app else { print("player did not start"); exit(1) }
    if !placed { print("could not place window") }
    sleep(1.0)
    // Movist Pro's trial sheet comes up on the player window at each launch: Continue Trial (owner 2026-12-21), pressed through AX
    if playerName == "Movist" {
        func ax(_ e: AXUIElement, _ k: String) -> CFTypeRef? { var v: CFTypeRef?; AXUIElementCopyAttributeValue(e, k as CFString, &v); return v }
        func find(_ e: AXUIElement, _ d: Int) -> AXUIElement? {
            if (ax(e, "AXRole") as? String) == "AXButton", (ax(e, "AXTitle") as? String) == "Continue Trial" { return e }
            if d > 6 { return nil }
            for c in (ax(e, "AXChildren") as? [AXUIElement]) ?? [] { if let f = find(c, d + 1) { return f } }
            return nil
        }
        for _ in 0..<20 { if let b = find(AXUIElementCreateApplication(app.processIdentifier), 0) { AXUIElementPerformAction(b, kAXPressAction as CFString); sleep(0.5); break }; sleep(0.25) }
    }
    app.activate(options: [.activateIgnoringOtherApps])
    _ = placeWindow(app.processIdentifier)
    sleep(1.0)

    let content = try! await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    guard let win = content.windows.filter({ $0.owningApplication?.processID == app.processIdentifier && $0.windowLayer == 0 && $0.frame.width > 400 })
            .max(by: { $0.frame.width < $1.frame.width }) else { print("no window"); exit(1) }
    let display = content.displays.first { $0.frame.contains(CGPoint(x: win.frame.midX, y: win.frame.midY)) } ?? content.displays[0]
    let cfg = SCStreamConfiguration()
    let scale = Double(ProcessInfo.processInfo.environment["BENCH_SCALE"] ?? "") ?? 1.0
    cfg.sourceRect = CGRect(x: win.frame.minX - display.frame.minX, y: win.frame.minY - display.frame.minY, width: win.frame.width, height: win.frame.height)
    cfg.width = Int(win.frame.width * scale); cfg.height = Int(win.frame.height * scale)
    cfg.minimumFrameInterval = CMTime(value: 1, timescale: 240)
    cfg.queueDepth = 8
    cfg.showsCursor = false
    cfg.pixelFormat = kCVPixelFormatType_32BGRA
    let filter = SCContentFilter(display: display, excludingWindows: [])
    let stream = SCStream(filter: filter, configuration: cfg, delegate: nil)
    if let ro = ProcessInfo.processInfo.environment["RACE_OUT"] {
        let w = try! AVAssetWriter(outputURL: URL(fileURLWithPath: ro), fileType: .mov)
        w.movieFragmentInterval = CMTime(value: 2, timescale: 1)
        let i = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: cfg.width, AVVideoHeightKey: cfg.height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 20_000_000, AVVideoExpectedSourceFrameRateKey: 60]])
        i.expectsMediaDataInRealTime = true; w.add(i); rec.writer = w; rec.wInput = i
    }
    try! stream.addStreamOutput(rec, type: .screen, sampleHandlerQueue: DispatchQueue(label: "cap", qos: .userInteractive))
    try! await stream.startCapture()
    result["window"] = ["x": win.frame.minX, "y": win.frame.minY, "w": win.frame.width, "h": win.frame.height]

    // Make the window frontmost and settle; then pause if the player auto-played.
    let wf = win.frame
    // Focus by clicking the window's top edge (titlebar strip: no player acts on it), then insist it's frontmost.
    mouse(.mouseMoved, CGPoint(x: wf.midX, y: wf.minY + 6)); sleep(0.1)
    mouse(.leftMouseDown, CGPoint(x: wf.midX, y: wf.minY + 6)); sleep(0.05)
    mouse(.leftMouseUp, CGPoint(x: wf.midX, y: wf.minY + 6)); sleep(0.4)
    var front = false
    for _ in 0..<20 { if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier { front = true; break }; sleep(0.1) }
    guard front else { print("player is not frontmost; refusing to send keys"); try? await stream.stopCapture(); quitPlayer(); exit(1) }
    result["windowAfterPlace"] = ["w": wf.width, "h": wf.height]
    mouse(.mouseMoved, CGPoint(x: wf.midX, y: wf.midY))
    sleep(0.8)
    var vrect: CGRect?
    for _ in 0..<30 { if let px = rec.snapshot(), let r = calibrate(px) { vrect = r; break }; sleep(0.2) }
    if vrect == nil, let px = rec.snapshot() {
        let ci = CIImage(cvPixelBuffer: px)
        let cg = CIContext().createCGImage(ci, from: ci.extent)!
        try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: outPath + ".calfail.png"))
    }
    guard let vrect else { print("calibration failed (barcode not found)"); try? await stream.stopCapture(); quitPlayer(); exit(1) }
    rec.setVideo(vrect)
    result["videoRect"] = ["x": vrect.minX, "y": vrect.minY, "w": vrect.width, "h": vrect.height]
    sleep(0.6)
    func moving() -> Bool {
        if noBar {   // the picture's top rows half a second apart: control animations and dithering change them far less
            // a paused picture doesn't change at all (no captures even arrive); a slow drone pan changes a little
            guard let a = rec.thumbNow() else { return false }
            sleep(0.8)
            guard let b = rec.thumbNow() else { return false }
            return (16..<(6 * 16)).reduce(0.0) { $0 + abs(a[$1] - b[$1]) } / 80 > 0.3
        }
        // compare the last *readable* frame numbers half a second apart
        func lastValid() -> Int? { rec.take().last(where: { $0.1 >= 0 })?.1 }
        var a: Int?
        for _ in 0..<10 { a = lastValid(); if a != nil { break }; sleep(0.1) }
        sleep(0.5)
        return a != lastValid()
    }
    if true {   // every scenario starts paused (playback scenarios press Play themselves)
        if moving() { tap(49); sleep(0.4) }
        if moving() { tap(49); sleep(0.4) }
        if moving() { print("could not pause player") }
    }
    sleep(1.0)
    for _ in 0..<20 { if let px = rec.snapshot(), let r = calibrate(px) { rec.setVideo(r); result["videoRect"] = ["x": r.minX, "y": r.minY, "w": r.width, "h": r.height]; break }; sleep(0.2) }
    sleep(0.3)
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else {
        print("lost focus; aborting"); try? await stream.stopCapture(); quitPlayer(); exit(1)
    }
    log("start")

    switch scenario {
    case "hold":
        // Hold → for 4 s with key repeat every 33 ms (fast user key-repeat setting), release, then watch it settle.
        // IINA on this Mac is configured with "x = seek 10" and no arrow binding: use the owner's skip key.
        let k: CGKeyCode = playerName == "IINA" ? 7 : 124
        result["holdKey"] = Int(k)
        key(k, down: true)
        sleep(0.25)
        let t0 = now()
        while now() - t0 < 4.0 { key(k, down: true, repeat: true); sleep(0.033) }
        key(k, down: false)
        sleep(2.5)
    case "race":
        // the promo's side-by-side: the same clicks and the same drag for every player, every input time logged
        guard let (x0, x1, yb) = barSpec else { print("--bar needed"); exit(2) }
        let y = wf.maxY - yb, ax = wf.minX + x0, bx = wf.minX + x1
        mouse(.mouseMoved, CGPoint(x: ax + 40, y: y)); sleep(0.7)
        for f in (ProcessInfo.processInfo.environment["RACE_NOCLICK"] != nil ? [] : [0.62, 0.41, 0.83, 0.28]) {
            let x = ax + (bx - ax) * f
            mouse(.mouseMoved, CGPoint(x: x, y: y)); sleep(0.3)
            log("raceClick", ["f": f])
            mouse(.leftMouseDown, CGPoint(x: x, y: y)); sleep(0.05)
            mouse(.leftMouseUp, CGPoint(x: x, y: y))
            sleep(2.2)
        }
        let fx = ax + (bx - ax) * 0.05, tx = ax + (bx - ax) * 0.95
        mouse(.mouseMoved, CGPoint(x: fx, y: y)); sleep(0.4)
        mouse(.leftMouseDown, CGPoint(x: fx, y: y))
        log("raceDrag")
        // RACE_HAND=1: the benchmark's hand-like drag (draghand's first sweep, same seed), so the film shows what was measured
        var hp = HandPath(hand: ProcessInfo.processInfo.environment["RACE_HAND"] != nil)
        hp.sweep(fx, tx, 3.0, y: y); sleep(0.3)
        mouse(.leftMouseUp, CGPoint(x: tx, y: y))
        log("raceDragEnd")
        sleep(2.0)
    case "drag", "draghand", "click":
        guard let (x0, x1, yb) = barSpec else { print("--bar needed"); exit(2) }
        let y = wf.maxY - yb
        let ax = wf.minX + x0, bx = wf.minX + x1
        mouse(.mouseMoved, CGPoint(x: ax + 40, y: y)); sleep(0.7)
        mouse(.mouseMoved, CGPoint(x: ax + 50, y: y)); sleep(0.3)
        if scenario == "drag" || scenario == "draghand" {
            // forward sweep 5% → 95% in 3 s, rest 0.5 s, back sweep to 30% in 1.5 s, release.
            // draghand: the same path and times, but like a hand: short bursts of movement with holds between them
            // (bursts 150–300 ms, holds 80–200 ms, from a fixed seed, so every player and run gets the same pointer
            // path). The steady drag never stops, and VLC shows no new picture until the pointer stops.
            var hp = HandPath(hand: scenario == "draghand")
            func sweep(_ from: CGFloat, _ to: CGFloat, _ dur: Double) { hp.sweep(from, to, dur, y: y) }
            let fx = ax + (bx - ax) * 0.05, tx = ax + (bx - ax) * 0.95, back = ax + (bx - ax) * 0.30
            mouse(.leftMouseDown, CGPoint(x: fx, y: y))
            log("dragStart")
            sweep(fx, tx, 3.0)
            log("dragRest")
            sleep(0.5)
            sweep(tx, back, 1.5)
            mouse(.leftMouseUp, CGPoint(x: back, y: y))
            sleep(2.0)
            // three more short drags released at fixed spots, the same for every player: how long a release
            // takes depends on how far past a keyframe it lands, so one release point is mostly luck
            var from = back
            for f in [0.47, 0.64, 0.21] {
                let to = ax + (bx - ax) * f
                mouse(.leftMouseDown, CGPoint(x: from, y: y))
                sweep(from, to, 1.0)
                mouse(.leftMouseUp, CGPoint(x: to, y: y))
                sleep(2.0)
                from = to
            }
        } else {
            // the same 12 spots on the bar for every run and every player, so medians compare like with like
            // (time to an exact frame depends on how far past a keyframe the click lands)
            let spots = [0.62, 0.17, 0.83, 0.41, 0.09, 0.71, 0.28, 0.94, 0.53, 0.35, 0.77, 0.22]
            for f in spots {
                let x = ax + (bx - ax) * f
                mouse(.mouseMoved, CGPoint(x: x, y: y)); sleep(0.15)
                mouse(.leftMouseDown, CGPoint(x: x, y: y)); sleep(0.05)
                mouse(.leftMouseUp, CGPoint(x: x, y: y))
                sleep(1.6)
            }
        }
    case "play1", "play2", "play4":
        // Normal playback for 10 s at 1×, 2× or 4×; frames shown vs expected comes from the capture,
        // CPU time and CPU energy from the kernel's per-process accounting (player + video decoder services).
        let rate = Int(scenario.dropFirst(4))!
        if playerName == "FFWD" {
            tap(CGKeyCode([1: 51, 2: 19, 4: 21][rate]!))          // FFWD: ⌫ is 1× (the owner has no 1 key), 2 and 4 set the speed
            sleep(0.4)
        } else if playerName == "Movist" {
            // Movist Pro: Z resets the speed, C adds Movist_playSpeedUnit (the suite sets it to 1.0, so C C C is 4×)
            tap(6); sleep(0.2); for _ in 1..<rate { tap(8); sleep(0.2) }
            sleep(0.2)
        } else if rate != 1 && !["IINA", "VLC"].contains(playerName) { print("\(playerName) has no speed control"); exit(3) }
        func pids() -> [Int32] { [app.processIdentifier] + decoderPIDs().filter { !preexistingDecoders.contains($0) } }
        func usage(_ pid: Int32) -> (cpu: Double, nj: Double) {
            var info = rusage_info_v6()
            let r = withUnsafeMutablePointer(to: &info) { p in p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) } }
            guard r == 0 else { return (0, 0) }
            var tb = mach_timebase_info(); mach_timebase_info(&tb)
            return (Double(info.ri_user_time + info.ri_system_time) * Double(tb.numer) / Double(tb.denom) / 1e9, Double(info.ri_energy_nj))
        }
        tap(49)                                                     // Space: play
        log("playStart")
        sleep(0.8)                                                  // let playback settle before measuring
        // BENCH_NOCAPTURE (power runs): the screen capture stops before the measured stretch; it would add GPU and
        // WindowServer work of its own (240 captures a second) to every player's reading
        if ProcessInfo.processInfo.environment["BENCH_NOCAPTURE"] != nil { try? await stream.stopCapture(); sleep(1.0) }
        // BENCH_FULLSCREEN (power runs, 2026-12-13, after a reader's point that drawing cost scales with pixels): every player
        // full screen on the same display for the measured stretch, through the window's own AXFullScreen, then back.
        let fullScreen = !(ProcessInfo.processInfo.environment["BENCH_FULLSCREEN"] ?? "").isEmpty
        func setFull(_ on: Bool) {
            let ax = AXUIElementCreateApplication(app.processIdentifier); var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(ax, kAXWindowsAttribute as CFString, &v) == .success, let w = (v as? [AXUIElement])?.first else { return }
            AXUIElementSetAttributeValue(w, "AXFullScreen" as CFString, (on ? kCFBooleanTrue : kCFBooleanFalse)!)
        }
        if fullScreen { setFull(true); sleep(3.0); log("fullScreen") }
        let ps = pids()
        let before = ps.map(usage)
        let secs = Double(ProcessInfo.processInfo.environment["BENCH_PLAYSECS"] ?? "") ?? 10
        log("measureStart", ["epoch": Date().timeIntervalSince1970])
        sleep(secs)
        let after = ps.map(usage)
        log("measureEnd", ["epoch": Date().timeIntervalSince1970])
        if fullScreen { setFull(false); sleep(2.0) }
        if ProcessInfo.processInfo.environment["BENCH_KEEP"] == nil { tap(49) }   // kept open for a memory sample: keep playing
        var appCPU = 0.0, vtCPU = 0.0, appJ = 0.0, vtJ = 0.0
        for (i, pid) in ps.enumerated() {
            let c = after[i].cpu - before[i].cpu, j = (after[i].nj - before[i].nj) / 1e9
            if pid == app.processIdentifier { appCPU += c; appJ += j } else { vtCPU += c; vtJ += j }
        }
        result["playback"] = ["rate": rate, "seconds": secs, "appCPU": appCPU, "vtCPU": vtCPU, "appJoules": appJ, "vtJoules": vtJ,
                              "decoders": ps.count - 1, "otherDecoders": decoderPIDs().filter { preexistingDecoders.contains($0) }.count]
        sleep(0.3)
    case "ui":
        // reveal controls and leave the player open for a screenshot
        mouse(.mouseMoved, CGPoint(x: wf.midX, y: wf.maxY - 40)); sleep(0.3)
        mouse(.mouseMoved, CGPoint(x: wf.midX + 10, y: wf.maxY - 30)); sleep(0.3)
        let content2 = try! await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        if let w2 = content2.windows.first(where: { $0.windowID == win.windowID }) {
            let c = SCStreamConfiguration(); c.width = Int(w2.frame.width); c.height = Int(w2.frame.height)
            let img = try! await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w2), configuration: c)
            try! NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: outPath + ".png"))
        }
        try? await stream.stopCapture()
        quitPlayer()
        exit(0)
    default: break
    }
    log("end")
    sleep(0.3)
    try? await stream.stopCapture()
    if let w = rec.writer { rec.lock.lock(); rec.wInput?.markAsFinished(); rec.lock.unlock(); await w.finishWriting(); result["movieFirstFrame"] = rec.wFirst }
    result["inputs"] = inputs
    result["frames"] = rec.take().map { [$0.0, $0.1] }
    if noBar { let (df, th) = rec.noBarData(); result["diffs"] = df; result["thumbs"] = th }
    result["recalibrations"] = rec.recalibrations
    result["pid"] = Int(app.processIdentifier)
    if ProcessInfo.processInfo.environment["BENCH_KEEP"] == nil { quitPlayer() }
    let data = try! JSONSerialization.data(withJSONObject: result, options: [])
    try! data.write(to: URL(fileURLWithPath: outPath))
    print("ok \(playerName) \(scenario): \(rec.take().count) captured frames")
    exit(0)
}
RunLoop.main.run()

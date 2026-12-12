import AppKit
import ScreenCaptureKit
// Drags the seek bar of a parked, muted player through PlayerView's own drag path (the scrubber's onBegin/onMove/onHover/onEnd,
// what mouseDown/mouseDragged/mouseUp call) and reports, per file: pictures shown during the drag (FFPlayback.probe: each
// picture handed to the layer), how far they were from the pointer, the longest stretch the pointer moved with no new
// picture, how long after release the exact frame was up, CPU, and memory (the process's footprint plus any
// VTDecoderXPCService started meanwhile) idle, playing, at the end of the drag and 6 s after. Never takes focus.
//   Bench/build-harness.sh scrubtest;  Bench/scrubtest/scrubtest [--quick] file…
// Two drags per file from paused: a steady sweep (60 Hz, 10 % → 90 % in 3 s) and bursts with holds (fixed seed); a third from playing.
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "scrub test")

func procCPU() -> Double {
    var r = rusage(); getrusage(RUSAGE_SELF, &r)
    return Double(r.ru_utime.tv_sec) + Double(r.ru_utime.tv_usec) / 1e6 + Double(r.ru_stime.tv_sec) + Double(r.ru_stime.tv_usec) / 1e6
}
func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
    return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
}
func shell(_ cmd: String) -> String {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/zsh"); p.arguments = ["-c", cmd]
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
    try? p.run(); p.waitUntilExit()
    return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
}
let vtBefore = Set(shell("pgrep -f VTDecoderXPCService").split(separator: "\n").map(String.init))
/// Decoder services started since this tool began (as Bench/suite.sh counts them), in MB.
func vtMB() -> Double {
    let now = shell("pgrep -f VTDecoderXPCService").split(separator: "\n").map(String.init).filter { !vtBefore.contains($0) }
    return now.reduce(0) { t, pid in
        let out = shell("footprint -p \(pid) 2>/dev/null | awk '/Footprint:/ {v=$(NF-5); u=$(NF-4); if (u==\"GB\") v*=1024; if (u==\"KB\") v/=1024; print v; exit}'")
        return t + (Double(out.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0)
    }
}
func mem() -> String { String(format: "%.0f MB + VT %.0f MB", footprintMB(), vtMB()) }

func darkLook(_ w: NSWindow) -> Bool? {
    let cfg = SCStreamConfiguration(); cfg.width = 320; cfg.height = 200
    guard let img = capture(w, cfg) else { return nil }
    var px = [UInt8](repeating: 0, count: 32 * 32)
    let ctx = CGContext(data: &px, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 32, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
    ctx.draw(img.cropping(to: CGRect(x: 0, y: img.height / 5, width: img.width, height: img.height * 3 / 5)) ?? img, in: CGRect(x: 0, y: 0, width: 32, height: 32))
    return px.reduce(0, { $0 + Int($1) }) / px.count <= 12
}

/// The middle of the window as 64×64 grey, for comparing two looks.
func look(_ w: NSWindow) -> [UInt8]? {
    let cfg = SCStreamConfiguration(); cfg.width = 640; cfg.height = 400
    guard let img = capture(w, cfg) else { return nil }
    var px = [UInt8](repeating: 0, count: 64 * 64)
    let ctx = CGContext(data: &px, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 64, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
    ctx.draw(img.cropping(to: CGRect(x: 0, y: img.height / 5, width: img.width, height: img.height * 3 / 5)) ?? img, in: CGRect(x: 0, y: 0, width: 64, height: 64))
    return px
}
func mean(_ a: [UInt8]) -> Double { Double(a.reduce(0) { $0 + Int($1) }) / Double(a.count) }
func diff(_ a: [UInt8], _ b: [UInt8]) -> Double { Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(a.count) }

let shownLog = Locked<[(wall: Double, pts: Double)]>([])
FFPlayback.probe = { pts in let t = CACurrentMediaTime(); shownLog.value.append((t, pts)) }

/// Deterministic random numbers (the same bursts every run).
struct Seeded { var s: UInt64; mutating func next() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 11) / Double(1 << 53) } }

let quick = CommandLine.arguments.contains("--quick")
if ProcessInfo.processInfo.environment["SCRUBTEST_VIVID"] == "1" { HDRMode.forTest = true; HDRMode.current = .vivid }   // drags in Vivid
let noHover = CommandLine.arguments.contains("--nohover")     // leave the preview bubble out (to tell its memory from the drag's)
for path in CommandLine.arguments.dropFirst().filter({ !$0.hasPrefix("--") }) {
    let url = URL(fileURLWithPath: path)
    let wc = PlayerWindowController(url: url)
    let w = wc.window!
    let observers = adopt(w)
    var waited = 0.0
    while wc.view.backend == nil && !wc.view.openFailed && waited < 20 { spin(0.1); waited += 0.1 }
    guard let b0 = wc.view.backend else { print("\(url.lastPathComponent): can't open"); continue }
    let start = (b0 as? FFPlayback)?.start ?? 0
    let scrubber = (Mirror(reflecting: wc.view).children.first { $0.label == "controls" }?.value as? ControlBar)?.scrubber
    guard let scrubber else { print("no scrubber"); exit(1) }
    spin(1)
    if wc.view.backend?.isPlaying == true { wc.view.togglePlay() }
    spin(quick ? 2 : 6)
    let idleMem = mem()
    wc.view.togglePlay(); spin(quick ? 2 : 5)
    let playMem = mem()
    let p0 = procCPU(), tp = CACurrentMediaTime(); spin(2); let playCPU = (procCPU() - p0) / (CACurrentMediaTime() - tp) * 100
    wc.view.togglePlay(); spin(6)
    let pausedMem = mem()                                   // what the drags' "6 s after" compares with: paused after playing, no drag
    let dur = wc.view.duration
    print(String(format: "%@ (%@, %.1f s): idle %@ | playing %@, %.0f%% CPU | paused 6 s after playing %@", url.lastPathComponent, String(describing: type(of: wc.view.backend ?? b0)), dur, idleMem, playMem, playCPU, pausedMem))

    if let n = ProcessInfo.processInfo.environment["SCRUB_SEEKS"].flatMap(Int.init) {   // plain exact seeks (a click on the bar), to compare memory with
        for i in 0..<n { wc.view.backend?.seek(to: start + dur * (0.2 + 0.6 * Double(i) / Double(max(1, n - 1))), completion: { _ in }); spin(1.5) }
        spin(6); print("  \(n) exact seeks, 6 s after: \(mem())")
    }
    let only = CommandLine.arguments.first { $0.hasPrefix("--only=") }.map { String($0.dropFirst(7)) }
    // --repeat=N: the drags N times, memory read 6 s after each round (does anything pile up?); --nodrag: none (a run to compare against)
    let rounds = CommandLine.arguments.first { $0.hasPrefix("--repeat=") }.flatMap { Int($0.dropFirst(9)) } ?? 1
    let noDrag = CommandLine.arguments.contains("--nodrag")
    for (ri, shape) in Array(repeating: ["sweep", "bursts", "sweep from playing"], count: rounds).joined().enumerated() where !noDrag && (only == nil || shape == only) {
        let fromPlaying = shape.hasSuffix("playing")
        if fromPlaying != (wc.view.backend?.isPlaying == true) { wc.view.togglePlay() }
        spin(1)
        var aims: [(wall: Double, at: Double)] = []          // where the pointer was asked to be, and when
        var rng = Seeded(s: 0x5eed)
        let n = 180                                           // 3 s at 60 Hz
        var f = 0.1, holdUntil = 0, lastF = -1.0
        shownLog.value = []
        // a real pointer rests on the bar before pressing: the hover preview (FFThumbnailer) starts first
        if !noHover { scrubber.onHover?(0.1); spin(0.4) }
        let c0 = procCPU(), t0 = CACurrentMediaTime()
        scrubber.onBegin?()
        for i in 0..<n {
            if shape == "bursts" {
                // a hand: moves of 0.1–0.4 s at varying speed, then holds of 0.1–0.5 s
                if i >= holdUntil {
                    if rng.next() < 0.4 { holdUntil = i + 6 + Int(rng.next() * 24) }
                    else { f = min(0.92, max(0.05, f + (rng.next() - 0.35) * 0.03)) }
                }
            } else { f = 0.1 + 0.8 * Double(i) / Double(n - 1) }
            let t = CACurrentMediaTime()
            // mouseDragged comes only when the pointer moves: a hold sends nothing
            if f != lastF { lastF = f; scrubber.onMove?(f); if !noHover { scrubber.onHover?(f) } }
            aims.append((t, f * dur))
            let next = t0 + Double(i + 1) / 60
            spin(max(0, next - CACurrentMediaTime()))
        }
        let release = CACurrentMediaTime()
        let dragCPU = (procCPU() - c0) / (release - t0) * 100
        let endMem = mem()
        let dark = darkLook(w)          // a quarter second or so, before letting go (the exact frame is timed from the release below)
        let letGo = CACurrentMediaTime()
        scrubber.onEnd?(); scrubber.onHover?(nil)
        let final = aims.last!.at
        // the exact frame: a picture at the final aim (within two frames)
        var exactAfter = -9.0
        while CACurrentMediaTime() - letGo < 5 && exactAfter == -9 {
            spin(0.01)
            if let hit = shownLog.value.first(where: { $0.wall >= aims.last!.wall && abs($0.pts - start - final) < 0.1 }) { exactAfter = hit.wall - letGo }
        }
        if ProcessInfo.processInfo.environment["SCRUB_DEBUG"] != nil {
            print("   release at aim \(String(format: "%.2f", final)); pictures after the last move:", shownLog.value.filter { $0.wall >= aims.last!.wall }.prefix(12).map { String(format: "%+.0f ms %.2f", ($0.wall - letGo) * 1000, $0.pts - start) }.joined(separator: ", "))
        }
        let during = shownLog.value.filter { $0.wall >= t0 && $0.wall < release }
        // distance from the pointer, in video seconds, at the moment each picture went up
        var lags: [Double] = []
        for s in during { if let a = aims.last(where: { $0.wall <= s.wall }) { lags.append(abs(s.pts - start - a.at)) } }
        lags.sort()
        func p(_ q: Double) -> Double { lags.isEmpty ? .nan : lags[min(lags.count - 1, Int(Double(lags.count) * q))] }
        // how long each move of the pointer waited for the next new picture (a hold is not a move; one never answered counts up to the release)
        var waits: [Double] = []
        let walls = during.map(\.wall)
        for (i, m) in aims.enumerated() where i > 0 && m.at != aims[i - 1].at {
            waits.append((walls.first { $0 >= m.wall } ?? release) - m.wall)
        }
        waits.sort()
        func q(_ a: [Double], _ x: Double) -> Double { a.isEmpty ? .nan : a[min(a.count - 1, Int(Double(a.count) * x))] }
        print(String(format: "  %@: %d pictures in %.1f s (%.1f/s) | from pointer: median %.2f s, p90 %.2f s of video | a move waited for a new picture: median %.0f ms, p90 %.0f, max %.0f | exact frame %.0f ms after release | CPU %.0f%% | end of drag %@%@",
                     shape, during.count, release - t0, Double(during.count) / (release - t0), p(0.5), p(0.9),
                     q(waits, 0.5) * 1000, q(waits, 0.9) * 1000, (waits.last ?? .nan) * 1000,
                     exactAfter * 1000, dragCPU, endMem, dark == true ? " DARK" : ""))
        spin(fromPlaying ? 1 : 0.5)
        if rounds > 1, only != nil || ri % 3 == 2 {
            if wc.view.backend?.isPlaying == true { wc.view.togglePlay() }
            spin(6); print("  round \(only != nil ? ri / 3 + 1 : ri / 3 + 1), 6 s after: \(mem())")
        }
    }
    if wc.view.backend?.isPlaying == true { wc.view.togglePlay() }
    spin(6)
    print("  6 s after the last drag (paused): \(mem())")
    if let w = Double(ProcessInfo.processInfo.environment["SCRUB_LATER"] ?? "") { spin(w); print("  \(Int(w + 6)) s after: \(mem())") }
    if ProcessInfo.processInfo.environment["SCRUB_PLAYAFTER"] != nil {     // does playing again give it back, or is it what playing holds anyway?
        wc.view.togglePlay(); spin(3); wc.view.togglePlay(); spin(6); print("  played 3 s more, paused 6 s: \(mem())")
    }
    // what is really on screen: press at 30 %, hold; move to 70 %: just after the jump, and after resting (the exact
    // frame, decoded on in software on a slow stream); let go. The first two must differ, nothing may be dark, and the
    // jump's picture (VideoToolbox's on a slow H.264/HEVC stream) should be about as bright as the exact one
    scrubber.onHover?(0.3); spin(0.3); scrubber.onBegin?(); scrubber.onMove?(0.3); spin(0.8)
    let a = look(w)
    scrubber.onMove?(0.7); spin(0.08)
    let b1 = look(w)
    spin(1.2)
    let b2 = look(w)
    scrubber.onEnd?(); scrubber.onHover?(nil); spin(1)
    let c = look(w)
    if let dir = ProcessInfo.processInfo.environment["SCRUB_SHOTS"] {     // the four looks as PNGs, for a person to check
        for (name, img) in [("a", a), ("b1", b1), ("b2", b2), ("c", c)] {
            guard let img else { continue }
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 1, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceWhite, bytesPerRow: 64, bitsPerPixel: 8)!
            img.withUnsafeBufferPointer { memcpy(rep.bitmapData!, $0.baseAddress!, 64 * 64) }
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(url.deletingPathExtension().lastPathComponent)-\(name).png"))
        }
    }
    if let a, let b1, let b2, let c {
        print(String(format: "  looks: 30%% vs 70%% differ by %.1f levels%@ | brightness 30%% %.1f, 70%% at once %.1f, resting %.1f, released %.1f | at once vs released %.1f levels",
                     diff(a, b1), diff(a, b1) < 2 ? " (SAME PICTURE)" : "", mean(a), mean(b1), mean(b2), mean(c), diff(b1, c)))
    } else { print("  looks: capture failed") }
    observers.forEach { NotificationCenter.default.removeObserver($0) }
    w.orderOut(nil); wc.view.teardown()
    spin(0.5)
}
print("ticks a test window showed more than a 2×2-pt corner on the mouse\u{2019}s screen:", cameOnScreen)

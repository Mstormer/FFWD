import AppKit
import ScreenCaptureKit
// Clicks on the seek bar of a parked, muted, playing player the way the mouse does (the scrubber's onBegin, progress, onMove, onEnd),
// singly and in quick runs, and follows each run's last click every 5 ms: where the bar is (any step back or jump ahead of the
// click), when the player takes over from the still scrub picture, when its clock moves on from the click and when sound comes.
// A reply on Reddit, 2026-12-21: a 20+ GB MKV on a portable SSD, "click or seek 3 times or more quickly across the video":
// a still picture, then the sound; the orange bar sometimes runs to the new place or back to an earlier one.
//   Bench/build-harness.sh clicktest && Bench/clicktest/clicktest [--cold] file…
// --cold drops the file's pages from the cache before each run (msync MS_INVALIDATE through a shared mapping, no sudo).
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
var args = Array(CommandLine.arguments.dropFirst())
let cold = args.contains("--cold"); args.removeAll { $0 == "--cold" }
func now() -> Double { CACurrentMediaTime() }

let loudAt = Locked(0.0)
AudioOut.probe = { b in
    guard let d = b.floatChannelData else { return }
    let n = Int(b.frameLength)
    var i = 0
    while i < n { if abs(d[0][i]) > 0.01 { loudAt.value = CACurrentMediaTime(); return }; i += 16 }
}

func dropCache(_ path: String) {
    let fd = open(path, O_RDONLY); guard fd >= 0 else { return }
    defer { close(fd) }
    var st = stat(); fstat(fd, &st)
    let size = Int(st.st_size), chunk = 1 << 30
    var off = 0
    while off < size {
        let len = min(chunk, size - off)
        if let p = mmap(nil, len, PROT_READ, MAP_SHARED, fd, off_t(off)), p != MAP_FAILED { msync(p, len, MS_INVALIDATE); munmap(p, len) }
        off += len
    }
}

func field<T>(_ v: Any, _ name: String) -> T? { Mirror(reflecting: v).children.first { $0.label == name }?.value as? T }

var failures = 0
for path in args {
    let url = URL(fileURLWithPath: path), name = url.lastPathComponent
    if cold { dropCache(path) }
    let wc = PlayerWindowController(url: url)
    let obs = adopt(wc.window!)
    let t0 = now()
    while (wc.view.backend == nil || wc.view.backend?.isPlaying != true) && now() - t0 < 60 { spin(0.01) }
    guard let _ = wc.view.backend else { print("FAIL \(name): no player"); failures += 1; continue }
    spin(1.5)
    let dur = wc.view.duration
    guard let controls: ControlBar = field(wc.view, "controls") else { print("no controls"); exit(1) }
    let bar = controls.scrubber
    print(String(format: "%@ (%.0f s%@):", name, dur, cold ? ", cold" : ""))
    // runs: clicks (fractions) and the gap between them
    let runs: [(String, [Double], Double)] = [
        ("1 click", [0.30], 0), ("1 click", [0.62], 0),
        ("3 clicks 150 ms", [0.15, 0.55, 0.85], 0.15), ("3 clicks back 150 ms", [0.80, 0.40, 0.10], 0.15),
        ("5 clicks 100 ms", [0.2, 0.7, 0.35, 0.9, 0.5], 0.10), ("4 clicks 300 ms", [0.25, 0.75, 0.45, 0.65], 0.30),
    ]
    for (label, fs, gap) in runs {
        if cold { dropCache(path) }
        for (i, f) in fs.enumerated() {
            if i > 0 { spin(gap) }
            bar.onBegin?(); bar.progress = f; bar.onMove?(f); bar.onEnd?()
        }
        let c0 = now(), target = fs.last! * dur
        var handedAt = -1.0, movedAt = -1.0, back = 0.0, ahead = 0.0, trail: [String] = [], firstLoud = -1.0, stall = 0.0
        var nextMark = 0.0, lastClock = -1.0, still0 = -1.0
        while now() - c0 < 3 {
            spin(0.005)
            let t = now() - c0, b = bar.progress * dur
            if firstLoud < 0, loudAt.value > c0 { firstLoud = loudAt.value - c0 }
            let tgt: Int? = field(wc.view, "target")
            if handedAt < 0, tgt == nil { handedAt = t }
            if let be = wc.view.backend {
                let c = be.currentSeconds
                if movedAt < 0, handedAt >= 0, be.isPlaying, c > target + 0.05 { movedAt = t }
                // once moving: the longest the clock stood still
                if movedAt >= 0 { if c != lastClock { still0 = t; lastClock = c } else { stall = max(stall, t - still0) } }
            }
            back = max(back, target - b)
            if t < 0.2 { ahead = max(ahead, b - target - 0.2 - t) }
            if t >= nextMark, trail.count < 15 { trail.append(String(format: "%.1f", b - target)); nextMark += 0.1 }
        }
        let snd = firstLoud
        let bad = movedAt < 0 || movedAt > 0.5 || back > 0.5 || ahead > 0.5 || snd < 0 || snd > 0.6 || stall > 0.15
        if bad { failures += 1 }
        print(String(format: "  %@%-22@ handed %.2fs  clock moving %.2fs  sound %.2fs  stall %.2fs  bar: back %.1fs ahead %.1fs  [bar−click per 0.1 s: %@]",
                     bad ? "FAIL " : "", label as NSString, handedAt, movedAt, snd, stall, back, ahead, trail.joined(separator: " ")))
    }
    obs.forEach { NotificationCenter.default.removeObserver($0) }
    wc.window?.orderOut(nil); wc.view.teardown()
    spin(0.5)
}
print("failures: \(failures)")
exit(0)

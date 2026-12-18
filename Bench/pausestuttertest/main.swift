import AppKit
import AVFoundation
// Issue 11: after a pause (or a seek while paused) the first sound out must be the new place's, not a tail left in the
// time-pitch unit from before. Clip: 440 Hz for 0–5 s, 1000 Hz for 5–10 s. Plays from 3 s, pauses, seeks to 7 s, plays,
// and reports the pitch (zero crossings) of each 5 ms of sound after Play; any 440 Hz there is stale sound.
//   Bench/build-harness.sh pausestuttertest; Bench/pausestuttertest/pausestuttertest tones.mp4 [tones.mkv]
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "pause test")
let chunks = Locked([(Double, Float)]())        // (Hz, peak) per 5 ms
AudioOut.probe = { b in
    guard let d = b.floatChannelData else { return }
    let n = Int(b.frameLength), sr = b.format.sampleRate, step = Int(sr * 0.005)
    var add: [(Double, Float)] = [], i = 0
    while i + step <= n {
        var z = 0, m: Float = 0
        for j in i..<(i + step) { m = max(m, abs(d[0][j])); if j > i, (d[0][j - 1] < 0) != (d[0][j] < 0) { z += 1 } }
        add.append((Double(z) / 2 / 0.005, m)); i += step
    }
    chunks.value += add
}
var failed = false
for path in CommandLine.arguments.dropFirst() {
    let wc = PlayerWindowController(url: URL(fileURLWithPath: path))
    let obs = adopt(wc.window!)
    var waited = 0.0
    while wc.view.backend == nil && !wc.view.openFailed && waited < 20 { spin(0.1); waited += 0.1 }
    guard let b = wc.view.backend else { print("\(path): no player"); failed = true; continue }
    var ok = false
    b.seek(to: 3) { _ in ok = true }; while !ok { spin(0.02) }
    b.play(rate: 1); spin(1.0)
    b.pause(); spin(0.4)
    ok = false; b.seek(to: 7) { _ in ok = true }; while !ok { spin(0.02) }
    spin(0.3)
    chunks.value = []
    let t0 = CACurrentMediaTime(), c0 = b.currentSeconds
    b.play(rate: 1)
    var moved = -1.0
    while CACurrentMediaTime() - t0 < 0.6 { spin(0.001); if moved < 0, b.currentSeconds > c0 + 0.001 { moved = CACurrentMediaTime() - t0 } }
    print(String(format: "  play → picture clock moving: %.0f ms", moved * 1000))
    let t1 = CACurrentMediaTime(); b.pause(); let c1 = b.currentSeconds; spin(0.3)
    print(String(format: "  pause → clock still: drift %.0f ms after pause call (call took %.1f ms)", (b.currentSeconds - c1) * 1000, (CACurrentMediaTime() - t1 - 0.3) * 1000))
    // the clock after Play: steady, no jump from steering (a sound out of step by more than 0.25 s is pulled over in one jump)
    var pts: [(Double, Double)] = []
    let t2 = CACurrentMediaTime(); b.play(rate: 1)
    while CACurrentMediaTime() - t2 < 2.5 { spin(0.01); pts.append((CACurrentMediaTime() - t2, b.currentSeconds)) }
    var worst = 0.0
    for (a, z) in zip(pts, pts.dropFirst()) where z.0 - a.0 > 0.005 { worst = max(worst, abs((z.1 - a.1) - (z.0 - a.0))) }
    let speed = (pts.last!.1 - pts[pts.count / 5].1) / (pts.last!.0 - pts[pts.count / 5].0)
    print(String(format: "  after Play: worst clock step off by %.0f ms, speed %.3f", worst * 1000, speed))
    if worst > 0.06 { failed = true; print("  FAIL: the clock jumped") }
    let c = chunks.value.filter { $0.1 > 0.01 }        // sound only
    let first = c.prefix(20).map { String(format: "%.0f", $0.0) }
    let stale = c.dropFirst().prefix(40).filter { $0.0 > 300 && $0.0 < 600 }.count     // 440 Hz: the old place (the first 5 ms may read low: the onset)
    print("\(path.split(separator: "/").last!) [\(type(of: b))]: first 100 ms Hz: \(first.joined(separator: " "))")
    print(stale > 0 ? "  FAIL: \(stale * 5) ms of the old place's sound after Play" : "  ok: only the new place's sound")
    if stale > 0 { failed = true }
    b.pause(); wc.window?.close(); _ = obs; spin(0.3)
}
_ = awake
exit(failed ? 1 : 0)

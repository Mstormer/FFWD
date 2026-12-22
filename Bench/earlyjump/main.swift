// Jumps made before a playlist's next video is up (owner 2026-12-22): paused, or still opening. Parked, muted.
//   Bench/build-harness.sh earlyjump && Bench/earlyjump/earlyjump first clip…      (each clip is one the playlist switches to)
import AppKit
let app = NSApplication.shared; app.setActivationPolicy(.accessory)
let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "test")
UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName)
OpenPrefs.resume = false                         // each step starts from the beginning
PlayerView.startMuted = true
Library.testFile = FileManager.default.temporaryDirectory.appendingPathComponent("libtest-\(getpid()).json")
let c = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
var fails = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { fails += 1 } }
func up(_ v: PlayerView) { var n = 0; while !v.clockForTest.up, n < 200 { spin(0.05); n += 1 }; spin(0.8) }
let wc = PlayerWindowController(urls: c), w = wc.window!, obs = adopt(w); up(wc.view)
for i in 1..<c.count {
    print("--- \(c[i].lastPathComponent)")
    func go(_ playing: Bool, _ act: (PlayerView) -> Void) -> (at: Double, of: Double, playing: Bool) {
        wc.play(0, autoplay: true); up(wc.view)
        wc.play(i, autoplay: playing); act(wc.view); up(wc.view)
        let t = wc.view.clockForTest; return (t.at, t.of, wc.view.isPlayingNow)
    }
    func near(_ t: (at: Double, of: Double, playing: Bool), _ part: Double, _ plus: Double = 0) -> Bool { t.of > 0 && abs(t.at - t.of * part - plus) < (t.playing ? 1.6 : 0.2) }
    var t = go(false) { $0.clickBarForTest(0.6) }
    check(near(t, 0.6) && !t.playing, "paused, click at 60 %: \(t)")
    t = go(true) { $0.clickBarForTest(0.6) }
    check(near(t, 0.6) && t.playing, "playing, click while it opens: \(t)")
    t = go(true) { $0.clickBarForTest(0.2); spin(0.02); $0.clickBarForTest(0.7) }
    check(near(t, 0.7), "two quick clicks: the last one counts: \(t)")
    t = go(false) { $0.clickBarForTest(0.5); $0.togglePlay() }
    check(near(t, 0.5) && t.playing, "paused, click, then Play at once: \(t)")
    t = go(false) { $0.run(.jumpToPercent, value: 40) }
    check(near(t, 0.4) && !t.playing, "paused, jump to 40 %: \(t)")
    t = go(false) { $0.run(.advance, value: 5); $0.run(.advance, value: 5) }
    check(near(t, 0, 10) && !t.playing, "paused, → twice: \(t)")
    t = go(false) { $0.togglePlay() }
    check(near(t, 0) && t.playing, "paused, Play alone still plays from the start: \(t)")
    t = go(true) { $0.togglePlay() }
    check(near(t, 0) && !t.playing, "Pause while it opens: opens paused: \(t)")
    wc.view.clickBarForTest(0.3); spin(0.8); let u = wc.view.clockForTest
    check(abs(u.at - u.of * 0.3) < 0.2, "a click once it is up: \(u)")
}
UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName)
print(fails == 0 ? "ALL PASS" : "\(fails) FAILED"); _ = obs; exit(fails == 0 ? 0 : 1)

// slowdisktest big.mkv (lazy-sized, on the drive under test; purge it from memory first): opens, then as issue 24's
// reporter did, jumps far in and plays, four times over, while the whole table is read behind. Prints each jump's time,
// stalls and late pictures, and when the text subtitles came. FFWD_MKV_SLOW=0/1 forces the way of reading.
import AppKit
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true; PlayerView.noSystemUI = true
UserDefaults.standard.set(false, forKey: "resumeOnOpen")
let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "playback test")
func now() -> Double { CACurrentMediaTime() }
let t0 = now()
let wc = PlayerWindowController(url: URL(fileURLWithPath: CommandLine.arguments[1])), observers = adopt(wc.window!)
var view: PlayerView { wc.view }
while view.backend == nil && !view.openFailed && now() - t0 < 300 { spin(0.02) }
guard let b = view.backend else { print("FAIL: no player"); exit(1) }
print(String(format: "open %.1f s", now() - t0))
var subs = -1.0
func look() { if subs < 0, view.captionSources.contains(where: { if case .cues(_, let c) = $0 { return !c.isEmpty }; return false }) { subs = now() - t0 } }
FrameStats.on = true
for part in [0.29, 0.6, 0.15, 0.8] {
    var landed = false
    let j = now()
    b.seek(to: view.duration * part) { _ in landed = true }
    while !landed && now() - j < 60 { spin(0.01); look() }
    let jump = now() - j
    FrameStats.counts.value = (0, 0)
    b.play(rate: 1)
    var last = b.currentSeconds, since = now(), still = 0.0
    let from = last, p = now()
    while now() - p < 12 {
        spin(0.02); look()
        if b.currentSeconds != last { last = b.currentSeconds; since = now() }
        still = max(still, now() - since)
    }
    let n = FrameStats.counts.value
    print(String(format: "  jump to %.0f%%: %.2f s | 12 s of play: moved %.1f s, longest still %.2f s, late %d of %d", part * 100, jump, last - from, still, n.late, n.queued))
    b.pause()
}
while subs < 0 && now() - t0 < 600 { spin(0.2); look() }
print(String(format: "subtitles after %.1f s", subs))
print(PlaybackProblems.text().split(separator: "\n").prefix(12).joined(separator: "\n"))
view.teardown(); observers.forEach { NotificationCenter.default.removeObserver($0) }
exit(0)

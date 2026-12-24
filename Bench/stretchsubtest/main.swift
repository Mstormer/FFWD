// stretchsubtest long.mkv (10 min, lazy-sized, a PGS and an SRT track with a line every 5 s): with the whole-file read held
// back (FFWD_MKV_HOLD=25) subtitles show from the stretches, at the start and after a jump; then the whole table fills in.
import AppKit
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true; PlayerView.noSystemUI = true
setenv("FFWD_MKV_HOLD", "25", 1)
var failed = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { failed += 1 } }
let began = CACurrentMediaTime()
let wc = PlayerWindowController(url: URL(fileURLWithPath: CommandLine.arguments[1])), observers = adopt(wc.window!)
var view: PlayerView { wc.view }
func cues() -> [[Cue]] { view.captionSources.compactMap { if case .cues(_, let c) = $0 { return c }; return nil } }
func has(_ t: Double) -> Bool { cues().count == 2 && cues().allSatisfy { $0.contains { abs($0.start - t) < 8 } } }
while !has(3) && CACurrentMediaTime() - began < 20 { spin(0.05) }
check(has(3), String(format: "both tracks have lines at the start after %.1f s", CACurrentMediaTime() - began))
check(!has(500), "the whole file is not read yet")
check(view.captionChoiceForTest != nil, "a subtitle is on")
let chosen = view.captionChoiceForTest
let jumped = CACurrentMediaTime()
view.backend?.seek(to: 400) { _ in }
while !has(400) && CACurrentMediaTime() - jumped < 10 { spin(0.05) }
check(has(400), String(format: "lines at a jump to 400 s after %.2f s", CACurrentMediaTime() - jumped))
check(!has(550), "still only stretches")
let drawn = cues().flatMap { $0 }.filter { abs($0.start - 400) < 8 }.compactMap(\.pic).filter { $0.0.picture($0.1) != nil }
check(!drawn.isEmpty, "picture lines from the stretch draw (\(drawn.count))")
view.backend?.play(rate: 1); spin(2)
while !has(550) && CACurrentMediaTime() - began < 60 { spin(0.2) }
spin(1)
let all = cues()
check(has(550) && has(200), "the whole table fills in every line")
for c in all { check(Set(c.map(\.start)).count == c.count && c.map(\.start) == c.map(\.start).sorted(), "no line twice, in order (\(c.count))") }
check(all.contains { $0.count == 120 }, "all 120 text lines")
check(view.captionChoiceForTest == chosen, "the same subtitle is still on")
wc.view.teardown(); observers.forEach { NotificationCenter.default.removeObserver($0) }
print("failures:", failed); exit(failed > 0 ? 1 : 0)

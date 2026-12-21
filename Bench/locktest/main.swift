import AppKit
// Lock Window Aspect Ratio (issue 23): off, the window keeps any shape, maximize fills the screen, Ambient lights the bars
// inside the window too; on again, the window takes the picture's shape and the inside glow goes.
//   Bench/build-harness.sh locktest && Bench/locktest/locktest clip
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
AmbientGlow.invisibleForTest = true
let clip = URL(fileURLWithPath: CommandLine.arguments[1])
var fails = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { fails += 1 } }
let saved = WindowAspect.locked
WindowAspect.locked = true
let wc = PlayerWindowController(url: clip)
let obs = adopt(wc.window!)
var t = 0.0; while wc.view.backend == nil && t < 8 { spin(0.1); t += 0.1 }
let w = wc.window!, v = wc.view
spin(0.5)
func ratio() -> CGFloat { let c = w.contentRect(forFrameRect: w.frame).size; return c.width / c.height }
let video = v.videoSizeForTest.width / v.videoSizeForTest.height
check(abs(ratio() - video) < 0.02, "locked: window in the video's shape (\(ratio()) vs \(video))")
check(Shortcuts.shared.items.contains { $0.action == .lockAspect }, "menu command in the table")
v.run(.toggleAmbient); spin(0.8)
check(v.ambientBackdrop.contents == nil, "locked, windowed: no glow inside the window")
v.run(.lockAspect); spin(0.3)
check(!WindowAspect.locked && w.contentAspectRatio.width == 0, "unlocked: no aspect lock on the window")
var f = w.frame; f.size = NSSize(width: f.height * 2.4, height: f.height); w.setFrame(f, display: true); spin(0.8)
check(abs(w.frame.width - f.width) < 2, "unlocked: a wide frame stays (\(w.frame.size))")
check(v.ambientBackdrop.contents != nil, "unlocked + Ambient: the bars inside the window glow")
check(wc.ambient?.windowForTest(0) == nil, "unlocked + `: nothing around the window, only the bars")
wc.maximize(); spin(1.0)
let vf = w.screen!.visibleFrame
check(abs(w.frame.width - vf.width) < 2 && abs(w.frame.height - vf.height) < 2, "unlocked: maximize fills the screen (\(w.frame.size) vs \(vf.size))")
v.run(.toggleAmbientAll); spin(0.8)
check(v.ambientBackdrop.contents != nil, "unlocked + Ambient on all screens: still glows inside")
check(wc.ambient?.windowForTest(0) != nil, "unlocked + ⇧`: the screens glow too")
v.run(.toggleAmbientAll); spin(0.5)
v.run(.lockAspect); spin(1.0)
check(WindowAspect.locked && abs(ratio() - video) < 0.02, "locked again: window back in the video's shape (\(ratio()))")
check(v.ambientBackdrop.contents == nil, "locked again: inside glow gone")
v.run(.toggleAmbient); spin(0.8)      // ⇧` a second time turned Ambient off
check(wc.ambient?.windowForTest(0) != nil, "locked again: ` glows around the window")
v.run(.toggleAmbient); spin(0.3)
WindowAspect.locked = saved
print(fails == 0 ? "PASS" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)

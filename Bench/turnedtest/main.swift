import AppKit
// Issue 22: a video whose track says to show it turned (iPhone portrait) opens in its shown shape, and gets no scrub engine
// (its pictures are unturned). Usage: turnedtest clip-tagged-portrait
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "test")
PlayerView.startMuted = true
var observers: [NSObjectProtocol] = []
AppDelegate.beforeShowing = { w in observers += adopt(w) }
guard let path = CommandLine.arguments.dropFirst().first else { print("usage: turnedtest clip"); exit(2) }
var fails = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { fails += 1 } }
let d = AppDelegate(); app.delegate = d
d.open(URL(fileURLWithPath: path)); spin(3)
guard let p = d.windows.first(where: { !$0.isEmpty }), let w = p.window else { print("FAIL no window"); exit(1) }
let v = p.view.videoSizeForTest, c = w.contentRect(forFrameRect: w.frame).size
check(v.height > v.width, "shown shape portrait: \(Int(v.width))×\(Int(v.height))")
check(c.height > c.width, "window portrait: \(Int(c.width))×\(Int(c.height)) pt")
check(!p.view.hasScrubEngineForTest, "no scrub engine")
print(fails == 0 ? "ALL PASS" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)

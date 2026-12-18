import AppKit
// View › Actual Size ⌘1, Double Size ⌘2, Half Size ⌘3 (owner, 2026-12-17): the picture area is that many points per video pixel,
// one video pixel per screen pixel at 1×, cut to the screen in the video's shape, at least 320 pt wide. Usage: scaletest clip… (an
// anamorphic MKV whose display size is a ratio, a 4K clip for the screen cut, an SD clip for the smallest size)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "test")
PlayerView.startMuted = true
var observers: [NSObjectProtocol] = []
AppDelegate.beforeShowing = { w in observers += adopt(w) }
let c = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
guard !c.isEmpty else { print("usage: scaletest clip…"); exit(2) }
var fails = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { fails += 1 } }
let d = AppDelegate(); app.delegate = d
UserDefaults.standard.removeObject(forKey: "shortcuts"); UserDefaults.standard.removeObject(forKey: "shortcutsVersion")
let keys = Shortcuts.shared.items.filter { $0.action == .windowScale }.map { "\($0.label)=\($0.value)" }
check(keys == ["⌘1=1.0", "⌘2=2.0", "⌘3=0.5"], "⌘1 ⌘2 ⌘3 in the table (\(keys))")
check([1.0, 2, 0.5].map { Shortcuts.title(.windowScale, $0) } == ["Actual Size", "Double Size", "Half Size"], "menu titles")
func content(_ p: PlayerWindowController) -> NSSize { p.window!.contentRect(forFrameRect: p.window!.frame).size }
/// What the picture area should be: `pixels` tall in screen pixels, in `shape`, cut to the screen, raised to 320 pt wide.
func expected(_ pixels: CGFloat, _ shape: CGFloat, _ scr: NSScreen) -> NSSize {
    var h = pixels / scr.backingScaleFactor, w = h * shape
    let k = min(1, scr.visibleFrame.width / w, scr.visibleFrame.height / h); w *= k; h *= k
    let g = max(1, 320 / w); return NSSize(width: (w * g).rounded(), height: (h * g).rounded())
}
for url in c {
    d.open(url); spin(2)
    guard let p = d.windows.first(where: { !$0.isEmpty }), let w = p.window, let scr = w.screen else { print("FAIL no window"); exit(1) }
    let v = p.view.videoSizeForTest, px = p.view.videoPixelHeight, shape = v.width / v.height
    print("  \(url.lastPathComponent): shape \(Int(v.width))×\(Int(v.height)), \(Int(px)) pixels tall; screen \(Int(scr.visibleFrame.width))×\(Int(scr.visibleFrame.height)) pt at \(scr.backingScaleFactor)×")
    for m in [1.0, 2, 0.5] as [CGFloat] {
        p.view.setWindowScale(m, name: "x"); spin(0.4)
        let s = content(p), want = expected(px * m, shape, scr)
        check(abs(s.width - want.width) <= 1 && abs(s.height - want.height) <= 1, "\(url.lastPathComponent) ×\(m): \(Int(s.width))×\(Int(s.height)) pt, want \(Int(want.width))×\(Int(want.height))")
    }
    p.view.rotate(by: 1); spin(0.5); p.view.setWindowScale(1, name: "x"); spin(0.4)
    let s = content(p), want = expected(px * shape, 1 / shape, scr)
    check(abs(s.width - want.width) <= 1 && abs(s.height - want.height) <= 1, "\(url.lastPathComponent) turned ×1: \(Int(s.width))×\(Int(s.height)) pt, want \(Int(want.width))×\(Int(want.height))")
    p.window?.close(); spin(0.5)
}
UserDefaults.standard.removeObject(forKey: "shortcuts"); UserDefaults.standard.removeObject(forKey: "shortcutsVersion")
print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
exit(fails == 0 ? 0 : 1)

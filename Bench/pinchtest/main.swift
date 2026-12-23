// Pinches one after another with the pointer standing still: every one must reach the video. The window is never shown.
//   Bench/build-harness.sh pinchtest && Bench/pinchtest/pinchtest clip.mp4
import AppKit
NSApplication.shared.setActivationPolicy(.prohibited)
UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName)
PlayerView.startMuted = true
Library.testFile = FileManager.default.temporaryDirectory.appendingPathComponent("libtest-\(getpid()).json")
var fails = 0
func check(_ ok: Bool, _ t: String) { print(ok ? "ok  " : "FAIL", t); if !ok { fails += 1 } }
final class Pinch: NSEvent {
    var m: CGFloat = 0, ph: NSEvent.Phase = .changed, at = NSPoint.zero
    override var type: NSEvent.EventType { .magnify }
    override var magnification: CGFloat { m }
    override var phase: NSEvent.Phase { ph }
    override var locationInWindow: NSPoint { at }
    override var modifierFlags: NSEvent.ModifierFlags { [] }
}
let u = URL(fileURLWithPath: CommandLine.arguments[1])
let wc = PlayerWindowController(urls: [u, u]), w = wc.window!, vis = NSScreen.main!.visibleFrame
var n = 0; while wc.view.backend == nil, n < 200 { spin(0.05); n += 1 }; spin(0.5)
check(wc.view.backend != nil && !w.isVisible, "a video is open, the window is not shown")
func reset(_ width: CGFloat) { wc.view.setPictureZoom(1, pan: .zero); let h = width * 9 / 16; w.setFrame(NSRect(x: vis.midX - width / 2, y: vis.midY - h / 2, width: width, height: h), display: false); w.contentView!.layoutSubtreeIfNeeded() }
/// One whole gesture at a place on the screen, handed to the view there as AppKit does. "" = it reached the video, else what took it.
func pinch(_ total: CGFloat, at p: NSPoint) -> String {
    PlayerView.pointerForTest = p
    guard w.frame.contains(p) else { return "the pointer is outside the window" }
    let q = w.convertPoint(fromScreen: p), c = w.contentView!
    guard let hit = c.hitTest(c.superview!.convert(q, from: nil)) else { return "nothing there" }
    let before = (w.frame.width, wc.view.pictureZoom)
    for i in 0..<12 { let e = Pinch(); e.m = i == 0 ? 0 : total / 11; e.ph = i == 0 ? .began : i == 11 ? .ended : .changed; e.at = w.convertPoint(fromScreen: p); hit.magnify(with: e) }
    w.contentView!.layoutSubtreeIfNeeded()
    return abs(w.frame.width - before.0) > 1 || abs(wc.view.pictureZoom - before.1) > 0.001 ? "" : "swallowed by \(type(of: hit))"
}
// 1. what lies over the video lets a pinch through
func grid(_ what: String) {
    var bad: [String: Int] = [:], all = 0
    for x in stride(from: 0.04, to: 1, by: 0.08) { for y in stride(from: 0.04, to: 1, by: 0.08) {
        reset(1000); all += 1
        let r = pinch(-0.1, at: NSPoint(x: w.frame.minX + w.frame.width * x, y: w.frame.minY + w.frame.height * y)); if r != "" { bad[r, default: 0] += 1 }
    } }
    check(bad.isEmpty, "\(what): \(all - bad.values.reduce(0, +)) of \(all) places take a pinch \(bad.isEmpty ? "" : "\(bad)")")
}
grid("video and controls")
if !wc.view.playlistVisible() { wc.togglePlaylist() }; spin(0.5); grid("with the playlist")
wc.togglePlaylist(); wc.view.setInfoForTest(true); spin(1); grid("with the info panel")
wc.view.infoPanelForTest.pin = ("File", "Name"); spin(0.5); grid("with one info line")
wc.view.setInfoForTest(false)
// 2. pinch, spread, pinch… without moving the pointer
for (name, fx, fy) in [("middle", 0.5, 0.5), ("left third", 0.3, 0.5), ("near the left edge", 0.06, 0.5), ("top right", 0.9, 0.85), ("bottom", 0.5, 0.08), ("bottom left", 0.08, 0.1)] {
    reset(1200); let p = NSPoint(x: w.frame.minX + w.frame.width * fx, y: w.frame.minY + w.frame.height * fy)
    var lost: [String] = []
    for (i, m) in [-0.4, 0.3, -0.5, 0.4, -0.6, 0.5].enumerated() { let r = pinch(m, at: p); if r != "" { lost.append("\(i + 1): \(r)") } }
    check(lost.isEmpty, "\(name): six pinches in a row\(lost.isEmpty ? "" : ", lost \(lost)")")
}
// 3. at every size and place: never lost, never off the screen, no jump of more than the shrinking needs
var worst: CGFloat = 0, lost = 0, off = 0
for fx in stride(from: 0.01, to: 1, by: 0.14) { for fy in stride(from: 0.01, to: 1, by: 0.14) { for corner in 0..<3 {
    reset(1100)
    if corner > 0 { w.setFrameOrigin(NSPoint(x: corner == 1 ? vis.minX : vis.maxX - w.frame.width, y: corner == 1 ? vis.minY : vis.maxY - w.frame.height)) }
    let p = NSPoint(x: w.frame.minX + w.frame.width * fx, y: w.frame.minY + w.frame.height * fy); PlayerView.pointerForTest = p
    for m in [CGFloat](repeating: -0.03, count: 45) + [CGFloat](repeating: 0.03, count: 50) {
        let a = w.frame; wc.view.zoomWindow(by: m, pinched: true); let b = w.frame
        worst = max(worst, max(abs(b.minX - a.minX), abs(b.maxX - a.maxX)) - abs(b.width - a.width))
        if !b.contains(p) { lost += 1 }
        if !vis.insetBy(dx: -1, dy: -1).contains(b) { off += 1 }
    }
} } }
check(lost == 0 && off == 0, "\(8 * 8 * 3) places, 95 steps each: pointer lost \(lost) times, off the screen \(off) times")
check(worst <= 2, "no jump: an edge never moves more than the size changed (\(worst) pt over)")
// 4. the pointer in the middle all along: no gesture may do nothing (owner 2026-12-22)
func run(_ m: CGFloat, _ steps: Int, begin: Bool = true) -> (win: CGFloat, zoom: CGFloat) {
    let p = NSPoint(x: w.frame.midX, y: w.frame.midY); PlayerView.pointerForTest = p; let a = (w.frame.width, wc.view.pictureZoom)
    for i in 0..<steps { let e = Pinch(); e.m = m; e.ph = i == 0 && begin ? .began : .changed; e.at = w.convertPoint(fromScreen: p); wc.view.magnify(with: e) }
    let e = Pinch(); e.ph = .ended; wc.view.magnify(with: e)
    return (w.frame.width / a.0, wc.view.pictureZoom / a.1)
}
func big(_ short: CGFloat = 0) { let k = min(vis.width / 16, vis.height / 9); reset((k * 16).rounded(.down) - short) }
for m in [CGFloat(0.0004), 0.0008, 0.002, 0.01] {
    big(); let a = run(m, Int(0.3 / m)).zoom; big(); let b = run(-m, Int(0.3 / m)).win
    check(a > 1.25 && b < 0.8, "full window, steps of \(m): spread zooms \(a), pinch shrinks to \(b)")
}
for short in [CGFloat(5), 12, 40, 100] { big(short); let a = run(0.02, 15); check(a.zoom > 1.15, "window \(Int(short)) pt short of full: a spread goes on into the picture (zoom \(a.zoom))") }
big(400); check(run(0.03, 20).zoom == 1, "a window well short of full: the spread stops at full (one stage)"); check(run(0.02, 15).zoom > 1.2, "and the next zooms")
wc.view.setPictureZoom(1.5, pan: .zero); check(run(-0.05, 20).win == 1 && wc.view.pictureZoom == 1, "zoomed 150 %: a pinch stops at the whole picture"); check(run(-0.02, 15).win < 0.8, "and the next shrinks the window")
big(); wc.view.setPictureZoom(1.03, pan: .zero); check(run(-0.02, 15).win < 0.85, "zoomed only 3 %: the pinch goes on to the window")
big(); check(run(0.02, 15, begin: false).zoom > 1.2, "the first event missing: still zooms")
big(); var dead = 0; srand48(7)
for _ in 0..<400 { let out = drand48() < 0.5, m = CGFloat(0.001 + drand48() * 0.02) * (out ? 1 : -1); let a = (w.frame.width, wc.view.pictureZoom); _ = run(m, Int(0.25 / abs(m)), begin: drand48() > 0.1)
    let least = a.0 <= 321 && !out, most = wc.view.pictureZoom >= 7.99 && out   // at the 800 % limit
    if !least, !most, abs(w.frame.width / a.0 - 1) < 0.03, abs(wc.view.pictureZoom / a.1 - 1) < 0.03 { dead += 1; print("     dead:", m, "window \(a.0) -> \(w.frame.width)", "zoom \(a.1) -> \(wc.view.pictureZoom)") } }
check(dead == 0, "400 random pinches and spreads: \(dead) did nothing")
reset(1000); let mid = w.frame.midX; PlayerView.pointerForTest = NSPoint(x: w.frame.minX + 5, y: w.frame.midY)
wc.view.zoomWindow(by: -0.3); check(abs(w.frame.midX - mid) <= 1, "⌘− still shrinks round the middle")
print(fails == 0 ? "ALL PASS" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)

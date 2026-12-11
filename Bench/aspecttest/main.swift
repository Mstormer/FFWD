import AppKit
import ScreenCaptureKit
// Fit, Fill, Stretch and the aspect ratio overrides (owner asked 2026-12-11: Stretch didn't fill the player or screen; custom ratios).
// Opens each clip (Bench/make-aspect-clips.sh: 4:3, green, red stripe over the left tenth, blue over the top tenth) in a parked, muted
// window, and for every ratio, mode and window shape captures the window and measures the picture: its edges and the stripe widths
// must be where the shape says. Window shapes: the window the ratio reshapes it to (windowed) and wide and tall ones forced on
// the window (what full screen does to it: a window that is not the picture's shape). The native clip also goes through the idle trim
// (the scrub layer) and a wake from it. PNGs go to out-dir.
//   Bench/build-harness.sh aspecttest && defaults delete aspecttest; Bench/aspecttest/aspecttest out-dir Media/aspect/stripes.mp4 Media/aspect/stripes.avi
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
PlayerView.noSystemUI = true
let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "aspect test")
var failures = 0, checks = 0
func check(_ ok: Bool, _ what: String) { checks += 1; if !ok { failures += 1; print("FAIL  " + what) } }
let outDir = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
OpenPrefs.autoplay = false; OpenPrefs.resume = false

struct Px { var r: UInt8, g: UInt8, b: UInt8 }
func pixels(_ img: CGImage) -> (w: Int, h: Int, px: [Px]) {
    let w = img.width, h = img.height
    var raw = [UInt8](repeating: 0, count: w * h * 4)
    let ctx = CGContext(data: &raw, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    return (w, h, (0..<w * h).map { Px(r: raw[$0 * 4], g: raw[$0 * 4 + 1], b: raw[$0 * 4 + 2]) })
}
func near(_ p: Px, _ r: Int, _ g: Int, _ b: Int) -> Bool { abs(Int(p.r) - r) + abs(Int(p.g) - g) + abs(Int(p.b) - b) < 90 }
// the clip's three colours as the window shows them (read off a capture, in sRGB); the badge's text and the black are none of them
func isGreen(_ p: Px) -> Bool { near(p, 46, 191, 0) }
func isRed(_ p: Px) -> Bool { near(p, 248, 36, 0) }
func isBlue(_ p: Px) -> Bool { near(p, 27, 34, 255) }
func isPicture(_ p: Px) -> Bool { isGreen(p) || isRed(p) || isBlue(p) }

/// Where the picture should be, in the window's points, top-left origin (may reach past the window: Fill).
func expected(_ W: Double, _ H: Double, shape a: Double, mode: PlayerView.VideoFit) -> CGRect {
    if mode == .stretch { return CGRect(x: 0, y: 0, width: W, height: H) }
    let wide = W / H > a
    let fit = mode == .fit
    let w = (wide == fit) ? H * a : W, h = (wide == fit) ? H : W / a
    return CGRect(x: (W - w) / 2, y: (H - h) / 2, width: w, height: h)
}
func overlap(_ a0: Double, _ a1: Double, _ b0: Double, _ b1: Double) -> Double { max(0, min(a1, b1) - max(a0, b0)) }

func shot(_ w: NSWindow, _ name: String) -> (w: Int, h: Int, px: [Px])? {
    let cfg = SCStreamConfiguration(); cfg.width = Int(w.frame.width); cfg.height = Int(w.frame.height)
    guard let img = capture(w, cfg) else { return nil }
    if let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) { try? png.write(to: URL(fileURLWithPath: "\(outDir)/\(name).png")) }
    return pixels(img)
}

/// Captures and compares with the shape `a` drawn in `mode`; returns a one-line account.
var printedColours = false
func verify(_ wc: PlayerWindowController, shape a: Double, mode: PlayerView.VideoFit, name: String, label: String) {
    spin(0.25)
    guard let s = shot(wc.window!, name) else { check(false, "\(label): no capture"); return }
    let W = Double(s.w), H = Double(s.h)
    if !printedColours { printedColours = true; let q = { (x: Int, y: Int) -> String in let c = s.px[y * s.w + x]; return "(\(c.r),\(c.g),\(c.b))" }; print("colours at the left edge, top edge and middle of the first picture: \(q(2, s.h / 2)) \(q(s.w / 2 + 50, 2)) \(q(s.w / 2, s.h / 2))") }
    let e = expected(W, H, shape: a, mode: mode)
    var minX = s.w, maxX = -1, minY = s.h, maxY = -1
    for y in 0..<s.h { for x in 0..<s.w where isPicture(s.px[y * s.w + x]) { minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y) } }
    let tol = 4.0
    let ex0 = max(0, e.minX), ex1 = min(W, e.maxX), ey0 = max(0, e.minY), ey1 = min(H, e.maxY)
    let got = (Double(minX), Double(maxX + 1), Double(minY), Double(maxY + 1))
    let edgesOK = maxX >= 0 && abs(got.0 - ex0) <= tol && abs(got.1 - ex1) <= tol && abs(got.2 - ey0) <= tol && abs(got.3 - ey1) <= tol
    // stripes: red is the left tenth of the picture (seen on the middle row), blue the top tenth (seen down the middle column)
    let midY = s.h / 2, midX = 0
    let red = (0..<s.w).filter { isRed(s.px[midY * s.w + $0]) }.count
    let vx0 = max(0, e.minX + e.width * 0.1), vx1 = min(W, e.maxX)       // a column inside the picture, right of the red stripe, clear of the badge at the centre
    let col = Int(vx0 + (vx1 - vx0) * 0.2)
    let blue = (0..<s.h).filter { isBlue(s.px[$0 * s.w + min(s.w - 1, col)]) }.count
    let redWant = overlap(e.minX, e.minX + e.width * 0.1, 0, W), blueWant = overlap(e.minY, e.minY + e.height * 0.1, 0, H)
    let stripesOK = abs(Double(red) - redWant) <= tol && abs(Double(blue) - blueWant) <= tol
    check(edgesOK && stripesOK, "\(label): picture \(Int(got.0)),\(Int(got.2))–\(Int(got.1)),\(Int(got.3)) want \(Int(ex0)),\(Int(ey0))–\(Int(ex1)),\(Int(ey1)); red \(red) want \(Int(redWant.rounded())), blue \(blue) want \(Int(blueWant.rounded()))")
}
func setMode(_ v: PlayerView, _ m: PlayerView.VideoFit) { var n = 0; while v.videoFit != m && n < 4 { v.run(.videoFit); n += 1 } }

let ratios: [(String, Double?)] = [("default", nil)] + AspectRatio.presets.map { ($0.name.replacingOccurrences(of: ":", with: "-"), Optional($0.ratio)) } + [("custom-2.2", AspectRatio.parse("2.2:1"))]
let modes: [(String, PlayerView.VideoFit)] = [("fit", .fit), ("fill", .fill), ("stretch", .stretch)]
let videoShape = 4.0 / 3

// the typed forms
check(AspectRatio.parse("16:9") == 16.0 / 9 && AspectRatio.parse("2,39:1") == 2.39 && AspectRatio.parse("1.85") == 1.85 && AspectRatio.parse("4/3") == 4.0 / 3 && AspectRatio.parse("0") == nil && AspectRatio.parse("abc") == nil && AspectRatio.parse("16:0") == nil && AspectRatio.parse("999:1") == nil, "typed ratios are read (16:9, 2,39:1, 1.85, 4/3) and nonsense is refused")

for path in CommandLine.arguments.dropFirst(2) {
    let url = URL(fileURLWithPath: path)
    for av in [false, true] where !(av && url.pathExtension != "mp4") {
        let wc = PlayerWindowController(url: url)
        let w = wc.window!
        let obs = adopt(w)
        var waited = 0.0
        while wc.view.backend == nil && !wc.view.openFailed && waited < 20 { spin(0.1); waited += 0.1 }
        if av { wc.reopenAV(.airPlay); waited = 0; while !(wc.view.backend is AVPlayerPlayback) && waited < 15 { spin(0.1); waited += 0.1 } }
        guard let b = wc.view.backend else { check(false, "\(url.lastPathComponent): no player"); continue }
        let kind = String(describing: type(of: b))
        let tag = "\(kind)-\(url.pathExtension)"
        print("== \(url.lastPathComponent) on \(kind)")
        spin(1.0)
        wc.view.run(.toggleController)            // controls out of the picture
        spin(0.6)
        let v = wc.view
        let reviveOnly = ProcessInfo.processInfo.environment["REVIVE_ONLY"] != nil     // just the idle-trim and wake checks (native)
        if !reviveOnly {
        // 1. windowed: the ratio reshapes the window, and the picture fills it (Fit) or fills it too (Fill, Stretch)
        for (rn, r) in ratios {
            v.setAspect(r, badge: false); spin(0.2)
            let f = w.frame
            check(abs(f.width / f.height - (r ?? videoShape)) < 0.01, "\(tag) \(rn): the window is \(String(format: "%.3f", f.width / f.height)):1, want \(String(format: "%.3f", r ?? videoShape))")
            check(abs(w.contentAspectRatio.width / w.contentAspectRatio.height - (r ?? videoShape)) < 0.01, "\(tag) \(rn): the window keeps that shape when resized")
            for (mn, m) in modes { setMode(v, m); verify(wc, shape: r ?? videoShape, mode: m, name: "\(tag)-win-\(rn)-\(mn)", label: "\(tag) windowed \(rn) \(mn)") }
        }
        // 2. a window that is not the picture's shape (what full screen is): wide and tall
        for (sn, size) in [("wide", NSSize(width: 960, height: 400)), ("tall", NSSize(width: 420, height: 640))] {
            for (rn, r) in ratios {
                v.setAspect(r, badge: false)
                w.setFrame(NSRect(origin: w.frame.origin, size: size), display: true); spin(0.2)
                for (mn, m) in modes { setMode(v, m); verify(wc, shape: r ?? videoShape, mode: m, name: "\(tag)-\(sn)-\(rn)-\(mn)", label: "\(tag) \(sn) window \(rn) \(mn)") }
            }
        }
        // 3. full screen entry: the window's fixed shape is released, and the delegate lets it take the whole screen
        v.setAspect(nil, badge: false); setMode(v, .fit); spin(0.2)
        check(wc.window(w, willUseFullScreenContentSize: NSSize(width: 1920, height: 1080)) == NSSize(width: 1920, height: 1080), "\(tag) full screen takes the whole screen size, not the video's shape")
        wc.windowWillEnterFullScreen(Notification(name: NSWindow.willEnterFullScreenNotification, object: w))
        check(w.contentAspectRatio.width == 0 || w.contentAspectRatio.width == w.contentAspectRatio.height && w.resizeIncrements == NSSize(width: 1, height: 1), "\(tag) entering full screen releases the window's fixed shape: \(w.contentAspectRatio)")
        wc.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: w))
        check(abs(w.contentAspectRatio.width / w.contentAspectRatio.height - videoShape) < 0.01, "\(tag) leaving full screen puts the shape back")
        // 4. the menu and the cycle: each preset checked in turn, Default last, a custom one checked under Custom…
        v.setAspect(nil, badge: false)
        var seen: [String] = []
        for _ in 0..<(AspectRatio.presets.count + 1) { v.run(.cycleAspect); seen.append(v.aspect.map(AspectRatio.name) ?? "Default") }
        check(seen == AspectRatio.presets.map(\.name) + ["Default"], "\(tag) the cycle visits every preset and returns to Default: \(seen.joined(separator: " "))")
        v.setAspect(2.2, badge: false); check(v.aspect == 2.2, "\(tag) a custom ratio is kept")
        }
        // 5. native only: after the idle trim (scrub layer on screen) and after waking from it
        if b is NativePlayback {
            for (rn, r) in [("default", nil), ("2-39", 2.39)] as [(String, Double?)] {
                v.setAspect(r, badge: false); setMode(v, .stretch)
                w.setFrame(NSRect(origin: w.frame.origin, size: NSSize(width: 960, height: 400)), display: true)
                spin(5.0)
                verify(wc, shape: r ?? videoShape, mode: .stretch, name: "\(tag)-trimmed-\(rn)-stretch", label: "\(tag) trimmed (scrub layer, suspended) \(rn) stretch (\(b.isSuspended ? "suspended" : "not suspended"))")
                print("   \(rn): before Play the player is \(b.isSuspended ? "suspended (scrub layer shows the picture)" : "not suspended")")
                v.run(.playPause); spin(1.5)
                verify(wc, shape: r ?? videoShape, mode: .stretch, name: "\(tag)-woke-\(rn)-stretch", label: "\(tag) after waking (revived layer) \(rn) stretch")
                v.run(.playPause); spin(0.5)
            }
        }
        obs.forEach { NotificationCenter.default.removeObserver($0) }
        v.teardown(); w.orderOut(nil); wc.close()
    }
}
print(failures == 0 ? "ALL OK (\(checks) checks)" : "\(failures) of \(checks) FAILED")
exit(failures == 0 ? 0 : 1)

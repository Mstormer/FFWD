import AppKit
import ImageIO
// Ambient mode (` , owner 2026-12-17): the glow around the player takes each side's colour from that edge of the picture, follows
// the video at the chosen rate while playing and not while paused, turns with the picture, and goes away when switched off. The
// glow window is never put on a screen here (`AmbientGlow.invisibleForTest`); its drawn image is read back instead.
// Usage: ambienttest clip… (640×360 clips with a green top, yellow bottom, red left and blue right edge; one per backend: MP4,
// TS, and an MP4 with a text track for AVPlayer)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "test")
PlayerView.startMuted = true
AmbientGlow.invisibleForTest = true
AmbientGlow.areaForTest = { $0.insetBy(dx: -400, dy: -300) }
var observers: [NSObjectProtocol] = []
AppDelegate.beforeShowing = { w in observers += adopt(w) }
let clips = CommandLine.arguments.dropFirst().map { $0.hasPrefix("http") ? URL(string: $0)! : URL(fileURLWithPath: $0) }   // an address plays as a web video (yt-dlp hands FFWD an HLS playlist)
guard !clips.isEmpty else { print("usage: ambienttest clip…"); exit(2) }
var fails = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { fails += 1 } }
let d = AppDelegate(); app.delegate = d
UserDefaults.standard.removeObject(forKey: "shortcuts"); UserDefaults.standard.removeObject(forKey: "shortcutsVersion")
UserDefaults.standard.removeObject(forKey: "ambientFPS")
check(Shortcuts.shared.items.contains { $0.action == .toggleAmbient && $0.key == "`" && $0.modifiers == 0 } && Shortcuts.shared.items.contains { $0.action == .toggleAmbientAll && $0.key == "~" && $0.modifiers == 0 }, "` and ⇧` in the table")
check(AmbientRate.fps == 10, "rate 10 by default")

/// The glow's colour at a screen point (RGB 0…255).
func color(_ g: AmbientGlow, at q: NSPoint) -> (Int, Int, Int)? {
    guard let img = g.imageForTest else { return nil }
    let s = g.windowForTest.frame
    let w = img.width, h = img.height
    var px = [UInt8](repeating: 0, count: w * h * 4)
    guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: img.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    let x = min(w - 1, max(0, Int((q.x - s.minX) / s.width * CGFloat(w)))), y = min(h - 1, max(0, Int((1 - (q.y - s.minY) / s.height) * CGFloat(h))))
    let i = (y * w + x) * 4
    return (Int(px[i]), Int(px[i + 1]), Int(px[i + 2]))
}
func name(_ c: (Int, Int, Int)?) -> String {
    guard let (r, g, b) = c else { return "none" }
    if r > 2 * b && g > 2 * b && r > 20 && g > 20 { return "yellow" }
    if r > 2 * max(g, b) && r > 20 { return "red" }
    if g > 2 * max(r, b) && g > 20 { return "green" }
    if b > 2 * max(r, g) && b > 20 { return "blue" }
    return "grey"
}
/// Each side of the picture, 60 pt out from its middle.
func sides(_ g: AmbientGlow, _ v: PlayerView) -> [String] {
    guard let r = v.ambientPictureOnScreen else { return [] }
    return [NSPoint(x: r.minX - 60, y: r.midY), NSPoint(x: r.maxX + 60, y: r.midY), NSPoint(x: r.midX, y: r.maxY + 60), NSPoint(x: r.midX, y: r.minY - 60)]
        .map { name(color(g, at: $0)) }
}

for url in clips {
    var web: PlayerWindowController?
    if url.isFileURL { d.open(url) } else { let w = PlayerWindowController(url: url); observers += adopt(w.window!); web = w }
    spin(url.isFileURL ? 2 : 4); var waited = 0; while !url.isFileURL, (web?.view.backend == nil || web!.view.videoSize.width == 0), waited < 40 { spin(1); waited += 1 }
    guard let p = web ?? d.windows.first(where: { !$0.isEmpty }) else { print("FAIL no window"); exit(1) }
    let n = url.isFileURL ? url.lastPathComponent : "web " + url.lastPathComponent
    print("  \(n): \(p.view.backend.map { String(describing: type(of: $0)) } ?? "none")")
    p.view.run(.toggleAmbient)
    spin(1.5)
    guard let g = p.ambient else { check(false, "\(n): on"); p.window?.close(); spin(0.5); continue }
    check(g.shown, "\(n): on")
    let s = sides(g, p.view)
    if let dir = ProcessInfo.processInfo.environment["AMB_SHOT"], let img = g.imageForTest {     // the glow scaled up as the window shows it, the picture's place marked
        let W = Int(g.windowForTest.frame.width), H = Int(g.windowForTest.frame.height)
        if let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), let r = p.view.ambientPictureOnScreen {
            ctx.interpolationQuality = .high; ctx.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
            ctx.setFillColor(gray: 0.5, alpha: 1); ctx.fill(r.offsetBy(dx: -g.windowForTest.frame.minX, dy: -g.windowForTest.frame.minY))
            if let out = ctx.makeImage(), let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: dir).appendingPathComponent(n + ".png") as CFURL, "public.png" as CFString, 1, nil) { CGImageDestinationAddImage(d, out, nil); CGImageDestinationFinalize(d) }
        }
    }
    // the window may sit at the screen's edge (parked), so a side can fall off the screen: only sides on it are judged
    check(s == ["red", "blue", "green", "yellow"], "\(n): left, right, top, bottom = \(s)")
    let f0 = g.framesForTest; spin(2); let f1 = g.framesForTest
    check((10...30).contains(f1 - f0), "\(n): \(f1 - f0) pictures in 2 s at 10 a second")
    AmbientRate.fps = 30; spin(0.3)
    let f2 = g.framesForTest; spin(2); let f3 = g.framesForTest
    check(f3 - f2 > 35, "\(n): \(f3 - f2) pictures in 2 s at 30 a second")
    AmbientRate.fps = 10
    p.view.run(.playPause); spin(1)
    let f4 = g.framesForTest; spin(2)
    check(g.framesForTest - f4 <= 1, "\(n): \(g.framesForTest - f4) pictures in 2 s while paused")
    p.view.rotate(by: 1); spin(1)
    p.view.run(.advance, value: 3); spin(1.5)                 // a picture taken since the turn
    let t = sides(g, p.view)
    check(t == ["yellow", "green", "red", "blue"], "\(n): turned clockwise: left, right, top, bottom = \(t)")
    // ⇧`: out to every screen (here a second area to the right of the first, as a screen beside it would be), then off
    p.view.run(.toggleAmbientAll); spin(0.8)
    let side: String = {
        guard let w2 = g.windowForTest(1), let img = g.imageForTest(1) else { return "none" }
        let ww = img.width, hh = img.height
        var px = [UInt8](repeating: 0, count: ww * hh * 4)
        guard let ctx = CGContext(data: &px, width: ww, height: hh, bitsPerComponent: 8, bytesPerRow: ww * 4, space: img.colorSpace ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return "none" }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: ww, height: hh))
        let i = ((hh / 2) * ww + ww / 2) * 4
        _ = w2
        return name((Int(px[i]), Int(px[i + 1]), Int(px[i + 2])))
    }()
    // the picture is turned a quarter now: its right edge on screen is what was its top (green)
    check(p.ambient === g && g.allScreens && g.paneCountForTest == 2 && side == "green", "\(n): ⇧` on every screen (\(g.paneCountForTest) areas, the one beside it \(side))")
    p.view.run(.toggleAmbientAll); spin(0.6)
    check(p.ambient == nil && g.paneCountForTest == 0, "\(n): ⇧` again turns it off")
    p.view.run(.toggleAmbientAll); spin(0.8)
    check(p.ambient?.allScreens == true, "\(n): ⇧` from off is every screen")
    p.view.run(.toggleAmbient); spin(0.6)
    check(p.ambient == nil, "\(n): ` turns every screen off")
    p.window?.close(); spin(0.5)
}
UserDefaults.standard.removeObject(forKey: "shortcuts"); UserDefaults.standard.removeObject(forKey: "shortcutsVersion"); UserDefaults.standard.removeObject(forKey: "ambientFPS")
print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
exit(fails == 0 ? 0 : 1)

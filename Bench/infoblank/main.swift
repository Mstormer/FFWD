// The compact info on each new video: is there ever a pill with nothing in it? Parked, muted.
//   Bench/build-harness.sh infoblank && Bench/infoblank/infoblank out-dir clip…
import AppKit
let app = NSApplication.shared; app.setActivationPolicy(.accessory)
let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "test")
let dom = ProcessInfo.processInfo.processName, ud = UserDefaults.standard
ud.removePersistentDomain(forName: dom)
ud.set(["File", "Name"], forKey: "infoRow"); ud.set(true, forKey: "infoPinned"); ud.set(true, forKey: "infoShown")
PlayerView.startMuted = true
Library.testFile = FileManager.default.temporaryDirectory.appendingPathComponent("libtest-\(getpid()).json")
let out = URL(fileURLWithPath: CommandLine.arguments[1]); try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let c = CommandLine.arguments.dropFirst(2).map { URL(fileURLWithPath: $0) }
var fails = 0
/// Bright pixels in the panel's own drawing: its text (0 = blank).
func ink(_ p: InfoPanel, _ save: String? = nil) -> Int {
    let t = p.textForTest; guard p.bounds.width > 4, let sv = t.superview?.superview, sv.bounds.width > 2, let r = sv.bitmapImageRepForCachingDisplay(in: sv.bounds) else { return 0 }
    sv.cacheDisplay(in: sv.bounds, to: r)
    var n = 0; for y in 0..<r.pixelsHigh { for x in stride(from: 0, to: r.pixelsWide, by: 1) { if let k = r.colorAt(x: x, y: y), k.alphaComponent > 0.3 { n += 1 } } }
    if let save { try? r.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(save + ".png")) }
    return n
}
func shown(_ p: InfoPanel) -> Int {
    guard let l = p.textForTest.superview?.superview?.layer, l.bounds.width > 2 else { return 0 }
    let w = Int(l.bounds.width * 2), h = Int(l.bounds.height * 2); var d = [UInt8](repeating: 0, count: w * h * 4)
    let c = CGContext(data: &d, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: 2, y: 2); l.render(in: c)
    var n = 0; for i in stride(from: 3, to: d.count, by: 4) where d[i] > 80 { n += 1 }; return n
}
func watch(_ wc: PlayerWindowController, _ what: String) {
    let t0 = CACurrentMediaTime(); var blank = 0.0, last = t0, widest: CGFloat = 0
    while CACurrentMediaTime() - t0 < 0.9 {
        spin(0.01); wc.window!.contentView!.layoutSubtreeIfNeeded()
        let p = wc.view.infoPanelForTest, now = CACurrentMediaTime()
        if !p.isHidden, p.alphaValue > 0.05, !p.blankForTest, shown(p) == 0 { blank += now - last; widest = max(widest, p.frame.width) }
        last = CACurrentMediaTime()
    }
    let p = wc.view.infoPanelForTest, n = shown(p), text = (p.textForTest as! NSTextView).string
    let ok = blank < 0.02 && n > 0
    if !ok { fails += 1 }
    print("\(ok ? "ok  " : "FAIL") \(what): blank for \(Int(blank * 1000)) ms (up to \(Int(widest)) pt wide), at the end \(n) px of text, panel \(Int(p.frame.width))x\(Int(p.frame.height)), \"\(text.prefix(40))\"")
}
// 1. a real title bar's inset (windows never shown)
func info(_ n: String) -> MediaInfo { var i = MediaInfo(); i.sections = [MediaInfo.Section(title: "File", rows: [("Name", n), ("Container", "MP4")])]; return i }
func origin(_ p: InfoPanel) -> (CGFloat, CGFloat) { let c = p.textForTest.superview!.superview as! NSClipView; return (c.bounds.origin.y, c.documentVisibleRect.intersection(p.textForTest.frame).height) }
func layoutAll(_ w: NSWindow) { w.contentView!.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date() + 0.05) }
for order in 0..<5 {
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden; w.isReleasedWhenClosed = false
    let host = NSView(frame: w.contentView!.bounds); let p = InfoPanel(frame: .zero)
    func put(_ y: CGFloat = 400) { p.compact = p.isPinnedRow; p.place(NSRect(x: 600 - p.fittingWidth, y: y - p.fittingHeight, width: p.fittingWidth, height: p.fittingHeight)) }
    func say(_ s: String) { let o = origin(p); print("order \(order) \(s): scrolled \(o.0), text showing \(o.1) pt", o.1 < 10 ? "  <-- BLANK" : ""); if o.1 < 10 { fails += 1 } }
    p.isHidden = false
    switch order {
    case 0: host.addSubview(p); w.contentView!.addSubview(host); put(); layoutAll(w); p.show(info("A name about this wide here.mp4")); put(); layoutAll(w); say("shown, then named")
    case 1: host.addSubview(p); p.show(info("A name about this wide here.mp4")); put(); host.layoutSubtreeIfNeeded(); w.contentView!.addSubview(host); layoutAll(w); say("named before it joins the window")
    case 2: host.addSubview(p); w.contentView!.addSubview(host); p.show(info("A name about this wide here.mp4")); put(300); layoutAll(w); put(400); layoutAll(w); say("moved up under the title bar")
    case 3: host.addSubview(p); w.contentView!.addSubview(host); p.show(info("A name about this wide here.mp4")); put(); layoutAll(w); w.setContentSize(NSSize(width: 900, height: 700)); host.frame = w.contentView!.bounds; p.place(NSRect(x: 700, y: 676, width: 200, height: 24)); layoutAll(w); say("window resized to the video")
    default: host.addSubview(p); w.contentView!.addSubview(host); p.show(info("A name about this wide here.mp4")); put(); layoutAll(w); host.removeFromSuperview(); w.contentView!.addSubview(host); layoutAll(w); say("taken out and put back")
    }
    p.setFrame("12 of 3,000"); layoutAll(w); say("next frame")
}
// 2. new videos in one player and in new windows
let wc = PlayerWindowController(urls: c), o = adopt(wc.window!); watch(wc, "playlist 0")
for r in 0..<3 { for i in 0..<c.count { wc.play(i, autoplay: r != 1); watch(wc, "round \(r) video \(i)") } }
for (i, u) in (c + c).enumerated() { let wc = PlayerWindowController(url: u); let o = adopt(wc.window!); watch(wc, "new window \(i)"); _ = o; wc.close(); spin(0.05) }
ud.removePersistentDomain(forName: dom)
print(fails == 0 ? "ALL PASS" : "\(fails) FAILED"); _ = o; exit(fails == 0 ? 0 : 1)

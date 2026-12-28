import AppKit
import ScreenCaptureKit
// The other-projects icon in a blank window: where it sits, that it opens amplifyinteractions.com, that it goes with the prompt; pictures of it.
//   Bench/build-harness.sh festivetest && cp Player/Corner/*-25*.png Bench/festivetest/ && Bench/festivetest/festivetest OUTDIR
NSApplication.shared.setActivationPolicy(.prohibited)
let out = CommandLine.arguments[1]
var bad = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "OK  " : "FAIL", what); if !ok { bad += 1 } }
UserDefaults.standard.removeObject(forKey: MoreBadge.key)
for (name, size) in [("default", NSSize?.none), ("narrow", NSSize(width: 420, height: 300)), ("smallest", NSSize(width: 100, height: 100))] {
    let wc = PlayerWindowController(urls: [])
    let w = wc.window!
    let obs = adopt(w)
    if let size { let m = w.minSize; w.setContentSize(NSSize(width: max(size.width, m.width), height: max(size.height, m.height))) }
    spin(1)
    let host = w.contentView!
    guard let p = wc.prompt, let b = p.more, b.superview === host else { check(false, "\(name): badge present"); continue }
    let s = host.bounds.size
    check(b.frame.maxX == s.width - 12 && b.frame.maxY == s.height - 12 && b.frame.size == NSSize(width: 25, height: 25), "\(name): \(b.frame) in \(s)")
    check(p.box.isHidden || !p.box.convert(p.box.bounds, to: host).intersects(b.frame), "\(name): clear of the drop box")
    let hit = host.hitTest(NSPoint(x: b.frame.midX, y: b.frame.midY))
    check(hit === b, "\(name): takes the click (\(type(of: hit as Any)))")
    var went: URL?
    b.open = { went = $0 }
    b.performClick(nil)
    check(went?.absoluteString == MoreBadge.link.absoluteString && went?.query?.contains("utm_source=ffwd") == true, "\(name): opens \(went?.absoluteString ?? "nothing")")
    let cfg = SCStreamConfiguration(); cfg.width = Int(s.width * 2); cfg.height = Int(s.height * 2)
    if let img = capture(w, cfg), let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) {
        try? png.write(to: URL(fileURLWithPath: "\(out)/corner-\(name).png"))
    } else { check(false, "\(name): picture") }
    let rest = b.frame
    check(b.alphaValue == MoreBadge.resting, "\(name): dimmed at rest (\(b.alphaValue))")
    b.mouseEntered(with: NSEvent()); spin(0.6)
    check(b.hovered && abs(b.frame.width - 28) < 0.01 && abs(b.frame.midX - rest.midX) < 0.01 && abs(b.frame.midY - rest.midY) < 0.01 && b.alphaValue == 1,
          "\(name): over the window it grows to \(b.frame) lit")
    if let img = capture(w, cfg), let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) {
        try? png.write(to: URL(fileURLWithPath: "\(out)/corner-\(name)-hover.png"))
    }
    b.mouseExited(with: NSEvent()); spin(0.6)
    check(!b.hovered && b.frame == rest && b.alphaValue == MoreBadge.resting, "\(name): and settles back")
    MoreBadge.shown = false; spin(0.3)
    check(b.superview == nil && p.more == nil, "\(name): switched off, gone at once")
    MoreBadge.shown = true; spin(0.3)
    let back = p.more
    check(back?.superview === host, "\(name): switched on, back")
    UserDefaults.standard.removeObject(forKey: MoreBadge.key)
    p.removeFromSuperview()
    check(back?.superview == nil, "\(name): gone with the prompt")
    obs.forEach { NotificationCenter.default.removeObserver($0) }
    w.orderOut(nil); wc.view.teardown()
}
print(bad == 0 ? "all passed" : "\(bad) failed"); exit(bad == 0 ? 0 : 1)

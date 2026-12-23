// Every speed's label fits the badge and the control bar's button. Shows no window.
import AppKit
NSApplication.shared.setActivationPolicy(.prohibited)
var fails = 0
func check(_ ok: Bool, _ t: String) { if !ok { fails += 1; print("FAIL", t) } }
let v = PlayerView(frame: NSRect(x: 0, y: 0, width: 800, height: 450)); v.layoutSubtreeIfNeeded()
let c = ControlBar(frame: NSRect(x: 0, y: 0, width: 800, height: 60))
let b = BadgeLabel(); b.font = v.hud.font; b.alignment = .center; b.lineBreakMode = .byTruncatingMiddle
let inner = b.subviews.compactMap { $0 as? NSTextField }.first!
var n = 0
for i in 1...320 { let r = Float(i) / 20; n += 1
    let t = PlayerView.label(r); b.stringValue = t; b.setFrameSize(NSSize(width: v.speedBadgeWidth(r), height: 32)); b.layoutSubtreeIfNeeded()
    check(inner.cell!.expansionFrame(withFrame: inner.bounds, in: inner) == .zero && inner.cell!.cellSize.width <= inner.bounds.width, "badge \(t): needs \(inner.cell!.cellSize.width), has \(inner.bounds.width)")
    c.setRate(r); c.layoutSubtreeIfNeeded()
    if let k = c.tourView(.speed) as? NSButton { check(k.attributedTitle.size().width <= k.bounds.width, "button \(t): needs \(k.attributedTitle.size().width), has \(k.bounds.width)") }
}
print("\(n) speeds, 0.05x to 16x (the fastest); widths 1x \(v.speedBadgeWidth(1)), 10.25x \(v.speedBadgeWidth(10.25))"); print(fails == 0 ? "ALL PASS" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)

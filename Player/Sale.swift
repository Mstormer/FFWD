import AppKit

/// Docuria's New Year sale, in the top right corner of a blank window (owner, 2026-12-25). It comes and goes with the
/// blank window's prompt and is gone for good when the sale ends; delete this file and Player/Festive after that.
final class SaleBadge: NSButton {
    static let ends = Date(timeIntervalSince1970: 1_798_866_000)   // 2027-01-02T05:00:00Z, midnight Eastern as January 1 ends
    static var onSale: Bool { Date() < ends }
    static let side: CGFloat = 40, margin: CGFloat = 12
    /// The tag says the visit came from FFWD; it carries nothing about the person.
    static let link = URL(string: "https://docuria.app/?utm_source=ffwd&utm_medium=app&utm_campaign=new-year-sale")!
    var open: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// At rest the icon is 70% grey; with the pointer over the window it takes its colour and stands up off it (owner, 2026-12-25).
    private(set) var hovered = false
    private var colour = NSImage(), grey = NSImage(), area: NSTrackingArea?
    private var timer: Timer?

    static func add(to host: NSView) -> SaleBadge? {
        guard onSale, let art = Bundle.main.image(forResource: "Docuria-festive-44") else { return nil }
        let b = SaleBadge(frame: NSRect(x: host.bounds.maxX - side - margin, y: host.bounds.maxY - side - margin, width: side, height: side))
        guard let cg = art.representations.max(by: { $0.pixelsWide < $1.pixelsWide })?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        guard let g = dull(cg) else { return nil }
        b.colour = NSImage(cgImage: cg, size: b.frame.size); b.grey = NSImage(cgImage: g, size: b.frame.size)
        b.wantsLayer = true; b.image = b.grey; b.shadow = lift(false); b.isBordered = false; b.title = ""; b.imagePosition = .imageOnly; b.imageScaling = .scaleProportionallyUpOrDown
        b.autoresizingMask = [.minXMargin, .minYMargin]
        b.toolTip = L("My other app, Docuria: New Year sale, $59 until January 1"); b.setAccessibilityLabel(b.toolTip)
        b.target = b; b.action = #selector(clicked)
        let t = Timer(fire: ends, interval: 0, repeats: false) { [weak b] _ in b?.removeFromSuperview() }
        RunLoop.main.add(t, forMode: .common); b.timer = t
        host.addSubview(b)
        return b
    }
    deinit { timer?.invalidate() }
    @objc private func clicked() { open(Self.link) }

    /// 70% of the colour out. By hand: Core Image took up to 38 ms to start here, in the way of the first frame.
    static func dull(_ cg: CGImage) -> CGImage? {
        let w = cg.width, h = cg.height
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let data = c.data else { return nil }
        c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let px = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        for i in stride(from: 0, to: w * h * 4, by: 4) {
            let grey = 0.2126 * Double(px[i]) + 0.7152 * Double(px[i + 1]) + 0.0722 * Double(px[i + 2])
            for k in i..<i + 3 { px[k] = UInt8(min(255, (grey + 0.3 * (Double(px[k]) - grey)).rounded())) }
        }
        return c.makeImage()
    }

    private static func lift(_ up: Bool) -> NSShadow {
        let s = NSShadow()
        s.shadowColor = NSColor.black.withAlphaComponent(up ? 0.6 : 0.25)
        s.shadowBlurRadius = up ? 9 : 2; s.shadowOffset = NSSize(width: 0, height: up ? -5 : -1)
        return s
    }
    func hover(_ on: Bool) {
        guard on != hovered, let sv = superview else { return }
        hovered = on
        image = on ? colour : grey; shadow = Self.lift(on)
        let s = on ? Self.side * 1.1 : Self.side, c = NSPoint(x: sv.bounds.maxX - Self.margin - Self.side / 2, y: sv.bounds.maxY - Self.margin - Self.side / 2)
        NSAnimationContext.runAnimationGroup { $0.duration = Motion.reduced ? 0 : 0.15; animator().frame = NSRect(x: c.x - s / 2, y: c.y - s / 2, width: s, height: s) }
    }
    // the whole window is the hover area, not only the icon
    override func viewWillMove(toSuperview new: NSView?) {
        if let a = area { superview?.removeTrackingArea(a); area = nil }
        super.viewWillMove(toSuperview: new)
    }
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        guard let sv = superview else { return }
        let a = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
        sv.addTrackingArea(a); area = a
    }
    override func mouseEntered(with e: NSEvent) { hover(true) }
    override func mouseMoved(with e: NSEvent) { hover(true) }   // the pointer was already there when the window opened
    override func mouseExited(with e: NSEvent) { hover(false) }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

import AppKit

/// The maker's other projects, in the top right corner of a blank window (owner, 2026-12-27; it took the place of
/// Docuria's New Year sale). It comes and goes with the blank window's prompt,
/// and Settings › General can turn it off.
final class MoreBadge: NSButton {
    static let side: CGFloat = 25, raised: CGFloat = 28, margin: CGFloat = 12, resting: CGFloat = 0.5   // raised: an odd step would land between pixels
    static let key = "showProjectsIcon", changed = Notification.Name("FFWDProjectsIconChanged")
    static var shown: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: key); NotificationCenter.default.post(name: changed, object: nil) }
    }
    /// The tag says the visit came from FFWD; it carries nothing about the person.
    static let link = URL(string: "https://amplifyinteractions.com/?utm_source=ffwd&utm_medium=app&utm_campaign=more-projects")!
    var open: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// At rest the icon is dimmed (the mark is black and white, so there is no colour to take away); with the pointer
    /// over the window it lights up and stands up off it, as Docuria's icon did (owner, 2026-12-27).
    private(set) var hovered = false
    private var area: NSTrackingArea?

    static func add(to host: NSView) -> MoreBadge? {
        guard shown, let art = Bundle.main.image(forResource: "Amplify-25") else { return nil }
        let b = MoreBadge(frame: NSRect(x: host.bounds.maxX - side - margin, y: host.bounds.maxY - side - margin, width: side, height: side))
        b.wantsLayer = true; art.size = b.frame.size; b.image = art; b.alphaValue = resting; b.shadow = lift(false); b.isBordered = false; b.title = ""; b.imagePosition = .imageOnly; b.imageScaling = .scaleProportionallyUpOrDown
        b.autoresizingMask = [.minXMargin, .minYMargin]
        b.toolTip = L("My other projects at Amplify Interactions"); b.setAccessibilityLabel(b.toolTip)
        b.target = b; b.action = #selector(clicked)
        host.addSubview(b)
        return b
    }
    @objc private func clicked() { open(Self.link) }

    private static func lift(_ up: Bool) -> NSShadow {
        let s = NSShadow()
        s.shadowColor = NSColor.black.withAlphaComponent(up ? 0.3 : 0.2)
        s.shadowBlurRadius = up ? 4 : 1.5; s.shadowOffset = NSSize(width: 0, height: up ? -2 : -0.5)
        return s
    }
    func hover(_ on: Bool) {
        guard on != hovered, let sv = superview else { return }
        hovered = on
        shadow = Self.lift(on)
        let s = on ? Self.raised : Self.side, c = NSPoint(x: sv.bounds.maxX - Self.margin - Self.side / 2, y: sv.bounds.maxY - Self.margin - Self.side / 2)
        NSAnimationContext.runAnimationGroup { $0.duration = Motion.reduced ? 0 : 0.15; animator().alphaValue = on ? 1 : Self.resting; animator().frame = NSRect(x: c.x - s / 2, y: c.y - s / 2, width: s, height: s) }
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

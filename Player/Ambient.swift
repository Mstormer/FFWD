import AppKit
import AVFoundation
import VideoToolbox

/// Ambient mode (` , owner 2026-12-17, as the browser extension has it after the owner's feedback): outside full screen the
/// screen around the player goes dark and glows with the colours of the picture's edges, spread outwards from the picture's
/// middle like rays (every point takes the colour of the edge point between it and the middle: no blurred copy of the whole
/// frame, no strips stretched from each edge, which crossed at the corners). Soft, no hard borders, out to the screen's edges.
/// It follows the video as often as Settings › Audio/Visual says while it plays (10 a second unless changed, 1 to 60) and not
/// while paused. The same key turns it off.
enum AmbientRate {
    static let changed = Notification.Name("FFWDAmbientRateChanged")
    static let choices = [1, 2, 5, 10, 15, 20, 30, 60]
    static var fps: Int {
        get { let v = UserDefaults.standard.integer(forKey: "ambientFPS"); return v == 0 ? 10 : min(60, max(1, v)) }
        set { UserDefaults.standard.set(min(60, max(1, newValue)), forKey: "ambientFPS"); NotificationCenter.default.post(name: changed, object: nil) }
    }
}

/// A tiny copy (32×18) of the pictures on their way to the screen. FFWD's own players hand each picture over as they queue it
/// (`offer`); the copy is made at most as often as the rate says, and the last picture skipped is copied when its turn comes,
/// so the picture a pause or a seek leaves up is the one that glows. Nothing is copied while the tap is off.
final class AmbientTap: @unchecked Sendable {
    static let w = 32, h = 18
    struct Frame { var bytes: [UInt8]; var w: Int; var h: Int }     // BGRA, top row first
    /// Called on main with each new copy.
    var onFrame: ((Frame) -> Void)?
    private let lock = NSLock()
    private var armed = false, interval = 0.1, last = 0.0, flushQueued = false
    private var pending: CVPixelBuffer?
    private var session: VTPixelTransferSession?, small: CVPixelBuffer?
    /// A deferred copy is made here, off the main thread (review 2026-12-18); only the finished copy goes to main.
    private static let q = DispatchQueue(label: "ffwd.ambient", qos: .utility)

    func arm(_ on: Bool, fps: Int) {
        lock.withLock {
            armed = on; interval = 1 / Double(max(1, fps))
            if !on { pending = nil; small = nil; if let s = session { VTPixelTransferSessionInvalidate(s) }; session = nil; last = 0 }
        }
    }
    var isArmed: Bool { lock.withLock { armed } }

    /// Any thread. Cheap when off, or when the last copy is recent: then only the newest picture is kept for later.
    func offer(_ px: CVPixelBuffer) {
        lock.lock()
        guard armed else { lock.unlock(); return }
        let now = CACurrentMediaTime()
        if now - last >= interval * 0.9 {
            last = now; pending = nil
            let f = shrink(px)
            lock.unlock(); deliver(f); return
        }
        pending = px
        if !flushQueued {
            flushQueued = true
            let wait = max(0.005, interval - (now - last))
            Self.q.asyncAfter(deadline: .now() + wait) { [weak self] in self?.flush() }
        }
        lock.unlock()
    }
    private func flush() {
        lock.lock(); flushQueued = false
        guard armed, let p = pending else { lock.unlock(); return }
        pending = nil; last = CACurrentMediaTime()
        let f = shrink(p)
        lock.unlock(); deliver(f)
    }
    private func deliver(_ f: Frame?) {
        guard let f else { return }
        DispatchQueue.main.async { [weak self] in self?.onFrame?(f) }
    }
    /// Under the lock. VideoToolbox scales and converts any picture FFWD shows (10-bit, compressed &xv0 included) to BGRA.
    private func shrink(_ px: CVPixelBuffer) -> Frame? {
        if session == nil {
            var s: VTPixelTransferSession?
            VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &s)
            if let s { VTSessionSetProperty(s, key: kVTPixelTransferPropertyKey_ScalingMode, value: kVTScalingMode_Normal) }
            session = s
        }
        if small == nil {
            CVPixelBufferCreate(nil, Self.w, Self.h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &small)
        }
        guard let s = session, let out = small, VTPixelTransferSessionTransferImage(s, from: px, to: out) == noErr else { return nil }
        CVPixelBufferLockBaseAddress(out, .readOnly); defer { CVPixelBufferUnlockBaseAddress(out, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(out) else { return nil }
        let row = CVPixelBufferGetBytesPerRow(out)
        var bytes = [UInt8](repeating: 0, count: Self.w * Self.h * 4)
        bytes.withUnsafeMutableBytes { d in
            for y in 0..<Self.h { memcpy(d.baseAddress! + y * Self.w * 4, base + y * row, Self.w * 4) }
        }
        return Frame(bytes: bytes, w: Self.w, h: Self.h)
    }
}

/// The glow itself: borderless black windows just below the player window with the rays on them: one over the player's
/// screen, or (⇧`, owner 2026-12-17) one over every screen, the rays carried on from the picture's middle across them.
/// One per player window (the state outlives each video); hidden in full screen, Picture in Picture and while minimised.
/// While a glow shows and FFWD is the active app the menu bar and the Dock hide until the pointer reaches them (owner: the
/// menu bar drew its own strip over the glow; macOS lets an app hide the menu bar only together with the Dock).
final class AmbientGlow: NSObject {
    private weak var wc: PlayerWindowController?
    /// A window and its glow layer, per screen.
    private final class Pane {
        let win = AmbientWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        let glow = CALayer()
        init(onClick: @escaping () -> Void) {
            win.isReleasedWhenClosed = false
            win.backgroundColor = .black; win.isOpaque = true; win.hasShadow = false
            win.collectionBehavior = [.ignoresCycle, .fullScreenNone]
            win.animationBehavior = .none
            win.alphaValue = 0
            let v = NSView(); v.wantsLayer = true; v.layer?.backgroundColor = NSColor.black.cgColor
            glow.magnificationFilter = .linear; glow.minificationFilter = .linear; glow.contentsGravity = .resize
            glow.actions = ["contents": NSNull(), "frame": NSNull(), "bounds": NSNull(), "position": NSNull()]
            v.layer?.addSublayer(glow)
            win.contentView = v
            win.onClick = onClick
        }
    }
    private var panes: [Pane] = []
    /// Every screen (⇧`), or only the player's (`).
    private(set) var allScreens = false
    private var frame: AmbientTap.Frame?
    private var observers: [NSObjectProtocol] = []
    private weak var bound: PlayerView?
    private var poll: Timer?, output: (AVPlayerItemVideoOutput, AVPlayerItem)?, nudgeUntil = 0.0
    private(set) var shown = false
    /// A harness draws the glow without ever putting its window on a screen (it would cover the whole screen).
    static var invisibleForTest = false
    /// A harness's player is parked almost off the screen: the area to glow over is then given around the picture.
    static var areaForTest: ((NSRect) -> NSRect)?
    private(set) var framesForTest = 0
    /// How dark the glow is: the extension's 70 % black over it.
    static let strength: Float = 0.3

    private var lastDisplay: CGDirectDisplayID?
    init(_ wc: PlayerWindowController, allScreens: Bool) {
        self.wc = wc
        self.allScreens = allScreens
        super.init()
        guard let w = wc.window else { return }
        let nc = NotificationCenter.default
        for n in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification] {
            observers.append(nc.addObserver(forName: n, object: w, queue: .main) { [weak self] _ in self?.refresh() })
        }
        // dragged to another screen: the menu bar there kept showing now and then (owner 2026-12-21), so the hiding is set again
        // only when it lands on another display: macOS also sends this for the same screen (owner 2026-12-21: the menu bar bounced)
        lastDisplay = w.screen?.displayID
        observers.append(nc.addObserver(forName: NSWindow.didChangeScreenNotification, object: w, queue: .main) { [weak self, weak w] _ in
            guard let self, let d = w?.screen?.displayID, d != self.lastDisplay else { return }
            self.lastDisplay = d
            if self.shown { self.reassertBarsAfterDrag() }
        })
        for n in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.didDeminiaturizeNotification] {
            observers.append(nc.addObserver(forName: n, object: w, queue: .main) { [weak self] _ in self?.refresh(order: true) })
        }
        observers.append(nc.addObserver(forName: WindowAspect.changed, object: nil, queue: .main) { [weak self] _ in self?.refresh() })
        observers.append(nc.addObserver(forName: NSWindow.willMiniaturizeNotification, object: w, queue: .main) { [weak self] _ in self?.hide() })
        // no hide on the way into full screen: the glow stays up through the change either way (owner 2026-12-21: F lapsed it)
        observers.append(nc.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: w, queue: .main) { [weak self] _ in self?.refresh(order: true) })
        observers.append(nc.addObserver(forName: NSWindow.didExitFullScreenNotification, object: w, queue: .main) { [weak self] _ in self?.refresh(order: true) })
        observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.refresh(order: true) })
        for n in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            observers.append(nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.refresh(order: true) })
        }
        observers.append(nc.addObserver(forName: AmbientRate.changed, object: nil, queue: .main) { [weak self] _ in self?.rateChanged() })
    }

    /// From the player's screen to every screen or back.
    func setAllScreens(_ on: Bool) { allScreens = on; refresh(order: true) }

    /// The video now in the window (a new `PlayerView` per video).
    func bind(_ v: PlayerView) {
        if let old = bound, old !== v { old.ambientBackdrop.contents = nil; old.ambientTap.arm(false, fps: 1); old.ambientTap.onFrame = nil; old.onPictureChanged = nil }
        dropOutput()
        bound = v
        v.ambientTap.onFrame = { [weak self] f in self?.take(f) }
        v.ambientTap.arm(true, fps: AmbientRate.fps)
        v.onPictureChanged = { [weak self] in self?.nudge() }
        nudge()
        refresh(order: true)
    }

    /// Off: the glow fades out and every picture tap stops.
    func stop() {
        poll?.invalidate(); poll = nil
        dropOutput()
        if let v = bound { v.ambientTap.arm(false, fps: 1); v.ambientTap.onFrame = nil; v.onPictureChanged = nil }
        bound?.ambientBackdrop.contents = nil
        bound = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }; observers = []
        hide(close: true)
    }

    private func rateChanged() { bound?.ambientTap.arm(true, fps: AmbientRate.fps); poll?.invalidate(); poll = nil; nudge() }

    private func take(_ f: AmbientTap.Frame) { frame = f; framesForTest += 1; refresh() }

    /// Should the glow be up now: a window on a screen, not full screen, Picture in Picture or minimised, with a picture to read.
    private var wanted: Bool {
        // full screen: only the other screens glow (⇧`, owner 2026-12-18)
        guard let wc, let w = wc.window, w.isVisible, !w.isMiniaturized, !wc.inPiP, w.screen != nil else { return false }
        return true
    }

    private func hide(close: Bool = false) {
        guard shown || close else { return }
        shown = false
        Self.showing.remove(ObjectIdentifier(self)); Self.applyBars()
        for p in panes { fadeOut(p, close: close) }
        if close { panes = [] }
    }
    private func fadeOut(_ p: Pane, close: Bool) {
        let w = p.win
        NSAnimationContext.runAnimationGroup({ $0.duration = Motion.d(0.25); w.animator().alphaValue = 0 },
                                            completionHandler: { if close || w.alphaValue == 0 { w.orderOut(nil) } })
    }

    /// Glows that show now; while any does, the menu bar and the Dock hide until the pointer reaches them.
    private static var showing = Set<ObjectIdentifier>()
    private static var fullScreenLeft: NSObjectProtocol?
    /// Read from the options as they are, not remembered: AppKit puts back the options it saved when a window leaves full screen,
    /// so a glow turned off meanwhile would otherwise leave the bars hiding (review 2026-12-18).
    private static func applyBars() {
        if fullScreenLeft == nil {
            fullScreenLeft = NotificationCenter.default.addObserver(forName: NSWindow.didExitFullScreenNotification, object: nil, queue: .main) { _ in
                DispatchQueue.main.async { applyBars() }
            }
        }
        var o = NSApp.presentationOptions
        let want = !showing.isEmpty && !invisibleForTest
        // full screen keeps its own options: only add or take away ours, outside it
        guard want != o.contains(.autoHideMenuBar), !o.contains(.fullScreen) else { return }
        if want { o.insert(.autoHideMenuBar); if !o.contains(.hideDock) { o.insert(.autoHideDock) } }
        else { o.remove(.autoHideMenuBar); o.remove(.autoHideDock) }
        NSApp.presentationOptions = o
    }

    /// macOS applies the menu bar's hiding to the screen in front when it is set; after a move to another screen it can stay with the
    /// old one, so the options are taken off and put back on a turn later.
    private static func reassertBars() {
        var o = NSApp.presentationOptions
        guard !showing.isEmpty, !invisibleForTest, o.contains(.autoHideMenuBar), !o.contains(.fullScreen) else { return }
        o.remove(.autoHideMenuBar); o.remove(.autoHideDock); NSApp.presentationOptions = o
        DispatchQueue.main.async { applyBars() }
    }

    /// Hiding the menu bar mid-drag changed the screen's usable area and macOS moved the window under the pointer
    /// (owner 2026-12-21: the grab point jumped on the new screen), so it waits for the mouse button to come up.
    private func reassertBarsAfterDrag() {
        guard NSEvent.pressedMouseButtons & 1 != 0 else { Self.reassertBars(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, self.shown else { return }
            self.reassertBarsAfterDrag()
        }
    }
    /// Places a window on each screen the glow covers, below the player, and draws the rays from the last copy of the picture.
    func refresh(order: Bool = false) {
        guard wanted, let pw = wc?.window, let screen = pw.screen else { hide(); return }
        let pic = bound?.ambientPictureOnScreen
        // the screens' areas at a normal level, below the player; then, while FFWD is active, a strip over the menu bar of each other
        // screen above it (every screen has its own menu bar and hiding it reaches only the one in front). A whole screen raised
        // that high covered FFWD's other windows there: Settings, the Library, another player (review 2026-12-18).
        var areas: [(rect: NSRect, bar: Bool)]
        if let pic, let a = Self.areaForTest?(pic) { areas = (allScreens ? [a, a.offsetBy(dx: a.width, dy: 0)] : [a]).map { ($0, false) } }
        else {
            let others = allScreens ? NSScreen.screens.filter { $0 != screen } : []
            let full = pw.styleMask.contains(.fullScreen)
            // ` with the window's aspect ratio unlocked (owner 2026-12-21): only the bars inside the window glow, nothing around it
            let barsOnly = !full && !allScreens && !WindowAspect.locked
            areas = ((full || barsOnly ? [] : [screen]) + others).map { ($0.frame, false) }
            if NSApp.isActive, !barsOnly {
                areas += others.compactMap { s in
                    // with "Displays have separate Spaces" off macOS reports no menu bar area on the other screens (visible frame = frame)
                    // yet still draws one there (owner 2026-12-21: ⇧` left them showing): at least a menu bar's height, from the top
                    let h = max(s.frame.maxY - s.visibleFrame.maxY, max(NSStatusBar.system.thickness, s.safeAreaInsets.top) + 8)
                    return (NSRect(x: s.frame.minX, y: s.frame.maxY - h, width: s.frame.width, height: h), true)
                }
            }
        }
        while panes.count < areas.count { panes.append(Pane { [weak self] in self?.wc?.window?.makeKeyAndOrderFront(nil) }) }
        while panes.count > areas.count { fadeOut(panes.removeLast(), close: true) }
        let added = panes.contains { !$0.win.isVisible }
        let src = frame.map { (Self.soften($0), $0.w, $0.h) }          // softened once for every screen
        for (p, area) in zip(panes, areas) {
            if p.win.frame != area.rect { p.win.setFrame(area.rect, display: false) }
            if let v = bound, let r = pic, let src { draw(src, picture: r, quarter: v.ambientQuarter, screen: area.rect, into: p) }
        }
        // full screen: the bars around the picture glow inside the player itself (owner 2026-12-21), the other screens as before
        if let v = bound {
            // and in a window shaped freely (Lock Window Aspect Ratio off, issue 23) the bars inside it, continuing the glow outside
            let player = pw.styleMask.contains(.fullScreen) ? screen.frame : v.window.map { $0.convertToScreen(v.convert(v.bounds, to: nil)) } ?? .zero
            if let r = pic, let src, player.width - r.width > 2 || player.height - r.height > 2 {
                draw(src, picture: r, quarter: v.ambientQuarter, screen: player, layer: v.ambientBackdrop,
                     size: v.bounds, space: screen.colorSpace?.cgColorSpace)
            } else if v.ambientBackdrop.contents != nil { v.ambientBackdrop.contents = nil }
        }
        if Self.invisibleForTest { shown = true; pollIfNeeded(); return }
        let high = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        let full = pw.styleMask.contains(.fullScreen)
        for (p, area) in zip(panes, areas) {
            // in full screen the player has a Space of its own: the glow joins whatever Space the other screens show
            let cb: NSWindow.CollectionBehavior = full ? [.ignoresCycle, .fullScreenNone, .canJoinAllSpaces] : [.ignoresCycle, .fullScreenNone]
            if p.win.collectionBehavior != cb { p.win.collectionBehavior = cb }
            let lvl: NSWindow.Level = area.bar ? high : .normal
            let changed = p.win.level != lvl
            if changed { p.win.level = lvl }
            if lvl == high { if changed || !p.win.isVisible || order { p.win.orderFrontRegardless() } }
            else if order || changed || !p.win.isVisible { p.win.order(.below, relativeTo: pw.windowNumber) }
        }
        if panes.isEmpty, shown, Self.showing.contains(ObjectIdentifier(self)) { Self.showing.remove(ObjectIdentifier(self)); Self.applyBars() }   // bars only: the menu bar and Dock stay
        if !shown || added {
            shown = true
            if !panes.isEmpty { Self.showing.insert(ObjectIdentifier(self)); Self.applyBars() }
            for p in panes where p.win.alphaValue < 1 {
                let w = p.win
                NSAnimationContext.runAnimationGroup { $0.duration = Motion.d(0.25); w.animator().alphaValue = 1 }
            }
        }
        pollIfNeeded()
    }

    // MARK: AVPlayer files
    /// Pictures that AVPlayer draws never pass through FFWD, so a video output on the item gives them, read on a timer
    /// at the rate while playing (and for a moment after a seek or a step while paused).
    private func nudge() { nudgeUntil = CACurrentMediaTime() + 1.5; pollIfNeeded() }
    private func pollIfNeeded() {
        guard let v = bound, let av = v.backend as? AVPlayerPlayback, shown else { poll?.invalidate(); poll = nil; dropOutput(); return }
        guard v.isPlayingNow || CACurrentMediaTime() < nudgeUntil else { poll?.invalidate(); poll = nil; return }
        if let item = av.player.currentItem, output?.1 !== item {
            dropOutput()
            let o = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
            item.add(o); output = (o, item)
        }
        guard poll == nil else { return }
        let t = Timer(timeInterval: 1 / Double(AmbientRate.fps), repeats: true) { [weak self] _ in self?.pull() }
        t.tolerance = 0.2 / Double(AmbientRate.fps)
        RunLoop.main.add(t, forMode: .common); poll = t
    }
    private func pull() {
        guard let v = bound, let (o, _) = output, v.isPlayingNow || CACurrentMediaTime() < nudgeUntil, shown else { poll?.invalidate(); poll = nil; return }
        let t = o.itemTime(forHostTime: CACurrentMediaTime())
        if o.hasNewPixelBuffer(forItemTime: t), let px = o.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) { v.ambientTap.offer(px) }
    }
    private func dropOutput() { if let (o, item) = output { item.remove(o) }; output = nil }

    // MARK: drawing
    /// Every cell of a grid over the screen (one per 16 points) takes the colour of the picture's edge where the line from
    /// the picture's middle to the cell crosses it, read from the 32×18 copy softened first, so neighbouring rays blend;
    /// the grid is smoothed once more and scaled up by the layer, which leaves no visible cells.
    private func draw(_ f: (rgb: [Float], w: Int, h: Int), picture p: NSRect, quarter: Int, screen s: NSRect, into pane: Pane) {
        draw(f, picture: p, quarter: quarter, screen: s, layer: pane.glow, size: pane.win.contentView?.bounds ?? .zero, space: pane.win.screen?.colorSpace?.cgColorSpace)
    }
    private func draw(_ f: (rgb: [Float], w: Int, h: Int), picture p: NSRect, quarter: Int, screen s: NSRect, layer: CALayer, size: NSRect, space: CGColorSpace?) {
        guard p.width > 4, p.height > 4 else { return }
        let cell: CGFloat = 16
        let gw = max(2, Int((s.width / cell).rounded(.up))), gh = max(2, Int((s.height / cell).rounded(.up)))
        let cx = p.midX - s.minX, cy = p.midY - s.minY, hw = p.width / 2, hh = p.height / 2
        var out = [Float](repeating: 0, count: gw * gh * 3)
        for gy in 0..<gh {
            let y = (CGFloat(gy) + 0.5) * s.height / CGFloat(gh)             // from the bottom of the screen
            for gx in 0..<gw {
                let x = (CGFloat(gx) + 0.5) * s.width / CGFloat(gw)
                let dx = x - cx, dy = y - cy
                let t = min(abs(dx) > 0.001 ? hw / abs(dx) : .greatestFiniteMagnitude, abs(dy) > 0.001 ? hh / abs(dy) : .greatestFiniteMagnitude, 1)
                // the edge point, as a place on the picture seen: 0…1 from its left, 0…1 from its top
                let u = 0.5 + dx * t / (2 * hw), w = 0.5 - dy * t / (2 * hh)
                // the copy is the picture as decoded: undo the quarter turns
                let (su, sv): (CGFloat, CGFloat)
                switch quarter { case 1: (su, sv) = (w, 1 - u); case 2: (su, sv) = (1 - u, 1 - w); case 3: (su, sv) = (1 - w, u); default: (su, sv) = (u, w) }
                let c = Self.sample(f.rgb, f.w, f.h, Float(su), Float(sv))
                let i = ((gh - 1 - gy) * gw + gx) * 3                       // image rows top first
                out[i] = c.0; out[i + 1] = c.1; out[i + 2] = c.2
            }
        }
        out = Self.blur(out, gw, gh)
        var px = [UInt8](repeating: 255, count: gw * gh * 4)
        for i in 0..<(gw * gh) {
            px[i * 4] = UInt8(min(255, out[i * 3] * Self.strength)); px[i * 4 + 1] = UInt8(min(255, out[i * 3 + 1] * Self.strength)); px[i * 4 + 2] = UInt8(min(255, out[i * 3 + 2] * Self.strength))
        }
        let cs = space ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let dp = CGDataProvider(data: Data(px) as CFData),
              let img = CGImage(width: gw, height: gh, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: gw * 4, space: cs,
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: dp, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer.frame = size
        layer.contents = img
        CATransaction.commit()
    }
    /// RGB floats of the copy, each pixel averaged with its neighbours twice (a 3×3 box), so an edge is read as a band, not a line.
    private static func soften(_ f: AmbientTap.Frame) -> [Float] {
        var a = [Float](repeating: 0, count: f.w * f.h * 3)
        for i in 0..<(f.w * f.h) { a[i * 3] = Float(f.bytes[i * 4 + 2]); a[i * 3 + 1] = Float(f.bytes[i * 4 + 1]); a[i * 3 + 2] = Float(f.bytes[i * 4]) }
        return blur(blur(a, f.w, f.h), f.w, f.h)
    }
    private static func blur(_ a: [Float], _ w: Int, _ h: Int) -> [Float] {
        var o = a
        for y in 0..<h { for x in 0..<w {
            var r: Float = 0, g: Float = 0, b: Float = 0, n: Float = 0
            for yy in max(0, y - 1)...min(h - 1, y + 1) { for xx in max(0, x - 1)...min(w - 1, x + 1) {
                let i = (yy * w + xx) * 3; r += a[i]; g += a[i + 1]; b += a[i + 2]; n += 1
            } }
            let i = (y * w + x) * 3; o[i] = r / n; o[i + 1] = g / n; o[i + 2] = b / n
        } }
        return o
    }
    /// Bilinear, at a place 0…1 across and down, kept half a pixel inside.
    private static func sample(_ a: [Float], _ w: Int, _ h: Int, _ u: Float, _ v: Float) -> (Float, Float, Float) {
        let x = min(Float(w) - 1, max(0, u * Float(w) - 0.5)), y = min(Float(h) - 1, max(0, v * Float(h) - 0.5))
        let x0 = Int(x), y0 = Int(y), x1 = min(w - 1, x0 + 1), y1 = min(h - 1, y0 + 1), fx = x - Float(x0), fy = y - Float(y0)
        func at(_ x: Int, _ y: Int) -> (Float, Float, Float) { let i = (y * w + x) * 3; return (a[i], a[i + 1], a[i + 2]) }
        let p00 = at(x0, y0), p10 = at(x1, y0), p01 = at(x0, y1), p11 = at(x1, y1)
        func mix(_ a: Float, _ b: Float, _ c: Float, _ d: Float) -> Float { (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy }
        return (mix(p00.0, p10.0, p01.0, p11.0), mix(p00.1, p10.1, p01.1, p11.1), mix(p00.2, p10.2, p01.2, p11.2))
    }

    var windowForTest: NSWindow { panes[0].win }
    var imageForTest: CGImage? { imageForTest(0) }
    func imageForTest(_ i: Int) -> CGImage? { panes.indices.contains(i) ? (panes[i].glow.contents as AnyObject?).map { $0 as! CGImage } : nil }
    func windowForTest(_ i: Int) -> NSWindow? { panes.indices.contains(i) ? panes[i].win : nil }
    var paneCountForTest: Int { panes.count }
}

/// The glow's window: never key, and a click on it brings the player forward (it covers the screen, so a click there
/// would otherwise reach a window hidden behind the black).
final class AmbientWindow: NSWindow {
    var onClick: (() -> Void)?
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func mouseDown(with event: NSEvent) { onClick?() }
}

extension NSScreen {
    /// The display's number, the same for as long as it is connected.
    var displayID: CGDirectDisplayID? { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) } }
}

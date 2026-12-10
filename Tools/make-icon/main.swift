import AppKit
_ = NSApplication.shared
// Renders Player/AppIcon.icns: FFWD's dark squircle with a fast-forward mark (two triangles) in an orange-to-pink gradient.
// Usage: make-icon <iconset dir>, then iconutil -c icns <dir>.iconset -o Player/AppIcon.icns
let asp: CGFloat = 0.62, stepF: CGFloat = 0.92, streaks = false, glow = false, round = false, g = 2
let grads: [[NSColor]] = [[NSColor(red: 0.45, green: 0.35, blue: 1, alpha: 1), NSColor(red: 1, green: 0.30, blue: 0.60, alpha: 1)],
                          [NSColor(red: 0.25, green: 0.80, blue: 1, alpha: 1), NSColor(red: 0.55, green: 0.35, blue: 1, alpha: 1)],
                          [NSColor(red: 1, green: 0.60, blue: 0.20, alpha: 1), NSColor(red: 1, green: 0.25, blue: 0.50, alpha: 1)]]
func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let img = NSImage(size: NSSize(width: s, height: s), flipped: false) { _ in
        let inset = s * 0.1, r = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
        let shape = NSBezierPath(roundedRect: r, xRadius: r.width * 0.225, yRadius: r.width * 0.225)
        NSGraphicsContext.current?.saveGraphicsState()
        let sh = NSShadow(); sh.shadowColor = NSColor(white: 0, alpha: 0.35); sh.shadowBlurRadius = s * 0.025; sh.shadowOffset = NSSize(width: 0, height: -s * 0.012); sh.set()
        NSColor.black.setFill(); shape.fill()
        NSGraphicsContext.current?.restoreGraphicsState()
        NSGradient(colors: [NSColor(red: 0.20, green: 0.17, blue: 0.30, alpha: 1), NSColor(red: 0.07, green: 0.06, blue: 0.11, alpha: 1)])!.draw(in: shape, angle: -90)
        NSGradient(colors: [NSColor(white: 1, alpha: 0.10), NSColor(white: 1, alpha: 0)])!.draw(in: NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: r.width * 0.22, yRadius: r.width * 0.22), angle: -90)
        let h = r.width * 0.40, w = h * asp, step = w * stepF, cy = r.midY
        let sl = streaks ? r.width * 0.16 : 0
        let total = step + w + sl, x0 = r.midX - total / 2 + sl + r.width * 0.029  // optical centre: a fast-forward mark carries its weight on the left
        let mark = NSBezierPath()
        for k in 0..<2 {
            let x = x0 + CGFloat(k) * step
            let t = NSBezierPath(); t.move(to: NSPoint(x: x, y: cy + h / 2)); t.line(to: NSPoint(x: x + w, y: cy)); t.line(to: NSPoint(x: x, y: cy - h / 2)); t.close()
            if round { t.lineJoinStyle = .round; t.lineWidth = h * 0.09; let c = t.copy() as! NSBezierPath; mark.append(c) } else { mark.append(t) }
        }
        let bars = NSBezierPath()
        if streaks { for (i, len) in [0.09, 0.14, 0.09].enumerated() {
            let y = cy + CGFloat(i - 1) * h * 0.24, x1 = x0 - h * 0.10, xs = x1 - r.width * CGFloat(len), bh = h * 0.075
            bars.append(round ? NSBezierPath(roundedRect: NSRect(x: xs, y: y - bh / 2, width: x1 - xs, height: bh), xRadius: bh / 2, yRadius: bh / 2) : NSBezierPath(rect: NSRect(x: xs, y: y - bh / 2, width: x1 - xs, height: bh)))
        } }
        let cg = NSGraphicsContext.current!.cgContext
        if glow { cg.saveGState(); cg.setShadow(offset: .zero, blur: s * 0.06, color: grads[g][1].withAlphaComponent(0.65).cgColor); grads[g][0].setFill(); mark.fill(); cg.restoreGState() }
        cg.beginTransparencyLayer(auxiliaryInfo: nil)
        NSColor.white.setFill(); mark.fill(); if round { NSColor.white.setStroke(); for p in [mark] { p.lineJoinStyle = .round; p.lineWidth = h * 0.09; p.stroke() } }
        NSColor(white: 1, alpha: 0.7).setFill(); bars.fill()
        cg.setBlendMode(.sourceIn); NSGradient(colors: grads[g])!.draw(in: NSRect(x: r.minX + r.width * 0.15, y: r.minY, width: r.width * 0.7, height: r.height), angle: -25)
        cg.endTransparencyLayer()
        return true
    }
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    img.draw(in: NSRect(x: 0, y: 0, width: s, height: s)); NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
let dir = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
for (n, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! render(px).write(to: URL(fileURLWithPath: "\(dir)/icon_\(n).png"))
}

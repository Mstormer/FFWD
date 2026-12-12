import AppKit
import AVFoundation
import ScreenCaptureKit
import ImageIO
import UniformTypeIdentifiers
// HDR check: opens each clip parked and muted, captures the window (sRGB) mid-play, saves a PNG, and reports the backend,
// mean brightness / saturation and the 9 top colour bars (smptehdbars row, sampled at the bar centres in the picture's own box).
//   Bench/hdrtest/hdrtest out-dir clip…
// HDRTEST_MODE=vivid picks Vivid HDR (never written to defaults); HDRTEST_TARGET=sdr or edr:<nits> pins what Vivid maps to.
// With Vivid each line also gives the bars read straight from the mapped picture: nits for PQ out, 8-bit codes for SDR out.
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
HDRMode.forTest = true
HDRMode.current = ProcessInfo.processInfo.environment["HDRTEST_MODE"] == "vivid" ? .vivid : .standard
if let t = ProcessInfo.processInfo.environment["HDRTEST_TARGET"] {
    VividRenderer.pinned = t == "sdr" ? .init(edr: false, peak: 203) : .init(edr: true, peak: Double(t.split(separator: ":").last ?? "1000") ?? 1000)
}
let lastOut = Locked<CVPixelBuffer?>(nil)
let lastSrc = Locked<CVPixelBuffer?>(nil)
VividRenderer.probe = { src, out in lastOut.value = out; lastSrc.value = src }
/// The 9 bars of a mapped picture (x420, BT.2020 PQ or BT.709 BT.1886): PQ gives nits per channel, SDR 8-bit codes.
func bufferBars(_ px: CVPixelBuffer) -> String {
    CVPixelBufferLockBaseAddress(px, .readOnly); defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
    let w = CVPixelBufferGetWidth(px), h = CVPixelBufferGetHeight(px)
    let pq = (CVBufferCopyAttachment(px, kCVImageBufferTransferFunctionKey, nil) as? String) == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
    let (kr, kb) = pq ? (0.2627, 0.0593) : (0.2126, 0.0722)
    let y0 = CVPixelBufferGetBaseAddressOfPlane(px, 0)!.assumingMemoryBound(to: UInt16.self), ys = CVPixelBufferGetBytesPerRowOfPlane(px, 0) / 2
    let c0 = CVPixelBufferGetBaseAddressOfPlane(px, 1)!.assumingMemoryBound(to: UInt16.self), cs = CVPixelBufferGetBytesPerRowOfPlane(px, 1) / 2
    func nits(_ e: Double) -> Double { let p = pow(max(e, 0), 1 / 78.84375); return 10000 * pow(max(p - 0.8359375, 0) / (18.8515625 - 18.6875 * p), 1 / 0.1593017578125) }
    return barX.map { fx -> String in
        let x = Int(fx * Double(w)), y = Int(0.08 * Double(h))
        let Y = (Double(y0[y * ys + x] >> 6) - 64) / 876
        let cb = (Double(c0[(y / 2) * cs + (x / 2) * 2] >> 6) - 512) / 896, cr = (Double(c0[(y / 2) * cs + (x / 2) * 2 + 1] >> 6) - 512) / 896
        let r = Y + 2 * (1 - kr) * cr, b = Y + 2 * (1 - kb) * cb, g = (Y - kr * r - kb * b) / (1 - kr - kb)
        return pq ? [r, g, b].map { String(format: "%.0f", nits($0)) }.joined(separator: "/")
                  : [r, g, b].map { String(Int((min(max($0, 0), 1) * 255).rounded())) }.joined(separator: ",")
    }.joined(separator: " ")
}
let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "hdr test")
let outDir = CommandLine.arguments[1]
let barX: [Double] = [120, 342, 547, 753, 960, 1166, 1372, 1577, 1800].map { $0 / 1920 }
func grab(_ w: NSWindow) -> (img: CGImage, px: [UInt8], W: Int, H: Int)? {
    let cfg = SCStreamConfiguration(); cfg.width = 1280; cfg.height = 720
    cfg.colorSpaceName = CGColorSpace.sRGB; cfg.showsCursor = false
    guard let img = capture(w, cfg) else { return nil }
    let W = img.width, H = img.height
    var px = [UInt8](repeating: 0, count: W * H * 4)
    let ctx = CGContext(data: &px, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
    return (img, px, W, H)
}
func save(_ img: CGImage, _ path: String) {
    guard let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
}
for path in CommandLine.arguments.dropFirst(2) {
    let url = URL(fileURLWithPath: path)
    let name = url.lastPathComponent
    let wc = PlayerWindowController(url: url)
    let w = wc.window!
    let observers = adopt(w)
    defer { observers.forEach { NotificationCenter.default.removeObserver($0) } }
    var waited = 0.0
    while wc.view.backend == nil && !wc.view.openFailed && waited < 15 { spin(0.1); waited += 0.1 }
    guard let b = wc.view.backend else { print("\(name)\tNO PLAYER\topenFailed=\(wc.view.openFailed)"); w.orderOut(nil); wc.view.teardown(); spin(0.3); continue }
    let kind = String(describing: type(of: b))
    spin(2.0)
    let t0 = b.currentSeconds
    spin(0.5)
    let moved = b.currentSeconds - t0
    guard let g = grab(w) else { print("\(name)\t\(kind)\tcapture failed"); w.orderOut(nil); wc.view.teardown(); spin(0.3); continue }
    save(g.img, outDir + "/" + name.replacingOccurrences(of: ".", with: "-") + ".png")
    let W = g.W, H = g.H
    func p(_ x: Int, _ y: Int) -> (Int, Int, Int) { let i = (min(max(y, 0), H - 1) * W + min(max(x, 0), W - 1)) * 4; return (Int(g.px[i]), Int(g.px[i + 1]), Int(g.px[i + 2])) }
    // picture box: pixels brighter than 30 (luma)
    var x0 = W, x1 = 0, y0 = H, y1 = 0
    for y in 0..<H { for x in 0..<W { let c = p(x, y); if (c.0 * 3 + c.1 * 6 + c.2) / 10 > 30 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } } }
    let bw = max(1, x1 - x0 + 1), bh = max(1, y1 - y0 + 1)
    // whole-picture mean luma and saturation
    var sumL = 0.0, sumS = 0.0, n = 0.0
    for y in stride(from: y0, to: y1, by: 3) { for x in stride(from: x0, to: x1, by: 3) {
        let c = p(x, y); let mx = Double(max(c.0, c.1, c.2)), mn = Double(min(c.0, c.1, c.2))
        sumL += (0.2126 * Double(c.0) + 0.7152 * Double(c.1) + 0.0722 * Double(c.2)); sumS += mx > 0 ? (mx - mn) / mx : 0; n += 1 } }
    let by = y0 + Int(Double(bh) * 0.08)
    let bars = barX.map { p(x0 + Int($0 * Double(bw)), by) }
    print("\(name)\t\(kind)\tmoved \(String(format: "%.2f", moved))s\twin \(W)x\(H) box \(bw)x\(bh)@\(x0),\(y0)\tmeanL \(String(format: "%.1f", sumL / n))\tmeanSat \(String(format: "%.3f", sumS / n))\tbars " + bars.map { "\($0.0),\($0.1),\($0.2)" }.joined(separator: " ")
          + (lastOut.value.map { "\tmapped " + bufferBars($0) } ?? "")
          + (lastSrc.value.map { CVPixelBufferGetPixelFormatType($0) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ? "\tsource " + bufferBars($0) : "" } ?? ""))
    lastOut.value = nil; lastSrc.value = nil
    w.orderOut(nil); wc.view.teardown(); spin(0.3)
}
print("ticks window overlapped:", cameOnScreen)
exit(0)

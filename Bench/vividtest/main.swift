import AppKit
import ScreenCaptureKit
// Vivid HDR switched live: per clip, plays parked and muted, reads the grey bar (smptehdbars top row, first bar) from a capture
// in Default, switches to Vivid while playing, again after the paused idle trim (scrub layer), and back, checking the bar moves
// each time and the clock keeps going; then the Vivid screenshot path (FFStill) and that an SDR clip is untouched.
//   Bench/vividtest/vividtest hdr-clip… [--sdr sdr-clip]   (HDRTEST-style bars: expects the window on an SDR screen or pinned SDR)
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
HDRMode.forTest = true
HDRMode.current = .standard
VividRenderer.pinned = .init(edr: false, peak: 203)
let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "vivid test")
var failures = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { failures += 1 } }
func grey(_ w: NSWindow) -> Int {
    let cfg = SCStreamConfiguration(); cfg.width = 640; cfg.height = 360; cfg.colorSpaceName = CGColorSpace.sRGB; cfg.showsCursor = false
    guard let img = capture(w, cfg) else { return -1 }
    var px = [UInt8](repeating: 0, count: img.width * img.height * 4)
    let ctx = CGContext(data: &px, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
    let x = Int(Double(img.width) * 120 / 1920), y = Int(Double(img.height) * 0.08)
    return Int(px[(y * img.width + x) * 4 + 1])
}
func cgGrey(_ img: CGImage) -> Int {
    var px = [UInt8](repeating: 0, count: img.width * img.height * 4)
    let ctx = CGContext(data: &px, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
    return Int(px[(Int(Double(img.height) * 0.08) * img.width + img.width * 120 / 1920) * 4 + 1])
}
/// Switches the mode and looks about ten times over the next 0.8 s: the lowest grey bar seen (a black flash reads near 0).
func switchLowest(_ wc: PlayerWindowController) -> Int {
    wc.view.toggleHDRMode()
    var low = 255; let end = Date().addingTimeInterval(0.8)
    while Date() < end { let g = grey(wc.window!); if g >= 0 { low = min(low, g) }; spin(0.02) }
    return low
}
var args = Array(CommandLine.arguments.dropFirst())
var sdr: String?
if let i = args.firstIndex(of: "--sdr"), i + 1 < args.count { sdr = args[i + 1]; args.removeSubrange(i...(i + 1)) }
for path in args + (sdr.map { [$0] } ?? []) {
    let isSDR = path == sdr
    let url = URL(fileURLWithPath: path), name = url.lastPathComponent
    HDRMode.current = .standard
    let wc = PlayerWindowController(url: url)
    let w = wc.window!
    let obs = adopt(w)
    var waited = 0.0
    while wc.view.backend == nil && !wc.view.openFailed && waited < 15 { spin(0.1); waited += 0.1 }
    guard let b = wc.view.backend else { check(false, "\(name) opens"); continue }
    let kind = String(describing: type(of: b))
    spin(1.5)
    let g0 = grey(w)
    let low1 = switchLowest(wc)
    check(low1 >= min(g0, grey(w)) - 6, "\(name): no dark flash switching while playing (lowest \(low1), before \(g0))")
    spin(0.2)
    let t0 = b.currentSeconds; spin(0.5)
    let g1 = grey(w), moved = b.currentSeconds - t0
    if isSDR { check(g1 < g0 - 3, "\(name) \(kind): Vivid shows SDR with the 2.4 curve, darker mid-tones (\(g0) → \(g1))") }
    else { check(g1 > g0 + 8, "\(name) \(kind): Vivid while playing lifts the grey bar (\(g0) → \(g1))") }
    check(b.isPlaying && moved > 0.3, "\(name): still playing after the switch (clock +\(String(format: "%.2f", moved)) s)")
    wc.view.togglePlay()
    spin(4.5)                                  // past the 3 s idle trim: the scrub layer holds the picture
    let g2 = grey(w)
    let low2 = switchLowest(wc)
    check(low2 >= min(g2, g0) - 6, "\(name): no dark flash switching while paused (lowest \(low2), before \(g2))")
    spin(0.2)
    let g3 = grey(w)
    if isSDR { check(abs(g3 - g0) <= 1, "\(name): paused, SDR back to Default (\(g2) → \(g3), Default was \(g0))") }
    else { check(abs(g2 - g1) <= 3 && abs(g3 - g0) <= 3, "\(name): paused, back to Default (\(g2) → \(g3), Default was \(g0))") }
    check(!b.isPlaying, "\(name): still paused after the switch")
    HDRMode.current = .vivid
    spin(1.0)
    let g4 = grey(w)
    if !isSDR { check(abs(g4 - g1) <= 3, "\(name): paused, Vivid again (\(g4), playing Vivid was \(g1))") }
    let t = b.currentSeconds
    let still = FFStill.frame(url: url, at: t, vividOnly: true)
    if isSDR { check(still == nil, "\(name): screenshot of SDR takes the usual path") }
    else { check(still.map { abs(cgGrey($0) - g1) <= 4 } == true, "\(name): Vivid screenshot matches the screen (\(still.map(cgGrey) ?? -1) vs \(g1))") }
    obs.forEach { NotificationCenter.default.removeObserver($0) }
    w.orderOut(nil); wc.view.teardown(); spin(0.3)
}
print("ticks window overlapped:", cameOnScreen)
print(failures == 0 ? "all passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)

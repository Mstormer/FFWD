import AppKit
import ScreenCaptureKit
// Issue 21 check: plays a clip parked and muted, drags the seek bar a few times, and saves a capture every 0.2 s named by the
// clock, so each can be compared with FFmpeg's frame at that time (artifacts = a picture far from every nearby true frame).
//   Bench/build-harness.sh artifacttest && Bench/artifacttest/artifacttest clip out-dir
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "artifact test")
let a = CommandLine.arguments, out = URL(fileURLWithPath: a[2])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let wc = PlayerWindowController(url: URL(fileURLWithPath: a[1])); let w = wc.window!
let obs = adopt(w); _ = obs
var waited = 0.0
while wc.view.backend == nil && waited < 20 { spin(0.1); waited += 0.1 }
guard let b0 = wc.view.backend else { print("no backend"); exit(1) }
print("backend", type(of: b0))
let scrubber = (Mirror(reflecting: wc.view).children.first { $0.label == "controls" }?.value as? ControlBar)?.scrubber
var n = 0
func shoot(_ tag: String) {
    let cfg = SCStreamConfiguration(); cfg.width = Int(w.frame.width * 2); cfg.height = Int(w.frame.height * 2)
    let t = (wc.view.backend ?? b0).currentSeconds
    guard let img = capture(w, cfg) else { return }
    let rep = NSBitmapImageRep(cgImage: img)
    try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(String(format: "%03d-%@-%.3f.png", n, tag, t)))
    n += 1
}
spin(1)
for _ in 0..<15 { shoot("play"); spin(0.2) }
for f in [0.3, 0.62, 0.15, 0.8] {
    scrubber?.onHover?(f); spin(0.2); scrubber?.onBegin?()
    for k in 0..<20 { scrubber?.onMove?(f + Double(k) * 0.004); spin(1.0 / 30) }
    shoot("drag"); scrubber?.onEnd?(); scrubber?.onHover?(nil)
    for _ in 0..<12 { shoot("after"); spin(0.2) }
}
w.orderOut(nil); wc.view.teardown(); spin(0.3)
print("shots", n)

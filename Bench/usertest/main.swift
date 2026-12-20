import AppKit
import ScreenCaptureKit
// A user's requests (2026-12-20): two fingers on a zoomed picture seek unless "Two fingers move a zoomed picture" is on;
// the HUD badge in each place; the picture panel slides in, its sliders make a preset and change it, and it closes.
//   Bench/build-harness.sh usertest && Bench/usertest/usertest clip out-dir
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "playback test")
let args = CommandLine.arguments
let clip = URL(fileURLWithPath: args[1]), out = URL(fileURLWithPath: args.count > 2 ? args[2] : NSTemporaryDirectory())
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
var failures = 0
func check(_ ok: Bool, _ what: String) { if !ok { failures += 1 }; print("\(ok ? "OK  " : "FAIL") \(what)") }
HDRMode.forTest = true; Picture.setForTest([])
let wc = PlayerWindowController(url: clip)
let obs = adopt(wc.window!)
var waited = 0.0
while wc.view.backend == nil && waited < 8 { spin(0.1); waited += 0.1 }
let v = wc.view
v.togglePlay(); spin(0.3)
func shot(_ name: String) { if let i = capture(wc.window!, { let c = SCStreamConfiguration(); c.width = Int(wc.window!.frame.width * 2); c.height = Int(wc.window!.frame.height * 2); return c }()) { try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(name)) } }

// 1. a wheel notch on a zoomed picture
func wheel() -> NSEvent { NSEvent(cgEvent: CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 0, wheel2: -1, wheel3: 0)!)! }
v.setPictureZoom(2, pan: .zero)
ZoomPan.twoFingers = false
let t0 = (v.backend?.currentSeconds ?? -1); v.scrollWheel(with: wheel()); spin(1.5)
let t1 = (v.backend?.currentSeconds ?? -1)
check(abs(t1 - t0) > 2, "setting off: a sideways notch on a zoomed picture seeks (\(t0) → \(t1))")
ZoomPan.twoFingers = true
v.scrollWheel(with: wheel()); spin(1.5)
let t2 = (v.backend?.currentSeconds ?? -1)
check(abs(t2 - t1) < 1.5 && v.pictureZoom > 1.9, "setting on: the notch doesn't seek (\(t1) → \(t2)), zoom kept")
ZoomPan.twoFingers = false; v.setPictureZoom(1, pan: .zero)

// 2. the HUD in each place
let b = v.bounds
for p in HUDPlace.allCases {
    HUDPlace.choice = p; NotificationCenter.default.post(name: HUDPlace.changed, object: nil); spin(0.15)
    v.flashMessage("Volume 50%"); let f = v.hudFrameForTest
    let ok: Bool
    switch p {
    case .top: ok = abs(f.midX - b.midX) < 1 && f.maxY == b.maxY - 12
    case .topLeft: ok = f.minX == 12 && f.maxY == b.maxY - 12
    case .topRight: ok = abs(f.maxX - (b.maxX - 12)) < 1 && f.maxY == b.maxY - 12
    case .center: ok = abs(f.midX - b.midX) < 1 && abs(f.midY - b.midY) < 60
    case .bottomLeft: ok = f.minX == 16 && f.minY == 76
    case .bottomRight: ok = abs(f.maxX - (b.maxX - 16)) < 1 && f.minY == 76
    }
    check(ok, "badge \(p.title): \(f) in \(b.size)")
    if p == .topRight { shot("hud-topright.png") }
}
HUDPlace.choice = .top

// 3. the picture panel
v.togglePictureControls(); spin(0.5)
let pc = v.pictureControlsForTest
check(pc != nil && abs(pc!.frame.maxX - (b.maxX - 12)) < 1, "panel slid in at the right edge: \(pc.map { "\($0.frame)" } ?? "none")")
shot("panel.png")
if let s = pc?.slidersForTest.first { s.doubleValue = 30; _ = s.target?.perform(s.action, with: s) }
spin(0.2)
check(Picture.active?.brightness == 30, "brightness slider made a preset at +30 (\(Picture.active.map { "\($0.name) \($0.brightness)" } ?? "none"))")
v.togglePictureControls(); spin(0.5)
check(v.pictureControlsForTest == nil && pc?.superview == nil, "panel closed and gone")
v.togglePictureControls(); spin(0.4)
check(v.pictureControlsForTest?.slidersForTest.first?.doubleValue == 30, "reopened, shows the preset's +30")
v.togglePictureControls(); spin(0.4)
print(failures == 0 ? "ALL OK" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)

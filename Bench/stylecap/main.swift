import AppKit
import ScreenCaptureKit
// Pictures of the player's two control styles (PlayerStyle) and the Add-ons and Appearance settings pages, from parked windows.
//   Bench/build-harness.sh stylecap && defaults delete stylecap; Bench/stylecap/stylecap out-dir clip
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true; PlayerView.noSystemUI = true
OpenPrefs.autoplay = false; OpenPrefs.resume = false
let out = CommandLine.arguments[1], url = URL(fileURLWithPath: CommandLine.arguments[2])
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
func save(_ w: NSWindow, _ name: String) {
    let cfg = SCStreamConfiguration(); cfg.width = Int(w.frame.width * 2); cfg.height = Int(w.frame.height * 2)
    guard let img = capture(w, cfg) else { print("FAIL no capture \(name)"); return }
    let rep = NSBitmapImageRep(cgImage: img)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(out)/\(name).png")); print("saved \(name)")
}
let wc = PlayerWindowController(url: url)
let w = wc.window!; w.appearance = NSAppearance(named: .darkAqua)
_ = adopt(w)
var waited = 0.0
while wc.view.backend == nil && waited < 20 { spin(0.1); waited += 0.1 }
w.setContentSize(NSSize(width: 900, height: 506)); spin(1.5)
wc.view.run(.pinControlBar); spin(0.6)
for s in [PlayerStyle.standard, .ffwd] { PlayerStyle.current = s; spin(0.3); save(w, "player-\(s)") }
PlayerStyle.current = .standard
let sw = SettingsWindowController.shared
sw.window!.appearance = NSAppearance(named: .darkAqua)
_ = adopt(sw.window!)
sw.showWindow(nil); spin(0.5)
for (t, n) in [(3, "settings-addons"), (4, "settings-appearance")] { sw.select(tab: t); spin(1.0); save(sw.window!, n) }
exit(0)

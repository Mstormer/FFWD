import AppKit
import ScreenCaptureKit
// The player window opens at the width the last one was sized to (owner, 2026-12-11), its height in the video's shape.
// Never shows a window where the mouse is: frames are read before `adopt` parks it.
//   Bench/build-harness.sh sizetest && Bench/sizetest/sizetest clip.mp4   (writes its own defaults domain)
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
var failures = 0
func check(_ ok: Bool, _ what: String) { if !ok { failures += 1 }; print((ok ? "ok    " : "FAIL  ") + what) }
let url = URL(fileURLWithPath: CommandLine.arguments[1])

PlayerSize.width = nil
let first = PlayerWindowController(url: url)
let def = first.window!.frame.width
check(def > 0 && def <= 1280, "no width saved: the usual \(Int(def)) pt")
first.window!.setFrame(NSRect(x: 0, y: 0, width: 760, height: 428), display: false)
first.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification))
check(PlayerSize.width == 760, "a resize is remembered: \(PlayerSize.width.map { Int($0) } ?? 0) pt")
first.view.teardown(); first.close()

let second = PlayerWindowController(url: url)
check(second.window!.frame.width == 760, "the next window opens 760 pt wide: \(Int(second.window!.frame.width))")
let obs = adopt(second.window!)
var waited = 0.0
while second.view.backend == nil && waited < 20 { spin(0.1); waited += 0.1 }
spin(0.5)
obs.forEach { NotificationCenter.default.removeObserver($0) }
second.view.teardown(); second.close()

PlayerSize.width = 5000
let third = PlayerWindowController(url: url)
check(third.window!.frame.width <= (NSScreen.main?.visibleFrame.width ?? 5000), "a width wider than the screen is cut to it: \(Int(third.window!.frame.width))")
third.view.teardown(); third.close()
PlayerSize.width = nil
PlayerSize.width = 300
let video = PlayerWindowController(url: url)
check(video.window!.frame.width == 300 && video.window!.minSize.width < 300, "with a video it may be small: opens \(Int(video.window!.frame.width)), min \(Int(video.window!.minSize.width))")
video.view.teardown(); video.close()
let blank = PlayerWindowController(urls: [])
check(blank.window!.minSize == PlayerSize.blankMinimum && blank.window!.frame.width >= PlayerSize.blankMinimum.width, "the blank window stops at \(PlayerSize.blankMinimum): \(Int(blank.window!.frame.width)) wide")
// shrink the blank window step by step: the prompt never reaches the control bar or the title bar, and the box goes before the checkbox
var shrinkOK = true
for wdt in stride(from: 800.0, through: 380.0, by: -60) {
    blank.window!.setContentSize(NSSize(width: wdt, height: max(230, wdt * 9 / 16))); blank.window!.contentView!.layoutSubtreeIfNeeded()
    guard let p = blank.window!.contentView!.subviews.compactMap({ $0 as? OpenPrompt }).first else { shrinkOK = false; break }
    let b = blank.window!.contentView!.bounds
    if p.frame.minY < 50 || p.frame.maxY > b.maxY - 28 || p.frame.minX < 0 || p.frame.maxX > b.maxX { shrinkOK = false; print("      at \(Int(wdt)): prompt \(p.frame) in \(b)") }
}
check(shrinkOK, "the drop box shrinks and stays clear of the controls and title bar from 800 to 380 pt")
let blankP = blank.window!.contentView!.subviews.compactMap { $0 as? OpenPrompt }.first!
blank.window!.setContentSize(NSSize(width: 380, height: 230)); blank.window!.contentView!.layoutSubtreeIfNeeded()
check(blankP.box.isHidden || blankP.box.frame.height >= 64, "at the smallest the box is hidden or still usable (\(blankP.box.isHidden ? "hidden" : "\(Int(blankP.box.frame.height)) pt"))")
if CommandLine.arguments.count > 2 {                    // pictures of the blank window at three widths
    let obs = adopt(blank.window!)
    for wdt in [800.0, 520.0, 380.0] {
        blank.window!.setContentSize(NSSize(width: wdt, height: max(230, wdt * 9 / 16))); spin(0.3)
        let cfg = SCStreamConfiguration(); cfg.width = Int(wdt * 2); cfg.height = Int(max(230, wdt * 9 / 16) * 2)
        if let img = capture(blank.window!, cfg) {
            let rep = NSBitmapImageRep(cgImage: img)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[2] + "/blank-\(Int(wdt)).png"))
        }
    }
    obs.forEach { NotificationCenter.default.removeObserver($0) }
}
blank.view.teardown(); blank.close()
PlayerSize.width = nil
print(failures == 0 ? "ALL OK" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)

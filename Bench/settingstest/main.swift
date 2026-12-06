import AppKit
import ScreenCaptureKit
_ = NSApplication.shared
func ev(_ c: String, _ f: NSEvent.ModifierFlags = []) -> NSEvent {
    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: f, timestamp: 0, windowNumber: 0, context: nil,
                     characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: 0)!
}
for (c, f) in [("v", []), ("a", []), ("s", []), ("z", []), ("x", []), ("d", []), ("r", []), ("R", NSEvent.ModifierFlags.shift), ("q", [])] as [(String, NSEvent.ModifierFlags)] {
    let m = Shortcuts.shared.match(ev(c, f))
    print(c, f.contains(.shift) ? "+shift" : "", "->", m.map { "\($0.action.title) \($0.value)" } ?? "none")
}
NSApp.setActivationPolicy(.prohibited)   // never becomes the active app, never takes focus
let wc = SettingsWindowController.shared
let w = wc.window!
w.appearance = NSAppearance(named: CommandLine.arguments.count > 2 ? .darkAqua : .aqua)
w.setFrameOrigin(NSPoint(x: -20000, y: -20000))
wc.showWindow(nil)                          // the real path: showWindow asks the system for each type's status, off the main thread
var waited = 0.0
while wc.generalButtonTitles.contains("Button"), waited < 10 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)); waited += 0.05 }
let titles = Set(wc.generalButtonTitles)
print(titles.contains("Button") ? "FAIL  the per-type buttons never got their titles" : "ok    the per-type buttons were titled after \(String(format: "%.2f", waited)) s: \(titles.sorted())")
let gp = wc.generalPaneForTest
gp.pressForTest(checkAll: false)
print(!gp.checkStatesForTest.contains(true) && gp.topEnabledForTest == [false, false, true, false] ? "ok    Uncheck All clears every row and greys the two action buttons" : "FAIL  Uncheck All: \(gp.checkStatesForTest) \(gp.topEnabledForTest)")
print((UserDefaults.standard.stringArray(forKey: "defaultAppsUnchecked") ?? []).count == gp.checkStatesForTest.count ? "ok    and the choice is kept" : "FAIL  unchecked rows not kept")
gp.pressForTest(checkAll: true)
print(!gp.checkStatesForTest.contains(false) && gp.topEnabledForTest == [true, true, false, true] ? "ok    Check All checks every row" : "FAIL  Check All: \(gp.checkStatesForTest) \(gp.topEnabledForTest)")
UserDefaults.standard.removeObject(forKey: "defaultAppsUnchecked")
RunLoop.main.run(until: Date().addingTimeInterval(0.6))
let done = DispatchSemaphore(value: 0)
Task.detached {
    let c = try! await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    guard let sw = c.windows.first(where: { $0.windowID == CGWindowID(w.windowNumber) }) else { print("window not found"); exit(1) }
    let cfg = SCStreamConfiguration(); cfg.width = Int(sw.frame.width) * 2; cfg.height = Int(sw.frame.height) * 2
    let img = try! await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: sw), configuration: cfg)
    try! NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
    print("rendered", img.width, img.height)
    done.signal()
}
while done.wait(timeout: .now()) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
w.orderOut(nil)

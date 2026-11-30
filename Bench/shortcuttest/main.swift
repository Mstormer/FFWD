import AppKit
import ScreenCaptureKit
// Checks the shortcut table end to end without a screen or focus: defaults have no clashing keys, the menu is built
// from the table, a rebound key works and its old key is dead, "?" (made with the real keyboard layout) opens Help,
// a saved table from before 0.2.10 keeps its rows and gains the new defaults once, and Help draws in light and dark.
//   swiftc -O -swift-version 5 -target arm64-apple-macos14 -o Bench/shortcuttest/shortcuttest $(print -l Player/*.swift | grep -v /main.swift) \
//     Bench/Park.swift Bench/shortcuttest/main.swift -I Player/CFFmpeg -Xcc -IVendor/ffmpeg/include -L Vendor/ffmpeg/lib \
//     -Xlinker -rpath -Xlinker $PWD/Vendor/ffmpeg/lib
//   Bench/shortcuttest/shortcuttest video.mp4 [out-dir]      (use a throwaway defaults domain: it writes the shortcut table)
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
var failed = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok   " : "FAIL ", what); if !ok { failed += 1 } }

/// A key event made by the system's own keyboard layout, not typed in by hand (so Shift+/ is what a keyboard sends).
func realKey(_ code: CGKeyCode, shift: Bool = false, option: Bool = false, command: Bool = false) -> NSEvent {
    let c = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
    var f: CGEventFlags = []
    if shift { f.insert(.maskShift) }; if option { f.insert(.maskAlternate) }; if command { f.insert(.maskCommand) }
    c.flags = f
    return NSEvent(cgEvent: c)!
}

let ud = UserDefaults.standard
let first = Shortcuts.shared.items
print("rows:", first.count, "version:", ud.integer(forKey: "shortcutsVersion"))

// 1. defaults: no two rows share a key, every row has the right shape
var seen = Set<String>()
var clashes: [String] = []
for r in Shortcuts.defaults where !r.key.isEmpty { if !seen.insert("\(r.modifiers)|\(r.key)").inserted { clashes.append(r.label) } }
check(clashes.isEmpty, "default keys are unique \(clashes)")
check(Shortcuts.defaults.contains { $0.action == .toggleSubtitles && $0.key == "c" }, "C is a default for subtitles")
check(Shortcuts.defaults.contains { $0.action == .showHelp && $0.key == "?" && $0.modifiers == 0 }, "? is a default for Help")

// 2. migration (run with a saved old table in this process's defaults domain)
if let marker = ud.object(forKey: "old-table-marker") as? Int, marker == 1 {
    check(ud.integer(forKey: "shortcutsVersion") == 2, "saved table was migrated")
    check(first.prefix(7).map(\.action) == [.toggleController, .slower, .faster, .rewind, .advance, .resetSpeed, .preferredSpeed], "old rows kept first, in order")
    check(first.filter { $0.action == .rewind && $0.value == 10 }.count == 1, "no duplicate of an existing command")
    check(first.contains { $0.action == .advance && $0.value == 5 }, "new default rows were added")
    check(first.first { $0.action == .slower }?.value == 0.3, "the user's own value survived")
}

// 3. menu built from the table
let app = AppDelegate()
NSApp.delegate = app
NSApp.mainMenu = MainMenu.build(app)
func menuItems(_ title: String) -> [NSMenuItem] {
    func flat(_ m: NSMenu) -> [NSMenuItem] {
        var out: [NSMenuItem] = []
        for i in m.items { out.append(i); if let sub = i.submenu { out += flat(sub) } }
        return out
    }
    guard let top = NSApp.mainMenu!.items.first(where: { $0.submenu?.title == title }), let sub = top.submenu else { return [] }
    return flat(sub)
}
for t in ["File", "View", "Playback", "Help"] {
    print("--", t)
    for i in menuItems(t) where !i.isSeparatorItem { print("   ", i.title, i.keyEquivalent.isEmpty ? "" : "[\(i.keyEquivalentModifierMask.glyphs)\(i.keyEquivalent)]") }
}
check(menuItems("Playback").contains { $0.title == "Skip Forward 5 Seconds" && $0.keyEquivalent == MainMenu.key(NSRightArrowFunctionKey) }, "Skip Forward 5 Seconds is on → in the menu")
check(menuItems("File").contains { $0.title == "Open…" && $0.keyEquivalent == "o" && $0.keyEquivalentModifierMask == .command }, "Open… keeps ⌘O")
check(menuItems("Flick").contains { $0.title == "Quit Flick" && $0.keyEquivalent == "q" }, "Quit Flick is the system's")

// 4. "?" from the real layout: what does Cocoa report, does the table match it, does the menu open Help?
let q = realKey(44, shift: true)
print("shift+/ gives characters=\(q.characters ?? "nil") ignoring=\(q.charactersIgnoringModifiers ?? "nil") flags=\(q.modifierFlags.intersection(Shortcut.relevantFlags).rawValue)")
check(Shortcuts.shared.match(q)?.action == .showHelp, "the table matches Shift+/ as ?")
HelpWindow.shared.window?.alphaValue = 0
let handled = NSApp.mainMenu!.performKeyEquivalent(with: q)
check(handled, "the menu bar handles ? on its own")
check(HelpWindow.shared.window?.isVisible == true, "Help opened")
HelpWindow.shared.window?.orderOut(nil)

// 5. a rebound key works, its old key is dead (through a real player window, parked)
let args = CommandLine.arguments
if args.count > 1 {
    let wc = PlayerWindowController(url: URL(fileURLWithPath: args[1]))
    let w = wc.window!
    let obs = adopt(w)
    var waited = 0.0
    while wc.view.backend == nil && !wc.view.openFailed && waited < 20 { spin(0.1); waited += 0.1 }
    guard let b = wc.view.backend else { print("no player"); exit(1) }
    spin(0.5)
    func at() -> Double { b.currentSeconds }
    let right = realKey(124)
    let t0 = at()
    wc.view.keyDown(with: right); spin(0.6)
    check(abs(at() - t0 - 5) < 0.6, "→ skips 5 s by default (moved \(at() - t0))")
    // rebind "Skip Forward 5 Seconds" from → to K
    var items = Shortcuts.shared.items
    let i5 = items.firstIndex { $0.action == .advance && $0.value == 5 }!
    items[i5].key = "k"; items[i5].modifiers = 0
    Shortcuts.shared.items = items
    spin(0.3)
    check(menuItems("Playback").contains { $0.title == "Skip Forward 5 Seconds" && $0.keyEquivalent == "k" }, "the menu now shows K")
    check(!menuItems("Playback").contains { $0.title == "Skip Forward 5 Seconds" && $0.keyEquivalent == MainMenu.key(NSRightArrowFunctionKey) }, "the menu no longer shows →")
    let t1 = at()
    wc.view.keyDown(with: right); spin(0.6)
    check(at() - t1 < 2, "the old key → does nothing (moved \(at() - t1), 0.8 is just playing)")
    let kev = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "k", charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40)!
    let t2 = at()
    wc.view.keyDown(with: kev); spin(0.6)
    check(abs(at() - t2 - 5) < 0.6, "K now skips 5 s (moved \(at() - t2))")
    // speed keys come from the table too
    wc.view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "3", charactersIgnoringModifiers: "3", isARepeat: false, keyCode: 20)!)
    spin(0.2)
    check(ud.float(forKey: "rate") == 3, "3 sets 3× (rate \(ud.float(forKey: "rate")))")
    wc.view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)!)
    spin(0.2)
    check(ud.float(forKey: "rate") == 1, "⌫ is normal speed")
    // volume keys (↑) change volume with no playlist
    b.volume = 0.5                  // below 100%, so ↑ stays on the player's own volume and never touches the Mac's
    let v0 = b.volume
    wc.view.keyDown(with: realKey(126)); spin(0.2)
    check(b.volume != v0, "↑ changes the volume (\(v0) → \(b.volume))")
    obs.forEach { NotificationCenter.default.removeObserver($0) }
    w.close()
}

// 6. Help drawn in light and dark: the real window composited by the system (parked, off the mouse's screen)
if args.count > 2 {
    HelpWindow.shared.show()
    let hw = HelpWindow.shared.window!
    _ = adopt(hw)
    hw.setContentSize(NSSize(width: 480, height: 900))
    for (name, ap) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        hw.appearance = NSAppearance(named: ap)
        hw.contentView?.layoutSubtreeIfNeeded()
        spin(0.3)
        let cfg = SCStreamConfiguration()
        cfg.width = Int(hw.frame.width * 2); cfg.height = Int(hw.frame.height * 2)
        if let img = capture(hw, cfg) {
            let rep = NSBitmapImageRep(cgImage: img)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[2]).appendingPathComponent("help-\(name).png"))
            print("help captured", name, img.width, img.height)
        } else { print("help capture failed", name) }
    }
    hw.orderOut(nil)
}
// 7. the Settings window with all rows (it scrolls)
if args.count > 2 {
    let sw = SettingsWindowController.shared.window!
    _ = adopt(sw)
    SettingsWindowController.shared.reload()
    for (name, ap) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        sw.appearance = NSAppearance(named: ap)
        sw.contentView?.layoutSubtreeIfNeeded()
        spin(0.3)
        let cfg = SCStreamConfiguration()
        cfg.width = Int(sw.frame.width * 2); cfg.height = Int(sw.frame.height * 2)
        if let img = capture(sw, cfg) {
            try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[2]).appendingPathComponent("settings-\(name).png"))
            print("settings captured", name, img.width, img.height, "window", sw.frame.size)
        }
    }
}
print(failed == 0 ? "ALL OK" : "\(failed) FAILED")
exit(failed == 0 ? 0 : 1)

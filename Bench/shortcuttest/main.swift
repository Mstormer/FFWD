import AppKit
import ScreenCaptureKit
// Checks the shortcut table end to end without a screen or focus: defaults have no clashing keys, the menu is built
// from the table, a rebound key works and its old key is dead, "?" (made with the real keyboard layout) opens Help,
// a saved table from before 0.2.10 keeps its rows and gains the new defaults once, and Help draws in light and dark.
//   swiftc -O -swift-version 5 -target arm64-apple-macos14 -o Bench/shortcuttest/shortcuttest $(print -l Player/*.swift | grep -v /main.swift) \
//     Bench/Park.swift Bench/shortcuttest/main.swift -I Player/CFFmpeg -Xcc -IVendor/ffmpeg/include -Xcc -IVendor/lame/include -L Vendor/ffmpeg/lib -L Vendor/lame/lib \
//     -Xlinker -rpath -Xlinker $PWD/Vendor/ffmpeg/lib -Xlinker -rpath -Xlinker $PWD/Vendor/lame/lib
//   Bench/shortcuttest/shortcuttest long.mp4 plain.mp4 [out-dir]
//     long.mp4: 12 s or more (skips are measured on it); plain.mp4: no subtitle tracks and none beside it; out-dir: where the
//     window pictures go. It writes the shortcut table, so its own defaults domain (shortcuttest) should be empty first.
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
if ProcessInfo.processInfo.environment["MAKE_MOVED_TABLE"] != nil {
    // leaves a version-2 table in which Skip Forward 5 was moved from → to K, for the "old-table-marker 3" run
    var t = Shortcuts.shared.items
    let i = t.firstIndex { $0.action == .advance && $0.value == 5 }!
    t[i].key = "k"; t[i].modifiers = 0
    Shortcuts.shared.items = t
    ud.set(3, forKey: "old-table-marker")
    exit(0)
}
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

if let marker = ud.object(forKey: "old-table-marker") as? Int, marker == 2 {
    // a table whose owner had put Play on P and Z on 5 s: the keys that used to be built in must still arrive
    check(first.contains { $0.action == .playPause && $0.key == " " }, "Space still plays when the old table had Play on another key")
    check(first.contains { $0.action == .rewind && $0.value == 5 && $0.key == MainMenu.key(NSLeftArrowFunctionKey) && $0.modifiers == 0 }, "← still skips back 5 s when the old table had Z on 5 s")
    check(first.contains { $0.action == .playPause && $0.key == "p" }, "the owner's own P row is kept")
}

if let marker = ud.object(forKey: "old-table-marker") as? Int, marker == 3 {
    // a table 0.2.10 already migrated, where the owner then moved Skip Forward 5 from → to K: → must stay free
    check(!first.contains { $0.key == MainMenu.key(NSRightArrowFunctionKey) && $0.modifiers == 0 }, "a key freed on purpose in 0.2.10 is not given back")
    check(first.contains { $0.action == .advance && $0.value == 5 && $0.key == "k" }, "the moved row is kept")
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
if (ud.object(forKey: "old-table-marker") as? Int) != 3 {       // (that run moved it to K on purpose)
    check(menuItems("Playback").contains { $0.title == "Skip Forward 5 Seconds" && $0.keyEquivalent == MainMenu.key(NSRightArrowFunctionKey) }, "Skip Forward 5 Seconds is on → in the menu")
}
check(menuItems("File").contains { $0.title == "Open…" && $0.keyEquivalent == "o" && $0.keyEquivalentModifierMask == .command }, "Open… keeps ⌘O")
check(menuItems("Flick").contains { $0.title == "Quit Flick" && $0.keyEquivalent == "q" }, "Quit Flick is the system's")

// 3b. a removed row keeps its menu item (without a key), and plain keys never reach windows that aren't players
do {
    let saved = Shortcuts.shared.items
    Shortcuts.shared.items = saved.filter { $0.action != .openFile && $0.action != .playPause }
    spin(0.2)
    check(menuItems("File").contains { $0.title == "Open…" && $0.keyEquivalent.isEmpty }, "Open… stays in the File menu when its row is removed")
    check(menuItems("Playback").contains { $0.title == "Play" && $0.keyEquivalent.isEmpty }, "Play stays in the Playback menu when its row is removed")
    Shortcuts.shared.items = saved
    spin(0.2)
    let plainF = menuItems("View").first { $0.keyEquivalent == "f" && $0.keyEquivalentModifierMask.isEmpty }
    check(plainF != nil && plainF!.action != #selector(NSWindow.toggleFullScreen(_:)), "plain F goes through the player, not to whichever window is key")
    let cmdF = menuItems("View").first { $0.keyEquivalent == "f" && $0.keyEquivalentModifierMask.contains(.command) }
    check(cmdF?.action == #selector(NSWindow.toggleFullScreen(_:)), "⌃⌘F keeps the system's full-screen action")
}

// 4. "?" from the real layout: what does Cocoa report, does the table match it, does the menu open Help?
let q = realKey(44, shift: true)
print("shift+/ gives characters=\(q.characters ?? "nil") ignoring=\(q.charactersIgnoringModifiers ?? "nil") flags=\(q.modifierFlags.intersection(Shortcut.relevantFlags).rawValue)")
check(Shortcuts.shared.match(q)?.action == .showHelp, "the table matches Shift+/ as ?")
HelpWindow.shared.window?.alphaValue = 0
let handled = NSApp.mainMenu!.performKeyEquivalent(with: q)
check(handled, "the menu bar handles ? on its own")
check(HelpWindow.shared.window?.isVisible == true, "Help opened")
HelpWindow.shared.window?.orderOut(nil)
// (⌘? is on a hidden item and is not tested here: a layout-made ⇧⌘/ event reports "/" and matches no "?" item, and a
// hand-written one only shows the item exists. It needs a real key press.)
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
if args.count > 3 {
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
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[3]).appendingPathComponent("help-\(name).png"))
            print("help captured", name, img.width, img.height)
        } else { print("help capture failed", name) }
    }
    hw.orderOut(nil)
}
// 7. the Settings window, both pages
if args.count > 3 {
    let sw = SettingsWindowController.shared.window!
    _ = adopt(sw)
    SettingsWindowController.shared.reload()
    for (page, tab) in [("general", 0), ("shortcuts", 1)] {
        SettingsWindowController.shared.select(tab: tab)
        for (name, ap) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            sw.appearance = NSAppearance(named: ap)
            sw.contentView?.layoutSubtreeIfNeeded()
            spin(0.4)
            let cfg = SCStreamConfiguration()
            cfg.width = Int(sw.frame.width * 2); cfg.height = Int(sw.frame.height * 2)
            if let img = capture(sw, cfg) {
                try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[3]).appendingPathComponent("settings-\(page)-\(name).png"))
                print("settings captured", page, name, img.width, img.height, "window", sw.frame.size)
            }
        }
    }
}
// 8. a real default-app round trip, only when asked: DEFAULTAPP=/Applications/Flick.app. Keep TESTEXT to a type no other
// app opens (.nut): changing one that another app holds may wait on a macOS confirmation nobody can answer here.
if let app = ProcessInfo.processInfo.environment["DEFAULTAPP"] {
    DefaultApps.flickURL = URL(fileURLWithPath: app)
    DefaultApps.flickID = Bundle(url: DefaultApps.flickURL)?.bundleIdentifier
    let nut = DefaultApps.Group(title: "t", extensions: [ProcessInfo.processInfo.environment["TESTEXT"] ?? "nut"]).types
    print("types for nut:", nut.map(\.identifier), "handler before:", nut.first.flatMap { DefaultApps.handler($0) }?.lastPathComponent ?? "none")
    var done = false, setFailed = -1, restoreFailed = -1
    Task { @MainActor in
        setFailed = await DefaultApps.makeFlickDefault(nut)
        print("after set:", nut.first.flatMap { DefaultApps.handler($0) }?.lastPathComponent ?? "none", "failed", setFailed)
        restoreFailed = await DefaultApps.restore(nut)
        print("after restore:", nut.first.flatMap { DefaultApps.handler($0) }?.lastPathComponent ?? "none", "failed", restoreFailed)
        done = true
    }
    let t0 = Date()
    while !done && Date().timeIntervalSince(t0) < 40 { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    check(done && setFailed == 0, "set Flick as the default for .nut")
}
// 9. subtitles: C looks in the folder, a dropped subtitle file starts at once (needs the caption-free clip)
if args.count > 2 {
    let fm = FileManager.default
    let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("flick-subtest-\(getpid())")
    try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)
    let vid = tmp.appendingPathComponent("vid.mp4")
    try? fm.copyItem(at: URL(fileURLWithPath: args[2]), to: vid)
    let srt = URL(fileURLWithPath: "Media/captest/subs.srt"), vtt = URL(fileURLWithPath: "Media/captest/other.vtt")
    func open() -> PlayerWindowController {
        let wc = PlayerWindowController(url: vid)
        _ = adopt(wc.window!)
        var waited = 0.0
        while wc.view.backend == nil && !wc.view.openFailed && waited < 20 { RunLoop.main.run(until: Date().addingTimeInterval(0.005)); waited += 0.005 }
        return wc
    }
    // a file dropped while the video is still loading its own subtitle list must survive that list arriving
    var wc = open()
    wc.handleDrop([vtt])
    spin(1)
    check(wc.view.captionSources.count == 1 && wc.view.captionChoice == 0, "a file dropped while the video was still loading stays listed and on (sources \(wc.view.captionSources.count), choice \(String(describing: wc.view.captionChoice)))")
    wc.window?.close()

    wc = open()
    spin(0.5)
    func c() { wc.view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "c", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8)!) }
    func state() -> String { "sources \(wc.view.captionSources.count), choice \(String(describing: wc.view.captionChoice))" }
    check(wc.view.captionSources.isEmpty, "no subtitles beside the video at first")
    c(); spin(0.6)
    check(wc.view.captionChoice == nil, "C with no file anywhere turns nothing on")
    try? fm.copyItem(at: srt, to: tmp.appendingPathComponent("vid.srt"))          // appears while the video is open
    c(); c(); spin(0.8)                                                            // two quick presses: one look, one copy
    check(wc.view.captionSources.count == 1 && wc.view.captionChoice == 0, "C found vid.srt that appeared later, once, and turned it on (\(state()))")
    c(); spin(0.3)
    check(wc.view.captionChoice == nil, "C again turns it off")
    try? fm.createDirectory(at: tmp.appendingPathComponent("Subs"), withIntermediateDirectories: true)
    try? fm.copyItem(at: srt, to: tmp.appendingPathComponent("Subs/vid.en.srt"))
    c(); c(); spin(0.8)                                                            // on, then off before the look finishes: off wins
    check(wc.view.captionSources.count == 2 && wc.view.captionChoice == nil, "on then off quickly stays off, and the new file is still listed (\(state()))")
    try? fm.copyItem(at: srt, to: tmp.appendingPathComponent("vid.fr.srt"))
    c(); spin(0.8)
    check(wc.view.captionSources.count == 3 && wc.view.captionChoice == 2, "C found vid.fr.srt and chose the new one (\(state()))")
    c(); spin(0.2)                                                                 // off
    // a dropped subtitle file: on at once, video stays
    let before = wc.url
    wc.handleDrop([vtt]); spin(0.3)
    check(wc.url == before && wc.items.count == 1, "dropping a subtitle file leaves the video alone")
    check(wc.view.captionSources.count == 4 && wc.view.captionChoice == 3, "the dropped file was loaded and turned on (\(state()))")
    wc.handleDrop([vtt]); spin(0.2)
    check(wc.view.captionSources.count == 4, "dropping the same file again doesn't add a copy")
    wc.window?.close()
    try? fm.trashItem(at: tmp, resultingItemURL: nil)
    // files next to the video come before the ones in Subs
    let order = tmp.appendingPathComponent("order"); try? fm.createDirectory(at: order.appendingPathComponent("Subs"), withIntermediateDirectories: true)
    for n in ["vid.mp4", "vid.srt", "Subs/vid.en.srt", "._vid.srt"] { fm.createFile(atPath: order.appendingPathComponent(n).path, contents: Data("x".utf8)) }
    check(CaptionParser.sidecars(for: order.appendingPathComponent("vid.mp4")).map(\.lastPathComponent) == ["vid.srt", "vid.en.srt"], "subtitle files beside the video are listed before the Subs folder's, hidden files skipped")
    try? fm.trashItem(at: tmp, resultingItemURL: nil)
}
print(failed == 0 ? "ALL OK" : "\(failed) FAILED")
exit(failed == 0 ? 0 : 1)

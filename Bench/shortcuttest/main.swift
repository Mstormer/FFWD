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
if ProcessInfo.processInfo.environment["MAKE_V3_TABLE"] != nil {
    // leaves a version-3 table (0.3.x: none of the 0.4.0 commands) in which the owner already uses G for Next Frame, for the "old-table-marker 4" run
    var t = Shortcuts.defaults.filter { !$0.action.addedIn040 }
    t.append(Shortcut(action: .nextFrame, key: "g", modifiers: 0, value: 0))
    // 0.3.x still had New Audio Recording on ⌃⌥⌘N
    if let i = t.firstIndex(where: { $0.action == .newRecording }) { t[i].modifiers = NSEvent.ModifierFlags([.control, .option, .command]).rawValue }
    Shortcuts.shared.items = t
    ud.set(3, forKey: "shortcutsVersion")
    ud.set(4, forKey: "old-table-marker")
    exit(0)
}
if ProcessInfo.processInfo.environment["MAKE_V4_TABLE"] != nil {
    // a table a test build of 0.4.0 saved at version 4 (no pins; old recording key) where the owner has their own row on ⇧⌘N and on ⇧V: both clashes must go the owner's way, for "old-table-marker 5"
    var t = Shortcuts.defaults.filter { $0.action != .pinInfo && $0.action != .pinControlBar }
    let i = t.firstIndex { $0.action == .newRecording }!
    t[i].modifiers = NSEvent.ModifierFlags([.control, .option, .command]).rawValue
    t.append(Shortcut(action: .nextFrame, key: "n", modifiers: NSEvent.ModifierFlags([.shift, .command]).rawValue, value: 0))
    t.append(Shortcut(action: .previousFrame, key: "v", modifiers: NSEvent.ModifierFlags.shift.rawValue, value: 0))
    Shortcuts.shared.items = t
    ud.set(4, forKey: "shortcutsVersion")
    ud.set(5, forKey: "old-table-marker")
    exit(0)
}
if ProcessInfo.processInfo.environment["MAKE_V26_TABLE"] != nil {
    // a 0.6.0 table whose owner has Mute on ⌥5 and Screenshot on ⌥⌘O: neither may be taken, for the "old-table-marker 6" run
    var t = Shortcuts.complete(Shortcuts.defaults).filter { !$0.action.addedInPercent }
    t.append(Shortcut(action: .mute, key: "5", modifiers: NSEvent.ModifierFlags.option.rawValue, value: 0))
    t.append(Shortcut(action: .screenshot, key: "o", modifiers: NSEvent.ModifierFlags([.option, .command]).rawValue, value: 0))
    Shortcuts.shared.items = t
    ud.set(26, forKey: "shortcutsVersion"); ud.set(6, forKey: "old-table-marker")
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

// 1b. the 0.4.0 commands: every one has a default row with its documented key, and a menu title
for (a, k, m) in [(ShortcutAction.cycleAudioTrack, "b", UInt(0)), (.audioDelayEarlier, "j", 0), (.audioDelayLater, "k", 0), (.resetAudioDelay, "j", NSEvent.ModifierFlags.shift.rawValue),
                  (.subtitleDelayEarlier, "g", 0), (.subtitleDelayLater, "h", 0), (.resetSubtitleDelay, "g", NSEvent.ModifierFlags.shift.rawValue),
                  (.nextChapter, MainMenu.key(NSRightArrowFunctionKey), NSEvent.ModifierFlags.command.rawValue),
                  (.previousChapter, MainMenu.key(NSLeftArrowFunctionKey), NSEvent.ModifierFlags.command.rawValue),
                  (.screenshot, "p", 0), (.openURL, "u", NSEvent.ModifierFlags.command.rawValue),
                  (.toggleLoop, "l", NSEvent.ModifierFlags.option.rawValue), (.toggleABLoop, "a", NSEvent.ModifierFlags.shift.rawValue),
                  (.pictureInPicture, "p", NSEvent.ModifierFlags.option.rawValue), (.airPlay, "a", NSEvent.ModifierFlags.option.rawValue),
                  (.pinInfo, "i", NSEvent.ModifierFlags.shift.rawValue), (.pinControlBar, "v", NSEvent.ModifierFlags.shift.rawValue)] {
    check(Shortcuts.defaults.contains { $0.action == a && $0.key == k && $0.modifiers == m }, "\(a.rawValue) is a default row (\(k))")
    check(a.addedIn040, "\(a.rawValue) is in the 0.4.0 migration list")
}
check(Shortcuts.defaults.contains { $0.action == .newRecording && $0.key == "n" && $0.modifiers == NSEvent.ModifierFlags([.command, .shift]).rawValue }, "New Audio Recording is on ⇧⌘N by default")
check(ShortcutAction.allCases.allSatisfy { !Shortcuts.title($0, $0.defaultValue).isEmpty && !$0.title.isEmpty }, "every command has a menu title and a Settings title")
check(ShortcutAction.openURL.isAppLevel && !ShortcutAction.cycleAudioTrack.isAppLevel, "Open URL works with no video open; the audio track needs one")
// raw values never change (saved tables decode by name): the 0.3.x ones are spot-checked, the 0.4.0 ones pinned
check(ShortcutAction.toggleController.rawValue == "toggleController" && ShortcutAction.splitRecording.rawValue == "splitRecording", "0.3.x raw values are unchanged")
check([ShortcutAction.cycleAudioTrack, .audioDelayEarlier, .audioDelayLater, .resetAudioDelay, .subtitleDelayEarlier, .subtitleDelayLater, .resetSubtitleDelay, .nextChapter, .previousChapter, .screenshot, .openURL, .searchSubtitles, .toggleLoop, .toggleABLoop, .pictureInPicture, .airPlay, .pinInfo, .pinControlBar].map(\.rawValue)
      == ["cycleAudioTrack", "audioDelayEarlier", "audioDelayLater", "resetAudioDelay", "subtitleDelayEarlier", "subtitleDelayLater", "resetSubtitleDelay", "nextChapter", "previousChapter", "screenshot", "openURL", "searchSubtitles", "toggleLoop", "toggleABLoop", "pictureInPicture", "airPlay", "pinInfo", "pinControlBar"], "0.4.0 raw values are pinned")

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

if let marker = ud.object(forKey: "old-table-marker") as? Int, marker == 4 {
    // a 0.3.x table (version 3) gains the 0.4.0 rows once, where their keys are free (here the owner had G on Next Frame)
    check(ud.integer(forKey: "shortcutsVersion") == 18, "the saved table moved to version 18")
    check(first.contains { $0.action == .toggleHDRMode && $0.key == "h" && $0.modifiers == NSEvent.ModifierFlags.shift.rawValue }, "Vivid HDR (⇧H) was added in version 9")
    check(first.contains { $0.action == .cycleAspect && $0.key == "e" } && first.filter { $0.action == .setAspect }.count == AspectRatio.presets.count && first.contains { $0.action == .customAspect } && first.contains { $0.action == .resetAspect }, "the aspect ratio rows (E cycles them) were added in version 8")
    check(first.contains { $0.action == .videoFit && $0.key == "f" && $0.modifiers == NSEvent.ModifierFlags.shift.rawValue }, "Fit, Fill or Stretch (⇧F) was added")
    let shiftCmd = NSEvent.ModifierFlags([.shift, .command]).rawValue
    check(first.contains { $0.action == .newRecording && $0.key == "n" && $0.modifiers == shiftCmd }, "New Audio Recording moved from ⌃⌥⌘N to ⇧⌘N")
    check(first.contains { $0.action == .pinInfo && $0.key == "i" && $0.modifiers == NSEvent.ModifierFlags.shift.rawValue }, "Pin Info (⇧I) was added")
    check(first.contains { $0.action == .pinControlBar && $0.key == "v" && $0.modifiers == NSEvent.ModifierFlags.shift.rawValue }, "Pin Controls (⇧V) was added")
    for a in [ShortcutAction.cycleAudioTrack, .audioDelayEarlier, .audioDelayLater, .resetAudioDelay, .nextChapter, .previousChapter, .screenshot, .openURL] {
        check(first.contains { $0.action == a }, "\(a.rawValue) was added to the old table")
    }
    check(first.contains { $0.action == .subtitleDelayEarlier && $0.key.isEmpty } && !first.contains { $0.action == .subtitleDelayEarlier && !$0.key.isEmpty }, "Subtitles Earlier was added with no key: G was already taken")
    check(first.contains { $0.action == .nextFrame && $0.key == "g" }, "the owner's own G row is kept")
    check(first.filter { $0.action == .screenshot }.count == 1, "no duplicate rows")
}

if let marker = ud.object(forKey: "old-table-marker") as? Int, marker == 6 {
    let opt = NSEvent.ModifierFlags.option.rawValue
    check(ud.integer(forKey: "shortcutsVersion") == 27, "the 0.6.0 table moved to version 27")
    check(first.filter { $0.key == "5" && $0.modifiers == opt }.map(\.action) == [.mute], "the user's own ⌥5 is kept")
    check(first.contains { $0.action == .jumpToPercent && $0.value == 50 && $0.key.isEmpty }, "Jump to 50% came with no key")
    check(first.contains { $0.action == .jumpToPercent && $0.value == 70 && $0.key == "7" && $0.modifiers == opt }, "Jump to 70% is on ⌥7")
    check(first.filter { $0.action == .jumpToPercent }.count == 10, "ten jumps")
    check(first.contains { $0.action == .openInNewWindow && $0.key.isEmpty } && first.contains { $0.action == .screenshot && $0.key == "o" }, "the user's own ⌥⌘O is kept")
    exit(failed == 0 ? 0 : 1)
}
if let marker = ud.object(forKey: "old-table-marker") as? Int, marker == 5 {
    check(ud.integer(forKey: "shortcutsVersion") == 18, "the version-4 table moved to version 18")
    check(first.contains { $0.action == .toggleHDRMode }, "Vivid HDR was added")
    check(first.contains { $0.action == .videoFit }, "Fit, Fill or Stretch was added")
    check(first.contains { $0.action == .newRecording && $0.key == "n" && $0.modifiers == NSEvent.ModifierFlags([.control, .option, .command]).rawValue }, "New Audio Recording keeps ⌃⌥⌘N: the owner's own row holds ⇧⌘N")
    check(first.contains { $0.action == .nextFrame && $0.key == "n" }, "the owner's row on ⇧⌘N is kept")
    check(first.contains { $0.action == .pinControlBar && $0.key.isEmpty } && !first.contains { $0.action == .pinControlBar && !$0.key.isEmpty }, "Pin Controls is added with no key: the owner's row holds ⇧V")
    check(first.contains { $0.action == .previousFrame && $0.key == "v" }, "the owner's row on ⇧V is kept")
    check(first.contains { $0.action == .pinInfo && $0.key == "i" }, "Pin Info (⇧I) was added")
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
for t in ["File", "View", "Playback", "Video", "Audio", "Subtitles", "Help"] {
    print("--", t)
    for i in menuItems(t) where !i.isSeparatorItem { print("   ", i.title, i.keyEquivalent.isEmpty ? "" : "[\(i.keyEquivalentModifierMask.glyphs)\(i.keyEquivalent)]") }
}
// Search Online Subtitles… (table version 18): a row in the table, but no menu item and no Settings row in a build without FFWD's key
check(Shortcuts.shared.items.contains { $0.action == .searchSubtitles }, "the table has a Search Online Subtitles row (version 18)")
check(!OpenSubtitles.enabled && !menuItems("Subtitles").contains { $0.title == "Search Online Subtitles…" } && !ShortcutAction.listed.contains(.searchSubtitles),
      "with no OpenSubtitles key there is no Search Online Subtitles… item or Settings row")
do {   // version 18 where ⇧⌘D is already the user's: the row comes with no key
    let sc = NSEvent.ModifierFlags([.shift, .command]).rawValue
    var t = [Shortcut(action: .screenshot, key: "d", modifiers: sc, value: ShortcutAction.screenshot.defaultValue)]
    Shortcuts.addNewCommands(to: &t) { $0.addedInOnlineSubs }
    check(t.count == 2 && t[1].action == .searchSubtitles && t[1].key.isEmpty && t[0].key == "d", "version 18 adds Search Online Subtitles with no key where ⇧⌘D is taken")
    OpenSubtitles.keyOverride = "shortcuttest"
    NSApp.mainMenu = MainMenu.build(app)
    let it = menuItems("Subtitles").first { $0.title == "Search Online Subtitles…" }
    let row = Shortcuts.shared.items.first { $0.action == .searchSubtitles }
    check(it != nil && it?.keyEquivalent == row?.key && (row?.key != "d" || it?.keyEquivalentModifierMask == [.shift, .command]),
          "with a key, File › Search Online Subtitles… is in the menu on its row's key (\(row?.key ?? "nil"))")
    OpenSubtitles.keyOverride = nil
    NSApp.mainMenu = MainMenu.build(app)
}
if (ud.object(forKey: "old-table-marker") as? Int) != 3 {       // (that run moved it to K on purpose)
    check(menuItems("Playback").contains { $0.title == "Skip Forward 5 Seconds" && $0.keyEquivalent == MainMenu.key(NSRightArrowFunctionKey) }, "Skip Forward 5 Seconds is on → in the menu")
}
check(menuItems("File").contains { $0.title == "Open…" && $0.keyEquivalent == "o" && $0.keyEquivalentModifierMask == .command }, "Open… keeps ⌘O")
check(["x", "c", "v", "a"].allSatisfy { Shortcuts.isReserved($0, NSEvent.ModifierFlags.command.rawValue) }, "the key recorder refuses ⌘X, ⌘C, ⌘V and ⌘A (the Edit menu owns them)")
check(ShortcutAction.listed.filter { $0.addedIn040 }.allSatisfy { a in Shortcuts.shared.items.contains { $0.action == a } },
      "every 0.4.0 command has a row in the table, with its key or (where the user's own key was in the way) none")
check(["Default Aspect Ratio", "Custom Aspect Ratio…", "Next Aspect Ratio"].allSatisfy { t in menuItems("Video").contains { $0.title == t } } && AspectRatio.presets.allSatisfy { p in menuItems("Video").contains { $0.title == p.name } },
      "View › Aspect Ratio lists Default, every preset, Custom… and Next")
check(Shortcuts.shared.items.first { $0.action == .cycleAspect }.map { $0.key == "e" || $0.key.isEmpty } == true && menuItems("Video").first { $0.title == "Next Aspect Ratio" }.map { $0.keyEquivalent == "e" || $0.keyEquivalent.isEmpty } == true, "Next Aspect Ratio is on E (or has no key where the owner's own row held it)")
do {   // the Edit menu has the standard text commands, so ⌘V pastes into the Open URL field, the subtitle search and the key fields
    for (t, k, sel) in [("Cut", "x", #selector(NSText.cut(_:))), ("Copy", "c", #selector(NSText.copy(_:))), ("Paste", "v", #selector(NSText.paste(_:))), ("Select All", "a", #selector(NSText.selectAll(_:)))] {
        check(menuItems("Edit").contains { $0.title == t && $0.keyEquivalent == k && $0.keyEquivalentModifierMask == .command && $0.action == sel && $0.target == nil }, "Edit › \(t) is on ⌘\(k.uppercased()), sent to whatever has focus")
    }
    check(menuItems("Edit").contains { $0.title == "Undo" && $0.keyEquivalent == "z" } && menuItems("Edit").contains { $0.title == "Trim to Selection" }, "the recorder's Undo and Trim are still in the Edit menu")
    // a pasted address lands in a text field: the same responder-chain call the menu makes (the clipboard is put back afterwards)
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
    let f = NSTextField(frame: NSRect(x: 10, y: 10, width: 280, height: 24)); w.contentView?.addSubview(f)
    w.makeFirstResponder(f)
    let pb = NSPasteboard.general, saved = pb.pasteboardItems?.map { i in Dictionary(uniqueKeysWithValues: i.types.compactMap { t in i.data(forType: t).map { (t, $0) } }) } ?? []
    pb.clearContents(); pb.setString("https://example.com/video.mp4", forType: .string)
    let handled = w.firstResponder?.tryToPerform(#selector(NSText.paste(_:)), with: nil) ?? false
    check(handled && f.currentEditor()?.string == "https://example.com/video.mp4", "pasting puts the copied address into the focused field")
    f.abortEditing(); w.orderOut(nil)
    pb.clearContents()
    for item in saved { let n = NSPasteboardItem(); for (t, d) in item { n.setData(d, forType: t) }; pb.writeObjects([n]) }
}
if (ud.object(forKey: "old-table-marker") as? Int) == nil {
    check(menuItems("File").contains { $0.title == "Open URL…" && $0.keyEquivalent == "u" && $0.keyEquivalentModifierMask == .command }, "Open URL… is in the File menu on ⌘U")
    check(!menuItems("Subtitles").contains { $0.title == "Search Online Subtitles…" }, "Search Online Subtitles… is gone from the File menu")
    check(menuItems("Playback").contains { $0.title == "Loop" && $0.keyEquivalent == "l" && $0.keyEquivalentModifierMask == .option }, "Loop is in the Playback menu on ⌥L")
    check(menuItems("Playback").contains { $0.title == "Set Loop Start (A)" && $0.keyEquivalent == "a" }, "the A-B loop item is in the Playback menu on ⇧A")
    check(menuItems("View").contains { $0.title == "Pin Window" }, "Pin Window is in the View menu")
    check(menuItems("View").contains { $0.title == "AirPlay…" }, "AirPlay… is in the View menu")
    let fs = menuItems("View").filter { $0.title == "Enter Full Screen" }
    check(fs.count == 2 && fs.filter { !$0.isHidden }.count == 1 && fs.filter { $0.isHidden }.allSatisfy { $0.allowsKeyEquivalentWhenHidden && !$0.keyEquivalent.isEmpty }, "Full Screen is listed once; its second key is a hidden item that still works (\(fs.count) items)")
    let titles = ["View", "Playback", "File", "Video", "Audio", "Subtitles"].flatMap { menuItems($0) }.filter { !$0.isHidden && !$0.isSeparatorItem && !$0.hasSubmenu }.map(\.title)
    check(Set(titles).count == titles.count, "no command is listed twice in a menu (\(titles.filter { t in titles.filter { $0 == t }.count > 1 }))")
    check(menuItems("Audio").contains { $0.title == "Next Audio Track" && $0.keyEquivalent == "b" }, "Next Audio Track is in the Playback menu on B")
    check(menuItems("Audio").contains { $0.title == "Audio Later by 0.1 Seconds" && $0.keyEquivalent == "k" }, "Audio Later is on K")
    check(menuItems("Audio").contains { $0.title == "Audio Earlier by 0.1 Seconds" && $0.keyEquivalent == "j" }, "Audio Earlier is on J")
    check(menuItems("Playback").contains { $0.title == "Next Chapter" && $0.keyEquivalent == MainMenu.key(NSRightArrowFunctionKey) }, "Next Chapter is on ⌘→")
    check(menuItems("Video").contains { $0.title == "Save Screenshot" && $0.keyEquivalent == "p" }, "Save Screenshot is on P")
    check(menuItems("Audio").contains { $0.title == "Audio Track" && $0.submenu != nil } && menuItems("Playback").contains { $0.title == "Chapters" && $0.submenu != nil }, "the Audio Track and Chapters submenus exist")
    check(menuItems("Subtitles").contains { $0.title == "Subtitles Later by 0.1 Seconds" && $0.keyEquivalent == "h" }, "Subtitles Later is in the Subtitles menu on H")
}
check(menuItems("FFWD").contains { $0.title == "Quit FFWD" && $0.keyEquivalent == "q" }, "Quit FFWD is the system's")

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

// ⌥` and ⌃` are window switchers' keys: Cocoa matches them to the plain ` item, FFWD's menu bar must not (a plain NSMenu is the control)
for (what, f) in [("⌥`", CGEventFlags.maskAlternate), ("⌃`", .maskControl), ("⌥⇧`", [.maskAlternate, .maskShift]), ("⌥⌘`", [.maskAlternate, .maskCommand])] as [(String, CGEventFlags)] {
    let c = CGEvent(keyboardEventSource: nil, virtualKey: 50, keyDown: true)!; c.flags = f
    let e = NSEvent(cgEvent: c)!
    check(Shortcuts.shared.match(e) == nil && !NSApp.mainMenu!.performKeyEquivalent(with: e), "\(what) does nothing in FFWD")
}
do {
    let c = CGEvent(keyboardEventSource: nil, virtualKey: 50, keyDown: true)!
    check(Shortcuts.shared.match(NSEvent(cgEvent: c)!)?.action == .toggleAmbient, "` alone is still Ambient Mode")
    c.flags = .maskShift
    check(Shortcuts.shared.match(NSEvent(cgEvent: c)!)?.action == .toggleAmbientAll, "⇧` is still Ambient Mode on all screens")
}

// 5. a rebound key works, its old key is dead (through a real player window, parked)
let args = CommandLine.arguments
if args.count > 1 {
    let wc = PlayerWindowController(url: URL(fileURLWithPath: args[1]))
    let w = wc.window!
    let obs = adopt(w)
    var waited = 0.0
    while wc.view.backend == nil && !wc.view.openFailed && waited < 20 { spin(0.1); waited += 0.1 }
    guard let b = wc.view.backend else { print("no player; openFailed:", wc.view.openFailed, "after", waited, "s"); exit(1) }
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
    b.volume = 0.5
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
// 7. the Settings window, every page (Subtitles with a yellow text and an outline set, then reset)
if args.count > 3 {
    let sw = SettingsWindowController.shared.window!
    _ = adopt(sw)
    SettingsWindowController.shared.reload()
    for (page, tab) in [("general", 0), ("shortcuts", 1), ("subtitles", 2)] {
        if tab == 2 { SettingsWindowController.shared.subtitlesPaneForTest.setForTest(textColor: .systemYellow, outline: 2, outlineColor: .black) }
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
SubtitleStyle.reset()
// 8. a real default-app round trip, only when asked: DEFAULTAPP=/Applications/FFWD.app. Keep TESTEXT to a type no other
// app opens (.nut): changing one that another app holds may wait on a macOS confirmation nobody can answer here.
if let app = ProcessInfo.processInfo.environment["DEFAULTAPP"] {
    DefaultApps.appURL = URL(fileURLWithPath: app)
    DefaultApps.appID = Bundle(url: DefaultApps.appURL)?.bundleIdentifier
    let nut = DefaultApps.Group(title: "t", extensions: [ProcessInfo.processInfo.environment["TESTEXT"] ?? "nut"]).types
    print("types for nut:", nut.map(\.identifier), "handler before:", nut.first.flatMap { DefaultApps.handler($0) }?.lastPathComponent ?? "none")
    var done = false, setFailed = -1, restoreFailed = -1
    Task { @MainActor in
        setFailed = await DefaultApps.makeFFWDDefault(nut)
        print("after set:", nut.first.flatMap { DefaultApps.handler($0) }?.lastPathComponent ?? "none", "failed", setFailed)
        restoreFailed = await DefaultApps.restore(nut)
        print("after restore:", nut.first.flatMap { DefaultApps.handler($0) }?.lastPathComponent ?? "none", "failed", restoreFailed)
        done = true
    }
    let t0 = Date()
    while !done && Date().timeIntervalSince(t0) < 40 { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    check(done && setFailed == 0, "set FFWD as the default for .nut")
}
// 9. subtitles: C looks in the folder, a dropped subtitle file starts at once (needs the caption-free clip)
if args.count > 2 {
    let fm = FileManager.default
    let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ffwd-subtest-\(getpid())")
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
    wc.view.keyDown(with: realKey(4)); spin(0.2)
    check(abs(wc.view.subtitleDelay - 0.1) < 1e-9, "H delays the subtitles by 0.1 s (\(wc.view.subtitleDelay))")
    wc.view.keyDown(with: realKey(5)); wc.view.keyDown(with: realKey(5)); spin(0.2)
    if (ud.object(forKey: "old-table-marker") as? Int) != 4 {      // (that table keeps the owner's G on Next Frame, so G is not Subtitles Earlier there)
        check(abs(wc.view.subtitleDelay + 0.1) < 1e-9, "G G moves them to −0.1 s (\(wc.view.subtitleDelay))")
    }
    wc.view.keyDown(with: realKey(5, shift: true)); spin(0.2)
    check(wc.view.subtitleDelay == 0, "⇧G resets the delay")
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

import AppKit
for k in ["infoShown", "infoPinned", "infoRow"] { UserDefaults.standard.removeObject(forKey: k) }   // each run starts with the info hidden
import ScreenCaptureKit
// Shuffle, Maximize, PiP frame memory, playlist side and the info panel's pin across videos (owner 2026-12-20).
// Parked, muted. Usage: pltest clipA clipB clipC clipD
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "test")
PlayerView.startMuted = true
Library.testFile = FileManager.default.temporaryDirectory.appendingPathComponent("libtest-\(getpid()).json")   // never the owner's
let c = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
guard c.count >= 4 else { print("usage: pltest a b c d"); exit(2) }
var fails = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { fails += 1 } }
for k in ["shuffle", "playlistRight", "pipFrame"] { UserDefaults.standard.removeObject(forKey: k) }
autoreleasepool {
    let wc = PlayerWindowController(urls: c), w = wc.window!
    let obs = adopt(w); spin(2)
    // shuffle: every video once, Previous walks back
    wc.view.run(.toggleShuffle); spin(0.2)
    check(Shuffle.on, "Shuffle on")
    var seen = [wc.current]
    for _ in 1..<c.count { wc.view.run(.nextVideo); spin(1.2); seen.append(wc.current) }
    check(Set(seen).count == c.count, "shuffled order plays each once: \(seen)")
    wc.view.run(.previousVideo); spin(1.2)
    check(wc.current == seen[seen.count - 2], "Previous goes back through what played")
    wc.view.run(.toggleShuffle); spin(0.2); check(!Shuffle.on, "Shuffle off")
    // info pin carried to the next video
    wc.view.run(.toggleInfo); spin(1)
    wc.view.infoPanelForTest.pin = ("File", nil)
    wc.view.run(.nextVideo); spin(2)
    check(wc.view.infoPanelForTest.pin?.section == "File", "a pinned info section stays on the next video")
    // playlist on the right, info on the left
    if !wc.view.playlistVisible() { wc.togglePlaylist() }
    wc.view.infoPanelForTest.pin = nil
    wc.view.run(.togglePlaylistSide); spin(0.5)
    wc.view.needsLayout = true; wc.view.layoutSubtreeIfNeeded(); spin(0.6)
    let list = wc.window!.contentView!.subviews.flatMap { [$0] + $0.subviews }.first { $0 is PlaylistPanel }
    let b = wc.view.bounds
    check(PlaylistSide.right && (list?.frame.maxX ?? 0) > b.width - 20, "playlist on the right (\(list?.frame ?? .zero) in \(b.width))")
    check(wc.view.infoPanelForTest.frame.minX < 20, "info on the left (\(wc.view.infoPanelForTest.frame))")
    wc.view.run(.togglePlaylistSide); spin(0.5)
    // maximize
    let before = w.frame
    wc.maximize(); spin(1)
    let vf = (w.screen ?? NSScreen.main!).visibleFrame, f = w.frame
    check(abs(f.width - vf.width) < 3 || abs(f.height - vf.height) < 3, "maximize fills the screen one way (\(f) in \(vf))")
    wc.maximize(); spin(1)
    check(abs(w.frame.width - before.width) < 3, "maximize again goes back (\(w.frame.width) vs \(before.width))")
    obs.forEach { NotificationCenter.default.removeObserver($0) }
    wc.view.teardown(); wc.close()
}
// PiP frame remembered (written on leaving PiP)
do {
    let r = NSRect(x: 300, y: 200, width: 360, height: 203)
    UserDefaults.standard.set(NSStringFromRect(r), forKey: "pipFrame")
    check(PlayerWindowController.PiPFrame.saved == r, "PiP frame read back")
}
print(fails == 0 ? "ALL OK" : "\(fails) FAILED")
for k in ["shuffle", "playlistRight", "pipFrame"] { UserDefaults.standard.removeObject(forKey: k) }
// the button row: a picture of the list, sort ascending then descending, repeat cycling
autoreleasepool {
    let wc = PlayerWindowController(urls: c), w = wc.window!
    let obs = adopt(w); spin(2)
    if !wc.view.playlistVisible() { wc.togglePlaylist() }; spin(2.5)
    let list = w.contentView!.subviews.flatMap { [$0] + $0.subviews }.first { $0 is PlaylistPanel } as! PlaylistPanel
    let sort = list.subviews.first { $0 is SortButton } as! SortButton
    let name: (URL) -> String = { $0.deletingPathExtension().lastPathComponent.lowercased() }
    sort.performClick(nil); spin(1)
    let up = wc.items.map(name); check(up == up.sorted(), "sort ascending \(up)")
    sort.performClick(nil); spin(1)
    let down = wc.items.map(name); check(down == up.sorted().reversed(), "sort descending \(down)")
    wc.cycleRepeat(); check(RepeatAll.on && !wc.view.loopOne, "repeat all")
    wc.cycleRepeat(); check(!RepeatAll.on && wc.view.loopOne, "repeat one")
    wc.cycleRepeat(); check(!RepeatAll.on && !wc.view.loopOne, "repeat off")
    if let dir = ProcessInfo.processInfo.environment["PL_SHOT"] {
        print("panel", list.frame, "hidden", list.isHidden, "alpha", list.alphaValue)
        list.alphaValue = 1; list.isHidden = false
        if let rep = list.bitmapImageRepForCachingDisplay(in: list.bounds) {
            list.cacheDisplay(in: list.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/panel.png"))
        }
    }
    obs.forEach { NotificationCenter.default.removeObserver($0) }
    wc.view.teardown(); wc.close()
}
print(fails == 0 ? "ALL OK" : "\(fails) FAILED")
// Picture in Picture is the player as usual, on top (owner 2026-12-21): the playlist stays, the window keeps its buttons
autoreleasepool {
    PlayerWindowController.pipPlace = { w, r in NSRect(x: w.frame.minX, y: w.frame.minY, width: r.width, height: r.height) }
    let wc = PlayerWindowController(urls: [c[0], c[1]]), w = wc.window!
    let obs = adopt(w); spin(2)
    let listShown = wc.playlistShownForTest
    wc.togglePiP(); spin(1.5)
    check(wc.inPiP && w.level == .floating, "PiP floats")
    check(wc.playlistShownForTest == listShown, "PiP keeps the playlist as it was (\(listShown))")
    check(w.standardWindowButton(.closeButton)?.isHidden != true, "PiP keeps the window's own buttons (none on a parked window)")
    check(wc.pipButtons?.lockButton != nil, "PiP adds the touch button")
    wc.togglePiP(); spin(1.5)
    check(!wc.inPiP && w.level == .normal, "back to a normal window")
    PlayerWindowController.pipPlace = nil
    obs.forEach { NotificationCenter.default.removeObserver($0) }
    wc.view.teardown(); wc.close()
}
// the Library stays docked to a player that goes into Picture in Picture, its drawer at the same level
autoreleasepool {
    Library.alwaysFits = true
    PlayerWindowController.pipPlace = { w, r in NSRect(x: w.frame.minX, y: w.frame.minY, width: r.width, height: r.height) }
    let wc = PlayerWindowController(urls: [c[0]]), w = wc.window!
    let obs = adopt(w); spin(2)
    Library.shared.open(in: wc); spin(1.5)
    check(Library.shared.isWith(wc), "Library docked before PiP")
    wc.togglePiP(); spin(1.5)
    let drawer = w.childWindows?.first { $0 is LibraryDrawer }
    check(wc.inPiP && Library.shared.isWith(wc), "Library still docked in PiP")
    check(drawer == nil || drawer!.level == w.level, "drawer level \(drawer?.level.rawValue ?? -1) = PiP \(w.level.rawValue)")
    wc.togglePiP(); spin(1.5)
    check(Library.shared.isWith(wc), "Library docked after PiP")
    Library.shared.toggle(); spin(0.5)
    obs.forEach { NotificationCenter.default.removeObserver($0) }
    wc.view.teardown(); wc.close()
}
print(fails == 0 ? "ALL OK" : "\(fails) FAILED")
// playlist on the right stays below the info pill
autoreleasepool {
    PlaylistSide.right = true
    for k in ["infoShown", "infoPinned", "infoRow"] { UserDefaults.standard.removeObject(forKey: k) }   // the info panel is remembered (owner 2026-12-21)
    let wc = PlayerWindowController(urls: Array(c.prefix(3))), w = wc.window!
    let obs = adopt(w); spin(2)
    if !wc.view.playlistVisible() { wc.togglePlaylist() }
    wc.view.run(.toggleInfo); spin(1)
    wc.view.infoPanelForTest.pin = ("File", "Name")
    wc.view.needsLayout = true; wc.view.layoutSubtreeIfNeeded(); w.contentView!.layoutSubtreeIfNeeded(); spin(1)
    let list = w.contentView!.subviews.flatMap { [$0] + $0.subviews }.first { $0 is PlaylistPanel }!
    let i = wc.view.infoPanelForTest
    let li = list.convert(list.bounds, to: wc.view), ii = i.frame
    check(!li.intersects(ii), "playlist \(li) clear of the pill \(ii) (pinned row: \(i.isPinnedRow))")
    PlaylistSide.right = false
    obs.forEach { NotificationCenter.default.removeObserver($0) }
    wc.view.teardown(); wc.close()
}
print(fails == 0 ? "ALL OK" : "\(fails) FAILED")
// dragging the playlist by its header to the other side (events posted to this window only)
autoreleasepool {
    PlaylistSide.right = false
    for k in ["infoShown", "infoPinned", "infoRow"] { UserDefaults.standard.removeObject(forKey: k) }   // the info panel is remembered (owner 2026-12-21)
    let wc = PlayerWindowController(urls: Array(c.prefix(3))), w = wc.window!
    let obs = adopt(w); spin(2)
    if !wc.view.playlistVisible() { wc.togglePlaylist() }; spin(0.5)
    let host = w.contentView!.subviews.flatMap { [$0] + $0.subviews }.first { $0 is PlaylistPanel }!.superview!
    let list = host.subviews.first { $0 is PlaylistPanel } as! PlaylistPanel
    let hp = NSPoint(x: list.frame.midX, y: list.frame.maxY - 12)
    check(host.hitTest(hp) === list, "a press on the header goes to the playlist (\(String(describing: host.hitTest(hp))))")
    let start = host.convert(hp, to: nil), end = NSPoint(x: start.x + host.bounds.width * 0.7, y: start.y)
    func ev(_ t: NSEvent.EventType, _ p: NSPoint) -> NSEvent { NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
    for k in 1...10 { NSApp.postEvent(ev(.leftMouseDragged, NSPoint(x: start.x + (end.x - start.x) * CGFloat(k) / 10, y: start.y)), atStart: false) }
    NSApp.postEvent(ev(.leftMouseUp, end), atStart: false)
    list.mouseDown(with: ev(.leftMouseDown, start)); spin(0.8)
    check(PlaylistSide.right && list.frame.maxX > host.bounds.width - 20, "dragged to the right side snaps there (\(list.frame))")
    PlaylistSide.right = false
    obs.forEach { NotificationCenter.default.removeObserver($0) }
    wc.view.teardown(); wc.close()
}
print(fails == 0 ? "ALL OK" : "\(fails) FAILED")
// a pinned row in a narrow PiP window keeps its text (truncated, never wrapped away)
autoreleasepool {
    for k in ["infoShown", "infoPinned", "infoRow"] { UserDefaults.standard.removeObject(forKey: k) }   // the info panel is remembered (owner 2026-12-21)
    let wc = PlayerWindowController(urls: [c[0]]), w = wc.window!
    let obs = adopt(w); spin(2)
    wc.view.run(.toggleInfo); spin(1)
    wc.togglePiP(); spin(1.5)
    wc.view.infoPanelForTest.pin = ("File", "Name")
    w.setFrame(NSRect(x: w.frame.minX, y: w.frame.minY, width: 230, height: 130), display: true); spin(1.2)
    let i = wc.view.infoPanelForTest
    print("pill", i.frame, "compact", i.compact)
    if let dir = ProcessInfo.processInfo.environment["PL_SHOT"], let rep = i.bitmapImageRepForCachingDisplay(in: i.bounds) {
        i.cacheDisplay(in: i.bounds, to: rep); try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/pill.png"))
    }
    obs.forEach { NotificationCenter.default.removeObserver($0) }
    wc.view.teardown(); wc.close()
}

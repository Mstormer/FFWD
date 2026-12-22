import AppKit
// ⌘W and closing windows (owner, 2026-12-14): a playlist steps on; the last window closed quits unless the Library is open, which stays.
// Every player window is parked before it shows (Bench/Park.swift) and muted. Usage: lastwindowtest clip [clip2]
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "test")
PlayerView.startMuted = true
Library.testFile = FileManager.default.temporaryDirectory.appendingPathComponent("libtest-\(getpid()).json")   // never the owner's
var observers: [NSObjectProtocol] = []
AppDelegate.beforeShowing = { w in observers += adopt(w) }
let clips = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
guard let clip = clips.first else { print("usage: lastwindowtest clip [clip2]"); exit(2) }
var fails = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { fails += 1 } }
let d = AppDelegate()
app.delegate = d          // the player and the Library find the other players through it, as in the app
func players() -> [PlayerWindowController] { d.windows }

// what the process holds: CPU, wakeups, footprint (proc_pid_rusage)
func usage() -> rusage_info_v4 { var r = rusage_info_v4(); _ = withUnsafeMutablePointer(to: &r) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }; return r }
func idle(_ label: String, _ seconds: Double = 10) {
    let a = usage(), t0 = Date()
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))   // not spin(): its 10 ms polling would be the wakeups measured
    let b = usage(), dt = Date().timeIntervalSince(t0)
    var tb = mach_timebase_info(); mach_timebase_info(&tb)
    let cpu = Double((b.ri_user_time + b.ri_system_time) - (a.ri_user_time + a.ri_system_time)) * Double(tb.numer) / Double(tb.denom) / 1e9
    print(String(format: "  %@: CPU %.2f %% of a core, %.1f wakeups/s, footprint %.0f MB", label, cpu / dt * 100,
                 Double((b.ri_pkg_idle_wkups + b.ri_interrupt_wkups) - (a.ri_pkg_idle_wkups + a.ri_interrupt_wkups)) / dt, Double(b.ri_phys_footprint) / 1e6))
}
spin(1); idle("before any window")
weak var gone1: PlayerWindowController?, gone2: PlayerView?
// 1. one video, closed, no Library: the window closes and FFWD keeps running with none (owner, 2026-12-14)
autoreleasepool {   // as the app's run loop drains per event: what this top-level code autoreleases must not outlive it
    d.open([clip]); spin(2)
    check(players().count == 1 && players().first?.isEmpty == false, "a video opens in one window")
    check(players().first?.closeVideo() == false, "⌘W on the only video closes its window")
    gone1 = players().first; gone2 = players().first?.view
    players().first?.window?.close()
}
spin(0.5)
check(players().isEmpty, "closing the last video leaves no player")
check(!d.applicationShouldTerminateAfterLastWindowClosed(app), "and FFWD keeps running")
// 2. two videos in two windows: closing one leaves the other
let second = clips.count > 1 ? clips[1] : clip
d.open([clip]); spin(1); d.open([second]); spin(1.5)
check(players().count == 2 && players().allSatisfy { !$0.isEmpty }, "two videos open in two windows")
check(players().first?.closeVideo() == false, "two players: ⌘W closes the window, not just the video")
players().first?.window?.close(); spin(0.5)
check(players().count == 1 && players().first?.isEmpty == false, "closing one of two leaves the other")
players().forEach { $0.window?.close() }; spin(0.3)
// 3. ⌘W with a playlist: the video leaves the list and the next plays; on the last one the window closes
let a = clip, b = second, c = clips.count > 2 ? clips[2] : clip
d.open([a, b, c]); spin(2)
let pl = players().first
check(players().count == 1 && pl?.items.count == 3, "three files open as one playlist")
check(pl?.closeVideo() == true, "⌘W with a playlist is handled by the player"); spin(1.5)
check(pl?.items.count == 2 && pl?.url == b && pl?.window?.isVisible == true, "the video leaves the list and the next one is up (\(pl?.url?.lastPathComponent ?? "-"))")
check(pl?.view.isPlayingNow == true, "and plays")
_ = pl?.closeVideo(); spin(1.5)
check(pl?.items.count == 1 && pl?.url == c, "again: one left")
check(pl?.closeVideo() == false, "⌘W on the last video of the list closes the window")
pl?.window?.close(); spin(0.3)
// 4. the Library (only with a throwaway home: CFFIXED_USER_HOME). A parked window is borderless, so windows close with close().
if ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil {
    Library.windowHook = { w in observers += adopt(w) }
    // docked beside the only player: ⌘W closes the player, the Library stays open in its own window, FFWD does not quit
    d.open([a]); spin(1.5)
    Library.shared.move(to: .left); spin(1.5)     // opens it at an edge (a run before may have left it in its own window)
    let with = players().first { Library.shared.isWith($0) }
    check(with != nil, "the Library docks with the player")
    check(with?.closeVideo() == false, "⌘W there closes the player window")
    let before = Library.shared.panel.window.map { $0.convertToScreen(Library.shared.panel.convert(Library.shared.panel.bounds, to: nil)) }
    with?.window?.close()
    let after = Library.shared.panel.window.map { $0.convertToScreen(Library.shared.panel.convert(Library.shared.panel.bounds, to: nil)) }
    check(Library.shared.standsAlone, "at once, with no gap, the Library stands on its own (\(Library.shared.leftBehind ? "the drawer, left where it was" : "its own window"))")
    check(before != nil && before == after, "in the same place and size on screen (\(before.map { "\($0)" } ?? "-") → \(after.map { "\($0)" } ?? "-"))")
    spin(0.8)
    check(players().isEmpty, "no player is left")
    check(Library.shared.standsAlone, "the Library stays open in its own window")
    check(!d.applicationShouldTerminateAfterLastWindowClosed(app), "and FFWD does not quit")
    // ⌥R with only the Library open plays the most recent video (it typed ® into the search field, owner 2026-12-14)
    NSDocumentController.shared.noteNewRecentDocumentURL(a)
    if let ev = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .option, timestamp: 0, windowNumber: 0, context: nil,
                                 characters: "®", charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15) {
        let lw = Library.shared.panel.window!
        Library.shared.focusSearch(); spin(0.2)                   // the caret in the search field, as ⌘L leaves it
        let typing = lw.firstResponder is NSTextView
        lw.sendEvent(ev); spin(1.5)
        let took = typing
        check(took && players().count == 1, "⌥R from the Library alone opens the most recent video (\(NSDocumentController.shared.recentDocumentURLs.count) recent)")
        players().first?.window?.close(); spin(0.5)
    }
    for edge in [Library.Place.bottom, .right] {           // the bottom drawer kept its 8-pt top inset and shifted when it changed windows
        d.open([a]); spin(1); Library.shared.move(to: edge); spin(1.2)
        let p0 = Library.shared.panel.window.map { $0.convertToScreen(Library.shared.panel.convert(Library.shared.panel.bounds, to: nil)) }
        players().first?.window?.close()
        let p1 = Library.shared.panel.window.map { $0.convertToScreen(Library.shared.panel.convert(Library.shared.panel.bounds, to: nil)) }
        check(Library.shared.standsAlone && p0 != nil && p0 == p1, "\(edge): ⌘W leaves the Library in place (\(p0.map { "\($0)" } ?? "-") → \(p1.map { "\($0)" } ?? "-"))")
        spin(0.5)
    }
    // ⌘W with only the Library left closes it (owner, 2026-12-14: its drawer has no close button, so nothing happened)
    if let lw = Library.shared.panel.window { lw.closeEvenFaded(nil); spin(0.4) }
    check(!Library.shared.isOpen, "⌘W on the Library standing alone closes it")
    Library.shared.move(to: .left); spin(0.5)
    d.open([b]); spin(1); Library.shared.settle(); spin(1)   // what Library.playerOpened does in the app (it skips a harness: no bundle ID)
    check(players().count == 1 && Library.shared.isWith(players()[0]), "the next video opens and the Library docks with it again")
    // closed (contracted) Library: closing the last player quits
    Library.shared.toggle(); spin(0.5)
    check(!Library.shared.isOpen, "the Library closed")
    players().first?.window?.close(); spin(0.5)
    check(players().isEmpty && !d.applicationShouldTerminateAfterLastWindowClosed(app), "closing the last player with the Library closed: FFWD keeps running")
    // its own window: ⌘W closes the player, the Library stays
    d.open([a]); spin(1.5)
    Library.shared.move(to: .window); spin(1)
    check(Library.shared.standsAlone, "the Library is open in its own window")
    check(players().first?.closeVideo() == false, "⌘W on the last video closes the player window")
    players().first?.window?.close(); spin(0.5)
    check(players().isEmpty && Library.shared.standsAlone, "the Library's window stays")
    check(!d.applicationShouldTerminateAfterLastWindowClosed(app), "and FFWD does not quit")
    d.open([b]); spin(1.5)
    check(players().count == 1 && players().first?.isEmpty == false, "a video opens again beside it")
    Library.shared.move(to: .left); Library.shared.close(); spin(0.3)
    players().forEach { $0.window?.close() }; spin(0.3)
} else { print("skip the Library cases: set CFFIXED_USER_HOME") }
// Undo and Redo for videos (owner, 2026-12-14): a change in a window, a close, and both again
do {
    let h = VideoHistory.shared
    func path(_ u: URL?) -> String? { u?.standardizedFileURL.path }
    d.open([a]); spin(1.5)
    let w = players().first
    w?.show([b]); spin(1.5)
    check(path(w?.url) == path(b) && h.undoName != nil, "a change of video is a step (\(h.undoName ?? "-"))")
    h.undo(); spin(1.5)
    check(players().count == 1 && path(players().first?.url) == path(a), "Undo brings the first video back in the same window")
    h.redo(); spin(1.5)
    check(players().count == 1 && path(players().first?.url) == path(b), "Redo goes to the second again")
    let f = players().first?.window?.frame
    players().first?.window?.close(); spin(0.8)
    check(players().isEmpty && h.undoName != nil, "closing the window is a step (\(h.undoName ?? "-"))")
    h.undo(); spin(1.5)
    print("  after undo of close:", players().map { "\($0.url?.lastPathComponent ?? "-") \($0.window?.frame ?? .zero) visible \($0.window?.isVisible == true)" }, "was", f ?? .zero, "undo next:", h.undoName ?? "-")
    check(players().count == 1 && path(players().first?.url) == path(b) && players().first?.window?.frame.size == f?.size, "Undo opens the window again, same video, same place")
    h.redo(); spin(0.8)
    check(players().isEmpty, "Redo closes it again")
    h.undo(); spin(1.5); h.undo(); spin(1.5)
    print("  after two undos:", players().map { "\($0.url?.lastPathComponent ?? "-")" }, "undo next:", h.undoName ?? "-", "redo next:", h.redoName ?? "-")
    check(players().count == 1 && path(players().first?.url) == path(a), "Undo twice: back to the first video")
    players().forEach { $0.window?.close() }; spin(0.5)
}
// nothing open: no player kept alive, and nothing ticking
players().forEach { $0.window?.close() }; spin(3)
observers.forEach { NotificationCenter.default.removeObserver($0) }; observers = []; testWindow = nil   // the harness's own hold on the last window
RunLoop.main.run(until: Date().addingTimeInterval(1))
check(gone1 == nil, "a closed player's controller is freed"); check(gone2 == nil || gone2?.backend == nil, "and its view is gone or holds no player (\(gone2 == nil ? "gone" : "kept empty by AppKit"))")
if let hold = ProcessInfo.processInfo.environment["LW_HOLD"].flatMap(Double.init), gone1 != nil || gone2 != nil {   // time for `leaks --traceTree`
    print("held: pid \(getpid()) controller \(gone1.map { Unmanaged.passUnretained($0).toOpaque() }.map { "\($0)" } ?? "-") view \(gone2.map { Unmanaged.passUnretained($0).toOpaque() }.map { "\($0)" } ?? "-")"); fflush(stdout)
    RunLoop.main.run(until: Date().addingTimeInterval(hold))
}
idle("all windows closed")
if let hold = ProcessInfo.processInfo.environment["LW_IDLEHOLD"].flatMap(Double.init) { print("idle-hold pid \(getpid())"); fflush(stdout); RunLoop.main.run(until: Date().addingTimeInterval(hold)) }
if ProcessInfo.processInfo.environment["LW_TIMERS"] != nil {   // what still wakes the main thread
    let d = CFCopyDescription(CFRunLoopGetMain()) as String
    for line in d.components(separatedBy: "\n") where line.contains("CFRunLoopTimer") { print("  timer:", line.prefix(400)) }
}
print("came on screen: \(cameOnScreen)")
print(fails == 0 ? "ALL OK" : "\(fails) FAILED")
ProcessInfo.processInfo.endActivity(activity)
exit(fails == 0 && cameOnScreen == 0 ? 0 : 1)

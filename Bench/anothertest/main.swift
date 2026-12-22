import AppKit
// Settings › General › Opening another video (owner, 2026-12-17): new window + pause the other (default), replace, add to playlist.
// Opens through AppDelegate.open as Finder does. Every player is parked and muted. Usage: anothertest clipA clipB clipC
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "test")
PlayerView.startMuted = true
Library.testFile = FileManager.default.temporaryDirectory.appendingPathComponent("anothertest-\(getpid())/Library.json")   // never the owner's
try? FileManager.default.createDirectory(at: Library.testFile!.deletingLastPathComponent(), withIntermediateDirectories: true)
var observers: [NSObjectProtocol] = []
var placed: [NSRect] = []   // each window's frame as FFWD set it, before the harness parks it
AppDelegate.beforeShowing = { w in placed.append(w.frame); observers += adopt(w) }
let c = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
guard c.count >= 3 else { print("usage: anothertest a b c"); exit(2) }
var fails = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { fails += 1 } }
let d = AppDelegate(); app.delegate = d
func players() -> [PlayerWindowController] { d.windows.filter { !$0.isEmpty } }
func closeAll() { d.windows.forEach { $0.window?.close() }; spin(0.5) }

UserDefaults.standard.removeObject(forKey: "whenOpeningAnother")
check(OpenAnother.choice == .newWindow, "default is a new window, the other paused")
d.open(c[0]); spin(2)
let first = players().first
check(first?.view.isPlayingNow == true, "first video plays")
d.open(c[1]); spin(2)
check(players().count == 2, "second video opens in its own window (\(players().count))")
check(first?.view.isPlayingNow == false, "the first is paused")
check(players().last?.view.isPlayingNow == true, "the second plays")
d.open(c[0]); spin(1)
check(players().count == 2, "opening one already open brings its window forward, no third")
closeAll()

OpenAnother.choice = .replace
d.open(c[0]); spin(2)
d.open(c[1]); spin(2)
check(players().count == 1 && players().first?.url == c[1], "replace: one window, now the second video")
check(players().first?.view.isPlayingNow == true, "and it plays")
d.open([c[1], c[2]]); spin(2)
check(players().count == 1 && players().first?.items == [c[1], c[2]], "replace with two files: they become the playlist")
closeAll()

OpenAnother.choice = .playlist
d.open(c[0]); spin(2)
let w = players().first
d.open(c[1]); spin(1)
check(players().count == 1 && w?.items == [c[0], c[1]], "playlist: added to the end (\(w?.items.map(\.lastPathComponent) ?? []))")
check(w?.url == c[0] && w?.view.isPlayingNow == true, "the first goes on playing")
d.open([c[1], c[2]]); spin(1)
check(w?.items == [c[0], c[1], c[2]], "a file already listed is not added twice")
VideoHistory.shared.undo(); spin(0.5)
check(w?.items == [c[0], c[1]], "Undo takes the addition back (\(w?.items.count ?? 0))")
closeAll()
OpenAnother.choice = .together
d.open(c[0]); spin(2)
d.open(c[1]); spin(2)
check(players().count == 2 && players().allSatisfy { $0.view.isPlayingNow }, "together: a new window and both play")
players().first?.view.togglePlay(); spin(0.5); players().first?.view.togglePlay(); spin(1)
check(players().allSatisfy { $0.view.isPlayingNow }, "play pressed on both: both play")
closeAll()
placed = []
d.open([c[0], c[1], c[2]]); spin(2.5)
let tiles = players()
check(tiles.count == 3 && tiles.allSatisfy { $0.items.count == 1 && $0.view.isPlayingNow }, "together: three files at once open three windows, all playing")
let xs = placed.map(\.minX), vis = NSScreen.main!.visibleFrame
check(Set(xs.map { Int($0) }).count == 3 && placed.allSatisfy { vis.contains($0) } && !placed[0].intersects(placed[1]) && !placed[1].intersects(placed[2]), "side by side on the screen, not overlapping (\(placed.map { "\(Int($0.minX)),\(Int($0.width))" }))")
closeAll()

// one new window with its own playlist, the first playing on (a user, 2026-12-22)
OpenAnother.choice = .alongside
d.open([c[0], c[1]]); spin(2)
let a1 = players().first!
d.application(app, open: [c[1], c[2]]); spin(2)
check(players().count == 2 && players().last!.items == [c[1], c[2]], "alongside: a second set opens one new window with its own playlist")
check(a1.view.isPlayingNow && players().last!.view.isPlayingNow && a1.items == [c[0], c[1]], "alongside: both play, the first keeps its list")
closeAll()
// one Finder open delivered in two parts (downloaded files apart from the others): one set, in every mode
let byName = c.prefix(3).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
for ch in [OpenAnother.newWindow, .alongside] {
    OpenAnother.choice = ch
    d.open(c[0]); spin(1.5)
    d.application(app, open: [c[2]]); spin(0.01); d.application(app, open: [c[0], c[1]]); spin(2)
    check(players().count == 2 && players().last!.items == byName, "\(ch): a split delivery opens one window with all three (\(players().map(\.items.count)))")
    closeAll()
}
OpenAnother.choice = .newWindow
d.application(app, open: [c[2]]); spin(0.01); d.application(app, open: [c[0], c[1]]); spin(2)
check(players().count == 1 && players().first?.items == byName, "nothing open: a split delivery is one window (\(players().map(\.items.count)))")
closeAll()
OpenAnother.choice = .together
d.application(app, open: [c[2]]); spin(0.01); d.application(app, open: [c[0], c[1]]); spin(2.5)
check(players().count == 3, "together: a split delivery tiles all three (\(players().count))")
closeAll()
d.application(app, open: [c[0]]); spin(2); d.application(app, open: [c[1]]); spin(2)
check(players().count == 2, "two separate opens stay separate (\(players().count))")
closeAll()
// Open in New Window… whatever the setting
for ch in [OpenAnother.replace, .playlist, .newWindow] {
    OpenAnother.choice = ch
    d.open(c[0]); spin(1.5)
    d.openNew([c[0], c[1]]); spin(1.5)
    check(players().count == 2 && players().last!.items == [c[0], c[1]], "Open in New Window with \(ch): a new window with both files")
    closeAll()
}
// several pinned windows, each where and as big as it was
OpenAnother.choice = .alongside; PinPlace.last = false
d.open(c[0]); spin(1.5); d.open(c[1]); spin(1.5)
let pins = players(), sizes = pins.map { $0.window!.frame.size }
pins.forEach { $0.togglePiP() }; spin(1)
check(pins.count == 2 && pins.allSatisfy { $0.inPiP && $0.window!.level == .floating } && pins.map { $0.window!.frame.size } == sizes, "two windows pinned at once, sizes unchanged")
pins[0].togglePiP(); spin(0.5)
check(!pins[0].inPiP && pins[0].window!.level == .normal && pins[1].inPiP && pins[0].window!.frame.size == sizes[0], "unpinning one leaves the other pinned")
pins[1].togglePiP(); spin(0.3)
PinPlace.last = true
UserDefaults.standard.set("{{100, 100}, {300, 169}}", forKey: "pipFrame")
PlayerWindowController.pipPlace = { w, r in NSRect(origin: w.frame.origin, size: r.size) }
pins[0].togglePiP(); pins[1].togglePiP(); spin(1)
check(pins[0].window!.frame.width < sizes[0].width && pins[1].window!.frame.size == sizes[1], "last place on: only the first pinned window moves")
pins.forEach { $0.togglePiP() }; spin(0.5)
let back = pins[0].window!.frame.size
check(abs(back.width - sizes[0].width) <= 1 && abs(back.height - sizes[0].height) <= 1, "and goes back to its size (\(sizes[0]) then \(back))")
PlayerWindowController.pipPlace = nil; PinPlace.last = false
// percentage jumps and the double-click
let pv = pins[0].view
if pv.isPlayingNow { pv.togglePlay() }; spin(0.3)
for pct in [50.0, 90, 0] {
    pv.run(.jumpToPercent, value: pct); spin(1)
    check(abs(pv.reopenState.at - pv.duration * pct / 100) < 0.15, "jump to \(Int(pct))%: \(pv.reopenState.at) of \(pv.duration)")
}
let w0 = pins[0].window!.frame.size
DoubleClick.choice = .nothing; pv.doubleClickAction(onTop: false); spin(0.3)
check(pins[0].window!.frame.size == w0, "double-click set to nothing: nothing")
DoubleClick.choice = .maximize; pv.doubleClickAction(onTop: false); spin(0.8)
check(pins[0].window!.frame.width > w0.width, "double-click set to maximize: bigger")
pv.doubleClickAction(onTop: false); spin(0.8)
check(pins[0].window!.frame.size == w0, "and again: the size it had")
UserDefaults.standard.removeObject(forKey: "doubleClickPicture"); UserDefaults.standard.removeObject(forKey: "pinToLastPlace")
closeAll()

// a playlist row dragged out of the window
OpenAnother.choice = .newWindow
d.open([c[0], c[1], c[2]]); spin(2)
let pw = players().first!
let out = NSPoint(x: (pw.window?.frame.maxX ?? 0) + 400, y: (pw.window?.frame.midY ?? 0))
pw.tearOff(2, at: out); do { let t = Date(); while Date().timeIntervalSince(t) < 5, players().last?.view.isPlayingNow != true { spin(0.1) }; print(String(format: "torn-off video playing after %.1f s", Date().timeIntervalSince(t))) }
check(pw.items == [c[0], c[1]] && pw.url == c[0], "a row dragged out leaves the list; what was playing stays up")
check(players().count == 2 && players().last?.url == c[2], "and opens in a window of its own")
check(pw.view.isPlayingNow == false && players().last?.view.isPlayingNow == true, "the old window pauses and the new one plays (old \(pw.view.isPlayingNow), new \(players().last?.view.isPlayingNow ?? false))")
pw.view.togglePlay(); spin(1)
pw.tearOff(0, at: NSPoint(x: pw.window!.frame.midX, y: pw.window!.frame.midY)); spin(0.5)
check(pw.items.count == 2, "let go inside its own window: nothing happens")
pw.tearOff(0, at: out); spin(1.5)
check(pw.items == [c[1]] && pw.view.isPlayingNow == false, "the one up dragged out: the next shows, paused")
check(players().count == 3 && players().last?.url == c[0] && players().last?.view.isPlayingNow == true, "and it plays on in its new window")
closeAll()
OpenAnother.choice = .together
d.open([c[0], c[1], c[2]]); spin(2)
let tw = players().first!
tw.view.togglePlay(); spin(0.5); if !tw.view.isPlayingNow { tw.view.togglePlay(); spin(0.5) }
tw.tearOff(2, at: NSPoint(x: (tw.window?.frame.maxX ?? 0) + 400, y: tw.window?.frame.midY ?? 0)); spin(1.5)
check(tw.view.isPlayingNow && players().last?.view.isPlayingNow == true, "side by side: a row dragged out plays and the old window keeps playing")
closeAll()
// Open in New Window (the row menu and VoiceOver): no drop point, the window cascades from this one
OpenAnother.choice = .newWindow
d.open([c[0], c[1], c[2]]); spin(2)
let mw = players().first!
mw.tearOff(1, at: nil); spin(1.5)
check(mw.items == [c[0], c[2]] && players().count == 2 && players().last?.url == c[1], "Open in New Window: the row opens in a window of its own")
closeAll()
// Library rows dragged out of FFWD, or Open in New Window there: a window of their own, the playing one paused
let lib = Library.shared
lib.add([c[0], c[1], c[2]]); spin(2); lib.refresh(); spin(0.5)
d.open(c[0]); spin(2)
let lw = players().first!
check(lw.view.isPlayingNow, "Library out: the first window plays")
lib.openOut(IndexSet(integer: 1), at: NSPoint(x: 400, y: 400)); spin(2)
let one = players().last!
check(players().count == 2 && one !== lw && one.items.count == 1 && c.map(\.lastPathComponent).contains(one.url!.lastPathComponent) && !lw.view.isPlayingNow, "Library row out: a window of its own, the other paused (\(players().count) windows, \(one.items.count) items, \(one.url?.lastPathComponent ?? "-"), first playing \(lw.view.isPlayingNow))")
lib.openOut(IndexSet([0, 2]), at: nil); spin(2)
check(players().count == 3 && players().last!.items.count == 2, "Library rows out: one window with them as its playlist")
closeAll()
closeAll()
// ⌥R after Open Recent › Clear Menu: nothing to go back to, even part-way through the old list
OpenAnother.choice = .newWindow
d.clearRecents(nil)
for u in c.prefix(3) { RecentOpens.note(u) }
d.open(c[2]); spin(2)
players().first?.window?.makeKey()
d.openMostRecent(nil); spin(1.5)
let stepped = players().map(\.url)
d.clearRecents(nil)
let listed = RecentOpens.list().count
d.openMostRecent(nil); spin(1.5)
check(stepped.contains { $0 != c[2] }, "⌥R steps back before the clear (\(stepped.map { $0?.lastPathComponent ?? "-" }))")
check(listed == 0 && players().map(\.url) == stepped, "after Clear Menu ⌥R opens nothing (\(listed) listed, \(players().map { $0.url?.lastPathComponent ?? "-" }))")
closeAll()
UserDefaults.standard.removeObject(forKey: "whenOpeningAnother")
print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
exit(fails == 0 ? 0 : 1)

import AppKit
// Space to pause shows the control bar for a second, then it fades (owner 2026-12-21: it didn't show). A parked, muted player gets
// a real key event, as the keyboard sends it.
//   Bench/build-harness.sh spacetest && Bench/spacetest/spacetest clip
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
for k in ["infoRow", "infoRows", "infoShown", "infoPinned"] { UserDefaults.standard.removeObject(forKey: k) }     // a pin left by the last run
var failed = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok   " : "FAIL ", what); if !ok { failed += 1 } }
autoreleasepool {
    let wc = PlayerWindowController(url: URL(fileURLWithPath: CommandLine.arguments[1])); let w = wc.window!
    let obs = adopt(w)
    spin(3)
    let v = wc.view
    print("playing:", v.isPlayingNow, "bar:", v.controlBarAlphaForTest)
    func key(_ c: String, _ code: UInt16) -> NSEvent { NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code)! }
    for round in 0..<3 {
        if round == 2 { v.gesturesLocked = true }     // PiP with the touch button off
        let before = v.controlBarAlphaForTest
        // the way the app receives it: the menu bar first (Space is a menu key), then the view
        let e = key(" ", 49)
        if !(NSApp.mainMenu?.performKeyEquivalent(with: e) ?? false) { v.keyDown(with: e) }
        spin(0.4); let up = v.controlBarAlphaForTest, paused = !v.isPlayingNow
        spin(1.4); let down = v.controlBarAlphaForTest
        check(paused && up > 0.9 && down < 0.1, "round \(round): Space pauses (\(paused)), the bar comes up (\(before) → \(up)) and fades after a second (\(down))")
        v.keyDown(with: key(" ", 49)); spin(2)
    }
    // the volume badge keeps clear of the info panel (owner 2026-12-21): under a compact pill, left of the full panel
    v.gesturesLocked = false
    if v.isPlayingNow { v.keyDown(with: key(" ", 49)) }       // paused: the info stays up (playing, it fades with the controls)
    HUDPlace.choice = .topRight
    let ip = v.infoPanelForTest
    v.setInfoForTest(true); spin(0.6)
    v.changeVolumeForTest(0.05); spin(0.2)
    let full = ip.frame, b1 = v.volumeBadgeFrameForTest
    check(!b1.intersects(full) && b1.maxX <= full.minX, "beside the full info panel: badge \(b1), panel \(full)")
    check(v.bounds.maxX - full.maxX == 9 && v.bounds.maxY - full.maxY == 9 && v.bounds.maxY - b1.maxY == 9, "the full panel and the badge 9 pt from the edges, as the traffic lights (panel \(v.bounds.maxX - full.maxX), \(v.bounds.maxY - full.maxY); badge top \(v.bounds.maxY - b1.maxY))")
    InfoPanel.testing = true; InfoPanel.testingOption = false
    let tv = ip.textForTest as! NSTextView
    if let r = tv.string.range(of: "Duration\t") { ip.clickForTest(line: String(tv.string[r])) }; spin(0.7)
    v.changeVolumeForTest(0.05); spin(0.2)
    let pill = ip.frame, b2 = v.volumeBadgeFrameForTest
    check(ip.compact && !b2.intersects(pill) && b2.maxY <= pill.minY, "under the compact pill: badge \(b2), pill \(pill)")
    ip.unpin(); HUDPlace.choice = .top
    obs.forEach { NotificationCenter.default.removeObserver($0) }
    v.teardown(); wc.close()
}
print(failed == 0 ? "ALL OK" : "\(failed) FAILED"); exit(failed == 0 ? 0 : 1)

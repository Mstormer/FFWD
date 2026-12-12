import AppKit
// Settings › General "Turn on subtitles when a video has them" (OpenPrefs.subtitles): each file opened with it on and off;
// on, a subtitle must be chosen and on screen within a few seconds; off, none. Parked, muted; writes its own defaults domain.
//   Bench/build-harness.sh subsontest && Bench/subsontest/subsontest file…
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "playback test")
var failures = 0
for path in CommandLine.arguments.dropFirst() {
    let url = URL(fileURLWithPath: path)
    for on in [true, false] {
        OpenPrefs.subtitles = on
        let wc = PlayerWindowController(url: url)
        let obs = adopt(wc.window!)
        var waited = 0.0
        while (wc.view.backend == nil || (on && wc.view.captionChoiceForTest == nil)) && waited < 5 { spin(0.1); waited += 0.1 }
        spin(2.0)
        let chosen = wc.view.captionChoiceForTest
        let has = !wc.view.captionTitlesForTest.isEmpty
        let ok = on && has ? chosen != nil : chosen == nil
        if !ok { failures += 1 }
        print("\(ok ? "OK  " : "FAIL") \(url.lastPathComponent) setting \(on ? "on " : "off"): \(chosen.map { "showing \(wc.view.captionTitlesForTest[$0])" } ?? "no subtitles") (of \(wc.view.captionTitlesForTest)), on screen now: \(wc.view.captionShown)")
        obs.forEach { NotificationCenter.default.removeObserver($0) }
        wc.window!.orderOut(nil); wc.view.teardown(); wc.close(); spin(0.3)
    }
}
// which comes first, and ⇧C round the list: on a file with both its own tracks and files beside it
if let path = ProcessInfo.processInfo.environment["BOTH"] {
    OpenPrefs.subtitles = true
    for side in [true, false] {
        OpenPrefs.preferSidecars = side
        let wc = PlayerWindowController(url: URL(fileURLWithPath: path))
        let obs = adopt(wc.window!)
        var waited = 0.0
        while wc.view.captionChoiceForTest == nil && waited < 8 { spin(0.1); waited += 0.1 }
        spin(1.0)
        let t = wc.view.captionTitlesForTest
        let first = wc.view.captionChoiceForTest.map { t[$0] } ?? "none"
        let isSide = first.contains(".srt") || first.contains(".vtt")
        var seen = [first]
        for _ in 0..<t.count { wc.view.cycleSubtitles(); spin(0.2); seen.append(wc.view.captionChoiceForTest.map { t[$0] } ?? "none") }
        let ok = isSide == side && Set(seen).count == t.count && seen.first == seen.last
        if !ok { failures += 1 }
        print("\(ok ? "OK  " : "FAIL") prefer \(side ? "files beside" : "the video's own"): starts on \(first); shift-C: \(seen.joined(separator: " → "))")
        obs.forEach { NotificationCenter.default.removeObserver($0) }
        wc.window!.orderOut(nil); wc.view.teardown(); wc.close(); spin(0.3)
    }
    OpenPrefs.preferSidecars = true
}
// FFWD's outline reaches the caption on screen
if let path = CommandLine.arguments.dropFirst().first {
    OpenPrefs.subtitles = true
    SubtitleStyle.outlineWidth = 2; SubtitleStyle.textColor = .systemYellow
    let wc = PlayerWindowController(url: URL(fileURLWithPath: path))
    let obs = adopt(wc.window!)
    var waited = 0.0
    while !wc.view.captionShown && waited < 8 { spin(0.1); waited += 0.1 }
    let a = wc.view.captionAttributedForTest
    let sw = a.length > 0 ? a.attribute(.strokeWidth, at: 0, effectiveRange: nil) as? CGFloat : nil
    let ok = (sw ?? 0) > 0
    if !ok { failures += 1 }
    print("\(ok ? "OK  " : "FAIL") outline on the caption: stroke \(sw.map { String(format: "%.1f", $0) } ?? "none") on \"\(a.string)\"")
    SubtitleStyle.reset()
    obs.forEach { NotificationCenter.default.removeObserver($0) }
    wc.window!.orderOut(nil); wc.view.teardown(); wc.close()
}
OpenPrefs.subtitles = true
print(failures == 0 ? "ALL OK" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)

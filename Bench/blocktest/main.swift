// blocktest clip…: the bug report's picture check. A good file must show no difference; with a referenced picture
// left out of Apple's decoder (BlockCheck.drop) it must show one.
import AppKit
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true; PlayerView.noSystemUI = true
var failed = 0
for path in CommandLine.arguments.dropFirst() {
    let url = URL(fileURLWithPath: path)
    let wc = PlayerWindowController(url: url), observers = adopt(wc.window!)
    var waited = 0.0
    while wc.view.backend == nil && !wc.view.openFailed && waited < 20 { spin(0.1); waited += 0.1 }
    spin(1.5)
    wc.view.backend?.pause(); wc.view.backend?.seek(to: 5) { _ in }
    spin(4)
    for drop in [false, true] {
        BlockCheck.drop = drop ? 6 : nil
        var report: String?
        let t = CACurrentMediaTime()
        Task { @MainActor in report = await wc.view.reportText() }
        while report == nil && CACurrentMediaTime() - t < 60 { spin(0.1) }
        let lines = (report ?? "no report").split(separator: "\n").map(String.init)
        let from = lines.firstIndex { $0.contains("Picture check") } ?? 0
        print("== \(url.lastPathComponent)\(drop ? ", one picture left out" : ""), \(String(format: "%.1f", CACurrentMediaTime() - t)) s")
        if !drop { lines[from...].forEach { print($0) } } else { lines[from...].filter { $0.contains("decoder") || $0.contains("screen") }.forEach { print($0) } }
        let hard = lines.filter { $0.contains("Apple's decoder from") }
        let clean = !hard.contains { $0.contains("first error") && !$0.contains("first error -17694") }
        let differs = hard.contains { !$0.contains(": 0 of ") || !$0.contains(" 0 errors") }   // refused outright counts too
        let ok = !hard.isEmpty && differs == drop && (drop || clean) && report?.contains("on the video chip: no") == true
        print(ok ? "ok" : "FAIL"); if !ok { failed += 1 }
    }
    BlockCheck.drop = nil
    // the player's own feed misses a referenced picture, then the report is made at once, as the menu does
    let skip = Int(ProcessInfo.processInfo.environment["SKIP"] ?? "73")!
    for fault in [nil, skip] as [Int?] {
        NativePlayback.harnessSkip = fault.map { $0..<$0 + 4 }
        wc.view.backend?.seek(to: 2) { _ in }; spin(1.5)
        wc.view.backend?.play(rate: 1); spin(1.5)
        var report: String?
        wc.view.pauseForAnother()
        Task { @MainActor in report = await wc.view.reportText() }
        let t = CACurrentMediaTime()
        while report == nil && CACurrentMediaTime() - t < 60 { spin(0.1) }
        let lines = (report ?? "").split(separator: "\n").filter { $0.contains("Picture from") || $0.contains("on screen:") || $0.contains("Player:") }
        print(PlaybackProblems.text().split(separator: "\n").suffix(5).joined(separator: "\n"))
        print("== on screen\(fault == nil ? "" : ", a picture kept from the player") at \(String(format: "%.2f", wc.view.backend?.currentSeconds ?? -1)) s")
        lines.forEach { print($0) }
        let ok = lines.contains { $0.contains(": 0 of 2304") } == (fault == nil) && lines.contains { $0.contains("the player") }
        print(ok ? "ok" : "FAIL"); if !ok { failed += 1 }
    }
    NativePlayback.harnessSkip = nil
    wc.view.teardown(); observers.forEach { NotificationCenter.default.removeObserver($0) }
}
print("failures:", failed)

// subreporttest zlib-pgs.mkv: compressed picture subtitles turn on, show, and the bug report says how they are stored;
// in Vivid the report's picture check still finds a clean file clean.
import AppKit
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true; PlayerView.noSystemUI = true
var failed = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { failed += 1 } }
let was = HDRMode.current
let wc = PlayerWindowController(url: URL(fileURLWithPath: CommandLine.arguments[1])), observers = adopt(wc.window!)
var waited = 0.0
while wc.view.backend == nil && !wc.view.openFailed && waited < 20 { spin(0.1); waited += 0.1 }
for mode in [HDRMode.standard, .vivid] {
    HDRMode.current = mode; spin(1)
    wc.view.backend?.seek(to: 2) { _ in }; spin(1); wc.view.backend?.play(rate: 1); spin(1.6)
    if wc.view.captionChoiceForTest == nil { wc.view.toggleSubtitlesForTest() }
    wc.view.pauseForAnother(); spin(0.3)
    var report: String?
    Task { @MainActor in report = await wc.view.reportText() }
    let t = CACurrentMediaTime()
    while report == nil && CACurrentMediaTime() - t < 60 { spin(0.1) }
    let text = report ?? ""
    print(text.split(separator: "\n").filter { $0.contains("track") || $0.contains("Choice") || $0.contains(" on:") || $0.contains("on screen") || $0.contains("Picture:") }.joined(separator: "\n"))
    check(text.contains("stored zlib"), "the report says how the track is stored")
    check(text.contains("on screen: 0 of 2304"), "clean picture, \(mode)")
}
HDRMode.current = was
wc.view.teardown(); observers.forEach { NotificationCenter.default.removeObserver($0) }
print("failures:", failed); exit(failed > 0 ? 1 : 0)

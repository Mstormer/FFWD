// problemtest damaged.mkv: what goes wrong while playing is in the bug report, without the file's name.
import AppKit
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true; PlayerView.noSystemUI = true
var failed = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { failed += 1 } }
check(PlaybackProblems.text().contains("None recorded."), "nothing before anything plays")
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let wc = PlayerWindowController(url: url), observers = adopt(wc.window!)
var waited = 0.0
while wc.view.backend == nil && !wc.view.openFailed && waited < 20 { spin(0.1); waited += 0.1 }
wc.view.backend?.seek(to: 12) { _ in }
spin(6)
let text = PlaybackProblems.text()
print(text.split(separator: "\n").prefix(6).joined(separator: "\n"))
check(text.contains("decode error"), "decoding errors are recorded")
check(!text.contains(url.lastPathComponent) && !text.contains(NSHomeDirectory()), "no file name in them")
wc.view.teardown(); observers.forEach { NotificationCenter.default.removeObserver($0) }
print("failures:", failed); exit(failed > 0 ? 1 : 0)

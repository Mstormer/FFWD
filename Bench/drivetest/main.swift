// drivetest clip [--fs name] [--external]: the bug report's drive section and its records of slow jumps.
import AppKit
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true; PlayerView.noSystemUI = true
var failed = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { failed += 1 } }
let a = CommandLine.arguments, url = URL(fileURLWithPath: a[1])
PlaybackProblems.slow = 0                                     // every jump counts, to see that they are recorded
let wc = PlayerWindowController(url: url), observers = adopt(wc.window!)
var waited = 0.0
while wc.view.backend == nil && !wc.view.openFailed && waited < 30 { spin(0.1); waited += 0.1 }
spin(1); wc.view.backend?.seek(to: 6) { _ in }; spin(2)
var report: String?
Task { @MainActor in report = await wc.view.reportText() }
let t = CACurrentMediaTime()
while report == nil && CACurrentMediaTime() - t < 90 { spin(0.1) }
let lines = (report ?? "").split(separator: "\n").map(String.init)
let from = lines.firstIndex { $0 == "  Drive" } ?? lines.count, to = lines.firstIndex { $0.contains("Picture check") } ?? lines.count
let drive = lines[min(from, to)..<to].joined(separator: "\n")
print(drive)
if let i = a.firstIndex(of: "--one") { check(drive.contains("Read in one place at a time: \(a[i + 1])"), "one place at a time: \(a[i + 1])") }
check(drive.contains("jumps of 1 MB") && drive.contains("Straight reading"), "the read test ran")
if let i = a.firstIndex(of: "--fs") { check(drive.contains(", \(a[i + 1])"), "file system \(a[i + 1])") }
check(!drive.contains(url.lastPathComponent) && !drive.contains("/Volumes") && !drive.contains("FFWDTEST"), "no names")
let problems = PlaybackProblems.text()
print(problems.split(separator: "\n").suffix(3).joined(separator: "\n"))
check(problems.contains("a jump to 6.0 s took"), "the jump is recorded")
let run = PlaybackProblems.LateRun()
for i in 0..<8 { run.note(late: true, at: 2 + Double(i) / 24) }; run.note(late: false, at: 3)
check(PlaybackProblems.text().contains("8 pictures late in a row"), "a stutter is recorded")
wc.view.teardown(); observers.forEach { NotificationCenter.default.removeObserver($0) }
print("failures:", failed); exit(failed > 0 ? 1 : 0)

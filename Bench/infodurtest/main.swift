import AppKit
// Info › Duration of a large MKV read in stretches is the file's whole length, not the first stretch's (user report 2026-12-21).
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let wc = PlayerWindowController(url: url); let obs = adopt(wc.window!)
var t = 0.0; while wc.view.backend == nil && t < 10 { spin(0.1); t += 0.1 }
var text = ""; Task { text = await wc.view.reportText() }
t = 0; while text.isEmpty && t < 30 { spin(0.1); t += 0.1 }
for l in text.split(separator: "\n") where l.contains("Duration") || l.contains("Bitrate") { print(l) }
exit(0)

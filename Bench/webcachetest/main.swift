// Opens a web page (yt-dlp) in a parked, muted player with WebCache pointed at a scratch folder, asks for 4×, and reports:
// the speed while streaming (held at 2×), when the saved file takes over, the backend after it, the real speed there,
// and that a second open plays from the file at once.   Bench/build-harness.sh webcachetest && Bench/webcachetest/webcachetest https://www.youtube.com/watch?v=… scratch-dir
import AppKit
import AVFoundation
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
PlayerView.noSystemUI = true
YTDLP.noticeShown = true
let page = URL(string: CommandLine.arguments[1])!
WebCache.rootOverride = URL(fileURLWithPath: CommandLine.arguments[2])
UserDefaults.standard.set(Float(4), forKey: "rate")
func name(_ b: Playback?) -> String { b.map { String(describing: type(of: $0)) } ?? "none" }
let t0 = CACurrentMediaTime()
let wc = PlayerWindowController(url: page)
let observers = adopt(wc.window!)
var w = 0.0
while wc.view.backend == nil && !wc.view.openFailed && w < 120 { spin(0.2); w += 0.2 }
print("openFailed \(wc.view.openFailed)")
print(String(format: "opened %@ after %.1f s", name(wc.view.backend), CACurrentMediaTime() - t0))
spin(3)
if let av = wc.view.backend as? AVPlayerPlayback { print("streaming: asked 4×, player rate \(av.player.rate), cap \(av.maxRate)") }
let first = wc.view; var last = -1.0
while wc.view === first && CACurrentMediaTime() - t0 < 300 { last = first.backend?.currentSeconds ?? last; spin(0.5) }
guard wc.view !== first else { print("FAIL: no switch within 300 s"); exit(1) }
let ts = CACurrentMediaTime() - t0
let before = first.backend?.currentSeconds ?? -1
while wc.view.backend == nil { spin(0.1) }
spin(0.5)
let b = wc.view.backend!
print(String(format: "switched after %.1f s to %@ at %.1f s (stream was at %.1f s)", ts, name(b), b.currentSeconds, last))
let a = b.currentSeconds; spin(5); let r = (b.currentSeconds - a) / 5
print(String(format: "from the file: %.2f× real speed", r))
let files = WebCache.entries(); print("saved: \(files.count) file(s), \(files.first.map { ByteCountFormatter.string(fromByteCount: $0.entry.bytes, countStyle: .file) } ?? "-"), title \(files.first?.entry.title ?? "-")")
wc.close()
let t1 = CACurrentMediaTime()
let wc2 = PlayerWindowController(url: page); let o2 = adopt(wc2.window!)
while wc2.view.backend == nil && !wc2.view.openFailed { spin(0.05) }
print(String(format: "second open: %@ after %.2f s", name(wc2.view.backend), CACurrentMediaTime() - t1))
let ok = !(b is AVPlayerPlayback) && r > 3.5 && !(wc2.view.backend is AVPlayerPlayback)
print(ok ? "PASS" : "FAIL"); _ = (observers, o2); exit(ok ? 0 : 1)

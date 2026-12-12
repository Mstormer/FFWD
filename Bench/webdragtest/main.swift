// Drags the seek bar of a parked, muted player on a web address (an HLS stream: AVPlayerPlayback), then reports
// whether the clock moves again and how late the main thread ran. Owner, 2026-12-12: a YouTube video froze after a drag.
//   Bench/build-harness.sh webdragtest && Bench/webdragtest/webdragtest https://…
import AppKit
import AVFoundation
func state(_ b: Playback) -> String {
    guard let p = (b as? AVPlayerPlayback)?.player, let i = p.currentItem else { return "" }
    let ev = i.accessLog()?.events.last
    return " tc \(p.timeControlStatus.rawValue) \(p.reasonForWaitingToPlay?.rawValue ?? "") item \(i.status.rawValue) \(i.error?.localizedDescription ?? "") keepUp \(i.isPlaybackLikelyToKeepUp) loaded \(i.loadedTimeRanges.map { String(format: "%.0f+%.0f", $0.timeRangeValue.start.seconds, $0.timeRangeValue.duration.seconds) }) bitrate \(Int(ev?.indicatedBitrate ?? 0))"
}
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
PlayerView.noSystemUI = true
let url = URL(string: CommandLine.arguments[1])!
let wc = PlayerWindowController(url: url)
let observers = adopt(wc.window!)
var waited = 0.0
while wc.view.backend == nil && !wc.view.openFailed && waited < 30 { spin(0.1); waited += 0.1 }
guard let b = wc.view.backend else { print("can't open"); exit(1) }
spin(Double(ProcessInfo.processInfo.environment["WEBDRAG_WAIT"] ?? "4") ?? 4)
print(String(format: "playing %@ t %.2f", "\(b.isPlaying)", b.currentSeconds) + state(b))
var rateWatch: NSKeyValueObservation?
if let p = (b as? AVPlayerPlayback)?.player {
    rateWatch = p.observe(\.rate, options: [.new]) { p, _ in
        print("rate -> \(p.rate)"); if p.rate == 0 { print(Thread.callStackSymbols.prefix(14).joined(separator: "\n")) }
    }
}
if let q = ProcessInfo.processInfo.environment["WEBDRAG_QUALITY"], let av = b as? AVPlayerPlayback {
    let bar = Mirror(reflecting: wc.view).children.first { $0.label == "controls" }?.value as! ControlBar
    let qb = Mirror(reflecting: bar).children.first { $0.label == "qualityButton" }?.value as! NSButton
    print("quality button shown \(!qb.isHidden) title \(qb.title) frame \(qb.frame)")
    for h in q.split(separator: ",").compactMap({ Int($0) }) {
        av.maxHeight = h; spin(12); print("cap \(h): playing \(av.playingHeight)p" + state(b))
    }
    exit(0)
}
let scrubber = (Mirror(reflecting: wc.view).children.first { $0.label == "controls" }?.value as? ControlBar)!.scrubber
var late = 0.0
func tick(_ s: Double) { let t0 = CACurrentMediaTime(); spin(s); late = max(late, CACurrentMediaTime() - t0 - s) }
scrubber.onBegin?()
for i in 0..<120 { let f = 0.2 + 0.4 * Double(i) / 120; scrubber.onMove?(f); scrubber.onHover?(f); tick(1.0 / 60) }
scrubber.onEnd?()
print(String(format: "drag done; main thread late at most %.0f ms", late * 1000))
late = 0
for k in 1...12 { tick(1); print(String(format: "%2d t %.2f playing %@", k, b.currentSeconds, "\(b.isPlaying)") + state(b)) }
print(String(format: "after: main thread late at most %.0f ms", late * 1000))
_ = observers

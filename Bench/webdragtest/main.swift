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
// WEBINFO=1: the info panel on a web page names the video and reads what plays, and the saved copy stays (owner 2026-12-21)
if ProcessInfo.processInfo.environment["WEBINFO"] != nil {
    func panel(_ v: PlayerView) -> String {
        v.toggleInfo(nil); var w = 0.0
        while !(v.infoPanelForTest.textForTest as! NSTextView).string.contains("Name") && w < 15 { spin(0.2); w += 0.2 }
        spin(1); let t = (v.infoPanelForTest.textForTest as! NSTextView).string; v.toggleInfo(nil); return t
    }
    print("streaming (\(type(of: b))):\n" + panel(wc.view))
    var w = 0.0
    while wc.view.backend is AVPlayerPlayback && w < 120 { spin(1); w += 1 }
    spin(2)
    let dirs = { (try? FileManager.default.contentsOfDirectory(atPath: WebCache.root.path)) ?? [] }
    print("after \(w) s (\(type(of: wc.view.backend!))), cache folders \(dirs())")
    print(panel(wc.view))
    spin(3)
    print("cache folders now \(dirs()), files \(dirs().map { (try? FileManager.default.contentsOfDirectory(atPath: WebCache.root.appendingPathComponent($0).path)) ?? [] })")
    exit(0)
}
// WEBVOL=1: what the volume reaches on this address (a stream stays at 100%; owner 2026-12-21)
if ProcessInfo.processInfo.environment["WEBVOL"] != nil {
    let bar = Mirror(reflecting: wc.view).children.first { $0.label == "controls" }?.value as! ControlBar
    let sl = Mirror(reflecting: bar).children.first { $0.label == "volume" }?.value as! NSSlider
    print("backend \(type(of: b)) streamed \((b as? AVPlayerPlayback)?.streamed ?? false) cap \(wc.view.volumeCap) slider max \(sl.maxValue)")
    wc.view.setVolumeForTest(1.8); print("after 180%: \(b.volume) slider \(sl.doubleValue)")
    for k in [20, 60] { spin(Double(k == 20 ? 20 : 40)); print("at \(k) s: cap \(wc.view.volumeCap) slider max \(sl.maxValue) volume \(b.volume) backend \(type(of: wc.view.backend!))") }
    exit(0)
}
// WEBRATE=3,4: plays 12 s at 1x so HD loads, then 30 s at each rate, reporting quality, buffer, waits, dropped frames
if let rs = ProcessInfo.processInfo.environment["WEBRATE"], let av = b as? AVPlayerPlayback, let p = av.player as AVPlayer?, let it = p.currentItem {
    var waits = 0; let o = p.observe(\.timeControlStatus) { pl, _ in if pl.timeControlStatus == .waitingToPlayAtSpecifiedRate { waits += 1 } }
    if ProcessInfo.processInfo.environment["NOWAIT"] != nil { p.automaticallyWaitsToMinimizeStalling = false }
    if ProcessInfo.processInfo.environment["SPECTRAL"] != nil { it.audioTimePitchAlgorithm = .spectral }
    if ProcessInfo.processInfo.environment["VARISPEED"] != nil { it.audioTimePitchAlgorithm = .varispeed }
    b.setRate(1); spin(12)
    for r in rs.split(separator: ",").compactMap({ Float($0) }) {
        let t0 = b.currentSeconds, d0 = it.accessLog()?.events.reduce(0) { $0 + $1.numberOfDroppedVideoFrames } ?? 0; waits = 0
        b.setRate(r)
        for k in 1...6 { spin(5)
            let ahead = it.loadedTimeRanges.map { $0.timeRangeValue }.first { $0.containsTime(p.currentTime()) }.map { $0.end.seconds - p.currentTime().seconds } ?? 0
            let dropped = (it.accessLog()?.events.reduce(0) { $0 + $1.numberOfDroppedVideoFrames } ?? 0) - d0
            print(String(format: "  %.0fx %2ds %dp %.0f kbps ahead %.1f s waits %d dropped %d", r, k*5, av.playingHeight, (it.accessLog()?.events.last?.indicatedBitrate ?? 0)/1000, ahead, waits, dropped)) }
        print(String(format: "rate %.0f: %.2fx actual", r, (b.currentSeconds - t0) / 30))
        b.setRate(1); spin(3)
    }
    _ = o; exit(0)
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

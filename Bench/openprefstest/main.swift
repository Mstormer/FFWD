import AppKit
import AVFoundation
import ScreenCaptureKit
// Settings › General "When a video opens": Play videos when they open (OpenPrefs.autoplay) and Resume where you left off
// (OpenPrefs.resume). For each file and each of the four combinations: a place is saved at 6 s, the file is opened in a
// parked, muted window as the app opens one, and the test checks whether it plays, where it starts, and that a picture
// (not black) is on screen when it opens paused. Writes its own defaults domain: `defaults delete openprefstest` first.
//   Bench/build-harness.sh openprefstest && Bench/openprefstest/openprefstest file…   (exits 1 on any failure)
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "playback test")

/// Mean grey level of the middle of the window (clear of the controls), 0–255.
func brightness(_ w: NSWindow) -> Int? {
    let cfg = SCStreamConfiguration(); cfg.width = 320; cfg.height = 200
    guard let img = capture(w, cfg) else { return nil }
    var px = [UInt8](repeating: 0, count: 32 * 32)
    let ctx = CGContext(data: &px, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 32, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
    ctx.draw(img.cropping(to: CGRect(x: 0, y: img.height / 5, width: img.width, height: img.height * 3 / 5)) ?? img, in: CGRect(x: 0, y: 0, width: 32, height: 32))
    return px.reduce(0) { $0 + Int($1) } / px.count
}

var failures = 0
for path in CommandLine.arguments.dropFirst() {
    let url = URL(fileURLWithPath: path)
    for (autoplay, resume) in [(true, true), (true, false), (false, true), (false, false)] {
        OpenPrefs.autoplay = autoplay; OpenPrefs.resume = resume
        let dur = AVURLAsset(url: url).duration.seconds
        PlaybackMemory.save(url, at: 6, duration: dur.isFinite && dur > 0 ? dur : 60, now: true)
        PlaybackMemory.flush(wait: true)
        let wc = PlayerWindowController(url: url)
        let w = wc.window!
        let observers = adopt(w)
        var waited = 0.0
        while wc.view.backend == nil && !wc.view.openFailed && waited < 20 { spin(0.1); waited += 0.1 }
        guard let b = wc.view.backend else {
            failures += 1; print("FAIL \(url.lastPathComponent) autoplay \(autoplay) resume \(resume): no player"); w.orderOut(nil); wc.view.teardown(); continue
        }
        spin(1.5)
        let t1 = b.currentSeconds, playing1 = b.isPlaying
        spin(1.0)
        let t2 = b.currentSeconds
        let lit = brightness(w) ?? 0
        let moved = t2 - t1
        let startOK = resume ? (t1 > 5.5 && t1 < 9.5) : t1 < 3.5
        let playOK = autoplay ? (playing1 && moved > 0.5) : (!playing1 && abs(moved) < 0.05)
        let picOK = autoplay || lit > 12 || b is FFAudioPlayback      // a sound-only file has no picture, playing or not
        let ok = startOK && playOK && picOK
        if !ok { failures += 1 }
        print(String(format: "%@ %@ autoplay %@ resume %@: %@ at %.2f s, clock moved %.2f s, brightness %d (%@)", ok ? "OK  " : "FAIL",
                     url.lastPathComponent, autoplay ? "on " : "off", resume ? "on " : "off", playing1 ? "playing" : "paused", t1, moved, lit,
                     String(describing: type(of: b))))
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        w.orderOut(nil); wc.view.teardown(); wc.close()
        PlaybackMemory.forget(url)
        spin(0.3)
    }
}
OpenPrefs.autoplay = true; OpenPrefs.resume = true
print(failures == 0 ? "ALL OK" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)

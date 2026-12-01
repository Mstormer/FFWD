import AppKit
import AVFoundation
// Plays a file off screen and muted, pauses it for a while (long enough for the idle memory trim), presses play
// again and checks that the clock moves. Never takes focus.
//   swiftc -O -swift-version 5 -target arm64-apple-macos14 -o Bench/pausetest/pausetest $(print -l Player/*.swift | grep -v /main.swift) \
//     Bench/Park.swift Bench/pausetest/main.swift -I Player/CFFmpeg -Xcc -IVendor/ffmpeg/include -Xcc -IVendor/lame/include -L Vendor/ffmpeg/lib -L Vendor/lame/lib \
//     -Xlinker -rpath -Xlinker $PWD/Vendor/ffmpeg/lib -Xlinker -rpath -Xlinker $PWD/Vendor/lame/lib
//   Bench/pausetest/pausetest file [--at seconds] [pause-seconds…]      (default pauses: 1 5 12)
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "pause test")
let args = CommandLine.arguments
let url = URL(fileURLWithPath: args[1])
var rest = Array(args.dropFirst(2)), startAt: Double?
if let i = rest.firstIndex(of: "--at"), i + 1 < rest.count { startAt = Double(rest[i + 1]); rest.removeSubrange(i...i + 1) }
let pauses = rest.isEmpty ? [1, 5, 12] : rest.compactMap(Double.init)
let wc = PlayerWindowController(url: url)
let w = wc.window!
let observers = adopt(w)
var waited = 0.0
while wc.view.backend == nil && !wc.view.openFailed && waited < 20 { spin(0.1); waited += 0.1 }
guard wc.view.backend != nil else { print("no player"); exit(1) }
print(String(describing: type(of: wc.view.backend!)))
var failed = 0
if let startAt { var done = false; wc.view.backend!.seek(to: startAt) { _ in done = true }; while !done { spin(0.05) } }
if !wc.view.isPlayingNow { wc.view.togglePlay() }
spin(2)
for p in pauses {
    wc.view.togglePlay()                                          // pause
    spin(0.3)
    let at = wc.view.backend!.currentSeconds
    spin(p)
    // what an app switch sends while paused
    NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
    spin(0.2)
    NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
    spin(0.2)
    wc.view.togglePlay()                                          // play
    // how long until the clock moves again (a press that never takes shows as no movement within 4 s)
    let pressed = CACurrentMediaTime(), from = wc.view.backend!.currentSeconds
    var started = -1.0
    while CACurrentMediaTime() - pressed < 4 {
        spin(0.02)
        if wc.view.backend!.currentSeconds > from + 0.05 { started = CACurrentMediaTime() - pressed; break }
    }
    spin(1)
    let b = wc.view.backend!, now = b.currentSeconds
    let ok = started >= 0 && wc.view.isPlayingNow
    if !ok { failed += 1 }
    print(ok ? "ok  " : "FAIL", String(format: "paused %.0f s at %.2f; clock moving again after %@, at %.2f 1 s later, playing %@", p, at, started >= 0 ? String(format: "%.2f s", started) : "never (4 s)", now, wc.view.isPlayingNow ? "yes" : "no"))
}
w.orderOut(nil); wc.view.teardown()
observers.forEach(NotificationCenter.default.removeObserver)
print(failed == 0 ? "ALL PASSED" : "\(failed) FAILED", "came on screen:", cameOnScreen)
exit(failed == 0 ? 0 : 1)

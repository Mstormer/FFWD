import AppKit
import AVFoundation
import ScreenCaptureKit
// Plays a file off screen, muted, changes the speed mid-playback and prints how the playback clock moved around the
// change (clock seconds per wall second in 25 ms steps), to find a stall. Never takes focus.
//   swiftc -O -swift-version 5 -target arm64-apple-macos14 -o Bench/ratetest/ratetest $(print -l Player/*.swift | grep -v /main.swift) \
//     Bench/Park.swift Bench/ratetest/main.swift -I Player/CFFmpeg -Xcc -IVendor/ffmpeg/include -Xcc -IVendor/lame/include -L Vendor/ffmpeg/lib -L Vendor/lame/lib \
//     -Xlinker -rpath -Xlinker $PWD/Vendor/ffmpeg/lib -Xlinker -rpath -Xlinker $PWD/Vendor/lame/lib
//   Bench/ratetest/ratetest file from to
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "rate test")
let args = CommandLine.arguments
let url = URL(fileURLWithPath: args[1]), from = Float(args[2]) ?? 1, to = Float(args[3]) ?? 1.5
// the sound on its way out (Flick's own output only; AVPlayer's can't be tapped here): the peak of every 5 ms
let peaks = Locked([Float]())
AudioOut.probe = { b in
    guard let d = b.floatChannelData else { return }
    let n = Int(b.frameLength), step = max(1, Int(b.format.sampleRate * 0.005))
    var add: [Float] = []
    var i = 0
    while i < n { var m: Float = 0; for j in i..<min(n, i + step) { m = max(m, abs(d[0][j])) }; add.append(m); i += step }
    peaks.value += add
}
let wc = PlayerWindowController(url: url)
let w = wc.window!
let observers = adopt(w)
var waited = 0.0
while wc.view.backend == nil && !wc.view.openFailed && waited < 20 { spin(0.1); waited += 0.1 }
guard let b = wc.view.backend else { print("no player"); exit(1) }
print(String(describing: type(of: b)))
b.play(rate: from)
spin(3)
var samples: [(Double, Double)] = []
let t0 = CACurrentMediaTime()
var changedAt = 0.0
var did = false
var changedPeak = 0
while CACurrentMediaTime() - t0 < 3 {
    spin(0.002)
    let now = CACurrentMediaTime() - t0
    if !did && now > 1 { did = true; changedAt = now; changedPeak = peaks.value.count; b.setRate(to) }
    samples.append((now, b.currentSeconds))
}
// clock speed over 25 ms windows
var out: [String] = []
var i = 0
while i < samples.count {
    var j = i
    while j < samples.count && samples[j].0 - samples[i].0 < 0.025 { j += 1 }
    if j >= samples.count { break }
    let v = (samples[j].1 - samples[i].1) / (samples[j].0 - samples[i].0)
    if abs(samples[i].0 - changedAt) < 0.6 { out.append(String(format: "%+.3f:%.2f", samples[i].0 - changedAt, v)) }
    i = j
}
print("clock speed (media s per wall s) from -0.6 to +0.6 s around the change; wanted \(from)→\(to):")
print(out.joined(separator: " "))
var mn = 99.0, mx = 0.0
var k = 0
for s in samples where s.0 > changedAt + 0.8 || s.0 < changedAt - 0.1 { k += 1 }
var failed = false
let p = peaks.value
if p.isEmpty { print("sound: not Flick's own output, nothing to measure") } else {
    // longest quiet stretch from half a second before the change to the end (the clips are steady tones)
    var run = 0, worst = 0
    for v in p[max(0, changedPeak - 100)...] { if v < 0.002 { run += 1; worst = max(worst, run) } else { run = 0 } }
    print(String(format: "sound: longest quiet stretch around the change %d ms (%d ms of sound measured)", worst * 5, (p.count - max(0, changedPeak - 100)) * 5))
    if worst * 5 > 30 || p.count - changedPeak < 200 { failed = true; print("FAIL: the sound dropped out") }
}
// the control bar at every width: nothing on it may overlap or leave the bar
for width in stride(from: 900.0, through: 180, by: -20) {
    var f = w.frame; f.size.width = width; w.setFrame(f, display: true); spin(0.02)
    let fr = wc.view.barFrames.filter { $0.width < width - 1 }.sorted { $0.minX < $1.minX }      // (not the full-width backing)
    var bad = fr.contains { $0.minX < 0 || $0.maxX > width }
    for (a, c) in zip(fr, fr.dropFirst()) where c.minX < a.maxX - 13 { bad = true }               // the seek bar's frame reaches 6 pt past its track each side
    if bad { failed = true; print("FAIL: control bar at \(Int(width)) pt: \(fr.map { "\(Int($0.minX))–\(Int($0.maxX))" })") }
    else if [900, 420, 340, 260, 180].contains(width) { print("bar at \(Int(width)) pt: \(fr.count) controls \(fr.map { "\(Int($0.minX))–\(Int($0.maxX))" })") }
}
// RATETEST_SHOTS=dir: pictures of the pinned bar at a few widths
if let dir = ProcessInfo.processInfo.environment["RATETEST_SHOTS"] {
    b.pause()
    if !wc.view.controlsPinned { wc.view.togglePinControls() }
    for width in [520.0, 340, 260, 200] {
        w.setFrame(NSRect(origin: w.frame.origin, size: NSSize(width: width, height: 180)), display: true); spin(0.4)
        let cfg = SCStreamConfiguration(); cfg.width = Int(width) * 2; cfg.height = 360; cfg.showsCursor = false
        if let img = capture(w, cfg) { try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("bar-\(Int(width)).png")) }
    }
}
w.orderOut(nil); wc.view.teardown()
if failed { exit(1) }
exit(0)

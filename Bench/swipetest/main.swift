import AppKit
// Sends synthetic two-finger swipes (60 Hz, then a momentum tail like the trackpad's) straight into a parked, muted PlayerView and reports how long
// each scrollWheel call takes, how late main-thread timers run while it goes on, and how long the picture keeps changing after the last event.
//   Bench/build-harness.sh swipetest;  Bench/swipetest/swipetest file [playing]
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "swipe test")
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let playing = CommandLine.arguments.contains("playing")
let drag = CommandLine.arguments.contains("drag")           // the scrub bar's own path (onMove), for comparison with the swipe
let wc = PlayerWindowController(url: url)
let w = wc.window!
_ = adopt(w)
var waited = 0.0
while wc.view.backend == nil && waited < 20 { spin(0.1); waited += 0.1 }
guard wc.view.backend != nil else { print("can't open"); exit(1) }
spin(1)
if !playing, wc.view.backend?.isPlaying == true { wc.view.togglePlay(); spin(0.5) }
func event(dx: Double, phase: Int64, momentum: Int64) -> NSEvent {
    let c = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: Int32(dx), wheel3: 0)!
    c.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
    c.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
    c.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
    return NSEvent(cgEvent: c)!
}
var calls: [Double] = []
let scrubber = (Mirror(reflecting: wc.view).children.first { $0.label == "controls" }?.value as? ControlBar)?.scrubber
let step = Double(CommandLine.arguments.first { $0.hasPrefix("px=") }.flatMap { Int($0.dropFirst(3)) } ?? 40)      // finger travel per event
let forward = !CommandLine.arguments.contains("back")      // a swipe's dx has the opposite sign to the direction it moves (natural scrolling off), a drag's the same
var dragFraction = forward ? 0.3 : 0.7
func send(_ dx: Double, _ phase: Int64, _ mom: Int64) {
    if drag {
        guard mom == 0 else { return }
        Trace.log("event"); dragFraction = min(0.95, max(0.02, dragFraction + dx / 2000))
        let t = CACurrentMediaTime(); scrubber?.onMove?(dragFraction); calls.append((CACurrentMediaTime() - t) * 1000); return
    }
    if mom == 0 { Trace.log("event") }
    let e = event(dx: dx, phase: phase, momentum: mom)
    let t = CACurrentMediaTime(); wc.view.scrollWheel(with: e); calls.append((CACurrentMediaTime() - t) * 1000)
}
// timer lateness: a 5 ms repeating timer on the main run loop
var late: [Double] = [], last = CACurrentMediaTime()
let timer = Timer(timeInterval: 0.005, repeats: true) { _ in let n = CACurrentMediaTime(); late.append((n - last - 0.005) * 1000); last = n }
RunLoop.main.add(timer, forMode: .common)
let start = CACurrentMediaTime()
// 0.4 s of finger travel (phase began/changed), then 1 s of momentum decaying
for i in 0..<24 { send(drag ? (forward ? step : -step) : (forward ? -step : step), i == 0 ? 1 : 2, 0); spin(1.0 / 60) }
let lift = CACurrentMediaTime()
send(0, 4, 0)
var resumedAfter = -1.0
var v = step
for _ in 0..<(CommandLine.arguments.contains("gentle") ? 0 : 60) { v *= 0.93; send(v, 0, 2); spin(1.0 / 60); if playing, resumedAfter < 0, wc.view.backend?.isPlaying == true { resumedAfter = CACurrentMediaTime() - lift } }
if !CommandLine.arguments.contains("gentle") { send(0, 0, 4) }
for _ in 0..<50 where playing && resumedAfter < 0 { spin(0.01); if wc.view.backend?.isPlaying == true { resumedAfter = CACurrentMediaTime() - lift } }
let lastEvent = CACurrentMediaTime()
// how long until the shown time stops moving
var prev = wc.view.backend?.currentSeconds ?? 0, still = CACurrentMediaTime(), settledAt = 0.0
while CACurrentMediaTime() - lastEvent < 3 {
    spin(0.02)
    let s = wc.view.backend?.currentSeconds ?? 0
    if abs(s - prev) > 0.001 { prev = s; still = CACurrentMediaTime() }
}
settledAt = still - lastEvent
timer.invalidate()
calls.sort(); late.sort()
func p(_ a: [Double], _ q: Double) -> Double { a.isEmpty ? 0 : a[min(a.count - 1, Int(Double(a.count) * q))] }
if playing { print(String(format: "playback resumed %.0f ms after the fingers lifted", resumedAfter * 1000)) }
print(String(format: "scrollWheel call: median %.2f ms, p95 %.2f, max %.2f | main-thread timer lateness: median %.1f ms, p95 %.1f, max %.1f | clock last moved %.2f s after the final event | total %.1f s",
             p(calls, 0.5), p(calls, 0.95), calls.last ?? 0, p(late, 0.5), p(late, 0.95), late.last ?? 0, settledAt, CACurrentMediaTime() - start))
wc.view.teardown(); exit(0)

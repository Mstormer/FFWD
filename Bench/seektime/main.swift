import AppKit
import CFFmpeg
// time from FFPlayback.seek to the target picture handed over and sound queued
NSApplication.shared.setActivationPolicy(.prohibited)
let url = URL(string: CommandLine.arguments[1])!; WebCache.rootOverride = URL(fileURLWithPath: CommandLine.arguments[2])

let (v, a, _) = FFPlayback.open(url)!; let b = FFPlayback(video: v, audio: a); b.isMuted = true
let first = Locked(0.0), snd = Locked(0.0); let want = Locked(0.0)
FFPlayback.probe = { p in if first.value == 0, p >= want.value - 0.05, p < want.value + 5 { first.value = CACurrentMediaTime() } }
AudioOut.probe = { _ in if snd.value == 0 { snd.value = CACurrentMediaTime() } }
b.play(rate: 1); spin(8)
for t in [120.0, 40, 160, 75, 45] { want.value = t; first.value = 0; let t0 = CACurrentMediaTime(); b.seek(to: t) { _ in }
  while first.value == 0, CACurrentMediaTime() - t0 < 40 { spin(0.005) }; let p = first.value - t0
  while b.currentSeconds < t + 0.3 || b.currentSeconds > t + 5, CACurrentMediaTime() - t0 < 40 { spin(0.005) }
  print(String(format: "seek to %.0f: target picture ready after %.2f s, clock 0.3 s past it after %.2f s", t, p, CACurrentMediaTime() - t0)); spin(2) }
let t0 = CACurrentMediaTime(); b.teardown(); print(String(format: "teardown %.1f ms", (CACurrentMediaTime() - t0) * 1000)); spin(0.3); exit(0)

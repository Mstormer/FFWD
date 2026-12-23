import AppKit
import CFFmpeg
// two seeks close together right after opening, at several distances: does a later seek still find its place at once?
NSApplication.shared.setActivationPolicy(.prohibited); setvbuf(stdout, nil, _IOLBF, 0)
WebCache.rootOverride = URL(fileURLWithPath: CommandLine.arguments[2]); WebCache.keepDays = 0
for (i, ms) in [5.0, 25, 45, 60, 80, 100, 130].enumerated() {
  let url = URL(string: CommandLine.arguments[1] + "?\(i)")!
  let first = Locked(0.0), want = Locked(1e9)
  FFPlayback.probe = { p in if first.value == 0, abs(p - want.value) < 1 { first.value = CACurrentMediaTime() } }
  let (v, a, _) = FFPlayback.open(url)!; let b = FFPlayback(video: v, audio: a); b.isMuted = true; b.play(rate: 1)
  spin(ms / 1000); b.seek(to: 60) { _ in }; spin(2)
  want.value = 160; let t0 = CACurrentMediaTime(); b.seek(to: 160) { _ in }
  while first.value == 0, CACurrentMediaTime() - t0 < 10 { spin(0.005) }
  print(String(format: "second seek %.0f ms after opening; later seek's picture after %.2f s", ms, first.value == 0 ? 99 : first.value - t0)); b.teardown(); spin(0.2)
}
exit(0)

// A 4K remux over a network: CPU, late pictures, how long the main thread is held, and closing while the server has stalled.
//   nettest http://127.0.0.1:port/file.mkv|file seconds [stall-file]
import AppKit
import AVFoundation
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true; PlayerView.noSystemUI = true; FrameStats.on = true
Library.testFile = FileManager.default.temporaryDirectory.appendingPathComponent("libtest-\(getpid()).json")
let s = CommandLine.arguments[1], u = s.hasPrefix("http") ? URL(string: s)! : URL(fileURLWithPath: s), secs = Double(CommandLine.arguments[2])!
func cpu() -> Double { var r = rusage(); getrusage(RUSAGE_SELF, &r); return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6 }
/// The longest the main thread was held, watched from another thread.
let beat = Locked(CACurrentMediaTime()), worst = Locked(0.0)
let tick = Timer(timeInterval: 0.01, repeats: true) { _ in let n = CACurrentMediaTime(); worst.value = max(worst.value, n - beat.value); beat.value = n }
RunLoop.main.add(tick, forMode: .common)
func held(_ what: String, _ f: () -> Void) { beat.value = CACurrentMediaTime(); worst.value = 0; let t = CACurrentMediaTime(); f(); let d = CACurrentMediaTime() - t; spin(0.3); print(String(format: "%@: call %.0f ms, main thread held %.0f ms", what, d * 1000, max(worst.value, d) * 1000)) }
var t0 = CACurrentMediaTime()
let wc = PlayerWindowController(urls: [u]); while wc.view.backend == nil, CACurrentMediaTime() - t0 < 40 { spin(0.02) }
let v = wc.view; print(String(format: "opened in %.2f s on %@", CACurrentMediaTime() - t0, v.backend.map { "\(type(of: $0))" } ?? "nothing"))
t0 = CACurrentMediaTime(); while v.nowTime < 0.2, CACurrentMediaTime() - t0 < 30 { spin(0.02) }; print(String(format: "moving after %.2f s", CACurrentMediaTime() - t0))
let c0 = cpu(), n0 = v.nowTime; worst.value = 0; t0 = CACurrentMediaTime(); spin(secs)
let d = CACurrentMediaTime() - t0; print(String(format: "played %.1f s in %.1f s, CPU %.0f %%, late %d of %d, main thread held at most %.0f ms", v.nowTime - n0, d, (cpu() - c0) / d * 100, FrameStats.counts.value.late, FrameStats.counts.value.queued, worst.value * 1000))
t0 = CACurrentMediaTime(); held("seek") { v.remote(.seek(120)) }; while !(v.nowTime > 120.3), CACurrentMediaTime() - t0 < 30 { spin(0.02) }; print(String(format: "playing at the new place after %.2f s", CACurrentMediaTime() - t0))
if CommandLine.arguments.count > 3 { FileManager.default.createFile(atPath: CommandLine.arguments[3], contents: nil); spin(6) 
    held("pause while stalled") { v.remote(.pause) }; held("play while stalled") { v.remote(.play) }; held("volume while stalled") { v.setVolumeForTest(0.5) }; held("seek while stalled") { v.remote(.seek(60)) } }
held("close") { wc.close() }
exit(0)

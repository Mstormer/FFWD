// A sound-only player on an address: seeks while the server has stalled must not look like the end.  soundseek url stall-file scratch
import AppKit
NSApplication.shared.setActivationPolicy(.prohibited); setvbuf(stdout, nil, _IOLBF, 0)
WebCache.rootOverride = URL(fileURLWithPath: CommandLine.arguments[3]); WebCache.keepDays = 0
let (d, a) = FFAudioPlayback.open(URL(string: CommandLine.arguments[1])!)!, p = FFAudioPlayback(demux: d, audio: a)!, stall = CommandLine.arguments[2]
var ends = 0; p.isMuted = true; p.onEnd = { ends += 1 }; p.play(rate: 1); spin(3)
func held(_ s: String, _ f: () -> Void) { let t = CACurrentMediaTime(); f(); print(String(format: "%@ held main %.1f ms", s, (CACurrentMediaTime() - t) * 1000)) }
FileManager.default.createFile(atPath: stall, contents: nil); spin(0.3)
held("seek 100") { p.seek(to: 100) { _ in } }; spin(1.5); held("seek 150") { p.seek(to: 150) { _ in } }; spin(1.5)
held("rate") { p.setRate(1.5) }; held("rate") { p.setRate(1) }; held("volume") { p.volume = 0.4 }
print("ends while stalled: \(ends)"); try? FileManager.default.removeItem(atPath: stall); spin(4)
print(String(format: "at %.1f s, ends %d", p.currentSeconds, ends)); print(ends == 0 && p.currentSeconds > 151 ? "ALL OK" : "FAIL")
FileManager.default.createFile(atPath: stall, contents: nil); held("teardown") { p.teardown() }; try? FileManager.default.removeItem(atPath: stall); exit(0)

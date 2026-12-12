import AppKit
import AVFoundation
// A blind user's report (2026-12-11): subtitle size, audio tracks beside the subtitles, double-click for 100% volume,
// Show Playlist with one video, and a notice while a slow file opens. Parked, muted window; never takes focus.
//   Bench/build-harness.sh feedbacktest && Bench/feedbacktest/feedbacktest two-audio-video-with-sidecar.mp4
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "playback test")
var failures = 0
func check(_ ok: Bool, _ what: String) { if !ok { failures += 1 }; print((ok ? "ok    " : "FAIL  ") + what) }

let url = URL(fileURLWithPath: CommandLine.arguments[1])
SubtitleSize.scale = 1
let wc = PlayerWindowController(url: url)
let w = wc.window!
let observers = adopt(w)
var waited = 0.0
while wc.view.backend == nil && waited < 20 { spin(0.1); waited += 0.1 }
spin(1.5)

// audio tracks in the subtitles button's menu
let titles = wc.view.subtitlesMenuTitlesForTest
print("      menu: \(titles)")
check(titles.contains("Audio") && titles.filter { $0.hasPrefix("1.") || $0.hasPrefix("2.") }.count >= 2, "the subtitles menu lists the two audio tracks")
check(titles.contains("Larger Subtitles") && titles.contains("Smaller Subtitles"), "the subtitles menu has Larger and Smaller Subtitles")

// subtitle size
let base = wc.view.captionFontSizeForTest
wc.view.largerSubtitles(nil); wc.view.largerSubtitles(nil); spin(0.2)
let big = wc.view.captionFontSizeForTest
check(abs(big / base - 1.5) < 0.01, String(format: "two steps larger: %.1f → %.1f pt (×1.5)", base, big))
check(UserDefaults.standard.double(forKey: SubtitleSize.key) == 1.5, "the size is kept for next time")
for _ in 0..<10 { wc.view.smallerSubtitles(nil) }
check(abs(wc.view.captionFontSizeForTest / base - 0.5) < 0.01, "smallest is half size, and it stops there")
wc.view.defaultSubtitleSize(nil)
check(abs(wc.view.captionFontSizeForTest - base) < 0.01, "Default Subtitle Size goes back")

// double-click on the volume slider
wc.view.setVolumeForTest(1.7); spin(0.1)
wc.view.doubleClickVolumeForTest(); spin(0.1)
check(abs(wc.view.volumeForTest - 1) < 0.001, "double-click sets 100% (was 170%)")

// Show Playlist with a single video says why
wc.togglePlaylist(); spin(0.1)
check(wc.view.statusTextForTest.contains("more than one video"), "Show Playlist with one video explains: \(wc.view.statusTextForTest)")

observers.forEach { NotificationCenter.default.removeObserver($0) }
w.orderOut(nil); wc.view.teardown(); wc.close()
SubtitleSize.scale = 1
print(failures == 0 ? "ALL OK" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)

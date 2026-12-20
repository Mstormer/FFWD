import AppKit
import ScreenCaptureKit
// Two subtitle tracks at once (SecondSubtitle): the second sits above the first by the set distance, or at the top;
// size is a share of the first; the subtitles button's drags move and resize both; C turns both off and back on;
// the second can't take the first's track. Parked, muted; writes its own defaults domain.
//   Bench/build-harness.sh dualsubtest && Bench/dualsubtest/dualsubtest clip out-dir    (clip 12 s or longer)
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "playback test")
let args = CommandLine.arguments
let clip = URL(fileURLWithPath: args[1]), out = URL(fileURLWithPath: args.count > 2 ? args[2] : NSTemporaryDirectory())
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
var failures = 0
func check(_ ok: Bool, _ what: String) { if !ok { failures += 1 }; print("\(ok ? "OK  " : "FAIL") \(what)") }
for k in [SecondSubtitle.placeKey, SecondSubtitle.gapKey, SecondSubtitle.sizeKey, SubtitlePosition.key, SubtitleSize.key] { UserDefaults.standard.removeObject(forKey: k) }
OpenPrefs.subtitles = false
// two sidecar files in a scratch folder, one cue each lasting the whole clip
let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dualsub-\(getpid())")
try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
let en = dir.appendingPathComponent("clip.en.srt"), fr = dir.appendingPathComponent("clip.fr.srt")
try! "1\n00:00:00,000 --> 00:10:00,000\nThe quick brown fox\n".write(to: en, atomically: true, encoding: .utf8)
try! "1\n00:00:00,000 --> 00:10:00,000\nLe renard brun rapide\n".write(to: fr, atomically: true, encoding: .utf8)

let wc = PlayerWindowController(url: clip)
let obs = adopt(wc.window!)
var waited = 0.0
while wc.view.backend == nil && waited < 8 { spin(0.1); waited += 0.1 }
wc.view.addSubtitleFiles([en, fr]); spin(0.5)
let titles = wc.view.captionTitlesForTest
let a = titles.firstIndex { $0.contains("en.srt") }!, b = titles.firstIndex { $0.contains("fr.srt") }!
wc.view.chooseCaptionsForTest(a, b); spin(0.4)
var (f1, f2) = wc.view.captionFramesForTest
check(wc.view.captionChoice2ForTest == b && f1 != nil && f2 != nil, "both on screen: first \(f1.map { "\($0)" } ?? "none"), second \(f2.map { "\($0)" } ?? "none")")
func gap() -> CGFloat { let (x, y) = wc.view.captionFramesForTest; guard let x, let y else { return -999 }; return y.minY - x.maxY }
let g0 = gap()
check(g0 >= 6 && g0 <= 6 + 12 + 1, "second above the first, gap \(g0) pt (setting 6 + box padding)")
check((f2!.height) < (f1!.height), "second smaller: \(f2!.height) vs \(f1!.height) pt tall")
func shot(_ name: String) { if let i = capture(wc.window!, { let c = SCStreamConfiguration(); c.width = Int(wc.window!.frame.width * 2); c.height = Int(wc.window!.frame.height * 2); return c }()) { let r = NSBitmapImageRep(cgImage: i); try? r.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(name)) } }
shot("above.png")
SecondSubtitle.gap = 40; spin(0.3)
let g1 = gap()
check(abs((g1 - g0) - 34) < 1.5, "distance 40: gap \(g1) pt (moved \(g1 - g0))")
SecondSubtitle.gap = 6; spin(0.2)
// drags on the subtitles button move and resize both
let before = wc.view.captionFramesForTest
for _ in 0..<5 { wc.view.captionDragForTest(sideways: true, by: 1) }; spin(0.3)
let after = wc.view.captionFramesForTest
let up1 = after.0!.minY - before.0!.minY, up2 = after.1!.minY - before.1!.minY
check(up1 > 2 && abs(up1 - up2) < 1.5, "drag sideways: first up \(up1), second up \(up2)")
wc.view.captionDragForTest(sideways: false, by: 1); spin(0.3)
let big = wc.view.captionFramesForTest
check(big.0!.height > after.0!.height && big.1!.height > after.1!.height, "drag up: both larger (\(after.0!.height)→\(big.0!.height), \(after.1!.height)→\(big.1!.height))")
SubtitleSize.scale = 1; SubtitlePosition.percent = SubtitlePosition.standard; spin(0.2)
// at the top
SecondSubtitle.place = .top; spin(0.3)
let top = wc.view.captionFramesForTest, h = wc.view.bounds.height
check(top.1!.maxY > h * 0.7, "at the top: second top at \(top.1!.maxY) of \(h)")
let hf = wc.view.hudFrameForTest
check(hf.maxY >= h - 8.5 && hf.minY >= top.1!.maxY, "at the top: HUD badge at the top edge (\(hf.minY)…\(hf.maxY)), clear of the second (top \(top.1!.maxY))")
shot("top.png")
for _ in 0..<5 { wc.view.captionDragForTest(sideways: true, by: 1) }; spin(0.3)
let top2 = wc.view.captionFramesForTest
check(top2.1!.maxY < top.1!.maxY - 2 && top2.0!.minY > top.0!.minY + 2, "at the top, drag sideways moves both away from their edges (second \(top.1!.maxY)→\(top2.1!.maxY), first \(top.0!.minY)→\(top2.0!.minY))")
SecondSubtitle.place = .above; SubtitlePosition.percent = SubtitlePosition.standard; spin(0.2)
check(wc.view.hudFrameForTest.maxY < h - 40, "above the first again: HUD badge back in its place (\(wc.view.hudFrameForTest.maxY))")
// the menu: second can't be the first's track
let menu = wc.view.captionMenuTitlesForTest
check(menu.contains("Second Subtitles") && menu.contains { $0.hasPrefix("(off)") && $0.contains("en.srt") } && menu.contains { $0.hasPrefix("✓") && $0.contains("fr.srt") }, "menu: \(menu)")
wc.view.chooseCaptionsForTest(b, b); spin(0.2)
check(wc.view.captionChoice2ForTest == nil, "choosing the first's track as second refused")
wc.view.chooseCaptionsForTest(a, b); spin(0.2)
// C off turns both off, C on brings both back
wc.view.toggleSubtitlesForTest(); spin(0.3)
let offF = wc.view.captionFramesForTest
check(wc.view.captionChoiceForTest == nil && wc.view.captionChoice2ForTest == nil && offF.0 == nil && offF.1 == nil, "C: both off")
wc.view.toggleSubtitlesForTest(); spin(0.8)
check(wc.view.captionChoiceForTest == a && wc.view.captionChoice2ForTest == b, "C again: both back (\(String(describing: wc.view.captionChoiceForTest)), \(String(describing: wc.view.captionChoice2ForTest)))")
// ⇧C toggles the second track as C does the first
wc.view.toggleSecondSubtitles(); spin(0.3)
check(wc.view.captionChoice2ForTest == nil && wc.view.captionChoiceForTest == a && wc.view.captionFramesForTest.1 == nil, "shift-C: second off, first stays")
wc.view.toggleSecondSubtitles(); spin(0.3)
check(wc.view.captionChoice2ForTest == b && wc.view.captionFramesForTest.1 != nil, "shift-C again: second back on")
wc.view.chooseCaptionsForTest(nil, nil); spin(0.2)
wc.view.toggleSecondSubtitles(); spin(0.4)
check(wc.view.captionChoiceForTest != nil && wc.view.captionChoice2ForTest != nil && wc.view.captionChoiceForTest != wc.view.captionChoice2ForTest, "shift-C with all off: both on, different tracks")
wc.view.chooseCaptionsForTest(a, b); spin(0.2)
// stacked, second below the first: the second sits where the first did and the first moves up
let ref = wc.view.captionFramesForTest
SecondSubtitle.place = .below; spin(0.4)
let bl = wc.view.captionFramesForTest
check(abs(bl.1!.minY - ref.0!.minY) < 1.5 && bl.0!.minY >= bl.1!.maxY + 5.5, "below: second at \(bl.1!.minY) (first was \(ref.0!.minY)), first above at \(bl.0!.minY)")
shot("below.png")
SecondSubtitle.place = .above; spin(0.2)
// width: a long line wraps sooner when narrower
SecondSubtitle.width = 40; spin(0.4)
let nw = wc.view.captionFramesForTest
check(nw.0!.width <= wc.view.bounds.width * 0.4 + 1, "width 40%: first \(nw.0!.width) of \(wc.view.bounds.width)")
SecondSubtitle.width = 84; spin(0.2)
// a reopen (audio track change) keeps the second
obs.forEach { NotificationCenter.default.removeObserver($0) }
wc.window!.orderOut(nil); wc.view.teardown(); wc.close()
for k in [SecondSubtitle.placeKey, SecondSubtitle.gapKey, SecondSubtitle.sizeKey, SubtitlePosition.key, SubtitleSize.key] { UserDefaults.standard.removeObject(forKey: k) }
try? FileManager.default.trashItem(at: dir, resultingItemURL: nil)
print(failures == 0 ? "ALL OK" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)

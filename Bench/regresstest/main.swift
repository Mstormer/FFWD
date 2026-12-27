import AppKit
import AVFoundation
// What must stay as it was around AirPlay for Matroska: volume past 100 %, mute, info, waveform, screenshots, captions, speed, resume,
// Library and a player with no window controller (Quick Look), while a Matroska file is sent.   regresstest rich.mkv clip.mp4 play.m3u8-address out-dir
//   rich.mkv: 120 s, 1280×720, two audio tracks, a text subtitle track of 2 s lines ("Line n"), three chapters
NSApplication.shared.setActivationPolicy(.prohibited)
UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName)
PlayerView.startMuted = true; PlayerView.noSystemUI = true; AirPlaySession.loopbackOnly = true; PlayerView.homeDelay = 0.4
Library.testFile = FileManager.default.temporaryDirectory.appendingPathComponent("libtest-\(getpid()).json")
let a = Array(CommandLine.arguments.dropFirst()), mkv = URL(fileURLWithPath: a[0]), mp4 = URL(fileURLWithPath: a[1])
let out = URL(fileURLWithPath: a[3]); Screenshot.folder = out
var fails = 0
func check(_ ok: Bool, _ t: String) { print(ok ? "ok  " : "FAIL", t); if !ok { fails += 1 } }
func wait(_ s: Double = 15, _ c: () -> Bool) -> Bool { let e = CACurrentMediaTime() + s; while !c() { if CACurrentMediaTime() > e { return false }; spin(0.03) }; return true }
func open(_ u: [URL]) -> PlayerWindowController { let w = PlayerWindowController(urls: u); _ = adopt(w.window!); check(wait { w.view.backend != nil }, "opens \(u[0].lastPathComponent)"); spin(0.8); return w }
func served(_ w: PlayerWindowController) -> AVPlayerPlayback? { (w.view.backend as? AVPlayerPlayback).flatMap { $0.served ? $0 : nil } }
func send(_ w: PlayerWindowController) { w.view.showAirPlay(); check(wait { served(w) != nil }, "sent as a stream"); _ = wait { served(w)?.player.currentItem?.status == .readyToPlay }; spin(1) }
func home(_ w: PlayerWindowController) { PlayerView.treatAsExternal = true; w.view.airPlayChanged(); spin(0.3); PlayerView.treatAsExternal = false; w.view.airPlayChanged(); check(wait { w.view.backend is NativePlayback }, "home again"); spin(0.8) }
func report(_ v: PlayerView) -> String { var t = ""; Task { @MainActor in t = await v.reportText() }; _ = wait { !t.isEmpty }; return t }
func rows(_ t: String) -> [String] { t.components(separatedBy: "\n").filter { !$0.contains("Speed:") && !$0.contains("Player:") && !$0.contains("Decod") && !$0.contains("Picture:") } }

print("-- volume and mute"); do {
    LastVolume.value = 1
    let w = open([mkv]); w.view.setVolumeForTest(1.5); w.view.backend?.isMuted = true
    check(w.view.volumeForTest == 1.5, "150 % in FFWD's own player")
    send(w); print("     while sent: \(w.view.volumeForTest), cap \(w.view.volumeCap), muted \(w.view.backend?.isMuted ?? false)")
    home(w); check(w.view.volumeForTest == 1.5, "150 % again after AirPlay: \(w.view.volumeForTest), LastVolume \(LastVolume.value)"); check(w.view.backend?.isMuted == true, "still muted"); w.close()
    let p = open([mkv, mp4]); print("     order", p.items.map(\.lastPathComponent)); p.view.setVolumeForTest(1.5); if served(p) == nil, p.view.nowURL?.pathExtension != "mkv" { p.play(1); spin(1.5); p.view.setVolumeForTest(1.5) }
    send(p); p.play(p.items.firstIndex { $0.pathExtension == "mp4" }!); spin(2); check(p.view.volumeForTest == 1.5, "150 % in the MP4 after a sent MKV: \(p.view.volumeForTest) on \(type(of: p.view.backend!))"); p.close()
    let m = open([mp4]); m.view.setVolumeForTest(1.5); m.reopenAV(.airPlay); _ = wait { m.view.backend is AVPlayerPlayback }; spin(1); check(m.view.volumeForTest == 1.5 && served(m) == nil, "an MP4 on AVPlayer keeps 150 % and no server: \(m.view.volumeForTest), \(AirPlaySession.live.value)"); m.close()
    LastVolume.value = 1
}
print("-- everything else, while sent"); do {
    let w = open([mkv]); w.view.remote(.seek(20)); spin(1); w.view.chooseCaptionsForTest(0, nil); spin(0.5)
    let caps = w.view.captionTitlesForTest, names = w.view.audioNames, ch = w.view.chapters.map(\.title), before = rows(report(w.view))
    SeekWave.set(true, sound: false); spin(2)
    send(w); let av = served(w)!
    check(w.view.captionTitlesForTest == caps && w.view.captionChoiceForTest == 0, "subtitles: \(w.view.captionTitlesForTest), chosen \(w.view.captionChoiceForTest.map(String.init) ?? "none")")
    check(wait(4) { w.view.captionShown }, "a subtitle shows"); let line = Int(w.view.nowTime) / 2
    check(w.view.captionAttributedForTest.string.contains("Line \(line)") || w.view.captionAttributedForTest.string.contains("Line \(line - 1)"), "the right one at \(w.view.nowTime): \(w.view.captionAttributedForTest.string)")
    check(w.view.audioNames == names && w.view.chapters.map(\.title) == ch && ch.count == 3, "audio tracks \(names) and chapters \(ch)")
    let after = rows(report(w.view)); let diff = Set(before).symmetricDifference(after); check(diff.isEmpty, "info lists the same: \(diff)")
    w.view.setInfoForTest(true); spin(1); check(w.view.frameOrdinal != nil, "frame row \(w.view.frameOrdinal ?? -1)"); w.view.setInfoForTest(false)
    let bar = Mirror(reflecting: w.view).children.first { $0.label == "controls" }?.value as? ControlBar
    check(wait(8) { (bar?.scrubber.wave?.contains { $0 > 0 }) == true }, "waveform drawn: \(bar?.scrubber.wave?.count ?? -1) bins"); SeekWave.set(false, sound: false)
    w.view.remote(.pause); spin(0.8); let t = w.view.nowTime; let old = Set((try? FileManager.default.contentsOfDirectory(atPath: out.path)) ?? []); w.view.takeScreenshot()
    check(wait { Set((try? FileManager.default.contentsOfDirectory(atPath: out.path)) ?? []).subtracting(old).contains { $0.hasSuffix("png") } }, "screenshot at \(t)")
    spin(5); check(!av.isSuspended && av.player.currentItem != nil && !w.view.isPlayingNow, "idle 5 s paused: the item is kept"); av.player.rate = 1; spin(1.5); check(w.view.nowTime > t + 0.8 && w.view.clockRunning, "played from outside: the clock goes on \(t) -> \(w.view.nowTime)")
    w.view.clickBarForTest(0.5); spin(1.5); check(abs(w.view.nowTime - 61) < 3, "a click on the bar's middle: \(w.view.nowTime)")
    w.view.savePosition(); check(abs((PlaybackMemory.position(for: mkv, duration: 120) ?? -1) - w.view.nowTime) < 1, "place kept under the file: \(PlaybackMemory.position(for: mkv, duration: 120) ?? -1)")
    Library.shared.add([w.view.nowURL!]); check(w.view.nowURL == mkv, "the Library gets the file")
    w.close(); check(wait(3) { AirPlaySession.live.value == 0 }, "no server")
    let r = open([mkv]); spin(1); check(r.view.nowTime > 58 && r.view.backend is NativePlayback, "opened again: resumes at \(r.view.nowTime) in FFWD's own player"); r.close(); PlaybackMemory.clear()
}
print("-- idle trim in FFWD's own player"); do {
    let w = open([mkv]); w.view.remote(.seek(10)); spin(1); w.view.remote(.pause); check(wait(8) { w.view.backend?.isSuspended == true }, "a paused MKV is trimmed"); w.view.remote(.play); spin(1.5); check(w.view.backend?.isPlaying == true, "and plays on"); w.close(); PlaybackMemory.clear()
    let m = open([mp4]); m.reopenAV(.airPlay); _ = wait { m.view.backend is AVPlayerPlayback }; spin(1); m.view.remote(.pause); check(wait(8) { m.view.backend?.isSuspended == true }, "a paused MP4 on AVPlayer, on no screen, is trimmed as before"); m.close(); PlaybackMemory.clear()
}
print("-- no window controller (Quick Look)"); do {
    for u in [mkv, mp4] {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 360), styleMask: .borderless, backing: .buffered, defer: false); w.isReleasedWhenClosed = false; _ = adopt(w)
        let v = PlayerView(frame: w.contentView!.bounds); w.contentView!.addSubview(v); v.load(u)
        check(wait { v.backend != nil }, "\(u.lastPathComponent) opens"); spin(1.5); let t = v.nowTime
        check(v.backend is NativePlayback && t > 0.5, "plays at \(t)")
        print("     AirPlay button offered: \(v.airPlayOfferShown)"); v.showAirPlay(); spin(1); check(v.backend is NativePlayback && AirPlaySession.live.value == 0 && v.nowTime > t, "the AirPlay key changes nothing: '\(v.statusTextForTest)'")
        v.teardown(); w.orderOut(nil); PlaybackMemory.clear()
    }
}
print("-- web stream"); do {
    let w = open([URL(string: a[2])!]); let av = w.view.backend as? AVPlayerPlayback
    check(av?.isStream == true && av?.served == false && av?.maxHeight == StreamQuality.height && w.view.volumeCap == 1, "a web stream: quality button \(av?.isStream ?? false), volume cap \(w.view.volumeCap)")
    w.view.setVolumeForTest(1.5); check(w.view.volumeForTest == 1, "stays at 100 %"); check(wait(6) { (av?.currentSeconds ?? 0) > 1 }, "plays"); w.close()
}
print(fails == 0 ? "ALL PASS" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)

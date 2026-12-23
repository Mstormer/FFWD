// AirPlay in the app at awkward moments:  airmendtest MODE FILES…   (clips: Bench/airmendtest/clips.sh FOLDER)
//   plans FILE…             what each file's plan is and what a press does      names two.ts        the Audio menu, here and on the TV
//   mendaudio bad2.mkv      a track that can't be sent, picked while another stream is being made      mendtrack two.ts   one that can
//   mendtext subs.mkv       subtitles turned on meanwhile     tvmenu subs.mkv   one picked in the TV's own menu
//   badnext subs.mkv FILE   the next video can't be sent      ownsubs av1sub.mp4   an MP4's own subtitles      storm FILE…   at random
import AppKit
import AVFoundation
NSApplication.shared.setActivationPolicy(.prohibited)
UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName)
PlayerView.startMuted = true; PlayerView.noSystemUI = true; AirPlaySession.loopbackOnly = true; PlayerView.homeDelay = 0.4
Library.testFile = FileManager.default.temporaryDirectory.appendingPathComponent("libtest-\(getpid()).json")
setvbuf(stdout, nil, _IOLBF, 0)
var fails = 0
func check(_ ok: Bool, _ t: String) { print(ok ? "ok  " : "FAIL", t); if !ok { fails += 1 } }
func rest(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
func wait(_ s: Double = 20, _ c: () -> Bool) -> Bool { let e = CACurrentMediaTime() + s; while !c() { if CACurrentMediaTime() > e { return false }; rest(0.03) }; return true }
var told: [String] = []
func served(_ wc: PlayerWindowController) -> AVPlayerPlayback? { (wc.view.backend as? AVPlayerPlayback).flatMap { $0.served ? $0 : nil } }
func kind(_ wc: PlayerWindowController) -> String { served(wc).map { "served(\($0.session!.stream.converted ? "converted" : "copied"))" } ?? wc.view.backend.map { "\(type(of: $0))" } ?? "none" }
func open(_ u: [URL]) -> PlayerWindowController {
    let w = PlayerWindowController(urls: u); told = []
    Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak w] t in guard let w else { t.invalidate(); return }; let s = w.view.statusTextForTest; if !s.isEmpty, told.last != s { told.append(s) } }
    check(wait { w.view.backend != nil }, "opens \(u[0].lastPathComponent)"); rest(0.8); return w
}
func shut(_ wc: PlayerWindowController) { PlayerView.treatAsExternal = false; wc.close(); PlaybackMemory.clear(); check(wait(5) { AirPlaySession.live.value == 0 }, "no server left: \(AirPlaySession.live.value)") }
func on(_ wc: PlayerWindowController) { PlayerView.treatAsExternal = true; wc.view.airPlayChanged(); rest(0.6) }
let args = Array(CommandLine.arguments.dropFirst()), u = args.dropFirst().map { $0.hasPrefix("http") ? URL(string: $0)! : URL(fileURLWithPath: $0) }
AirSubtitles.countHere = true
switch args[0] {
case "plans":                                             // what each file's plan is, and what a press does
    for f in u {
        var p: AirPlayPlan?; Task { p = await PlayerView.airPlan(of: f, ff: false) }; _ = wait { p != nil }
        let wc = open([f]); let home = kind(wc); rest(1.5); let offer = wc.view.airPlayOfferShown; told = []
        wc.view.showAirPlay(); _ = wait(6) { wc.view.backend is AVPlayerPlayback && !(home == "AVPlayerPlayback") }; rest(1.5)
        let item = (wc.view.backend as? AVPlayerPlayback)?.player.currentItem
        print("ROW \(f.lastPathComponent): plan \(p!), home \(home), button \(offer), after a press \(kind(wc)), item \((item?.asset as? AVURLAsset)?.url.lastPathComponent ?? "-") tracks \(item?.tracks.compactMap { $0.assetTrack?.mediaType.rawValue } ?? []), said \(told)")
        shut(wc)
    }
case "mendaudio":                                         // another stream is being made; a track that can't be sent is picked meanwhile
    let wc = open([u[0]]); wc.view.showAirPlay(); check(wait { served(wc)?.isPlaying == true }, "sent"); on(wc); PlayerView.stuckAfter = 4; wc.view.airPlayChanged()
    let first = served(wc)!.session!
    first.stream.onTrouble?(.smaller); while !wc.view.airSmall { RunLoop.main.run(until: Date().addingTimeInterval(0.0005)) }
    wc.view.selectAudioTrack(1); rest(4); print("   said \(told), \(kind(wc))")
    check(served(wc) == nil || served(wc)!.session !== first, "the stream that couldn't go on was replaced, or came home")
    served(wc)?.onFail?(); rest(1); (wc.view.backend as? AVPlayerPlayback)?.session?.end(); wc.view.remote(.seek(400)); let ok = wait(20) { served(wc) == nil && wc.view.backend != nil }
    check(ok, "and when its item then fails it comes home: \(kind(wc)), at \(wc.view.nowTime)"); shut(wc)
case "mendtrack":                                         // a track that can be sent, picked just before and while another stream is being made
    for before in [true, false] {
        let wc = open([u[0]]); wc.view.showAirPlay(); check(wait { served(wc)?.isPlaying == true }, "sent"); on(wc)
        let first = served(wc)!.session!, was = first.stream.chosen!, want = 1 - was
        if before { wc.view.selectAudioTrack(want); first.stream.onTrouble?(.smaller) } else { first.stream.onTrouble?(.smaller); while !wc.view.airSmall { RunLoop.main.run(until: Date().addingTimeInterval(0.0005)) }; wc.view.selectAudioTrack(want) }
        check(wait(25) { served(wc)?.session !== first && served(wc)?.session?.stream.chosen == want && served(wc)?.isPlaying == true && AirPlaySession.live.value == 1 } && wc.view.chosenAudio == want, "\(before ? "just before" : "meanwhile"): track \(served(wc)?.session?.stream.chosen ?? -1) on the TV, \(wc.view.chosenAudio ?? -1) in the menu"); shut(wc)
    }
case "mendtext":                                          // subtitles turned on while another stream is being made
    let wc = open([u[0]]); _ = wait { wc.view.captionTitlesForTest.count >= 2 }; wc.view.chooseCaptionsForTest(nil, nil); wc.view.showAirPlay(); check(wait { served(wc)?.isPlaying == true }, "sent"); _ = wait { wc.view.captionTitlesForTest.count >= 2 }; on(wc)
    let av = served(wc)!, first = av.session!
    first.stream.onTrouble?(.smaller); while !wc.view.airSmall { RunLoop.main.run(until: Date().addingTimeInterval(0.0005)) }
    wc.view.chooseCaptionsForTest(0, nil); check(wait { served(wc)?.session !== first && served(wc)?.isPlaying == true }, "another stream"); rest(4)
    check(wc.view.captionChoiceForTest == 0 && served(wc)?.streamText != nil, "chosen \(wc.view.captionChoiceForTest ?? -1), on the TV \(served(wc)?.streamText.map(String.init) ?? "nothing")"); shut(wc)
case "badnext":                                           // playlist on the TV; the next one can't be made into a stream
    let wc = open(Array(u)); let a = wc.items.firstIndex(of: u[0])!, b = wc.items.firstIndex(of: u[1])!
    wc.play(a); _ = wait { wc.view.backend != nil }; rest(0.8); wc.view.showAirPlay(); check(wait { served(wc)?.isPlaying == true }, "sent"); on(wc); let p = served(wc)!.player
    AirPlaySession.converter = { _, _, _, _ in .failure(.message("This Mac can't convert this video fast enough for AirPlay")) }
    told = []; wc.play(b); _ = wait { wc.view.backend != nil }; rest(2)
    let raw = (p.currentItem?.asset as? AVURLAsset)?.url
    check(served(wc) == nil && wc.view.backend != nil && (wc.view.backend as? AVPlayerPlayback)?.player !== p && p.currentItem == nil, "plays here: \(kind(wc)), the TV's player has \(raw?.lastPathComponent ?? "nothing"), said \(told)"); shut(wc)
case "ownsubs":                                           // a converted MP4's own text track
    let wc = open([u[0]]); _ = wait(6) { !wc.view.captionTitlesForTest.isEmpty }; print("   home \(kind(wc)), texts \(wc.view.captionTitlesForTest)"); wc.view.chooseCaptionsForTest(0, nil); told = []
    // as from a playlist on a TV: the file opened with the TV's player
    wc.view.showAirPlay(); rest(3); print("   a press: \(kind(wc)), item \(((wc.view.backend as? AVPlayerPlayback)?.player.currentItem?.asset as? AVURLAsset)?.url.lastPathComponent ?? "-")")
    wc.reopenAV(.airPlay); _ = wait { wc.view.backend != nil }; rest(3); on(wc); rest(1)
    print("   opened for the TV: \(kind(wc)), texts \(wc.view.captionTitlesForTest), chosen \(wc.view.captionChoiceForTest ?? -1), in the stream \(served(wc)?.session?.stream.subtitles.count ?? -1), said \(told)")
    let v = wc.view; PlayerView.treatAsExternal = false; wc.view.airPlayChanged(); _ = wait { wc.view !== v && wc.view.backend != nil }; rest(2)
    check(wc.view.captionChoiceForTest != nil, "home again \(kind(wc)): texts \(wc.view.captionTitlesForTest), chosen \(wc.view.captionChoiceForTest ?? -1)"); shut(wc)
case "tvmenu", "tvmenu2":                                            // delay set with subtitles off, then one picked in the TV's own menu
    let wc = open([u[0]]); _ = wait { wc.view.captionTitlesForTest.count >= 2 }; wc.view.chooseCaptionsForTest(0, nil); wc.view.run(.subtitleDelayLater, value: 5); wc.view.chooseCaptionsForTest(nil, nil); wc.view.showAirPlay(); check(wait { served(wc)?.isPlaying == true }, "sent"); _ = wait { wc.view.captionTitlesForTest.count >= 2 }; on(wc)
    if args[0] == "tvmenu2" { wc.view.chooseCaptionsForTest(1, nil); rest(1); wc.view.chooseCaptionsForTest(nil, nil); rest(1) }      // FFWD has had one on before
    rest(1); let av = served(wc)!, s = av.session!.stream.subtitles
    var g: AVMediaSelectionGroup?; Task { @MainActor in g = try? await av.player.currentItem!.asset.loadMediaSelectionGroup(for: .legible) }; _ = wait { g != nil }; rest(2.2)
    av.player.currentItem!.select(g!.options[0], in: g!); check(wait(6) { wc.view.captionChoiceForTest != nil }, "FFWD follows: \(wc.view.captionChoiceForTest ?? -1); the player has \(av.player.currentItem!.currentMediaSelection.selectedMediaOption(in: g!)?.displayName ?? "none")"); rest(1)
    let t = String(decoding: s.respond("t0-0.vtt", fromHere: true)!.data, as: UTF8.self).components(separatedBy: "\n\n").dropFirst().first ?? ""
    print("   the TV's first cue: \(t.replacingOccurrences(of: "\n", with: " / "))"); check(t.hasPrefix("00:00:05"), "with the 5 s delay FFWD shows"); wc.view.run(.resetSubtitleDelay); shut(wc)
case "names":                                             // the Audio menu, here and on the TV
    let wc = open([u[0]]); rest(1.5); func menu() -> [String] { let m = wc.view.subtitlesMenuTitlesForTest; return m.firstIndex(of: "Audio").map { Array(m[$0...]) } ?? [] }
    let here = menu(); wc.view.showAirPlay(); check(wait { served(wc)?.isPlaying == true }, "sent"); let there = menu(); check(here == there, "Audio menu here \(here), on the TV \(there)"); shut(wc)
case "cost":                                              // what the look at a file's plan costs an ordinary opening
    let wc = open([u[0]]); rest(0.2); print("   opened \(kind(wc)) at \(Date().timeIntervalSince1970)"); if CommandLine.arguments.contains("press") {}; rest(6); print("   button \(wc.view.airPlayOfferShown)"); shut(wc)
    if u[0].isFileURL { var p: AirPlayPlan?; let t = CACurrentMediaTime(); Task { p = await PlayerView.airPlan(of: u[0], ff: false) }; _ = wait { p != nil }; print("   plan \(p!) in \(CACurrentMediaTime() - t) s") }
case "storm":                                             // random ways in and out, seed as the last argument's file name is ignored
    struct G: RandomNumberGenerator { var s: UInt64; mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s ^ (s >> 29) } }
    var g = G(s: UInt64(ProcessInfo.processInfo.environment["SEED"] ?? "1")!); let wc = open(Array(u)); let end = CACurrentMediaTime() + 70; var log: [String] = []
    while CACurrentMediaTime() < end {
        let k = Int.random(in: 0..<14, using: &g); log.append("\(k)")
        switch k {
        case 0, 1: wc.play(Int.random(in: 0..<wc.items.count, using: &g))
        case 2, 3, 4: wc.view.showAirPlay()
        case 5, 6: PlayerView.treatAsExternal = true; wc.view.airPlayChanged()
        case 7: PlayerView.treatAsExternal = false; wc.view.airPlayChanged()
        case 8: wc.view.remote(.seek(Double.random(in: 0...40, using: &g)))
        case 9: if wc.view.backend != nil { let n = wc.view.captionTitlesForTest.count; wc.view.chooseCaptionsForTest(n > 0 ? Int.random(in: 0..<n, using: &g) : nil, nil) }
        case 10: served(wc)?.session?.stream.onTrouble?(.smaller)
        case 11: served(wc)?.session?.stream.onTrouble?(.convert)
        case 12: wc.view.selectAudioTrack(Int.random(in: 0...1, using: &g))
        default: served(wc)?.onFail?()
        }
        rest(Double.random(in: 0...1.2, using: &g))
    }
    print("   \(log.count) actions"); PlayerView.treatAsExternal = false
    _ = wait(10) { wc.view.backend != nil }; wc.play(0, autoplay: true); _ = wait { wc.view.backend != nil }; rest(1.5); if served(wc) == nil { wc.view.showAirPlay() }; check(wait(25) { served(wc)?.isPlaying == true }, "still goes: \(kind(wc)), said \(told.suffix(3))"); let n = wc.view.nowTime; check(wait(10) { wc.view.nowTime > n + 0.5 }, "plays"); check(wait(6) { AirPlaySession.live.value == 1 }, "one server: \(AirPlaySession.live.value)"); shut(wc)
default: print("?")
}
print(fails == 0 ? "ALL PASS" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)

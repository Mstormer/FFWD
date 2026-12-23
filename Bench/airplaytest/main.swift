// AirPlay for Matroska, all but the TV: the file goes to AVPlayer as a stream and stays the same video in every other way.
//   zsh Bench/airstream/build.sh Bench/airplaytest/airplaytest Bench/airplaytest/main.swift; airplaytest h264-b-aac.mkv hevc-b-ac3.mkv clip.mp4 refused.mkv twotracks.mkv
//   airplaytest routes copy=a.ts convert=b.webm …: every row of the route table, one clip each (`routeChecks`)
//   airplaytest FOLDER: the checks of `appChecks`, on the clips Bench/airplaytest/make-clips.sh makes there
import AppKit
import AVFoundation
NSApplication.shared.setActivationPolicy(.prohibited)
UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName)
PlayerView.startMuted = true; PlayerView.noSystemUI = true; AirPlaySession.loopbackOnly = true; PlayerView.homeDelay = 0.4
Library.testFile = FileManager.default.temporaryDirectory.appendingPathComponent("libtest-\(getpid()).json")
var fails = 0; setvbuf(stdout, nil, _IOLBF, 0)
func check(_ ok: Bool, _ t: String) { print(ok ? "ok  " : "FAIL", t); if !ok { fails += 1 } }
func wait(_ s: Double = 15, _ c: () -> Bool) -> Bool { let e = CACurrentMediaTime() + s; while !c() { if CACurrentMediaTime() > e { return false }; spin(0.03) }; return true }
let a = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
var told = ""                                                     // the last message, also once it has faded
func ready(_ wc: PlayerWindowController) -> Bool { wait { wc.view.backend != nil } && { spin(0.6); return true }() }
func served(_ wc: PlayerWindowController) -> AVPlayerPlayback? { (wc.view.backend as? AVPlayerPlayback).flatMap { $0.served ? $0 : nil } }
func open(_ u: [URL]) -> PlayerWindowController { let w = PlayerWindowController(urls: u); told = ""; Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak w] t in guard let w else { t.invalidate(); return }; let s = w.view.statusTextForTest; if !s.isEmpty { told = s } }; check(ready(w), "opens \(u[0].lastPathComponent)"); return w }

/// Files FFmpeg reads, subtitles on the TV, a stream that has to be made again, and the clock: `airplaytest FOLDER` with subs.mkv (text tracks One
/// and Two, "One 12 …" at 12 s), subs.en.srt, film.ts + film.srt, cut.ts, film.avi, asp.avi, prores.mov (Bench/airplaytest/make-clips.sh).
func appChecks(_ d: URL) {
    func u(_ n: String) -> URL { d.appendingPathComponent(n) }
    func shown(_ av: AVPlayerPlayback) -> String {                  // the text on in the player, by its slot's name
        guard let i = av.player.currentItem else { return "?" }; var r: String?
        Task { @MainActor in let g = try? await i.asset.loadMediaSelectionGroup(for: .legible); guard let o = g.flatMap({ i.currentMediaSelection.selectedMediaOption(in: $0) }) else { r = "off"; return }; r = (try? await AVMetadataItem.metadataItems(from: o.commonMetadata, filteredByIdentifier: .commonIdentifierTitle).first?.load(.stringValue)) ?? o.displayName }; _ = wait(5) { r != nil }; return r ?? "?" }
    func said(_ s: String) -> Bool { wait(4) { told == s } }
    var wc: PlayerWindowController!
    print("-- subtitles on the TV (pretended)"); do {
        AirSubtitles.countHere = true; PlayerView.tvPatience = (0.3, 2); PlayerView.tvTexts = [:]
        wc = open([u("subs.mkv")]); _ = wait { wc.view.captionTitlesForTest.count == 3 }; print("    listed", wc.view.captionTitlesForTest); let own = wc.view.captionTitlesForTest
        let one = own.firstIndex { $0.contains("One") }!, two = own.firstIndex { $0.contains("Two") }!, side = own.firstIndex { $0.contains("subs.en.srt") }!
        wc.view.chooseCaptionsForTest(one, nil); wc.view.remote(.seek(100)); spin(1); wc.view.showAirPlay(); guard wait(15, { served(wc)?.isPlaying == true }) else { check(false, "sent: '\(told)'"); return }; let av = served(wc)!; let s = av.session!.stream.subtitles
        spin(1); check(s.count == 3 && wc.view.captionTitlesForTest == own, "all three texts in the stream, none listed twice: \(s.count) \(wc.view.captionTitlesForTest)"); check(av.streamText == nil && shown(av) == "off" && wc.view.captionShown, "not on a TV yet: FFWD draws, the player doesn't")
        let since = CACurrentMediaTime(); PlayerView.treatAsExternal = true; wc.view.airPlayChanged(); spin(1); check(av.streamText == s.count - 3 + one && shown(av).contains("One"), "on the TV: \(shown(av))"); check(s.fetchedElsewhere(since: since), "its text is fetched")
        var r = SystemRandomNumberGenerator(), item = av.player.currentItem
        for k in 0..<30 { switch Int.random(in: 0..<6, using: &r) { case 0: wc.view.chooseCaptionsForTest(nil, nil); case 1: wc.view.chooseCaptionsForTest(one, two); case 2: wc.view.chooseCaptionsForTest(two, nil); case 3: wc.view.chooseCaptionsForTest(side, one); default: wc.view.run(k % 2 == 0 ? .subtitleDelayLater : .subtitleDelayEarlier, value: 0.1) }; spin(Double.random(in: 0.01...0.4, using: &r)) }
        wc.view.chooseCaptionsForTest(two, one); wc.view.run(.resetSubtitleDelay); wc.view.run(.subtitleDelayLater, value: 0.7); spin(1.5)
        func body(_ n: Int) -> String { String(decoding: s.respond("t\(av.streamText ?? 9)-\(n).vtt", fromHere: true)?.data ?? Data(), as: UTF8.self) }
        check(shown(av).contains("Two") && av.player.currentItem === item, "30 random changes end on the right text, in the same item: \(shown(av))"); check(body(2).contains("00:02:00.700 --> 00:02:02.300\nOne 120 &amp;") || body(2).contains("One 120 &amp;\nTwo 120 &amp;"), "with the second track and the delay: \(body(2).components(separatedBy: "\n\n").dropFirst(1).prefix(3).joined(separator: " | ").replacingOccurrences(of: "\n", with: "/"))")
        check(PlayerView.tvTexts[""] == nil, "a TV that asks again needs no fresh item"); wc.view.chooseCaptionsForTest(nil, nil); spin(0.5); check(av.streamText == nil && shown(av) == "off", "off")
        // paused, then a file dropped on the video: a fresh item, same place, still paused
        wc.view.remote(.pause); spin(0.5); let at = wc.view.nowTime; try? FileManager.default.copyItem(at: u("Two.srt"), to: d.appendingPathComponent("dropped-\(getpid()).srt")); let drop = d.appendingPathComponent("dropped-\(getpid()).srt")
        wc.view.addSubtitleFiles([drop]); check(wait(6) { av.player.currentItem !== item && av.player.currentItem?.status == .readyToPlay } , "a new subtitle file: a fresh item"); spin(1); check(shown(av).contains("dropped") && abs(wc.view.nowTime - at) < 0.05 && !av.isPlaying && !wc.view.isPlayingNow, "on, at \(wc.view.nowTime) (was \(at)), still paused: \(shown(av))")
        try? FileManager.default.trashItem(at: drop, resultingItemURL: nil); wc.view.remote(.play); spin(1); check(av.isPlaying, "plays on")
        // a TV that never asks
        AirSubtitles.countHere = false; PlayerView.tvTexts = [:]; item = av.player.currentItem; wc.view.chooseCaptionsForTest(one, nil); check(wait(12) { PlayerView.tvTexts[""] == .fresh && av.player.currentItem !== item }, "it doesn't come for the text: a fresh item"); check(wait(12) { PlayerView.tvTexts[""] == .never } && said(L("Subtitles show on the Mac, not on the TV")), "still not: said so, '\(told)'"); spin(0.5); check(av.streamText == nil && av.isPlaying && wait(3) { wc.view.captionShown }, "the Mac's stay, and it plays on"); item = av.player.currentItem
        wc.view.chooseCaptionsForTest(two, nil); spin(2.5); check(av.player.currentItem === item && av.streamText == nil, "and it isn't tried again")
        PlayerView.tvTexts = [:]; AirSubtitles.countHere = true; wc.view.chooseCaptionsForTest(one, nil); spin(0.5); PlayerView.treatAsExternal = false; PlayerView.homeDelay = 5; wc.view.airPlayChanged(); spin(0.5); check(av.streamText == nil && shown(av) == "off", "off the TV: the player's text goes at once"); PlayerView.homeDelay = 0.4
        // the clock: FFWD's time is 0.5 s ahead of the player's
        av.offset = 0.5; var done = false; av.seek(to: 200) { _ in done = true }; _ = wait { done }; check(abs(av.player.currentTime().seconds - 199.5) < (av.isPlaying ? 0.3 : 0.01) && abs(av.currentSeconds - 200) < 0.3, "offset: film 200 is item \(av.player.currentTime().seconds)"); done = false; av.seek(to: 0.2) { _ in done = true }; check(wait { done }, "before the first picture: the start"); av.offset = 0
        wc.close(); PlaybackMemory.clear(); check(wait(3) { AirPlaySession.live.value == 0 }, "no server")
    }
    print("-- a stream that can't go on"); do {
        wc = open([u("subs.mkv")]); _ = wait { wc.view.captionTitlesForTest.count == 3 }; wc.view.chooseCaptionsForTest(1, 0); wc.view.run(.resetSubtitleDelay); wc.view.run(.subtitleDelayLater, value: 0.7)
        wc.view.remote(.seek(100)); spin(1); wc.view.showAirPlay(); _ = wait { served(wc)?.isPlaying == true }; PlayerView.treatAsExternal = true; wc.view.airPlayChanged(); spin(0.5); let av = served(wc)!, p = av.player, first = av.session!
        first.stream.onTrouble?(.smaller); check(wait { served(wc)?.session !== first && served(wc)?.isPlaying == true }, "smaller: another stream"); check(served(wc)?.player === p && wait(4) { wc.view.nowTime > 100 } && wc.view.nowTime < 112 && AirPlaySession.live.value == 1 && wc.view.airSmall, "same player, at \(wc.view.nowTime), one server")
        let t = av.streamText.flatMap { av.session?.stream.subtitles.respond("t\($0)-2.vtt", fromHere: true)?.data }.map { String(decoding: $0, as: UTF8.self) } ?? ""; check(shown(av) == "Two" && t.contains("00:02:01.000 --> 00:02:02.300\nOne 120 &amp;\nTwo 120 &amp;"), "its subtitles too: \(shown(av)), with the second track and the delay\(t.contains("Two 120") ? "" : ": " + t.prefix(200).debugDescription + " slot \(av.streamText ?? -1)")"); wc.view.run(.resetSubtitleDelay)
        // the item fails while the next stream is being made
        PlayerView.treatAsExternal = false; wc.close(); PlaybackMemory.clear(); wc = open([u("subs.mkv")]); wc.view.remote(.seek(100)); spin(1); wc.view.showAirPlay(); _ = wait { served(wc)?.isPlaying == true }; PlayerView.treatAsExternal = true; wc.view.airPlayChanged(); let b = served(wc)!, was = b.session!
        b.session!.stream.onTrouble?(.smaller); while !wc.view.airSmall { RunLoop.main.run(until: Date().addingTimeInterval(0.0002)) }; b.onFail?(); var low = 1e9
        check(wait { low = min(low, wc.view.nowTime); return b.session !== was && b.isPlaying } && { spin(1); return served(wc) === b }() && low > 99.9, "broke meanwhile: stays on the TV, at \(wc.view.nowTime), never below \(low), '\(told)'")
        served(wc)?.session?.stream.onTrouble?(.smaller); check(wait { wc.view.backend is NativePlayback } && wait { wc.view.nowTime > 100 } && wc.view.isPlayingNow, "a second time it comes home, at \(wc.view.nowTime), '\(told)'"); PlayerView.treatAsExternal = false
        if !AirPlayPlan.canConvert { wc.view.showAirPlay(); _ = wait { served(wc)?.isPlaying == true }; served(wc)?.session?.stream.onTrouble?(.convert); check(wait { wc.view.backend is NativePlayback }, "a copy that can't go on, with no converter: home") }
        wc.close(); PlaybackMemory.clear(); check(wait(3) { AirPlaySession.live.value == 0 }, "no server")
    }
    print("-- files FFmpeg reads"); for n in ["film.ts", "cut.ts", "film.avi"] where FileManager.default.fileExists(atPath: u(n).path) {      // cut.ts starts between two key pictures
        wc = open([u(n)]); let d = wc.view.nowDuration; check(wait(8) { wc.view.airPlayOfferShown }, "\(n): an AirPlay button (\(type(of: wc.view.backend!)))"); wc.view.remote(.seek(60)); spin(1); wc.view.showAirPlay(); guard wait(15, { served(wc)?.isPlaying == true }) else { check(false, "\(n) sent: '\(told)'"); wc.close(); continue }
        let av = served(wc)!; spin(1); check(wc.view.nowTime > 60 && wc.view.nowTime < 66 && abs(wc.view.nowDuration - d) < 0.2, "same place and length: \(wc.view.nowTime), \(wc.view.nowDuration) and \(d), offset \(av.offset)"); let m = av.player.currentTime().seconds; spin(2); check(av.player.currentTime().seconds > m + 1.5, "plays")
        check(av.player.currentItem?.tracks.contains { $0.assetTrack?.mediaType == .audio || $0.currentVideoFrameRate > 0 } == true, "tracks: \(av.player.currentItem?.tracks.map { $0.assetTrack?.mediaType.rawValue ?? "?" } ?? [])")
        if n == "film.ts" { check(av.session!.stream.subtitles.count == 1, "the SRT beside it goes along") }
        PlayerView.treatAsExternal = true; wc.view.airPlayChanged(); wc.view.remote(.pause); spin(0.7); let at = wc.view.nowTime; PlayerView.treatAsExternal = false; wc.view.airPlayChanged(); check(wait { !(wc.view.backend is AVPlayerPlayback) && wc.view.backend != nil } && wait(4) { abs(wc.view.nowTime - at) < 0.035 }, "home within a frame: \(wc.view.nowTime), was \(at)"); wc.close(); PlaybackMemory.clear(); check(wait(3) { AirPlaySession.live.value == 0 }, "no server")
    }
    print("-- straight onto the TV from the playlist"); do {
        wc = open([u("film.ts"), u("subs.mkv")]); wc.play(wc.items.firstIndex { $0.lastPathComponent == "subs.mkv" }!); _ = ready(wc); wc.view.showAirPlay(); _ = wait { served(wc)?.isPlaying == true }; PlayerView.treatAsExternal = true; wc.view.airPlayChanged(); let p = served(wc)?.player
        wc.play(wc.items.firstIndex { $0.lastPathComponent == "film.ts" }!); check(wait { served(wc)?.player === p && served(wc)?.isPlaying == true }, "MKV then TS: the same player"); check(served(wc)?.session?.stream.subtitles.count == 1, "with its text from the start"); PlayerView.treatAsExternal = false; wc.close(); PlaybackMemory.clear(); check(wait(3) { AirPlaySession.live.value == 0 }, "no server")
    }
    print("-- what has to be converted"); for n in ["asp.avi", "prores.mov"] {
        wc = open([u(n)]); spin(2.5); wc.view.showAirPlay()
        if AirPlayPlan.canConvert { check(wait(20) { served(wc)?.isPlaying == true } && wait(6) { wc.view.nowTime > 3 }, "\(n) converted, at \(wc.view.nowTime)") }
        else { spin(1.5); check(!(wc.view.backend is AVPlayerPlayback) && !told.isEmpty && AirPlaySession.live.value == 0, "\(n) refused in words: '\(told)'") }
        wc.close(); PlaybackMemory.clear(); check(wait(3) { AirPlaySession.live.value == 0 }, "no server")
    }
    print("-- subtitles beside an MP4 stay here"); do {
        let mp4 = u("beside.mp4"); if FileManager.default.fileExists(atPath: mp4.path) { wc = open([mp4]); _ = wait { !wc.view.captionTitlesForTest.isEmpty }; wc.view.chooseCaptionsForTest(0, nil); wc.view.showAirPlay(); _ = wait { wc.view.backend is AVPlayerPlayback }; spin(1); PlayerView.treatAsExternal = true; (wc.view.backend as? AVPlayerPlayback)?.onExternalChange?(); check(said(L("Subtitles show on the Mac, not on the TV")), "said: '\(wc.view.statusTextForTest)'"); PlayerView.treatAsExternal = false; wc.close() } }
}
/// A Matroska file at an address: `airplaytest http://127.0.0.1:PORT/subs.mkv` (Bench/rangeserver.py), the same with nothing FFmpeg could copy.
func webChecks(_ u: URL) {
    print("--", u.lastPathComponent, "from an address"); let wc = open([u]); print("    ", type(of: wc.view.backend!), wc.view.nowDuration); check(wait(15) { wc.view.airPlayOfferShown }, "an AirPlay button")
    wc.view.remote(.seek(100)); spin(2); let t0 = CACurrentMediaTime(); wc.view.showAirPlay()
    guard wait(20, { served(wc)?.isPlaying == true }) else { check(false, "sent: '\(told)'"); return }
    let av = served(wc)!; check(wait { wc.view.nowTime > 101 } && wc.view.nowTime < 110, String(format: "sent after %.1f s, plays at %.1f", CACurrentMediaTime() - t0, wc.view.nowTime)); check(av.player.currentItem?.tracks.contains { $0.assetTrack?.mediaType == .audio } == true, "with sound")
    wc.view.remote(.seek(400)); check(wait { wc.view.nowTime > 401 }, "a far seek"); PlayerView.treatAsExternal = true; wc.view.airPlayChanged(); spin(0.5); let at = wc.view.nowTime; PlayerView.treatAsExternal = false; wc.view.airPlayChanged()
    check(wait(20) { wc.view.backend != nil && !(wc.view.backend is AVPlayerPlayback) } && wait { wc.view.nowTime > at - 0.5 }, "home at \(wc.view.nowTime), was \(at)"); wc.close(); PlaybackMemory.clear(); check(wait(4) { AirPlaySession.live.value == 0 }, "no server")
}
/// One clip for each row of the route table, through the app: `airplaytest routes copy=FILE convert=FILE system=FILE changed=FILE no=FILE…` (a FILE may be
/// an address on 127.0.0.1). It must go the way named, keep its place and length, show the right picture after three exact seeks (against FFWD's own
/// decoder), carry every sound track and text, and come home within a frame. `changed`: copied until its parameter sets change, then converted;
/// `home`: the same from an address, which can't be converted.
struct Luma { var g: [Float]
    /// `into`: the picture as it lies in a frame of that shape, black bars and all.
    init(_ px: CVPixelBuffer, into shape: Double? = nil) {
        CVPixelBufferLockBaseAddress(px, .readOnly); defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }; g = []
        let w = CVPixelBufferGetWidth(px), h = CVPixelBufferGetHeight(px), s = CVPixelBufferGetBytesPerRowOfPlane(px, 0), y = CVPixelBufferGetBaseAddressOfPlane(px, 0)!, t = CVPixelBufferGetPixelFormatType(px)
        let two = [kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange].contains(t), full = [kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange].contains(t)
        let par = CVBufferCopyAttachment(px, kCVImageBufferPixelAspectRatioKey, nil) as? [String: Any], own = Double(w) * (par.map { ($0["HorizontalSpacing"] as! NSNumber).doubleValue / ($0["VerticalSpacing"] as! NSNumber).doubleValue } ?? 1) / Double(h)
        let bars = shape.map { abs(own / $0 - 1) > 0.02 } ?? false, fw = bars ? min(1, own / shape!) : 1, fh = bars ? min(1, shape! / own) : 1
        for r in 0..<36 { for c in 0..<64 { var sum = 0.0, n = 0.0
            if bars { let x = ((Double(c) + 0.5) / 64 - (1 - fw) / 2) / fw, y0 = ((Double(r) + 0.5) / 36 - (1 - fh) / 2) / fh; guard (0..<1).contains(x), (0..<1).contains(y0) else { g.append(16); continue }
                let bw = max(1, Int(Double(w) / 64 / fw)), bh = max(1, Int(Double(h) / 36 / fh)), x0 = max(0, min(w - bw, Int(x * Double(w)) - bw / 2)), yy0 = max(0, min(h - bh, Int(y0 * Double(h)) - bh / 2))
                for yy in stride(from: yy0, to: yy0 + bh, by: 2) { let row = y + yy * s; for x in stride(from: x0, to: x0 + bw, by: 2) { sum += two ? Double(row.load(fromByteOffset: 2 * x, as: UInt16.self)) / 256 : Double(row.load(fromByteOffset: x, as: UInt8.self)); n += 1 } }
                g.append(Float(full ? 16 + sum / n * 219 / 255 : sum / n)); continue }
            for yy in stride(from: r * h / 36, to: max(r * h / 36 + 1, (r + 1) * h / 36), by: max(1, h / 288)) { let row = y + yy * s; for x in stride(from: c * w / 64, to: max(c * w / 64 + 1, (c + 1) * w / 64), by: max(1, w / 512)) { sum += two ? Double(row.load(fromByteOffset: 2 * x, as: UInt16.self)) / 256 : Double(row.load(fromByteOffset: x, as: UInt8.self)); n += 1 } }
            g.append(Float(full ? 16 + sum / n * 219 / 255 : sum / n)) } }
    }
    func apart(_ o: Luma) -> Float { zip(g, o.g).reduce(0) { $0 + abs($1.0 - $1.1) } / Float(g.count) }
}
func routeChecks(_ list: [String]) { for x in list { autoreleasepool {
    let i = x.firstIndex(of: "=")!, want = String(x[..<i]), p = String(x[x.index(after: i)...]), u = p.hasPrefix("http") ? URL(string: p)! : URL(fileURLWithPath: p)
    print("--", want, u.lastPathComponent); let wc = open([u]); defer { PlayerView.treatAsExternal = false; wc.close(); PlaybackMemory.clear(); check(wait(5) { AirPlaySession.live.value == 0 }, "no server left") }
    let d = wc.view.nowDuration, native = String(describing: type(of: wc.view.backend!))
    func sounding() -> [String] { let m = wc.view.subtitlesMenuTitlesForTest; return m.firstIndex(of: "Audio").map { Array(m[$0...]) } ?? [] }; let menu = sounding()
    if want == "no" { spin(2); wc.view.showAirPlay(); check(wait(15) { !told.isEmpty && told != L("Preparing for AirPlay…") } && served(wc) == nil && AirPlaySession.live.value == 0, "refused: '\(told)'"); let at = wc.view.nowTime; check(wait { wc.view.nowTime > at }, "and plays on here"); return }
    check(wait(12) { wc.view.airPlayOfferShown }, "an AirPlay button (\(native), \(String(format: "%.2f", d)) s)")
    wc.view.remote(.seek(d * 0.3)); spin(0.7); let from = wc.view.nowTime, t0 = CACurrentMediaTime(); wc.view.showAirPlay()
    if want == "system" { check(wait(15) { (wc.view.backend as? AVPlayerPlayback)?.isPlaying == true } && served(wc) == nil && wait { wc.view.nowTime > from + 0.3 }, "goes as it is, at \(wc.view.nowTime)"); return }
    guard wait(40, { served(wc)?.isPlaying == true }) else { check(false, "sent: '\(told)'"); return }; var av = served(wc)!; let ready = CACurrentMediaTime() - t0
    check(wait(20) { wc.view.nowTime > from + 0.2 } && wc.view.nowTime < from + ready + 8 && abs(wc.view.nowDuration - d) < 0.25, String(format: "sent after %.2f s, at %.2f from %.2f, %.2f s long", ready, wc.view.nowTime, from, wc.view.nowDuration))
    if want == "home" { check(wait(40) { served(wc) == nil && wc.view.backend != nil && !(wc.view.backend is AVPlayerPlayback) } && wait { told != L("Preparing for AirPlay…") && !told.isEmpty }, "can't go on: home at \(wc.view.nowTime), '\(told)'"); return }
    if want == "changed" { let first = av.session, early = first?.stream.converted == true; check(wait(d + 20) { served(wc).map { $0.session?.stream.converted == true && $0.isPlaying } == true } && wc.view.airConvert, "copied, then converted \(early ? "before it began" : "while it played"), at \(wc.view.nowTime)"); guard let b = served(wc) else { return }; av = b }
    guard let st = av.session?.stream, let item = av.player.currentItem else { check(false, "a stream"); return }
    check(st.converted == (want != "copy"), st.converted ? "converted" : "copied")
    var heard = -1; Task { @MainActor in let g = try? await item.asset.loadMediaSelectionGroup(for: .audible); heard = g?.options.count ?? 0 }; _ = wait(8) { heard >= 0 }
    let sounds = st.source.mkv.map { $0.audioTracks.count } ?? st.source.sounds.count; check(heard == sounds || sounds == 0, "sound tracks: \(heard) of \(sounds)"); check(st.subtitles.count == wc.view.captionTitlesForTest.count, "texts: \(st.subtitles.count)"); check(sounding().count == menu.count && !sounding().contains(""), "the Audio menu: \(sounding()), here \(menu)")
    let o = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange]); item.add(o); wc.view.remote(.pause); spin(0.3)
    if let v = u.isFileURL ? FFVideo(url: u, forTV: true) : nil { for k in [0.62, 0.13, 0.87] {
        // (aimed well inside a picture: on its first instant the container's rounding would decide which one is up)
        let near = d * k, zero = st.source.zero, step = 1 / st.source.video.fps; var refs: [(Double, Luma)] = []
        for back in [1.5, 6, 20, 1e9] where refs.first.map({ $0.0 > near }) ?? true { refs = []; _ = v.seek(to: max(0, zero + near - back)); while let q = v.next(), q.pts < zero + near + 0.4 { if q.pts > zero + near - 0.8 { refs.append((q.pts - zero, Luma(q.0, into: st.source.video.display.width / st.source.video.display.height))) } } }      // (a seek in a TS can land late)
        guard let up = refs.last(where: { $0.0 <= near })?.0 else { check(false, "FFWD's own picture at \(near)"); continue }
        var done = false; av.seek(to: up + step * 0.4) { _ in done = true }; guard wait(20, { done }) else { check(false, "seek to \(up)"); continue }; let film = st.film(item.currentTime().seconds)
        var best: (Float, Float, Double) = (99, 0, 0); _ = wait(4) { guard let px = o.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil) else { return false }; let l = Luma(px), all = refs.map { $0.1.apart(l) }; guard let m = all.min(), let own = refs.lastIndex(where: { $0.0 <= film + 0.0005 }) else { return false }; best = (all[own], m, refs[all.firstIndex(of: m)!].0 - refs[own].0); return all[own] < m + 0.05 }
        check(best.0 < 4 && best.0 < best.1 + 0.05, String(format: "the picture of %.3f s: %.2f levels off, the nearest one %.2f (%+.3f s, a picture is %.3f)", film, best.0, best.1, best.2, step)) } }
    check((item.errorLog()?.events ?? []).isEmpty, "no errors logged \(item.errorLog()?.events.map { "\($0.errorStatusCode) \($0.errorComment ?? "")" } ?? [])")
    PlayerView.treatAsExternal = true; wc.view.airPlayChanged()
    if st.subtitles.count > 0 { wc.view.chooseCaptionsForTest(0, nil); wc.view.remote(.play); check(wait(6) { av.streamText != nil } && wait(6) { st.subtitles.fetchedElsewhere(since: 0) }, "its text is on and fetched"); wc.view.remote(.pause) }
    if sounds > 1 { let other = (st.chosen ?? 0) == 0 ? 1 : 0, p = av.player; wc.view.selectAudioTrack(other); check(wait(20) { served(wc)?.session?.stream.chosen == other && served(wc)?.player === p && served(wc)?.player.currentItem?.status == .readyToPlay } && AirPlaySession.live.value == 1, "the other sound track: same player, one server"); spin(0.5); guard let b = served(wc) else { return }; av = b }
    var landed = false; av.seek(to: max(0.3, min(d * 0.5, d - 2.5))) { _ in landed = true }; _ = wait(20) { landed }; spin(0.3); let at = wc.view.nowTime; PlayerView.treatAsExternal = false; wc.view.airPlayChanged()
    check(wait { served(wc) == nil && wc.view.backend != nil } && wait(6) { abs(wc.view.nowTime - at) < 1.01 / st.source.video.fps + 0.002 }, "home within a picture: \(wc.view.nowTime), was \(at)")
} } }
if CommandLine.arguments.count > 2, CommandLine.arguments[1] == "routes" { AirSubtitles.countHere = true; routeChecks(Array(CommandLine.arguments.dropFirst(2))); print(fails == 0 ? "ALL PASS" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1) }
if CommandLine.arguments.count == 2, let u = URL(string: CommandLine.arguments[1]), u.scheme == "http" { webChecks(u); print(fails == 0 ? "ALL PASS" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1) }
var folder: ObjCBool = false
if a.count == 1, FileManager.default.fileExists(atPath: a[0].path, isDirectory: &folder), folder.boolValue { appChecks(a[0]); print(fails == 0 ? "ALL PASS" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1) }

for f in a.prefix(2) {
    print("--", f.lastPathComponent); let wc = open([f])
    check(wc.view.backend is NativePlayback && wc.view.airPlayOfferShown, "FFWD's own player, with an AirPlay button")
    wc.view.remote(.seek(200)); spin(1)
    let title = wc.view.title, d = wc.view.nowDuration, t0 = CACurrentMediaTime()
    wc.view.showAirPlay()
    check(wait { served(wc) != nil }, String(format: "goes to AVPlayer as a stream after %.2f s", CACurrentMediaTime() - t0)); let av = served(wc)!
    check(wait { av.player.currentItem?.status == .readyToPlay && wc.view.nowTime > 199 }, "ready at the same place: \(wc.view.nowTime)")
    check(wc.view.title == title && wc.view.nowURL == f && abs(wc.view.nowDuration - d) < 0.05 && !av.isStream, "title, file and length are the file's: \(wc.view.nowDuration) and \(d)")
    let t1 = av.player.currentTime().seconds; spin(2); check(av.player.currentTime().seconds > t1 + 1, "plays")
    check(AirPlaySession.live.value == 1, "one server up")
    PlayerView.treatAsExternal = true; wc.view.airPlayChanged(); check(wc.view.onAirPlayScreen, "on a screen (pretended)"); spin(0.5)
    let at = wc.view.nowTime; PlayerView.treatAsExternal = false; wc.view.airPlayChanged()
    check(wait { wc.view.backend is NativePlayback }, "leaving the screen: FFWD's own player again"); check(wait { wc.view.nowTime > at - 0.5 } && wc.view.nowTime < at + 4 && wc.view.isPlayingNow, "same place, playing: \(at) -> \(wc.view.nowTime)")
    check(wait(3) { AirPlaySession.live.value == 0 }, "no server left")
    // the stream breaks: back here, and the place isn't lost
    wc.view.showAirPlay(); check(wait { served(wc) != nil }, "sent again"); spin(1); let b = wc.view.nowTime
    served(wc)?.onFail?(); check(wait { wc.view.backend is NativePlayback } && wait { wc.view.nowTime > b - 1 }, "a failure comes back here at \(wc.view.nowTime), was \(b)")
    // closed while sending, and while preparing
    wc.view.showAirPlay(); check(wait { served(wc) != nil }, "sent again"); wc.close(); check(wait(4) { AirPlaySession.live.value == 0 }, "closing the window ends the server")
    let w2 = open([f]); w2.view.showAirPlay(); w2.close(); spin(2); check(AirPlaySession.live.value == 0, "closed while preparing: nothing left")
}
print("-- playlist"); do {
    let wc = open([a[0], a[2], a[1], a[3]]); print("    order", wc.items.map(\.lastPathComponent)); func at(_ n: Int) -> Int { wc.items.firstIndex { $0.lastPathComponent == a[n].lastPathComponent }! }; wc.play(at(0)); _ = ready(wc); wc.view.showAirPlay(); _ = wait { served(wc) != nil }
    PlayerView.treatAsExternal = true; wc.view.airPlayChanged(); let p = served(wc)?.player
    wc.play(at(2)); check(wait { (wc.view.backend as? AVPlayerPlayback)?.player === p && served(wc) == nil }, "MKV then MP4: the same player"); check(wait(3) { AirPlaySession.live.value == 0 }, "the MKV's server is gone")
    wc.play(at(1)); check(wait { served(wc)?.player === p && p != nil }, "MP4 then MKV: the same player, streaming"); check(AirPlaySession.live.value == 1, "one server")
    wc.play(at(0)); spin(0.02); wc.play(at(1)); check(wait { served(wc)?.player === p }, "moved on while preparing: still the same player"); check(wait(3) { AirPlaySession.live.value == 1 }, "one server: \(AirPlaySession.live.value)")
    if AirPlayPlan.canConvert { wc.play(at(3)); check(wait(25) { served(wc)?.player === p && served(wc)?.session?.stream.converted == true && served(wc)?.isPlaying == true }, "one to be converted: the same player"); check(wait(3) { AirPlaySession.live.value == 1 }, "one server") }
    AirPlaySession.converter = nil; if served(wc) != nil { wc.play(at(1)); _ = wait { served(wc)?.session?.stream.converted == false } }      // from here as on a Mac that can't
    wc.play(at(3)); check(wait { wc.view.backend != nil } && !(wc.view.backend is AVPlayerPlayback) && p?.currentItem == nil, "a file that can't be sent plays here and lets the TV go"); check(wait(3) { AirPlaySession.live.value == 0 }, "no server")
    check(!wc.view.airPlayOfferShown, "no AirPlay button for it"); AirPlaySession.converter = AirPlaySession.conversion
    PlayerView.treatAsExternal = false; wc.close() }
print("-- two tracks"); do {
    let wc = open([a[4]]); wc.view.selectAudioTrack(1); _ = ready(wc); wc.view.showAirPlay(); check(wait { served(wc)?.session?.stream.chosen == 1 }, "the chosen track is the one sent")
    PlayerView.treatAsExternal = true; wc.view.airPlayChanged(); let p = served(wc)?.player; wc.view.selectAudioTrack(0)
    check(wait { served(wc)?.session?.stream.chosen == 0 } && served(wc)?.player === p, "another track on the TV: the same player"); check(wait(3) { AirPlaySession.live.value == 1 }, "one server")
    PlayerView.treatAsExternal = false; wc.close(); check(wait(3) { AirPlaySession.live.value == 0 }, "no server") }
print("-- the place, the pause and the volume on the way back"); do {
    // a seek under way when the stream fails: there, and still playing
    LastVolume.value = 1
    var wc = open([a[0]]); wc.view.setVolumeForTest(1.5); wc.view.showAirPlay(); _ = wait { served(wc)?.isPlaying == true }; spin(0.5)
    wc.view.remote(.seek(300)); served(wc)?.onFail?(); check(wait { wc.view.backend is NativePlayback } && wait(5) { wc.view.nowTime > 300.3 } && wc.view.isPlayingNow, "failed in the middle of a seek: at \(wc.view.nowTime), playing \(wc.view.isPlayingNow)")
    check(wc.view.volumeForTest == 1.5, "150 % again after AirPlay: \(wc.view.volumeForTest)"); wc.close(); PlaybackMemory.clear(); LastVolume.value = 1
    // the next film on the TV's player fails later: its own place, not the moment it took over
    wc = open([a[0], a[1]]); let one = wc.items.firstIndex { $0.lastPathComponent == a[0].lastPathComponent }!, two = 1 - one
    wc.play(one); _ = ready(wc); wc.view.showAirPlay(); _ = wait { served(wc)?.isPlaying == true }; PlayerView.treatAsExternal = true; wc.view.airPlayChanged(); spin(0.5)
    wc.play(two); _ = wait { served(wc)?.isPlaying == true }; wc.view.remote(.seek(150)); _ = wait(6) { wc.view.nowTime > 151 }
    check(served(wc)?.leftScreen == nil, "taking a player over isn't leaving a screen"); served(wc)?.onFail?()
    check(wait { wc.view.backend is NativePlayback } && wait(5) { wc.view.nowTime > 150 }, "the second film fails later: home at \(wc.view.nowTime)"); PlayerView.treatAsExternal = false; wc.close(); PlaybackMemory.clear()
    // the first seek still on its way: off the screen, and paused, right then
    func caught(_ f: () -> Void) -> Bool { let old = wc.view; f(); let e = CACurrentMediaTime() + 15
        while wc.view === old || wc.view.backend == nil || !wc.view.clockForTest.up { if CACurrentMediaTime() > e { return false }; RunLoop.main.run(until: Date().addingTimeInterval(0.0002)) }; return wc.view.isPlayingNow && wc.view.backend?.isPlaying == false }
    let delay = PlayerView.homeDelay; PlayerView.homeDelay = 0
    wc = open([a[0]]); wc.view.remote(.seek(200)); spin(1.5); check(caught { wc.view.showAirPlay() }, "caught on its way to its start")
    PlayerView.treatAsExternal = true; wc.view.airPlayChanged(); PlayerView.treatAsExternal = false; wc.view.airPlayChanged()
    check(wait { wc.view.backend is NativePlayback } && wait(5) { wc.view.nowTime > 199 }, "left before the first seek landed: home at \(wc.view.nowTime)"); PlayerView.homeDelay = delay; spin(1)
    check(caught { wc.view.showAirPlay() }, "caught again"); check(wc.view.nowRate > 0, "Now Playing agrees"); wc.view.pauseForAnother(); check(!wc.view.isPlayingNow, "paused then")
    spin(2.5); check(!wc.view.isPlayingNow && wc.view.backend?.isPlaying == false && wc.view.nowTime > 199, "and stays paused, at \(wc.view.nowTime)"); wc.view.remote(.play); check(wait(5) { wc.view.backend?.isPlaying == true }, "plays when asked")
    // paused on the TV the Mac stays awake
    check(!wc.view.pausedOnTV, "nothing held while no TV is there"); PlayerView.treatAsExternal = true; wc.view.airPlayChanged(); check(!wc.view.pausedOnTV, "nor while playing"); wc.view.remote(.pause); check(wc.view.pausedOnTV, "paused on the TV: the Mac is kept awake")
    // a TV that never gets the stream
    PlayerView.stuckAfter = 3; wc.view.airPlayChanged(); spin(4); check(served(wc) != nil, "paused isn't stuck"); wc.view.remote(.play); spin(1); served(wc)?.session?.end(); wc.view.remote(.seek(500))
    check(wait(20) { wc.view.backend is NativePlayback } && wait(5) { wc.view.nowTime > 499 }, "nothing comes: home at \(wc.view.nowTime), '\(wc.view.statusTextForTest)'"); PlayerView.stuckAfter = 30; PlayerView.treatAsExternal = false; wc.close(); PlaybackMemory.clear()
    check(wait(3) { AirPlaySession.live.value == 0 }, "no server") }
print("-- the button's menu: names, one click each"); do {
    func press(_ wc: PlayerWindowController, _ n: String) { guard let i = wc.view.airPlayItems(AirPlayScreens.forTest!).first(where: { $0.title == n }) else { check(false, "\(n) in the menu"); return }; NSApp.sendAction(i.action!, to: i.target, from: i) }
    func titles(_ wc: PlayerWindowController) -> [String] { wc.view.airPlayItems(AirPlayScreens.forTest!).map(\.title) }
    func player(_ wc: PlayerWindowController) -> AVPlayer? { (wc.view.backend as? AVPlayerPlayback)?.player }
    func on(_ wc: PlayerWindowController) { PlayerView.treatAsExternal = true; wc.view.airPlayChanged(); spin(0.2) }
    AirPlayReturn.drop(); AirPlayReturn.patience = 1.5; AirPlayScreens.forTest = ["Living Room", "Bedroom"]
    for f in [a[0], a[2]] {
        print("  ", f.lastPathComponent); let wc = open([f]); wc.view.remote(.seek(8)); spin(1)
        check(titles(wc) == ["Bedroom", "Living Room"], "here: \(titles(wc))"); press(wc, "Living Room"); check(wait { player(wc) != nil }, "on AVPlayer"); let p = player(wc); on(wc)
        check(wc.view.airPlayName == "Living Room" && titles(wc) == ["This Mac", "Bedroom"], "on \(wc.view.airPlayName ?? "?"): \(titles(wc))")
        let c = wc.view.controlsForTest; c.layoutSubtreeIfNeeded(); check(c.airPlaySaysOnTV, "the button says so"); let full = c.frame.size
        for w in stride(from: 1200, through: 200, by: -20) { c.setFrameSize(NSSize(width: Double(w), height: full.height)); c.needsLayout = true
            let r = c.shownFrames.sorted { $0.minX < $1.minX }; if zip(r, r.dropFirst()).contains(where: { $0.maxX > $1.minX + 5 }) { check(false, "overlap at \(w): \(r)") } }; c.setFrameSize(full)
        let at = wc.view.nowTime; press(wc, "This Mac"); PlayerView.treatAsExternal = false
        check(wait { wc.view.backend is NativePlayback } && wait { wc.view.nowTime > at - 0.5 } && wc.view.isPlayingNow, "This Mac: at \(wc.view.nowTime), was \(at)")
        check(p?.currentItem == nil && p?.allowsExternalPlayback == false && AirPlayReturn.names == ["Living Room"], "its player kept, empty"); check(wait(3) { AirPlaySession.live.value == 0 }, "no server")
        press(wc, "Living Room"); check(wait { player(wc) === p } && p!.allowsExternalPlayback, "Living Room: the same player"); on(wc); check(wc.view.airPlayName == "Living Room", "same name")
        // the second TV: the macOS list once, then both by name
        press(wc, "Bedroom"); spin(0.3); on(wc); check(wc.view.airPlayName == "Bedroom", "the other TV through the macOS list: \(wc.view.airPlayName ?? "?")")
        press(wc, "This Mac"); PlayerView.treatAsExternal = false; _ = wait { wc.view.backend is NativePlayback }; spin(0.5); let n = wc.view.nowTime
        press(wc, "Living Room"); _ = wait { player(wc) != nil }; let p2 = player(wc); on(wc); check(AirPlayReturn.names == ["Bedroom"], "Living Room again, Bedroom kept")
        press(wc, "Bedroom"); check(wait { player(wc) === p && p2 !== p }, "TV to TV by name"); on(wc); check(wc.view.airPlayName == "Bedroom" && AirPlayReturn.names == ["Living Room"], "\(wc.view.airPlayName ?? "?"), kept \(AirPlayReturn.names)")
        check(wait { wc.view.nowTime > n - 0.5 && wc.view.isPlayingNow }, "same place"); if f == a[0] { check(wait(3) { AirPlaySession.live.value == 1 }, "one server") }
        press(wc, "This Mac"); PlayerView.treatAsExternal = false; _ = wait { wc.view.backend is NativePlayback }; spin(0.5)
        press(wc, "Bedroom"); _ = wait { player(wc) != nil }; spin(2.5); check(AirPlayReturn.expected == "Bedroom", "a TV that doesn't come back: the macOS list")
        wc.close(); AirPlayReturn.drop(); PlaybackMemory.clear(); check(wait(3) { AirPlaySession.live.value == 0 }, "no server") } }
print("-- looking"); do {
    check(AirPlayScreens.isTV(model: "AppleTV14,1") && AirPlayScreens.isTV(model: "OLED55") && AirPlayScreens.isTV(model: nil) && !AirPlayScreens.isTV(model: "Mac17,10") && !AirPlayScreens.isTV(model: "AudioAccessory5,1"), "what counts as a TV")
    // the one check that uses the network (Bonjour): only when asked for with AIRPLAYTEST_LOOK=1
    if ProcessInfo.processInfo.environment["AIRPLAYTEST_LOOK"] == "1" { AirPlayScreens.forTest = nil; var r: [String]??; let t0 = CACurrentMediaTime(); AirPlayScreens.look(atMost: 2) { r = .some($0) }; check(wait(5) { r != nil }, String(format: "a real look: %d TV after %.2f s", r.flatMap { $0 }?.count ?? -1, CACurrentMediaTime() - t0)) }
    AirPlayReturn.drop(); AirPlayScreens.forTest = []; let wc = open([a[0]]); wc.view.showAirPlay(); spin(1.5); check(wc.view.backend is NativePlayback && AirPlaySession.live.value == 0, "none: the video stays, no server")
    AirPlayScreens.forTest = ["Living Room"]; wc.view.showAirPlay(); check(wait { served(wc) != nil } && AirPlayReturn.expected == "Living Room", "one, never used: straight to the macOS list"); wc.close(); AirPlayReturn.drop(); AirPlayScreens.forTest = nil }
print(fails == 0 ? "ALL PASS" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)

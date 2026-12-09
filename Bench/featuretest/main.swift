import AppKit
import AVFoundation
import ScreenCaptureKit
import Vision
// 0.4.0 features through a real player window (parked, muted, never taking focus): audio tracks on every backend (AVPlayer live,
// Matroska and FFmpeg by reopening), chapters, audio and subtitle delay, screenshots at full size, and web addresses.
//   build as the other harnesses (see opentest), then:
//   Bench/featuretest/featuretest out-dir http-dir|- [--native=whole.mp4] [--ff=mpeg2.mkv] clip…
//     each clip: 12 s or more, three audio tracks, the burned-in time counter of Media/formats/whole.mp4 (the screenshot check reads it);
//     .mp4 and .mkv clips also have three chapters at 0, 4 and 8 s; out-dir: screenshots go here (only files it makes are touched);
//     http-dir: a folder holding multi.mp4 (and play.m3u8 if present) that this serves on localhost for the URL checks, or - for none.
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
PlayerView.noSystemUI = true
let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "feature test")
var failed = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok   " : "FAIL ", what); if !ok { failed += 1 } }
func key(_ code: CGKeyCode, shift: Bool = false, option: Bool = false, command: Bool = false) -> NSEvent {
    let c = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
    var f: CGEventFlags = []
    if shift { f.insert(.maskShift) }; if option { f.insert(.maskAlternate) }; if command { f.insert(.maskCommand) }
    c.flags = f
    return NSEvent(cgEvent: c)!
}
func until(_ secs: Double, _ cond: () -> Bool) -> Bool { var t = 0.0; while !cond() && t < secs { spin(0.05); t += 0.05 }; return cond() }

var a = Array(CommandLine.arguments.dropFirst())
// --native=file: a 12 s or longer MP4 Flick's own player takes (one audio track); --ff=file: a file only FFmpeg plays (loop, PiP and AirPlay checks)
let nativeClip = a.first { $0.hasPrefix("--native=") }.map { String($0.dropFirst(9)) }
let ffClip = a.first { $0.hasPrefix("--ff=") }.map { String($0.dropFirst(5)) }
a.removeAll { $0.hasPrefix("--") }
guard a.count >= 3 else { print("usage: featuretest out-dir http-dir|- clip…"); exit(2) }
let out = URL(fileURLWithPath: a[0])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
Screenshot.folder = out
UserDefaults.standard.removeObject(forKey: "delays"); UserDefaults.standard.removeObject(forKey: "positions")

func open(_ url: URL) -> (PlayerWindowController, [NSObjectProtocol]) {
    let wc = PlayerWindowController(url: url)
    let obs = adopt(wc.window!)
    _ = until(20) { wc.view.backend != nil || wc.view.openFailed }
    spin(1.0)
    return (wc, obs)
}
/// The burned-in "00:00:05.372" of the test clips, read from the top-left of a picture with Vision.
func ocrStamp(_ u: URL) -> Double? {
    guard let src = CGImageSourceCreateWithURL(u as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
    return ocrStamp(img)
}
func ocrStamp(_ img: CGImage) -> Double? {
    guard let crop = img.cropping(to: CGRect(x: 0, y: 0, width: img.width * 3 / 10, height: img.height / 8)) else { return nil }
    let req = VNRecognizeTextRequest(); req.recognitionLevel = .accurate; req.usesLanguageCorrection = false
    try? VNImageRequestHandler(cgImage: crop).perform([req])
    for o in req.results ?? [] {
        guard let t = o.topCandidates(1).first?.string.replacingOccurrences(of: " ", with: ""),
              let m = t.range(of: #"\d+:\d\d:\d\d[.,]\d{3}"#, options: .regularExpression) else { continue }
        let p = t[m].replacingOccurrences(of: ",", with: ".").split(whereSeparator: { ":".contains($0) })
        if p.count == 3, let h = Double(p[0]), let mi = Double(p[1]), let sec = Double(p[2]) { return h * 3600 + mi * 60 + sec }
    }
    return nil
}
func shots() -> [URL] { ((try? FileManager.default.contentsOfDirectory(at: out, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "png" } }
func size(_ u: URL) -> (Int, Int)? {
    guard let s = CGImageSourceCreateWithURL(u as CFURL, nil), let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any] else { return nil }
    return (p[kCGImagePropertyPixelWidth] as? Int ?? 0, p[kCGImagePropertyPixelHeight] as? Int ?? 0)
}

for path in a[2...] {
    let url = URL(fileURLWithPath: path)
    let name = url.lastPathComponent
    var (wc, obs) = open(url)
    guard let b0 = wc.view.backend else { check(false, "\(name) opened"); continue }
    let kind = String(describing: type(of: b0))
    print("--", name, "plays on", kind)
    check(wc.view.audioNames.count == 3, "\(name): three audio tracks listed (\(wc.view.audioNames))")
    check(wc.view.audioChoice == 0, "\(name): track 1 plays first")
    let hasPicture = !(b0 is FFAudioPlayback)
    if name.hasSuffix("mp4") || name.hasSuffix("mkv") {
        check(wc.view.chapters.count == 3 && wc.view.chapters[1].start == 4 && wc.view.chapters[1].title == "Middle", "\(name): chapters read (\(wc.view.chapters))")
    }
    // the Audio Track menu lists them and marks the playing one
    let m = NSMenu(); wc.view.fillAudioMenu(m)
    check(m.items.count == 3 && m.items[0].state == .on, "\(name): Audio Track menu has 3 items, first checked")
    // chapters: next/previous (⌘→ / ⌘←)
    if !wc.view.chapters.isEmpty {
        let cm = NSMenu(); wc.view.fillChaptersMenu(cm)
        check(cm.items.count == 3, "\(name): Chapters menu has 3 items")
        wc.view.keyDown(with: key(124, command: true)); spin(1.0)
        let t = (wc.view.backend ?? b0).currentSeconds
        check(t >= 3.9 && t < 6, "\(name): next chapter lands at about 4 s (\(t))")
        wc.view.keyDown(with: key(124, command: true)); spin(1.0)
        let t2 = (wc.view.backend ?? b0).currentSeconds
        check(t2 >= 7.9 && t2 < 10, "\(name): next chapter again lands at about 8 s (\(t2))")
        wc.view.keyDown(with: key(123, command: true)); spin(1.0)
        let t3 = (wc.view.backend ?? b0).currentSeconds
        check(t3 >= 3.9 && t3 < 6, "\(name): previous chapter goes back to about 4 s (\(t3))")
    }
    if !wc.view.chapters.isEmpty {
        // the seek bar shows a gap at each chapter start (looked at by eye: the picture goes to out-dir)
        wc.view.reveal(); spin(0.6)
        let cfg = SCStreamConfiguration(); cfg.width = 1280; cfg.height = 853
        if let img = capture(wc.window!, cfg) {
            let rep = NSBitmapImageRep(cgImage: img)
            try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("\(name)-controls.keep"))
        }
    }
    // audio delay (J earlier, K later, ⇧J reset): where the backend can shift its sound
    let b = wc.view.backend ?? b0
    wc.view.keyDown(with: key(40)); spin(0.4)           // K
    if b.supportsAudioDelay {
        check(abs(wc.view.audioDelay - 0.1) < 1e-9, "\(name): K delays the audio by 0.1 s (\(wc.view.audioDelay))")
        wc.view.keyDown(with: key(38)); wc.view.keyDown(with: key(38)); spin(0.3)   // J J
        check(abs(wc.view.audioDelay + 0.1) < 1e-9, "\(name): J J moves it to −0.1 s (\(wc.view.audioDelay))")
        wc.view.keyDown(with: key(38, shift: true)); spin(0.3)
        check(wc.view.audioDelay == 0, "\(name): ⇧J resets it")
        wc.view.keyDown(with: key(40)); spin(0.3)
        let remembered = PlaybackMemory.delays(for: url).audio
        check(abs(remembered - 0.1) < 1e-9, "\(name): the delay is kept for the file (\(remembered))")
        wc.view.keyDown(with: key(38, shift: true))
    } else {
        check(wc.view.audioDelay == 0, "\(name): AVPlayer can't shift its sound: the delay stays 0")
    }
    // subtitle delay needs subtitles on: with none it does nothing
    wc.view.keyDown(with: key(4)); spin(0.2)           // H
    check(wc.view.subtitleDelay == 0, "\(name): subtitle delay does nothing without subtitles")
    // audio delay survives a pause: 0.5 s, pause, play: the picture clock must carry on from where it was, not jump to the delayed sound
    if b.supportsAudioDelay {
        for _ in 0..<5 { wc.view.keyDown(with: key(40)) }
        spin(1.5)
        wc.view.keyDown(with: key(49)); spin(0.6)                   // space: pause
        let p0 = (wc.view.backend ?? b0).currentSeconds
        wc.view.keyDown(with: key(49)); spin(1.5)                   // and play
        let p1 = (wc.view.backend ?? b0).currentSeconds
        check(p1 - p0 > 1.0 && p1 - p0 < 1.9, "\(name): after pause and play with a 0.5 s delay the clock carries on (+\(p1 - p0) s in 1.5 s)")
        wc.view.keyDown(with: key(38, shift: true)); spin(0.3)
    }
    // media keys / Now Playing commands, as the player receives them
    do {
        let v = wc.view
        v.remote(.seek(1)); spin(0.8)                                // (the clip is short: start near the beginning)
        v.remote(.pause); spin(0.4)
        check(!v.isPlayingNow, "\(name): the pause media key pauses")
        v.remote(.toggle); spin(0.8)
        check(v.isPlayingNow, "\(name): the play/pause media key plays")
        let t = v.reopenState.at
        v.remote(.skip(2)); spin(0.8)
        check(v.reopenState.at > t + 1.2, "\(name): the skip command moves forward (\(t) → \(v.reopenState.at))")
        v.remote(.seek(3)); spin(1.0)
        check(abs(v.reopenState.at - 3) < 1.5, "\(name): the position command seeks (\(v.reopenState.at))")
        if !v.isPlayingNow { v.remote(.play) }
    }
    // screenshot (P) of the frame that is on screen: exact size and exact frame (the burned-in counter is read back)
    if hasPicture {
        wc.view.keyDown(with: key(49)); spin(0.8)                   // pause so the frame stays put
        let shown = wc.view.reopenState.at
        let known = Set(shots())
        wc.view.keyDown(with: key(35))
        check(until(15) { Set(shots()).subtracting(known).count == 1 }, "\(name): P saved a screenshot")
        if let new = Set(shots()).subtracting(known).first {
            let sz = size(new) ?? (0, 0)
            check(sz == (720, 480), "\(name): the screenshot is 720×480 (\(sz.0)×\(sz.1))")
            let stamp = ocrStamp(new)
            check(stamp != nil && stamp! <= shown + 0.003 && shown - stamp! < 0.045, "\(name): it is the frame on screen: counter \(stamp.map { String($0) } ?? "unreadable"), clock \(shown)")
            try? FileManager.default.removeItem(at: out.appendingPathComponent("\(name)-shot.keep"))
            try? FileManager.default.moveItem(at: new, to: out.appendingPathComponent("\(name)-shot.keep"))
        }
        wc.view.keyDown(with: key(49)); spin(0.5)                   // play again
    }
    do { let v = wc.view; v.remote(.seek(1.5)); spin(0.8); if !v.isPlayingNow { v.remote(.play) }; spin(0.5) }
    // audio track: next (B). AVPlayer switches in place; the others reopen the video where it is
    let at = (wc.view.backend ?? b0).currentSeconds
    let viewBefore = wc.view
    wc.view.keyDown(with: key(11)); spin(0.5)
    if kind == "AVPlayerPlayback" {
        check(wc.view === viewBefore && wc.view.audioChoice == 1, "\(name): B switched to track 2 in place (choice \(wc.view.audioChoice))")
    } else {
        check(until(15) { wc.view !== viewBefore && wc.view.backend != nil }, "\(name): B reopened the video")
        spin(1.0)
        let nt = wc.view.backend?.currentSeconds ?? -1
        check(wc.view.audioChoice == 1, "\(name): the reopened video plays track 2 (choice \(wc.view.audioChoice))")
        check(abs(nt - at) < 3 && wc.view.backend?.isPlaying == true, "\(name): and carries on from where it was (\(at) → \(nt))")
        let moved0 = wc.view.backend?.currentSeconds ?? 0
        spin(1.5)
        check((wc.view.backend?.currentSeconds ?? 0) - moved0 > 1.0, "\(name): the clock moves on the new track")
    }
    wc.view.keyDown(with: key(11)); spin(1.5)
    wc.view.keyDown(with: key(11)); spin(1.5)             // 2 → 3 → 1
    check(until(10) { wc.view.audioChoice == 0 }, "\(name): B cycles back to track 1 (choice \(wc.view.audioChoice))")
    obs.forEach { NotificationCenter.default.removeObserver($0) }
    wc.window?.orderOut(nil); wc.view.teardown(); spin(0.3)
}

// web addresses
if a[1] != "-" {
    let dir = a[1]
    let port = 20000 + Int(getpid()) % 20000          // not a fixed port: other tools on this Mac may hold one
    let server = Process()
    server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    server.arguments = [CommandLine.arguments[0].replacingOccurrences(of: "featuretest/featuretest", with: "rangeserver.py"), "\(port)", dir]
    server.standardOutput = FileHandle.nullDevice; server.standardError = FileHandle.nullDevice
    try? server.run()
    _ = until(15) { (try? Data(contentsOf: URL(string: "http://127.0.0.1:\(port)/")!)) != nil }          // wait until it answers
    check(AppDelegate.webURL("  https://example.com/a.mp4 ")?.absoluteString == "https://example.com/a.mp4", "web addresses are accepted and trimmed")
    check(AppDelegate.webURL("file:///etc/passwd") == nil && AppDelegate.webURL("ftp://x/y") == nil && AppDelegate.webURL("nonsense") == nil, "other addresses are refused")
    var names = ["multi.mp4"]
    if FileManager.default.fileExists(atPath: dir + "/play.m3u8") { names.append("play.m3u8") }
    for n in names {
        let (wc, obs) = open(URL(string: "http://127.0.0.1:\(port)/\(n)")!)
        guard let b = wc.view.backend else { check(false, "\(n) opened over http (openFailed \(wc.view.openFailed))"); continue }
        check(b is AVPlayerPlayback, "\(n): plays through AVFoundation (\(type(of: b)))")
        let t0 = b.currentSeconds; spin(2.0)
        check(b.currentSeconds - t0 > 1.0, "\(n): the clock moves (+\(b.currentSeconds - t0))")
        var landed = -1.0
        b.seek(to: 6) { _ in landed = b.currentSeconds }
        _ = until(10) { landed >= 0 }
        check(abs(landed - 6) < 1.0, "\(n): a seek lands (\(landed))")
        if let av = b as? AVPlayerPlayback {       // does the 200% tap work on a web video (HLS included)? (peaks are read inside the tap, no sound needed)
            av.volume = 2.0; spin(4.0)
            let st = av.boostStats
            if n.hasSuffix(".m3u8") { check(av.volume == 1, "\(n): an HLS stream stays at 100% (no tap runs on it): \(av.volume)") }
            else { check(st.peakIn > 0.01 && abs(st.peakOut / st.peakIn - 2) < 0.2, "\(n): the 200% tap doubles the sound (in \(st.peakIn), out \(st.peakOut))") }
            av.volume = 1.0
        }
        wc.view.keyDown(with: key(35)); spin(0.1)
        check(until(20) { shots().contains { $0.lastPathComponent.hasPrefix("127.0.0.1") } }, "\(n): a screenshot of a web video is saved")
        obs.forEach { NotificationCenter.default.removeObserver($0) }
        wc.window?.orderOut(nil); wc.view.teardown(); spin(0.3)
    }

    // a web page (as YouTube's is): AVFoundation can't play it, so the user's yt-dlp (here a stand-in script) names the stream
    let fake = out.appendingPathComponent("fake-yt-dlp.sh")
    try? "#!/bin/sh\n[ \"$1\" = \"--no-playlist\" ] || exit 3\nfor last; do :; done\n[ \"$last\" = \"http://127.0.0.1:\(port)/page.html\" ] || exit 4\necho 'http://127.0.0.1:\(port)/multi.mp4'\necho 'A Fake Title'\n".write(to: fake, atomically: true, encoding: .utf8)
    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
    try? "<html><body>not a video</body></html>".write(toFile: dir + "/page.html", atomically: true, encoding: .utf8)
    YTDLP.executableOverride = out.appendingPathComponent("missing-yt-dlp").path
    let (none, nobs) = open(URL(string: "http://127.0.0.1:\(port)/page.html")!)
    check(none.view.openFailed, "a web page with no yt-dlp installed says it can't open")
    nobs.forEach { NotificationCenter.default.removeObserver($0) }
    none.window?.orderOut(nil); none.view.teardown()
    YTDLP.executableOverride = fake.path
    let (yt, yobs) = open(URL(string: "http://127.0.0.1:\(port)/page.html")!)
    _ = until(20) { yt.view.backend != nil }
    check(yt.view.backend is AVPlayerPlayback, "yt-dlp's stream address is played (\(yt.view.backend.map { String(describing: type(of: $0)) } ?? "nothing"))")
    check(yt.view.title == "A Fake Title" && yt.window?.title == "A Fake Title", "the page's title is used (\(yt.view.title))")
    let yt0 = yt.view.backend?.currentSeconds ?? 0; spin(2.0)
    check((yt.view.backend?.currentSeconds ?? 0) - yt0 > 1.0, "and it plays")
    yobs.forEach { NotificationCenter.default.removeObserver($0) }
    yt.window?.orderOut(nil); yt.view.teardown()
    // the output is the address first, then the title: an empty title falls back to the page's name, a title with a line break stays one title
    check(YTDLP.parse("http://x.example/v.mp4\n\n", status: 0, page: URL(string: "https://host.example/")!)?.title == "host.example", "an empty title falls back to the host")
    check(YTDLP.parse("http://x.example/v.mp4\nTwo\nLines\n", status: 0, page: URL(string: "https://host.example/a")!)?.title == "Two Lines", "a title with a line break stays one title")
    check(YTDLP.parse("http://x.example/v.mp4\nT\n", status: 1, page: URL(string: "https://host.example/")!) == nil, "a failed run gives nothing")
    YTDLP.executableOverride = nil
    // optional, real: FLICK_TEST_PAGE=<a video page address> plays it through the installed yt-dlp (contacts that site)
    if let page = ProcessInfo.processInfo.environment["FLICK_TEST_PAGE"], let pu = URL(string: page) {
        let (rp, robs) = open(pu)
        _ = until(60) { rp.view.backend != nil || rp.view.openFailed }
        check(rp.view.backend is AVPlayerPlayback, "real page \(page): played through yt-dlp's stream (\(rp.view.title))")
        let r0 = rp.view.backend?.currentSeconds ?? 0; spin(3.0)
        check((rp.view.backend?.currentSeconds ?? 0) - r0 > 2.0, "and the clock moves")
        robs.forEach { NotificationCenter.default.removeObserver($0) }
        rp.window?.orderOut(nil); rp.view.teardown()
    }
    // an address that doesn't answer says so
    let (bad, bobs) = open(URL(string: "http://127.0.0.1:\(port)/missing.mp4")!)
    check(bad.view.openFailed && bad.view.backend == nil, "a missing address says it can't open")
    bobs.forEach { NotificationCenter.default.removeObserver($0) }
    bad.window?.orderOut(nil); bad.view.teardown()
    server.terminate()
}
/// A-B loop on a playing player: A at about 2 s, B about 2 s later; the clock then stays between them and keeps going.
func abLoopTest(_ wc: PlayerWindowController, _ what: String) {
    let v = wc.view
    func clock() -> Double { wc.view.backend?.currentSeconds ?? -1 }
    guard let b = v.backend else { check(false, "\(what): opened"); return }
    b.seek(to: 2.0) { _ in }; spin(1.0); if !(wc.view.backend?.isPlaying ?? false) { v.remote(.play) }
    b.seek(to: 2.0) { _ in }; spin(0.6)
    v.keyDown(with: key(0, shift: true)); spin(0.2)
    check(v.abLoopTitle == "Set Loop End (B)" && v.abA != nil, "\(what): ⇧A sets the loop start")
    spin(2.0)
    v.keyDown(with: key(0, shift: true)); spin(0.2)
    check(v.abB != nil, "\(what): ⇧A again sets the loop end")
    var lo = 1e9, hi = -1.0
    for _ in 0..<60 { spin(0.1); lo = min(lo, clock()); hi = max(hi, clock()) }
    let A = v.abA ?? 0, B = v.abB ?? 0
    check(lo >= A - 0.15 && hi <= B + 0.4 && hi - lo > (B - A) * 0.7, "\(what): over 6 s the clock stays between A and B and keeps going (\(lo)…\(hi), A \(A) B \(B))")
    v.keyDown(with: key(0, shift: true)); spin(0.2)
    check(v.abA == nil && v.abB == nil, "\(what): a third ⇧A clears the A-B loop")
}

/// Picture in Picture: the player window itself becomes small and floating (kept where the test window is parked), still
/// shows the moving picture, keeps the video's shape, and goes back to the size it had; the touch button switches gestures off.
func pipTest(_ wc: PlayerWindowController, _ what: String) {
    let v = wc.view, w = wc.window!
    PlayerWindowController.pipPlace = { w, r in NSRect(origin: w.frame.origin, size: r.size) }
    defer { PlayerWindowController.pipPlace = nil }
    guard v.backend != nil else { check(false, "\(what): opened"); return }
    if !v.isPlayingNow { v.remote(.play) }
    spin(0.8)
    let before = w.frame.size, level = w.level
    v.keyDown(with: key(35, option: true)); w.setFrameOrigin(parkOrigin(w)); spin(1.0)                // ⌥P
    check(v.inPiP && wc.inPiP, "\(what): ⌥P turns Picture in Picture on")
    check(w.level == .floating && w.collectionBehavior.contains(.canJoinAllSpaces), "\(what): the same window floats above every app and Space")
    let r = w.frame.width / w.frame.height
    check(w.frame.width <= 480 && w.frame.width < before.width && abs(r - before.width / before.height) < 0.03, "\(what): it is small and keeps the video's shape (\(Int(w.frame.width)) pt wide, \(r))")
    check(w.standardWindowButton(.closeButton)?.isHidden != false && wc.pipButtons != nil, "\(what): the window's own buttons are gone and the two hover buttons are there")
    func snap() -> Double? {
        let cfg = SCStreamConfiguration(); cfg.width = Int(w.frame.width * 2); cfg.height = Int(w.frame.height * 2)
        guard let img = capture(w, cfg) else { return nil }
        return ocrStamp(img)
    }
    let a = snap(); spin(1.2); let b = snap()
    check(a != nil && b != nil && b! > a! + 0.5, "\(what): the picture in it moves (counter \(a.map { String($0) } ?? "unreadable") → \(b.map { String($0) } ?? "unreadable"))")
    func mouse(_ type: NSEvent.EventType, _ n: Int) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: NSPoint(x: 40, y: 40), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: n, pressure: 1)!
    }
    // the touch button: no gestures, no controls; the double-click that would go back does nothing
    wc.pipButtons?.lockButton.performClick(nil); spin(0.4)
    check(wc.pipLocked && v.gesturesLocked, "\(what): the touch button switches gestures off")
    v.mouseMoved(with: mouse(.mouseMoved, 0)); spin(0.3)
    check(v.controlBarAlphaForTest == 0, "\(what): and no controls come up when the pointer moves")
    v.mouseDown(with: mouse(.leftMouseDown, 2)); spin(0.3)
    check(v.inPiP, "\(what): and a double-click does nothing")
    wc.pipButtons?.lockButton.performClick(nil); spin(0.3)
    check(!wc.pipLocked && !v.gesturesLocked, "\(what): the touch button switches them on again")
    v.mouseDown(with: mouse(.leftMouseDown, 2)); spin(0.8)
    check(!v.inPiP && v.isPlayingNow, "\(what): a double-click goes back to the window and the video keeps playing")
    check(abs(w.frame.width - before.width) < 1 && w.level == level && w.standardWindowButton(.closeButton)?.isHidden != true && wc.pipButtons == nil, "\(what): at the size it had, with its own buttons (\(Int(w.frame.width)) pt)")
    let cfg = SCStreamConfiguration(); cfg.width = 1280; cfg.height = 853
    let back = capture(w, cfg).flatMap { ocrStamp($0) }
    check(back != nil, "\(what): the window shows the picture (counter \(back.map { String($0) } ?? "unreadable"))")
    // ✕ goes back too
    v.keyDown(with: key(35, option: true)); w.setFrameOrigin(parkOrigin(w)); spin(0.6)
    wc.pipButtons?.closeButton.performClick(nil); spin(0.6)
    check(!v.inPiP && abs(w.frame.width - before.width) < 1, "\(what): ✕ goes back to the window")
}

// loop, A-B loop, and the hand-over to AVPlayer for Picture in Picture and AirPlay (the system windows are never opened here)
if let nativeClip, let ffClip {
    let clip = URL(fileURLWithPath: nativeClip)
    let (wc, obs) = open(clip)
    let v = wc.view
    func clock() -> Double { (wc.view.backend)?.currentSeconds ?? -1 }
    if let b = v.backend {
        // Loop: at the end the video starts again; with Loop off it stops
        UserDefaults.standard.removeObject(forKey: "loop")
        let dur = v.duration
        check(!v.loopOne, "Loop starts off")
        v.keyDown(with: key(37, shift: true)); spin(0.2)          // ⇧L
        check(v.loopOne, "⇧L turns Loop on")
        b.seek(to: dur - 1.0) { _ in }; spin(3.0)
        check(clock() < dur - 1.5 && (wc.view.backend?.isPlaying ?? false), "with Loop on the video starts again at its end (clock \(clock()))")
        v.keyDown(with: key(37, shift: true)); spin(0.2)
        check(!v.loopOne, "⇧L turns it off again")
        b.seek(to: dur - 1.0) { _ in }; spin(3.0)
        check(!(wc.view.backend?.isPlaying ?? true) || clock() > dur - 0.5, "with Loop off it stops at the end (clock \(clock()))")
        abLoopTest(wc, "native")
        pipTest(wc, "native")
    } else { check(false, "the loop clip opened") }
    // Picture in Picture / AirPlay on a file Flick's own player has: reopened through AVPlayer
    let wasNative = !(wc.view.backend is AVPlayerPlayback)
    if wasNative { check(until(5) { wc.view.airPlayOfferShown } && !wc.view.systemUIState.airPlayShown, "a file macOS can play shows the AirPlay button before it is handed over") }
    wc.reopenAV(.airPlay)
    check(until(15) { wc.view.backend is AVPlayerPlayback }, "the AirPlay command hands a native file over to AVPlayer (was native: \(wasNative))")
    spin(2.0)
    let st = wc.view.systemUIState
    check(st.airPlayShown && st.airPlayHasPlayer, "the AirPlay button is on the bar and bound to the player")
    check(!wc.view.airPlayOfferShown, "the route picker replaces the plain AirPlay button once AVPlayer has the file")
    abLoopTest(wc, "AVPlayer")
    pipTest(wc, "AVPlayer")
    obs.forEach { NotificationCenter.default.removeObserver($0) }
    wc.window?.orderOut(nil); wc.view.teardown(); spin(0.3)
    // (the AVPlayer backend: this view was handed over to it above)
    // Fit, Fill, Stretch: ⇧F cycles, every video layer follows, and the choice is kept
    do {
        UserDefaults.standard.removeObject(forKey: "videoFit")
        let (fw, fobs) = open(clip)
        check(fw.view.videoFit == .fit && !fw.view.videoGravities.isEmpty && fw.view.videoGravities.allSatisfy { $0 == .resizeAspect }, "the picture starts as Fit on every layer (\(fw.view.videoGravities.count) layers)")
        fw.view.keyDown(with: key(3, shift: true)); spin(0.3)        // ⇧F
        check(fw.view.videoFit == .fill && fw.view.videoGravities.allSatisfy { $0 == .resizeAspectFill }, "⇧F fills")
        fw.view.keyDown(with: key(3, shift: true)); spin(0.3)
        check(fw.view.videoFit == .stretch && fw.view.videoGravities.allSatisfy { $0 == .resize }, "⇧F again stretches")
        fw.reopenAV(.airPlay); _ = until(15) { fw.view.backend is AVPlayerPlayback }; spin(1.0)
        check(fw.view.videoFit == .stretch && fw.view.videoGravities.allSatisfy { $0 == .resize }, "a reopened video keeps the choice, on AVPlayer too")
        fw.view.keyDown(with: key(3, shift: true)); spin(0.3)
        check(fw.view.videoFit == .fit && fw.view.videoGravities.allSatisfy { $0 == .resizeAspect }, "a third ⇧F is Fit again")
        fobs.forEach { NotificationCenter.default.removeObserver($0) }
        fw.window?.orderOut(nil); fw.view.teardown(); spin(0.3)
    }
    // a playlist on an AirPlay screen: the next video takes the same AVPlayer, so the screen stays connected
    do {
        let pl = PlayerWindowController(urls: [clip, clip, URL(fileURLWithPath: ffClip)])
        let pobs = adopt(pl.window!)
        _ = until(20) { pl.view.backend != nil || pl.view.openFailed }; spin(1.0)
        pl.reopenAV(.airPlay)
        _ = until(15) { pl.view.backend is AVPlayerPlayback }; spin(1.0)
        let first = (pl.view.backend as? AVPlayerPlayback)?.player
        let picker = pl.view.airPlayPickerForTest
        PlayerView.treatAsExternal = true
        pl.play(1, autoplay: true)
        check(until(15) { pl.view.backend is AVPlayerPlayback } && (pl.view.backend as? AVPlayerPlayback)?.player === first && first != nil, "on an AirPlay screen the next video in the list keeps the same player")
        spin(2.0)
        let s2 = pl.view.systemUIState
        check(s2.airPlayShown && s2.airPlayHasPlayer, "and the AirPlay button stays on the bar, bound to it")
        check(picker != nil && pl.view.airPlayPickerForTest === picker && picker?.window === pl.window && picker?.player === first, "and it is the same route picker, moved to the new bar")
        let volBefore = pl.view.backend?.volume ?? -1, muteBefore = pl.view.backend?.isMuted ?? false
        pl.view.keyDown(with: key(126)); pl.view.toggleMute(nil); spin(0.3)        // ↑, then Mute
        check(pl.view.backend?.volume == volBefore && pl.view.backend?.isMuted == muteBefore, "on an AirPlay screen the volume key and Mute change nothing (a note says to use the TV's)")
        check(pl.view.volumeGreyedForTest, "and the volume slider is greyed out")
        let fitBefore = pl.view.videoFit
        pl.view.keyDown(with: key(3, shift: true)); spin(0.3)
        check(pl.view.videoFit == fitBefore, "⇧F leaves the picture alone on an AirPlay screen (it shows a note instead)")
        check((pl.view.backend?.isPlaying ?? false) && first?.currentItem != nil, "and it plays (rate \(first?.rate ?? -1))")
        pl.play(2, autoplay: true)
        check(until(15) { pl.view.backend != nil && !(pl.view.backend is AVPlayerPlayback) }, "a next video macOS can't play goes back to Flick's own player")
        spin(1.0)
        check(first?.currentItem == nil, "and the handed-over player is emptied")
        PlayerView.treatAsExternal = false
        pl.play(0, autoplay: true)
        check(until(15) { pl.view.backend != nil } && !(pl.view.backend is AVPlayerPlayback), "off AirPlay the next video opens in Flick's own player again")
        spin(1.0); check(!pl.view.volumeGreyedForTest, "and the volume slider works again")
        pobs.forEach { NotificationCenter.default.removeObserver($0) }
        pl.window?.orderOut(nil); pl.view.teardown(); spin(0.3)
    }
    // an MKV the system can't play stays with Flick's own player, with a message
    let (mk, mobs) = open(URL(fileURLWithPath: ffClip))
    abLoopTest(mk, "FFmpeg")
    pipTest(mk, "FFmpeg")
    mk.view.showAirPlay(); spin(0.5)
    check(!(mk.view.backend is AVPlayerPlayback) && !mk.view.systemUIState.airPlayShown, "a Matroska file isn't handed over: no AirPlay button")
    mobs.forEach { NotificationCenter.default.removeObserver($0) }
    mk.window?.orderOut(nil); mk.view.teardown()
}

// pinned controls and info (⇧V, ⇧I), volume past 100% (Flick's own gain behind a limiter), all with no sound made
func offlinePeak(_ amplitude: Float, volume: Float) -> Float {
    let fmt = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
    let engine = AVAudioEngine(), node = AVAudioPlayerNode(), lim = Boost.makeLimiter()
    engine.attach(node); engine.attach(lim)
    engine.connect(node, to: lim, format: fmt); engine.connect(lim, to: engine.mainMixerNode, format: fmt)
    try? engine.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: 4096)
    Boost.apply(volume, to: lim)
    guard (try? engine.start()) != nil else { return -1 }
    let n = 48000
    let src = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n))!
    src.frameLength = AVAudioFrameCount(n)
    for i in 0..<n { src.floatChannelData![0][i] = amplitude * sinf(2 * .pi * 440 * Float(i) / 48000) }
    node.scheduleBuffer(src, completionHandler: nil); node.play()
    let out = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096)!
    var peak: Float = 0, done = 0
    while done < n - 4096, (try? engine.renderOffline(4096, to: out)) != nil {
        if done > 9600 { for i in 0..<Int(out.frameLength) { peak = max(peak, abs(out.floatChannelData![0][i])) } }    // past the limiter's lookahead
        done += Int(out.frameLength)
    }
    engine.stop()
    return peak
}
do {
    let p1 = offlinePeak(0.4, volume: 1), p2 = offlinePeak(0.4, volume: 2), p3 = offlinePeak(0.9, volume: 2), p4 = offlinePeak(0.4, volume: 1.5)
    check(abs(p1 - 0.4) < 0.02, "volume 100%: the limiter is out of the way (peak \(p1))")
    check(abs(p2 - 0.8) < 0.06, "volume 200% doubles a 0.4 signal (peak \(p2))")
    check(abs(p4 - 0.6) < 0.05, "volume 150% gives 1.5× (peak \(p4))")
    check(p3 <= 1.0 && p3 > 0.85, "volume 200% on a loud 0.9 signal is limited, not clipped (peak \(p3))")
    check(Boost.soft(0.5, gain: 2) < 1.0 && Boost.soft(3, gain: 2) <= 1.0 && Boost.soft(-3, gain: 2) >= -1.0 && Boost.soft(0.3, gain: 2) == 0.6, "the AVPlayer tap's soft clip stays within ±1 and leaves quiet sound alone")
}
if let nativeClip {
    let (wc, obs) = open(URL(fileURLWithPath: nativeClip))
    let v = wc.view
    if let b = v.backend {
        b.volume = 1.0
        for _ in 0..<5 { v.keyDown(with: key(126)) }            // ↑ at 100%: Flick's own gain, never the Mac's volume
        check(abs(b.volume - 1.25) < 0.001, "↑ ×5 from 100% goes to 125% (\(b.volume))")
        for _ in 0..<40 { v.keyDown(with: key(126)) }
        check(b.volume == 2.0, "↑ stops at 200% (\(b.volume))")
        for _ in 0..<45 { v.keyDown(with: key(125)) }
        check(b.volume < 0.001, "↓ comes all the way back down (\(b.volume))")
        b.volume = 1.0
    }
    // pins: with the controls and info fading while it plays, a pinned one stays
    func alpha() -> (CGFloat, CGFloat) { let a = wc.view.chromeAlpha; return (a.controls, a.info) }
    v.keyDown(with: key(34)); spin(0.3)                         // I: show info
    check(alpha().1 > 0.9, "I shows the info panel")
    spin(2.5)
    check(alpha().0 < 0.1 && alpha().1 < 0.1, "unpinned, the controls and the info fade while it plays (\(alpha()))")
    v.keyDown(with: key(34, shift: true)); spin(2.5)            // ⇧I
    check(v.infoPinned && alpha().1 > 0.9 && alpha().0 < 0.1, "⇧I pins the info: it stays while the controls fade (\(alpha()))")
    v.keyDown(with: key(9, shift: true)); spin(2.5)             // ⇧V
    check(v.controlsPinned && alpha().0 > 0.9, "⇧V pins the controls: they stay up (\(alpha()))")
    v.keyDown(with: key(9, shift: true)); spin(2.5)
    check(!v.controlsPinned && alpha().0 < 0.1, "⇧V again lets them fade (\(alpha()))")
    v.keyDown(with: key(34, shift: true)); v.keyDown(with: key(34)); spin(0.5)
    check(!v.infoPinned, "closing the info panel unpins it")
    obs.forEach { NotificationCenter.default.removeObserver($0) }
    wc.window?.orderOut(nil); wc.view.teardown(); spin(0.3)
}
// one hide timer serves every pointer move: a move shows the controls, moving keeps them up, and they fade after the last one
do {
    let (wc, obs) = open(URL(fileURLWithPath: a[1]).deletingLastPathComponent().appendingPathComponent("long.mp4"))   // (a clip longer than the waits below)
    if wc.view.backend != nil {
        let ev = NSEvent.mouseEvent(with: .mouseMoved, location: NSPoint(x: 300, y: 200), modifierFlags: [], timestamp: 0, windowNumber: wc.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
        spin(3)
        check(wc.view.chromeAlpha.controls < 0.1, "the controls have faded before the pointer moves (\(wc.view.chromeAlpha.controls))")
        wc.view.mouseMoved(with: ev); spin(0.3)
        check(wc.view.chromeAlpha.controls > 0.9, "a pointer move shows the controls (\(wc.view.chromeAlpha.controls))")
        for _ in 0..<12 { spin(0.15); wc.view.mouseMoved(with: ev) }          // 1.8 s of moving, longer than the 0.8 s delay
        check(wc.view.chromeAlpha.controls > 0.9, "…moving on keeps them up (\(wc.view.chromeAlpha.controls))")
        spin(2.5)
        check(wc.view.chromeAlpha.controls < 0.1, "…and they fade after the last move (\(wc.view.chromeAlpha.controls))")
        wc.view.keyDown(with: key(49)); spin(5)                                // Space: pause; the UI clock stops once the controls are gone
        wc.view.keyDown(with: key(49)); spin(1.2)
        check(wc.view.backend?.isPlaying == true && wc.view.chromeAlpha.controls < 0.5, "playing again after a pause with the clock stopped (the controls fade again: \(wc.view.chromeAlpha.controls), playing \(wc.view.backend?.isPlaying ?? false), at \(wc.view.backend?.currentSeconds ?? -1))")
    } else { check(false, "the clip opened for the hide-timer check") }
    obs.forEach { NotificationCenter.default.removeObserver($0) }
    wc.window?.orderOut(nil); wc.view.teardown(); spin(0.3)
}
// a paused clip with the controls hidden: → lands on a subtitle cue and the caption appears (the UI clock had stopped; the seek's completion wakes it)
do {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("flick-caption-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let clip = dir.appendingPathComponent("clip.ts")
    try? FileManager.default.copyItem(at: URL(fileURLWithPath: a[1]).deletingLastPathComponent().appendingPathComponent("en/aac.ts"), to: clip)
    try? "1\n00:00:20,000 --> 00:00:25,000\nHello there\n".write(to: dir.appendingPathComponent("clip.srt"), atomically: true, encoding: .utf8)
    let (wc, obs) = open(clip)
    if wc.view.backend != nil {
        wc.view.testSelectCaption(0); spin(1.5)
        wc.view.keyDown(with: key(49)); spin(4)                               // Space: pause, wait for the controls to go and the clock to stop
        check(wc.view.backend?.isPlaying == false && !wc.view.captionShown && wc.view.chromeAlpha.controls < 0.1, "paused before the cue, controls hidden (playing \(wc.view.backend?.isPlaying ?? true), caption \(wc.view.captionShown))")
        let t = wc.view.backend?.currentSeconds ?? 0
        let steps = Int(((20.5 - t) / 5).rounded(.up))
        for _ in 0..<max(1, steps) { wc.view.keyDown(with: key(124)); spin(0.4) }      // → skips 5 s
        spin(0.8)
        check(wc.view.captionShown, "→ onto a cue shows its caption with the clock stopped (at \(wc.view.backend?.currentSeconds ?? -1) s, subtitle choice \(String(describing: wc.view.captionChoice)) of \(wc.view.captionSources.count))")
    } else { check(false, "the clip opened for the paused-seek caption check") }
    obs.forEach { NotificationCenter.default.removeObserver($0) }
    wc.window?.orderOut(nil); wc.view.teardown(); spin(0.3)
    try? FileManager.default.removeItem(at: dir)
}
// a paused native MP4 after the idle trim (the scrub layer holds the picture, the player is suspended): the clock is stopped, and a skip, a subtitle choice and Play each still work
do {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("flick-trimmed-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let clip = dir.appendingPathComponent("clip.mp4")
    try? FileManager.default.copyItem(at: URL(fileURLWithPath: a[1]).deletingLastPathComponent().appendingPathComponent("long.mp4"), to: clip)
    try? "1\n00:00:00,000 --> 00:59:00,000\nHello there\n".write(to: dir.appendingPathComponent("clip.srt"), atomically: true, encoding: .utf8)
    let (wc, obs) = open(clip)
    if wc.view.backend is NativePlayback {
        spin(1)
        wc.view.keyDown(with: key(49)); spin(5)                               // Space: pause; the controls go, the 3 s idle trim lands
        check(wc.view.backend?.isPlaying == false && wc.view.backend?.isSuspended == true && !wc.view.clockRunning, "paused and trimmed, controls hidden: the UI clock is stopped (suspended \(wc.view.backend?.isSuspended ?? false), clock \(wc.view.clockRunning), \(wc.view.clockWhy))")
        wc.view.testSelectCaption(0); spin(0.6)
        check(wc.view.captionShown, "a subtitle choice on a trimmed, stopped clip shows the caption (\(wc.view.clockWhy))")
        let t0 = wc.view.backend?.currentSeconds ?? 0
        wc.view.keyDown(with: key(124)); spin(1.5)                            // → skips 5 s: the scrub engine, then the hand-off back to the player
        let t1 = wc.view.backend?.currentSeconds ?? 0
        check(t1 > t0 + 3 && wc.view.backend?.isPlaying == false, "→ on a trimmed, stopped clip moves the picture and time on (\(t0) → \(t1))")
        spin(4.5)
        check(!wc.view.clockRunning, "…and the clock stops again after the next trim (\(wc.view.clockWhy))")
        wc.view.keyDown(with: key(49)); spin(1.2)
        check(wc.view.backend?.isPlaying == true && wc.view.clockRunning && (wc.view.backend?.currentSeconds ?? 0) > t1, "Play on a trimmed, stopped clip plays and the clock runs (at \(wc.view.backend?.currentSeconds ?? -1))")
    } else { check(false, "the clip played on the native backend for the trimmed-clock check") }
    obs.forEach { NotificationCenter.default.removeObserver($0) }
    wc.window?.orderOut(nil); wc.view.teardown(); spin(0.3)
    try? FileManager.default.removeItem(at: dir)
}
// an AVPlayer clip paused with the UI clock stopped: a rate change from outside (an AirPlay receiver, the system) restarts the clock
do {
    let (wc, obs) = open(URL(fileURLWithPath: a[1]).appendingPathComponent("tone.m4a"))   // audio only: no scrub engine, so no idle trim holds a target
    // sound-only files play on Flick's own output since 2026-12-09: handed to AVPlayer as the AirPlay command does
    wc.reopenAV(.airPlay); _ = until(15) { wc.view.backend is AVPlayerPlayback }; spin(1.0)
    if let av = wc.view.backend as? AVPlayerPlayback {
        wc.view.keyDown(with: key(49)); spin(4)                                 // Space: pause; the clock stops once the controls are gone
        spin(0.6)
        check(!av.isPlaying && !wc.view.clockRunning, "paused, controls hidden, UI clock stopped (playing \(av.isPlaying), clock \(wc.view.clockRunning), subtitles shown \(wc.view.captionShown), \(wc.view.clockWhy), controls \(wc.view.chromeAlpha.controls), at \(av.currentSeconds) of \(wc.view.duration))")
        av.player.rate = 1; spin(0.4)                                          // from outside PlayerView
        check(av.isPlaying && wc.view.clockRunning, "a rate change from outside starts the UI clock again (playing \(av.isPlaying), clock \(wc.view.clockRunning))")
    } else { check(false, "the clip played on AVPlayer for the rate-change check") }
    obs.forEach { NotificationCenter.default.removeObserver($0) }
    wc.window?.orderOut(nil); wc.view.teardown(); spin(0.3)
}
// a slow two-finger swipe (small steps, 0.003 each) changes the volume instead of rounding away to nothing
do {
    let (wc, obs) = open(URL(fileURLWithPath: a[2]))
    if let b = wc.view.backend {
        b.volume = 0.5
        func scroll(_ dy: Int32) -> NSEvent {
            let c = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: dy, wheel2: 0, wheel3: 0)!
            c.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            return NSEvent(cgEvent: c)!
        }
        for _ in 0..<60 { wc.view.scrollWheel(with: scroll(1)) }
        check(abs(b.volume - 0.5) > 0.1, "60 tiny two-finger steps move the volume (0.5 → \(b.volume))")
        let before = b.volume
        wc.view.keyDown(with: key(126)); spin(0.1)                    // ↑ (or the table's volume-up): whole steps are still whole percents
        check(abs(b.volume * 100 - (b.volume * 100).rounded()) < 0.001 && b.volume != before, "a key step lands on a whole percent (\(b.volume))")
    } else { check(false, "the clip opened for the volume check") }
    obs.forEach { NotificationCenter.default.removeObserver($0) }
    wc.window?.orderOut(nil); wc.view.teardown(); spin(0.3)
}
if a.count > 2 {
    // AVPlayer files (several audio tracks): the tap adds the gain past 100% (read inside the tap, so no sound is needed)
    let (wc, obs) = open(URL(fileURLWithPath: a[2]))
    // several audio tracks play on Flick's own player since 2026-12-09: handed to AVPlayer as the AirPlay command does
    if !(wc.view.backend is AVPlayerPlayback) { wc.reopenAV(.airPlay); _ = until(15) { wc.view.backend is AVPlayerPlayback }; spin(1.0) }
    if let av = wc.view.backend as? AVPlayerPlayback {
        av.volume = 2.0; spin(4.0)
        let st = av.boostStats
        check(st.peakIn > 0.01 && abs(st.peakOut / st.peakIn - 2) < 0.2, "AVPlayer: the tap doubles the sound at 200% (in \(st.peakIn), out \(st.peakOut))")
        check(av.player.volume == 1.0 && av.volume == 2.0, "AVPlayer: the player's own volume stays at 1 while Flick's reads 2")
    } else { check(false, "the AVPlayer clip played on AVPlayer") }
    obs.forEach { NotificationCenter.default.removeObserver($0) }
    wc.window?.orderOut(nil); wc.view.teardown(); spin(0.3)
}

// online subtitles: the OpenSubtitles client against a stand-in server (no network, no account)
final class Stub: URLProtocol {
    static var seen: [URLRequest] = []
    override class func canInit(with r: URLRequest) -> Bool { true }
    override class func canonicalRequest(for r: URLRequest) -> URLRequest { r }
    override func startLoading() {
        var r = request
        if r.httpBody == nil, let s = r.httpBodyStream { s.open(); var d = Data(); var b = [UInt8](repeating: 0, count: 4096); while s.hasBytesAvailable { let n = s.read(&b, maxLength: 4096); if n <= 0 { break }; d.append(b, count: n) }; r.httpBody = d }
        Stub.seen.append(r)
        let path = r.url!.path
        let body: String
        if path.hasSuffix("/subtitles") {
            body = #"{"data":[{"attributes":{"language":"en","download_count":5,"release":"Plain","files":[{"file_id":11}]}},{"attributes":{"language":"fr","download_count":2,"release":"Exact","moviehash_match":true,"files":[{"file_id":22}]}},{"attributes":{"language":"de"}}]}"#
        } else if path.hasSuffix("/login") { body = #"{"token":"TOK"}"# }
        else if path.hasSuffix("/download") { body = #"{"link":"https://dl.example/x.srt","file_name":"x.srt","remaining":9}"# }
        else { body = "1\n00:00:01,000 --> 00:00:02,000\nHello\n" }
        let resp = HTTPURLResponse(url: r.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
do {
    let cfg = URLSessionConfiguration.ephemeral; cfg.protocolClasses = [Stub.self]
    OpenSubtitles.session = URLSession(configuration: cfg)
    OpenSubtitles.service = "com.amplifyinteractions.flick.opensubtitles.featuretest"      // never the real Keychain entries
    OpenSubtitles.apiKey = "KEY"; OpenSubtitles.user = "me"; OpenSubtitles.passwordOverride = "pw"
    check(UserDefaults.standard.string(forKey: "osApiKey") == nil && UserDefaults.standard.string(forKey: "osUser") == nil, "the API key and user name are kept in the Keychain, not UserDefaults")
    check(OpenSubtitles.configured, "the account fields make it configured")
    // the movie hash over a made-up 200000-byte file (reference value computed independently in Python)
    let hf = out.appendingPathComponent("hash.bin")
    try? Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 * 7 + 3) }).write(to: hf)
    check(OpenSubtitles.movieHash(hf) == "60a0df1f5fa2cd40", "the OpenSubtitles hash matches the reference (\(OpenSubtitles.movieHash(hf) ?? "nil"))")
    try? Data(count: 1000).write(to: out.appendingPathComponent("small.bin"))
    check(OpenSubtitles.movieHash(out.appendingPathComponent("small.bin")) == nil, "a file under 64 KB has no hash")
    check(OpenSubtitles.queryFor(URL(fileURLWithPath: "/x/My.Film_2019.1080p.mkv")) == "My Film 2019 1080p", "the search words come from the file name")
    var hits: [OpenSubtitles.Hit] = []
    var done = false
    Task { hits = (try? await OpenSubtitles.search(query: "My Film", language: "en", hash: "abc")) ?? []; done = true }
    _ = until(10) { done }
    check(hits.count == 2 && hits[0].release == "Exact" && hits[0].hashMatch && hits[1].release == "Plain", "search parses the hits, exact release first (\(hits.map(\.release)))")
    let s = Stub.seen.first { $0.url!.path.hasSuffix("/subtitles") }
    check(s?.value(forHTTPHeaderField: "Api-Key") == "KEY" && s?.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("Flick v") == true, "the search carries the API key and a Flick user agent")
    check(s?.url?.query == "languages=en&moviehash=abc&query=My%20Film", "the query is sorted and escaped (\(s?.url?.query ?? "nil"))")
    var got: Data?
    done = false
    Task { got = try? await OpenSubtitles.download(hits[0]); done = true }
    _ = until(10) { done }
    check(got.flatMap { String(data: $0, encoding: .utf8) }?.contains("Hello") == true, "download logs in, asks for the link and fetches the file")
    let dl = Stub.seen.first { $0.url!.path.hasSuffix("/download") }
    check(dl?.value(forHTTPHeaderField: "Authorization") == "Bearer TOK", "the download carries the login token")
    check((dl?.httpBody).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["file_id"] as? Int == 22, "and the file id")
    check(Stub.seen.contains { $0.url!.host == "dl.example" && $0.value(forHTTPHeaderField: "Api-Key") == nil }, "the account key isn't sent to the file host")
    let dest = OpenSubtitles.destination(for: out.appendingPathComponent("Film.mkv"), language: "fr")
    check(dest.lastPathComponent == "Film.fr.srt" && dest.deletingLastPathComponent().path == out.path, "the subtitle is saved beside the video as Film.fr.srt")
    OpenSubtitles.apiKey = ""
    var failure: Error?
    done = false
    Task { do { _ = try await OpenSubtitles.search(query: "x", language: "", hash: nil) } catch { failure = error }; done = true }
    _ = until(5) { done }
    check(failure is OpenSubtitles.Failure, "search without a key fails with a message instead of sending anything")
    OpenSubtitles.user = ""
}
// a web address is remembered by a hash, never kept in full (a link can carry a sign-in token)
do {
    let ud = UserDefaults.standard
    ud.set(["https://old.example/v?token=OLDSECRET": [40.0, 1.0]], forKey: "positions"); PlaybackMemory.reload()
    let web = URL(string: "https://example.com/watch?v=abc&token=SECRET123")!
    PlaybackMemory.save(web, at: 50, duration: 600)
    check(PlaybackMemory.position(for: web, duration: 600) == 50, "a web video's place is found again")
    PlaybackMemory.flush(wait: true)
    let keys = (ud.dictionary(forKey: "positions") ?? [:]).keys
    check(keys.count == 1 && !keys.contains { $0.contains("SECRET") || $0.contains("example") || $0.contains("http") }, "no web address (or token) is stored, and the old full-address entry was dropped")
    PlaybackMemory.saveDelays(web, audio: 0.5, subtitle: 0)
    check(!(ud.dictionary(forKey: "delays") ?? [:]).keys.contains { $0.contains("SECRET") } && PlaybackMemory.delays(for: web).audio == 0.5, "delays are kept under the hash too")
    PlaybackMemory.clear()
    check(PlaybackMemory.position(for: web, duration: 600) == nil && ud.dictionary(forKey: "delays") == nil, "Clear Playback Cache clears them")
}
print("failed:", failed)
exit(failed == 0 ? 0 : 1)

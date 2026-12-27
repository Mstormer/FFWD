import AppKit
import AVFoundation
import CryptoKit
import ScreenCaptureKit
// Edit Audio, Export Audio As…, segment volume, album art and the hover waveform, on real audio files. Nothing is heard
// (the players are muted, the editor's output volume is 0) and no source file is written to (hashed before and after).
//   Bench/audioedittest/audioedittest out-dir clip…     (clips: Bench/make-audioedit-clips.sh; names with "cover" must carry a cover)
// Build: Bench/build-harness.sh audioedittest. Check the exported files afterwards with ffprobe (AVAudioFile can't read Ogg).

var failed = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { failed += 1 } }
func f(_ v: Double) -> String { String(format: "%.2f", v) }
func sha(_ u: URL) -> String { (try? Data(contentsOf: u)).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } ?? "" }
/// RMS of the first channel of a stretch of a file.
func rms(_ url: URL, from: Double, length: Double) -> Double {
    guard let file = try? AVAudioFile(forReading: url) else { return -1 }
    let rate = file.processingFormat.sampleRate, n = AVAudioFrameCount(length * rate)
    guard let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: n) else { return -1 }
    file.framePosition = AVAudioFramePosition(from * rate)
    guard (try? file.read(into: b, frameCount: n)) != nil, b.frameLength > 0, let d = b.floatChannelData else { return -1 }
    var s = 0.0
    for i in 0..<Int(b.frameLength) { s += Double(d[0][i] * d[0][i]) }
    return (s / Double(b.frameLength)).squareRoot()
}

PlayerView.startMuted = true
PlayerView.noSystemUI = true
ClipPlayer.volume = 0
RecorderWindowController.usesMicrophone = false
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "audioedittest")
let args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 2 else { print("usage: audioedittest out-dir clip…"); exit(2) }
let out = URL(fileURLWithPath: args[0]); try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let clips = args.dropFirst().map { URL(fileURLWithPath: $0) }
let before = clips.map(sha)
func leftovers() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: Recording.directory.path)) ?? []).filter { $0.hasPrefix("Edit ") } }
let stale = Set(leftovers())

// 1. the gain list
typealias G = Recording.Gain
check(ClipEdit.setGain([], [100..<200], 6) == [G(range: 100..<200, db: 6)], "gain: a part made louder")
check(ClipEdit.setGain([G(range: 100..<200, db: 6)], [150..<250], -3) == [G(range: 100..<150, db: 6), G(range: 150..<250, db: -3)], "gain: a later change replaces what it covers")
check(ClipEdit.setGain([G(range: 100..<200, db: 6)], [120..<140], 0) == [G(range: 100..<120, db: 6), G(range: 140..<200, db: 6)], "gain: 0 dB puts a part back as recorded")
check(ClipEdit.setGain([G(range: 100..<200, db: 6)], [200..<300], 6) == [G(range: 100..<300, db: 6)], "gain: touching parts of one level join")
check(G(range: 0..<1, db: Recording.Gain.off).factor == 0 && abs(G(range: 0..<1, db: 6).factor - 1.995) < 0.01, "gain: −30 dB is silence, +6 dB doubles")

// 2. every clip into the editor's format and out in the four export formats
for (n, url) in clips.enumerated() {
    let name = url.deletingPathExtension().lastPathComponent
    var last = 0.0
    guard let r = try? AudioImport.read(url, progress: { last = $0 }) else { check(false, "\(name): reads"); continue }
    let want = FFAudioPlayback.open(url).map { $0.0.duration } ?? -1
    check(abs(r.seconds - want) < 0.15 && r.channels <= 2 && r.sampleRate <= 48000 && r.clips.count == 1 && last > 0.9,
          "\(name): read in, \(f(r.seconds)) s of \(f(want)) s, \(r.channels) ch at \(Int(r.sampleRate)) Hz, progress to \(f(last))")
    check(r.peaks.count > Int(r.seconds * 90) && (r.peaks.max() ?? 0) > 0.05, "\(name): waveform figures (\(r.peaks.count), loudest \(f(Double(r.peaks.max() ?? 0))))")
    for fmt in ExportFormat.allCases {
        let to = out.appendingPathComponent("\(name).\(fmt.rawValue)")
        let ok = (try? r.export(to: to, format: fmt)) != nil
        let size = ((try? FileManager.default.attributesOfItem(atPath: to.path))?[.size] as? Int) ?? 0
        check(ok && size > 2000, "\(name): exported as \(fmt.title) (\(size / 1000) kB)")
    }
    if n == 0 {
        // the second second 12 dB quieter, the third silent, the fourth 6 dB louder, a cut after them: read back from the WAV
        let rate = Int64(r.sampleRate)
        let plain = rms(out.appendingPathComponent("\(name).wav"), from: 0.2, length: 0.6)
        r.gains = ClipEdit.setGain(ClipEdit.setGain(ClipEdit.setGain([], [rate..<2 * rate], -12), [2 * rate..<3 * rate], Recording.Gain.off), [3 * rate..<4 * rate], 6)
        r.clips = ClipEdit.delete(r.clips, 0..<rate / 2)                       // the levels belong to the sound, not the timeline
        let to = out.appendingPathComponent("\(name)-levels.wav")
        _ = try? r.export(to: to, format: .wav)
        let a = rms(to, from: 0.0, length: 0.4), b = rms(to, from: 0.7, length: 0.6), c = rms(to, from: 1.7, length: 0.6), d = rms(to, from: 2.7, length: 0.6), e = rms(to, from: 3.7, length: 0.6)
        check(abs(a / plain - 1) < 0.05 && abs(b / plain - 0.251) < 0.02 && c < 0.0005 && abs(d / plain - 1.995) < 0.1 && abs(e / plain - 1) < 0.05,
              "\(name): saved levels as recorded \(f(a / plain)), −12 dB \(f(b / plain)), off \(f(c / plain)), +6 dB \(f(d / plain)), after \(f(e / plain)) (level \(f(plain)))")
        // no click where a level changes: the step between neighbouring samples stays what the tone itself makes
        if let file = try? AVAudioFile(forReading: to), let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)), (try? file.read(into: buf)) != nil, let ch = buf.floatChannelData {
            var step: Float = 0
            for i in 1..<Int(buf.frameLength) { step = max(step, abs(ch[0][i] - ch[0][i - 1])) }
            check(step < 0.12, "\(name): no jump at a level's edge (largest step \(f(Double(step))))")
        }
    }
    r.removeFiles(trash: false)
    check(!FileManager.default.fileExists(atPath: r.url.path), "\(name): working copy removed")
}

// 3. the edit window on the first clip
let src = clips[0]
let wc = RecorderWindowController()
let w = wc.window!
let watch = adopt(w)
w.setContentSize(NSSize(width: 640, height: 260))
let cfg = SCStreamConfiguration(); cfg.width = 1280; cfg.height = 520; cfg.showsCursor = false
func shot(_ name: String) {
    guard let img = capture(w, cfg) else { print("capture failed", name); return }
    try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("edit-\(name).png"))
}
var read = false
wc.beginEditing(src, export: false) { read = true }
check(wc.importing && wc.state == .stopped && wc.editing == src, "window: reading the file in")
shot("reading")
var waited = 0.0
while !read && waited < 30 { spin(0.05); waited += 0.05 }
let rec = wc.recording, rate = Int64(rec.sampleRate)
check(read && !wc.importing && wc.importFailed == nil && rec.seconds > 3 && !wc.hasUnsavedAudio && w.title.contains(src.lastPathComponent), "window: read in \(f(waited)) s, nothing unsaved, titled “\(w.title)”")
shot("read")
wc.wave.selection = rate..<2 * rate; wc.refresh()
wc.setVolume(db: -12)
check(wc.gaining && rec.gains == [G(range: rate..<2 * rate, db: -12)] && wc.hasUnsavedAudio, "window: the selection 12 dB quieter is one change, and unsaved")
waited = 0; while wc.gaining && waited < 10 { spin(0.05); waited += 0.05 }
check(!wc.gaining && rec.gainMap?.count == 1 && FileManager.default.fileExists(atPath: rec.gainURL.path), "window: the quieter part is ready to play after \(f(waited)) s")
let asPlayed = rms(rec.gainURL, from: 0.2, length: 0.6) / rms(rec.url, from: 1.2, length: 0.6)
check(abs(asPlayed - 0.251) < 0.02, "window: what Play uses for that part is 12 dB quieter (\(f(asPlayed)))")
shot("quieter")
wc.wave.selection = nil; wc.togglePlay(nil); spin(1.6)
let pos = Double(wc.player.position) / Double(rate)
check(wc.player.isPlaying && pos > 1.1, "window: plays through the quieter part (at \(f(pos)) s)")
wc.togglePlay(nil); spin(0.1)
wc.wave.selection = 2 * rate..<3 * rate; wc.refresh(); wc.setVolume(db: -40)
check(rec.gains.count == 2 && rec.gains[1].db == Recording.Gain.off, "window: below the slider's end is Off")
wc.undoEdit(nil); wc.undoEdit(nil)
check(rec.gains.isEmpty, "window: two undos take both changes back")
wc.redoEdit(nil)
check(rec.gains == [G(range: rate..<2 * rate, db: -12)], "window: redo brings the first back")
wc.wave.selection = rate / 2..<3 * rate; wc.trim(nil)
check(abs(rec.seconds - 2.5) < 0.01 && rec.gains.count == 1, "window: trim keeps the level change (\(f(rec.seconds)) s)")
waited = 0; while wc.gaining && waited < 10 { spin(0.05); waited += 0.05 }
shot("trimmed")
let files = [rec.url, rec.gainURL]
rec.saved = true
w.close(); spin(0.3)
check(files.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) }, "window: closing removes the working copies")
watch.forEach { NotificationCenter.default.removeObserver($0) }

// a window closed while its file is still being read leaves nothing behind
do {
    let wc2 = RecorderWindowController(); let w2 = wc2.window!; let o2 = adopt(w2)
    wc2.beginEditing(clips.last!, export: false)
    w2.close(); spin(1.5)
    o2.forEach { NotificationCenter.default.removeObserver($0) }
}
check(Set(leftovers()).subtracting(stale).isEmpty, "no working copy left in \(Recording.directory.lastPathComponent) (\(Set(leftovers()).subtracting(stale)))")

// the file being edited is never the place a save goes, however its name is spelled
do {
    let dir = out.appendingPathComponent("same"); try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let a = dir.appendingPathComponent("Song.mp3"), link = dir.appendingPathComponent("link.mp3")
    try? FileManager.default.removeItem(at: a); try? FileManager.default.removeItem(at: link)
    try? FileManager.default.copyItem(at: src, to: a); try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: a)
    let other = dir.appendingPathComponent("SONG.MP3")
    let insensitive = FileManager.default.fileExists(atPath: other.path)
    check(RecorderWindowController.sameFile(a, a) && RecorderWindowController.sameFile(a, link) && RecorderWindowController.sameFile(a, other) == insensitive && !RecorderWindowController.sameFile(a, dir.appendingPathComponent("new.mp3")),
          "save: the file itself, a link to it\(insensitive ? " and another spelling of its name" : "") are refused; a new name is not")
}
// a file with two sound tracks: the one asked for is the one read (440 Hz, then 880 Hz)
if let two = clips.first(where: { $0.lastPathComponent.contains("two-tracks") }) {
    func hz(_ i: Int?) -> Double {
        guard let r = try? AudioImport.read(two, audioIndex: i), let file = try? AVAudioFile(forReading: r.url), let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 48000),
              (try? file.read(into: b, frameCount: 48000)) != nil, let d = b.floatChannelData else { return -1 }
        defer { r.removeFiles(trash: false) }
        var n = 0
        for i in 1..<Int(b.frameLength) where (d[0][i - 1] < 0) != (d[0][i] < 0) { n += 1 }
        return Double(n) / 2 / (Double(b.frameLength) / 48000)
    }
    let first = hz(0), second = hz(1)
    check(abs(first - 440) < 3 && abs(second - 880) < 3, "two tracks: the first reads as \(f(first)) Hz, the second as \(f(second)) Hz")
}
// the cover as FFmpeg finds it (what Ogg, WMA and Matroska audio rely on)
for url in clips where url.lastPathComponent.contains("cover") {
    let d = FFDemux.attachedPicture(of: url)
    let img = d.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    check(img?.width == 600, "\(url.lastPathComponent): FFmpeg's attached picture decodes (\(d?.count ?? 0) bytes, \(img?.width ?? 0) px)")
}

// 4. the shortcut rows
let rows = Shortcuts.defaults
check(rows.contains { $0.action == .editAudio && $0.key == "e" && $0.modifiers == NSEvent.ModifierFlags.command.rawValue }
      && rows.contains { $0.action == .exportAudio && $0.key == "e" && $0.modifiers == NSEvent.ModifierFlags([.command, .shift]).rawValue }, "shortcuts: ⌘E edits, ⇧⌘E exports")

// 5. the player: cover, hover waveform
for url in clips {
    let name = url.lastPathComponent, covered = name.contains("cover")
    let pwc = PlayerWindowController(url: url)
    let pw = pwc.window!
    let obs = adopt(pw)
    var t = 0.0
    while pwc.view.backend == nil && !pwc.view.openFailed && t < 15 { spin(0.1); t += 0.1 }
    guard let b = pwc.view.backend else { check(false, "\(name) opens in the player"); continue }
    spin(1.5)
    check(pwc.view.isSoundFile && pwc.view.hasAlbumArt == covered, "\(name) (\(type(of: b))): \(covered ? "its cover is shown" : "no cover, the waveform symbol stays")")
    let pc = SCStreamConfiguration(); pc.width = Int(pw.frame.width); pc.height = Int(pw.frame.height); pc.showsCursor = false
    let kids = Mirror(reflecting: pwc.view).children
    let scrubber = (kids.first { $0.label == "controls" }?.value as? ControlBar)?.scrubber
    let peaks = kids.first { $0.label == "previewSource" }.flatMap { Mirror(reflecting: $0.value).children.first?.value as? AudioPeaks }
    check(peaks != nil && peaks?.progress.bins == 0, "\(name): hover waveform set up, nothing read before the pointer comes")
    // the pointer comes over the player (an event object handed to the view: nothing is posted, the real pointer stays where it is)
    if let e = NSEvent.mouseEvent(with: .mouseMoved, location: NSPoint(x: 40, y: 40), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: pw.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) { pwc.view.mouseMoved(with: e) }
    spin(0.3)
    scrubber?.onHover?(0.5); spin(0.5)
    _ = capture(pw, pc); scrubber?.onHover?(0.5)      // the fades only run while the window is visible: the first capture lets them finish
    if let img = capture(pw, pc) { try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("player-\(name).png")) }
    spin(0.8); scrubber?.onHover?(0.5); spin(0.2)
    // the bubble's own picture (a parked window doesn't run the control bar's fade, so the capture can't show it)
    if let bubble = kids.first(where: { $0.label == "previewBubble" })?.value as? PreviewBubble, let layer = Mirror(reflecting: bubble).children.first(where: { $0.label == "picture" })?.value as? CALayer {
        let cg = layer.contents.map { $0 as! CGImage }
        if let cg { try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("bubble-\(name).png")) }
        check(cg?.width == 384 && abs(bubble.frame.width / (bubble.frame.height - 22) - 3) < 0.1 && bubble.frame.midX > pw.frame.width * 0.3 && bubble.frame.midX < pw.frame.width * 0.7,
              "\(name): the bubble shows a waveform, 3:1, over the middle of the bar (\(bubble.frame), picture \(cg?.width ?? 0) px, alpha \(bubble.alphaValue))")
    } else { check(false, "\(name): bubble found") }
    let p = peaks?.progress ?? (bins: 0, finished: false), length = (b as? FFAudioPlayback)?.duration ?? -1
    check(p.finished && abs(Double(p.bins) / AudioPeaks.perSecond - length) < 0.3, "\(name): hover waveform read (\(p.bins) figures for \(f(length)) s)")
    scrubber?.onHover?(nil)
    // ⌥-click: the bar becomes the file's waveform (the picture is drawn straight from the view), and again puts the bar back
    if let bar = scrubber {
        b.seek(to: length * 0.4) { _ in }; spin(0.6)
        bar.onOptionClick?(); spin(0.4)
        check(SeekWave.on(sound: true) && bar.wave?.count == p.bins && bar.waveLength == Int(length * AudioPeaks.perSecond), "\(name): ⌥-click draws the seek bar as the waveform (\(bar.wave?.count ?? -1) figures over \(bar.waveLength))")
        if let rep = bar.bitmapImageRepForCachingDisplay(in: bar.bounds) { bar.cacheDisplay(in: bar.bounds, to: rep); try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("seekbar-\(name).png")) }
        // A and B of an A-B loop: two red lines on the bar, gone when the loop is cleared (pictured on the waveform and on the plain bar)
        func save(_ tag: String) { if let rep = bar.bitmapImageRepForCachingDisplay(in: bar.bounds) { bar.cacheDisplay(in: bar.bounds, to: rep); try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("\(tag)-\(name).png")) } }
        func reds() -> Int {
            guard let rep = bar.bitmapImageRepForCachingDisplay(in: bar.bounds) else { return -1 }
            bar.cacheDisplay(in: bar.bounds, to: rep)
            var cols = 0
            for x in 0..<rep.pixelsWide { if let c = rep.colorAt(x: x, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB), c.redComponent > 0.8, c.greenComponent < 0.45, c.blueComponent < 0.45 { cols += 1 } }
            return cols
        }
        let scale = Int(pw.backingScaleFactor)
        b.seek(to: length * 0.25) { _ in }; spin(0.5); pwc.view.toggleABLoop(); spin(0.1)
        let one = reds()
        b.seek(to: length * 0.7) { _ in }; spin(0.5); pwc.view.toggleABLoop(); spin(0.1)
        let two = reds(); save("loop-wave")
        bar.onOptionClick?(); spin(0.2)
        let plain = reds(); save("loop-plain")
        check(one == 2 * scale && two == 4 * scale && plain == 4 * scale && bar.loopMarks.count == 2 && abs(bar.loopMarks[0] - (pwc.view.abA ?? -9) / length) < 0.005 && abs(bar.loopMarks[1] - (pwc.view.abB ?? -9) / length) < 0.005 && bar.loopMarks[1] > bar.loopMarks[0] + 0.3,
              "\(name): A then B show as red lines 2 pt wide at \(bar.loopMarks.map { f($0) }) (red columns \(one), \(two), plain bar \(plain))")
        pwc.view.toggleABLoop(); spin(0.1)
        check(reds() == 0 && bar.loopMarks.isEmpty, "\(name): clearing the loop takes the lines away")
        check(!SeekWave.on(sound: true) && bar.wave == nil, "\(name): ⌥-click again brings the plain bar back")
    }
    check(b.isPlaying, "\(name): still playing")
    obs.forEach { NotificationCenter.default.removeObserver($0) }; pw.orderOut(nil); pwc.view.teardown(); spin(0.3)
}

check(zip(clips, before).allSatisfy { sha($0) == $1 }, "no source file changed")
check(cameOnScreen == 0, "the test windows stayed off the mouse's screen")
print(failed == 0 ? "all passed" : "\(failed) FAILED")
exit(failed == 0 ? 0 : 1)

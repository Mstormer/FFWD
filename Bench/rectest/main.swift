import AppKit
import AVFoundation
import ScreenCaptureKit
// Audio recorder checks, with generated tones in place of the microphone (a harness never opens the microphone).
//   Bench/rectest/rectest out-dir [video]      (with a video, the onboarding tour is stepped through and pictured too)
// Build: swiftc -O -swift-version 5 -target arm64-apple-macos14 -o Bench/rectest/rectest $(print -l Player/*.swift | grep -v /main.swift) \
//     Bench/Park.swift Bench/rectest/main.swift -I Player/CFFmpeg -Xcc -IVendor/ffmpeg/include -Xcc -IVendor/lame/include -L Vendor/ffmpeg/lib -L Vendor/lame/lib -Xlinker -rpath -Xlinker $PWD/Vendor/ffmpeg/lib -Xlinker -rpath -Xlinker $PWD/Vendor/lame/lib
// Writes the exported files and window pictures to out-dir; check the Ogg and MP3 files with ffprobe afterwards (see CLAUDE.md).

var failed = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { failed += 1 } }

/// One second each of 440, 880 and 1320 Hz (so every second can be told apart after an edit).
func tone(rate: Double, channels: AVAudioChannelCount, from: Int, frames: Int) -> AVAudioPCMBuffer {
    let f = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!
    let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(frames))!
    b.frameLength = AVAudioFrameCount(frames)
    for c in 0..<Int(channels) { for i in 0..<frames {
        let n = from + i, hz = 440.0 * Double(min(2, n / Int(rate)) + 1)
        b.floatChannelData![c][i] = Float(0.5 * sin(2 * .pi * hz * Double(n) / rate))
    } }
    return b
}

final class ToneCapture: AudioCapture {
    private var timer: Timer?, at = 0
    var onFailure: ((Error) -> Void)?
    func start(_ onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
        timer = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { [self] _ in onBuffer(tone(rate: 48000, channels: 1, from: at, frames: 960)); at += 960 }
    }
    func stop() { timer?.invalidate() }
}

/// The strongest tone in a stretch of a file, by counting zero crossings.
func pitch(_ url: URL, from: Double, length: Double) -> Double {
    // read from the start: a seek inside an MP3 lands a little off and leaves a gap in what AVAudioFile returns
    guard let f = try? AVAudioFile(forReading: url) else { return -1 }
    let rate = f.processingFormat.sampleRate, first = Int(from * rate), n = Int(length * rate)
    guard let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(first + n)) else { return -1 }
    while Int(b.frameLength) < first + n {
        guard let part = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 8192), (try? f.read(into: part)) != nil, part.frameLength > 0 else { break }
        let take = min(Int(part.frameLength), first + n - Int(b.frameLength))
        memcpy(b.floatChannelData![0] + Int(b.frameLength), part.floatChannelData![0], take * MemoryLayout<Float>.size)
        b.frameLength += AVAudioFrameCount(take)
    }
    guard Int(b.frameLength) == first + n else { return -1 }
    let d = b.floatChannelData![0] + first
    var crossings = 0
    for i in 1..<n where (d[i - 1] < 0) != (d[i] < 0) { crossings += 1 }
    return Double(crossings) / 2 / length
}

func seconds(_ url: URL) -> Double { (try? AVAudioFile(forReading: url)).map { Double($0.length) / $0.fileFormat.sampleRate } ?? -1 }

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : NSTemporaryDirectory())
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

// 1. the edit list
let one: [Range<Int64>] = [0..<300]
check(ClipEdit.split(one, at: 100) == [0..<100, 100..<300], "split inside a clip")
check(ClipEdit.split(one, at: 0) == one && ClipEdit.split(one, at: 300) == one, "split on an edge does nothing")
check(ClipEdit.keep([0..<100, 100..<300], 50..<150) == [50..<100, 100..<150], "trim across a cut")
check(ClipEdit.delete(one, 100..<200) == [0..<100, 200..<300], "delete the middle")
check(ClipEdit.delete([0..<100, 200..<300], 50..<150) == [0..<50, 250..<300], "delete on the edited timeline")
check(ClipEdit.length([0..<50, 250..<300]) == 100 && ClipEdit.starts([0..<50, 250..<300]) == [0, 50], "length and clip starts")

// 2. record, edit, export
for (rate, ch) in [(44100.0, AVAudioChannelCount(1)), (48000.0, 2), (16000.0, 1), (24000.0, 1)] {   // the last two: Bluetooth headset microphones
    let tag = "\(Int(rate))-\(ch)ch"
    let r = Recording(url: out.appendingPathComponent("work-\(tag).caf"))
    try? FileManager.default.removeItem(at: r.url)
    var at = 0
    while at < Int(rate) * 3 { let n = min(4096, Int(rate) * 3 - at); r.append(tone(rate: rate, channels: ch, from: at, frames: n)); at += n }
    r.finish()
    check(r.writeError == nil && r.frames == Int64(rate) * 3 && abs(r.peaks.count - 300) <= 1, "\(tag): 3 s recorded, \(r.peaks.count) peaks")
    check(r.peaks.allSatisfy { $0 > 0.4 && $0 < 0.6 }, "\(tag): peaks follow the level")
    // cut out the middle second: 440 Hz then 1320 Hz stay
    r.clips = ClipEdit.delete(r.clips, Int64(rate)..<Int64(rate) * 2)
    for f in ExportFormat.allCases {
        let u = out.appendingPathComponent("out-\(tag).\(f.rawValue)")
        do {
            let files = try r.export(to: u, format: f)
            let size = (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int) ?? 0
            check(files == [u] && size > 1000, "\(tag): \(f.rawValue) written, \(size) bytes")
            if f != .ogg {       // AVAudioFile can't read Ogg; ffprobe checks that one
                check(abs(seconds(u) - 2) < 0.06, "\(tag): \(f.rawValue) is 2 s (\(seconds(u)))")
                let a = pitch(u, from: 0.3, length: 0.4), b = pitch(u, from: 1.3, length: 0.4)
                check(abs(a - 440) < 15 && abs(b - 1320) < 30, "\(tag): \(f.rawValue) holds second 1 then second 3 (\(Int(a)) Hz, \(Int(b)) Hz)")
            }
        } catch { check(false, "\(tag): \(f.rawValue) export: \(error.localizedDescription)") }
    }
    // every quality level: a file of the right length, bigger at each step up
    for f in ExportFormat.allCases where !f.levels(sampleRate: rate).isEmpty {
        var sizes: [Int] = [], ok = true
        for l in f.levels(sampleRate: rate).indices {
            let u = out.appendingPathComponent("q\(l)-\(tag).\(f.rawValue)")
            do {
                _ = try r.export(to: u, format: f, level: l)
                sizes.append((try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int) ?? 0)
                // known: at 24 kHz mono, 48 kbps, MP3's length frame doesn't fit, so players count the encoder's 0.06 s of padding
                let known = f == .mp3 && rate == 24000 && l == 0
                if f != .ogg, abs(seconds(u) - 2) > (known ? 0.07 : 0.06) { ok = false; print("   ", u.lastPathComponent, seconds(u), "s") }
            } catch { ok = false; print("   ", f.rawValue, l, error.localizedDescription) }
        }
        let rising = sizes.count == f.levels(sampleRate: rate).count && zip(sizes, sizes.dropFirst()).allSatisfy { $0 < $1 }
        check(ok && rising, "\(tag): \(f.rawValue) quality levels \(f.levelTitles(channels: Int(ch), sampleRate: rate)) → \(sizes) bytes")
    }
    // each clip to its own file
    do {
        let files = try r.export(to: out.appendingPathComponent("parts-\(tag).m4a"), format: .m4a, separately: true)
        check(files.count == 2 && files.allSatisfy { abs(seconds($0) - 1) < 0.06 }, "\(tag): two clips saved as two 1 s files (\(files.map(\.lastPathComponent)))")
    } catch { check(false, "\(tag): separate export: \(error.localizedDescription)") }
}

// sensitivity: half gain halves the level, a large gain stops at full scale
do {
    let r = Recording(url: out.appendingPathComponent("work-gain.caf"))
    try? FileManager.default.removeItem(at: r.url)
    r.gain = 0.5
    for i in 0..<25 { r.append(tone(rate: 48000, channels: 1, from: i * 960, frames: 960)) }
    r.gain = 8
    for i in 25..<50 { r.append(tone(rate: 48000, channels: 1, from: i * 960, frames: 960)) }
    r.finish()
    let p = r.peaks
    check(p.count >= 95 && p[5..<45].allSatisfy { $0 > 0.2 && $0 < 0.3 }, "gain: 0.5× halves the level (\(p[10]))")
    check(p[55..<95].allSatisfy { $0 > 0.99 && $0 <= 1 }, "gain: 8× stops at full scale (\(p[60]))")
}
// sources: listing asks for nothing; the choice survives in the default
do {
    let mics = RecordingInput.microphones()
    print("microphones:", mics.map(\.name))
    check(mics.allSatisfy { AVCaptureDevice(uniqueID: $0.uid) != nil }, "source: every listed microphone can be found again by its ID")
    RecordingInput.current = .system; check(RecordingInput.current == .system, "source: System Audio is remembered")
    RecordingInput.current = .mic(uid: "x:y"); check(RecordingInput.current == .mic(uid: "x:y"), "source: a microphone is remembered by its UID")
    RecordingInput.current = .systemApp(bundleID: "com.example.app"); check(RecordingInput.current == .systemApp(bundleID: "com.example.app") && !RecordingInput.current.needsMicrophone, "source: one app is remembered by its bundle ID and asks for no microphone")
    RecordingInput.addMicrophone = true
    check(RecordingInput.current.needsMicrophone && RecordingInput.current.mixesMicrophone && RecordingInput.lastMicrophone == .mic(uid: "x:y"), "source: + Microphone with an app needs the microphone and uses the one chosen last")
    RecordingInput.current = .system; check(RecordingInput.current.mixesMicrophone, "source: + Microphone stays on for System Audio")
    RecordingInput.addMicrophone = false; check(!RecordingInput.current.needsMicrophone, "source: off, System Audio asks for no microphone")
    UserDefaults.standard.removeObject(forKey: "recordingAddMicrophone"); UserDefaults.standard.set("mix", forKey: "recordingSource")
    check(RecordingInput.current == .system && RecordingInput.addMicrophone, "source: 0.4.2's Microphone + System Audio choice reads as System Audio with + Microphone on")
    RecordingInput.current = .defaultMic
    check(RecordingInput.lastMicrophone == .defaultMic, "source: choosing the default microphone makes it the one the mix uses")
    print("apps:", RecordingInput.apps().map(\.name))
}
// the mix: a microphone tone (any rate, mono) laid over a 3 kHz stereo "system" tone, pushed as the two captures would
func sine(_ hz: Double, amp: Float, from: Int, frames: Int) -> AVAudioPCMBuffer {
    let b = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!, frameCapacity: AVAudioFrameCount(frames))!
    b.frameLength = AVAudioFrameCount(frames)
    for c in 0..<2 { for i in 0..<frames { b.floatChannelData![c][i] = amp * Float(sin(2 * .pi * hz * Double(from + i) / 48000)) } }
    return b
}
/// How strong one pitch is in a stretch of samples (its amplitude).
func level(_ d: [Float], _ hz: Double) -> Double {
    var re = 0.0, im = 0.0
    for (i, v) in d.enumerated() { let a = 2 * .pi * hz * Double(i) / 48000; re += Double(v) * cos(a); im += Double(v) * sin(a) }
    return 2 * (re * re + im * im).squareRoot() / Double(d.count)
}
do {        // the Mac's side at another rate (an output device at 44.1 kHz): still one second out, with its pitch kept
    var l: [Float] = []
    let m = AudioMixer { b in l.append(contentsOf: UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength))) }
    let f = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
    func sys(_ k: Int) {                      // buffer k arrives when its sound ends
        let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 4410)!; b.frameLength = 4410
        for c in 0..<2 { for i in 0..<4410 { b.floatChannelData![c][i] = 0.3 * Float(sin(2 * .pi * 3000 * Double(k * 4410 + i) / 44100)) } }
        m.system(b, at: Double(k + 1) * 0.1)
    }
    for k in 0..<10 {                         // the converter hands frames out unevenly
        sys(k); m.microphone(tone(rate: 48000, channels: 1, from: k * 4800, frames: 4800), at: Double(k + 1) * 0.1)
    }
    m.flush()
    let mid = Array(l[9600..<38400])
    check(l.count == 48000 && abs(level(mid, 3000) - 0.3) < 0.05 && abs(level(mid, 440) - 0.5) < 0.05, "mix: system sound at 44.1 kHz is brought to 48 kHz (3 kHz \(String(format: "%.2f", level(mid, 3000))))")
}
for (rate, withSystem) in [(44100.0, true), (16000.0, true), (48000.0, true), (44100.0, false)] {
    var l: [Float] = [], r: [Float] = [], formatOK = true
    let m = AudioMixer { b in
        formatOK = formatOK && b.format.sampleRate == 48000 && b.format.channelCount == 2
        l.append(contentsOf: UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength))); r.append(contentsOf: UnsafeBufferPointer(start: b.floatChannelData![1], count: Int(b.frameLength)))
    }
    let step = Int(rate) / 10
    for k in 0..<10 {                                  // one second, a tenth at a time
        if withSystem { m.system(sine(3000, amp: 0.3, from: k * 4800, frames: 4800), at: Double(k + 1) * 0.1) }
        m.microphone(tone(rate: rate, channels: 1, from: k * step, frames: step), at: Double(k + 1) * 0.1)
    }
    m.flush()
    let tag = "mix \(Int(rate)) Hz microphone" + (withSystem ? "" : ", no system sound")
    check(formatOK && abs(l.count - 48000) < 600 && l.count == r.count, "\(tag): one second of 48 kHz stereo came out (\(l.count) frames)")
    if l.count > 40000 {
        let mid = Array(l[9600..<38400]), a = level(mid, 440), b = level(mid, 3000), rb = level(Array(r[9600..<38400]), 440)
        check(abs(a - 0.5) < 0.05 && abs(rb - 0.5) < 0.05 && (withSystem ? abs(b - 0.3) < 0.05 : b < 0.01), "\(tag): the microphone is in both channels\(withSystem ? " with the system sound over it" : " and nothing else") (440 Hz \(String(format: "%.2f", a)), 3 kHz \(String(format: "%.2f", b)))")
    }
}
do {        // system sound that arrives with no microphone to pace it is held to half a second, then goes out with the next microphone sound
    var n = 0
    let m = AudioMixer { n += Int($0.frameLength) }
    for k in 0..<20 { m.system(sine(3000, amp: 0.3, from: k * 4800, frames: 4800), at: Double(k + 1) * 0.1) }
    m.microphone(tone(rate: 48000, channels: 1, from: 0, frames: 4800), at: 2.0); m.flush()
    check(n == 4800, "mix: the microphone sets the pace (\(n) frames out for 4800 in)")
}
do {        // the two tracks are in step: a click at the same moment in both lands on the same frame, though the Mac's side started
            // 0.45 s earlier, pauses for half a second and comes in other buffer sizes
    var mic: [Float] = [], side: [Float] = []
    let m = AudioMixer { _ in }
    m.separate = { a, b in mic.append(contentsOf: UnsafeBufferPointer(start: a.floatChannelData![0], count: Int(a.frameLength))); side.append(contentsOf: UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength))) }
    let clicks = [48000, 120000]              // at 1.0 s and 2.5 s on the clock
    func buf(_ channels: Int, from: Int, frames: Int) -> AVAudioPCMBuffer {
        let b = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: 48000, channels: AVAudioChannelCount(channels))!, frameCapacity: AVAudioFrameCount(frames))!; b.frameLength = AVAudioFrameCount(frames)
        for c in 0..<channels { for i in 0..<frames { b.floatChannelData![c][i] = clicks.contains(from + i) ? 1 : 0 } }
        return b
    }
    var events: [(Double, Bool, Int, Int)] = []           // when it arrives, microphone?, first frame, frames
    var f = 0; while f < 144000 { if f < 72000 || f >= 96000 { events.append((Double(f + 3000) / 48000 + 0.002, false, f, 3000)) }; f += 3000 }      // the Mac's side: nothing from 1.5 s to 2.0 s
    f = 21600; while f < 144000 { events.append((Double(f + 4096) / 48000 - 0.003, true, f, 4096)); f += 4096 }                                     // the microphone from 0.45 s
    for e in events.sorted(by: { $0.0 < $1.0 }) { if e.1 { m.microphone(buf(1, from: e.2, frames: e.3), at: e.0) } else { m.system(buf(2, from: e.2, frames: e.3), at: e.0) } }
    m.flush()
    let a = mic.indices.filter { mic[$0] > 0.5 }, b = side.indices.filter { side[$0] > 0.5 }
    check(mic.count == side.count && a.count == 2 && b.count == 2 && zip(a, b).allSatisfy { abs($0 - $1) <= 480 }, "mix: the two tracks are in step (clicks at \(a) and \(b))")
}
// a failure in either half of the mix reaches the recorder, and starting either twice never happens
do {
    final class Stub: AudioCapture { var onFailure: ((Error) -> Void)?; var started = 0, stopped = 0
        func start(_ onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws { started += 1 }; func stop() { stopped += 1 } }
    let a = Stub(), b = Stub(), mix = MixCapture(microphone: a, system: b)
    var got: [String] = []
    mix.onFailure = { got.append(($0 as? LocalizedError)?.errorDescription ?? "?") }
    try? mix.start { _ in }
    b.onFailure?(RecorderError.noSystemAudio); a.onFailure?(RecorderError.noInput)
    mix.stop()
    check(a.started == 1 && b.started == 1 && a.stopped == 1 && b.stopped == 1 && got.count == 2 && got[0] == RecorderError.noSystemAudio.errorDescription, "mix: both sources start and stop together, and a refusal of system audio is reported")
}
// two tracks: the microphone and the Mac's side written in step, their levels chosen afterwards
func samples(_ url: URL, channel: Int = 0) -> [Float] {
    guard let f = try? AVAudioFile(forReading: url), let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)), (try? f.read(into: b)) != nil else { return [] }
    return Array(UnsafeBufferPointer(start: b.floatChannelData![min(channel, Int(f.processingFormat.channelCount) - 1)], count: Int(b.frameLength)))
}
do {
    let r = Recording(url: out.appendingPathComponent("work-tracks.caf")); r.removeFiles(trash: false)
    for k in 0..<20 { r.append(tone(rate: 48000, channels: 1, from: k * 4800, frames: 4800), side: sine(3000, amp: 0.3, from: k * 4800, frames: 4800)) }
    r.finish()
    check(r.hasSide && r.writeError == nil && r.frames == 96000 && r.channels == 2 && r.peaks.count == r.sidePeaks.count && abs(r.peaks.count - 200) <= 1, "tracks: 2 s on two tracks, \(r.peaks.count) and \(r.sidePeaks.count) peaks")
    check(r.peaks.allSatisfy { $0 > 0.4 && $0 < 0.6 } && r.sidePeaks.allSatisfy { $0 > 0.25 && $0 < 0.35 }, "tracks: each track's peaks follow its own level")
    check(abs(seconds(r.url) - 2) < 0.001 && abs(seconds(r.sideURL) - 2) < 0.001, "tracks: both working files are 2 s")
    func mixed(_ name: String, _ mic: Float, _ side: Float) -> (Double, Double) {
        r.micLevel = mic; r.sideLevel = side
        let u = out.appendingPathComponent("tracks-\(name).wav"); _ = try? r.export(to: u, format: .wav)
        let d = samples(u); guard d.count >= 38400 else { return (-1, -1) }
        let mid = Array(d[9600..<38400]); return (level(mid, 440), level(mid, 3000))
    }
    var v = mixed("even", 1, 1); check(abs(v.0 - 0.5) < 0.03 && abs(v.1 - 0.3) < 0.03, "tracks: saved as recorded, both are there (\(v))")
    v = mixed("mic-only", 1, 0); check(abs(v.0 - 0.5) < 0.03 && v.1 < 0.01, "tracks: the Mac's side off leaves the microphone alone (\(v))")
    v = mixed("mic-half", 0.5, 1); check(abs(v.0 - 0.25) < 0.03 && abs(v.1 - 0.3) < 0.03, "tracks: the microphone at half (\(v))")
    v = mixed("side-only", 0, 2); check(v.0 < 0.01 && abs(v.1 - 0.6) < 0.03, "tracks: the microphone off, the Mac's side doubled (\(v))")
    r.micLevel = 1; r.sideLevel = 1
    for f in ExportFormat.allCases {
        let u = out.appendingPathComponent("tracks.\(f.rawValue)")
        do {
            _ = try r.export(to: u, format: f)
            let size = (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int) ?? 0
            check(size > 1000 && (f == .ogg || abs(seconds(u) - 2) < 0.06), "tracks: \(f.rawValue) written, \(size) bytes")
        } catch { check(false, "tracks: \(f.rawValue) export: \(error.localizedDescription)") }
    }
    // one track silenced for a stretch: the other sounds on, the length stays, and it holds through a later cut
    r.micMutes = ClipEdit.union([24000..<40000], [36000..<52800])
    let mutedURL = out.appendingPathComponent("tracks-muted.wav"); _ = try? r.export(to: mutedURL, format: .wav)
    let md = samples(mutedURL), flat = Recording.flat(r.peaks, r.micMutes, 48000)
    check(r.micMutes == [24000..<52800] && md.count == 96000 && level(Array(md[26400..<45600]), 440) < 0.01 && abs(level(Array(md[26400..<45600]), 3000) - 0.3) < 0.03 && abs(level(Array(md[2400..<21600]), 440) - 0.5) < 0.03,
          "tracks: a silenced part of the microphone is silent in the saved file, the Mac's side sounds on")
    check(flat.count == r.peaks.count && flat[50..<110].allSatisfy { $0 == 0 } && flat[0..<50].allSatisfy { $0 > 0.4 } && flat[110...].allSatisfy { $0 > 0.4 }, "tracks: the silenced part is flat in the waveform")
    r.clips = ClipEdit.delete(r.clips, 0..<48000)
    do {
        let u = out.appendingPathComponent("tracks-muted-cut.wav"); _ = try? r.export(to: u, format: .wav); let d = samples(u)
        check(d.count == 48000 && level(Array(d[600..<4200]), 880) < 0.01 && abs(level(Array(d[600..<4200]), 3000) - 0.3) < 0.05, "tracks: the silence stays on the same sound after a cut")
    }
    let cutURL = out.appendingPathComponent("tracks-cut.wav"); _ = try? r.export(to: cutURL, format: .wav)
    let tail = samples(cutURL)
    check(tail.count == 48000 && abs(level(Array(tail[9600..<38400]), 880) - 0.5) < 0.03 && abs(level(Array(tail[9600..<38400]), 3000) - 0.3) < 0.03, "tracks: an edit cuts both tracks alike")
    r.removeFiles(trash: false)
    check(!FileManager.default.fileExists(atPath: r.url.path) && !FileManager.default.fileExists(atPath: r.sideURL.path), "tracks: both working files are removed together")
}
var echoTake: Recording?
// without headphones the microphone hears the Mac: where the Mac's side is silenced, its sound comes out of the microphone too
for bleed in [true, false] {
    var seed: UInt64 = 12345
    func noise(_ n: Int, _ amp: Float) -> [Float] { (0..<n).map { _ in seed = seed &* 6364136223846793005 &+ 1442695040888963407; return (Float((seed >> 40) & 0xFFFF) / 32768 - 1) * amp } }
    let n = 576000, l = noise(n, 0.3), rr = noise(n, 0.3)
    let voice = (0..<n).map { Float(0.2 * sin(2 * .pi * 440 * Double($0) / 48000)) }
    let echo = (0..<n).map { bleed ? 0.3 * ($0 >= 100 ? l[$0 - 100] : 0) + 0.2 * ($0 >= 130 ? rr[$0 - 130] : 0) : 0 }
    Recording(url: out.appendingPathComponent("work-echo-\(bleed).caf")).removeFiles(trash: false)       // (a removed recording never makes a cleaned file)
    let r = Recording(url: out.appendingPathComponent("work-echo-\(bleed).caf"))
    let mono = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!, stereo = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    for k in 0..<n / 4800 {
        let m = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 4800)!, s = AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: 4800)!; m.frameLength = 4800; s.frameLength = 4800
        for i in 0..<4800 { let j = k * 4800 + i; m.floatChannelData![0][i] = voice[j] + echo[j]; s.floatChannelData![0][i] = l[j]; s.floatChannelData![1][i] = rr[j] }
        r.append(m, side: s)
    }
    r.finish()
    r.sideMutes = [96000..<288000]
    if bleed {                                // not ticked (as it comes): the Mac's track is silenced and the microphone left alone
        let off = out.appendingPathComponent("echo-off.wav"); _ = try? r.export(to: off, format: .wav)
        let d = samples(off)
        check(!r.useClean && r.clean == .none && d.count == n && (144000..<240000).allSatisfy { abs(d[$0] - voice[$0] - echo[$0]) < 0.001 }, "echo: unticked, the microphone is as recorded where the Mac's side is silenced")
    }
    r.useClean = true
    let u = out.appendingPathComponent("echo-\(bleed).wav")
    do { _ = try r.export(to: u, format: .wav) } catch { check(false, "echo: export bleed \(bleed) clean \(r.clean) \(error)") }
    let d = samples(u)
    func power(_ a: [Float]) -> Double { a.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(1, a.count)) }
    guard d.count == n else { check(false, "echo: \(d.count) frames saved"); continue }
    let inside = (144000..<240000).map { d[$0] - voice[$0] }, outside = (336000..<480000).map { d[$0] - voice[$0] - echo[$0] - l[$0] }
    if bleed {
        let left = 10 * log10(power(inside) / power(Array(echo[144000..<240000])))
        check(r.clean == .ready && FileManager.default.fileExists(atPath: r.cleanURL.path) && left < -15, "echo: where the Mac's side is silenced its sound is taken out of the microphone (\(String(format: "%.0f", left)) dB left), the voice stays")
        check(power(outside) < 1e-6, "echo: the rest of the microphone track is as recorded")
        check(abs(r.cleanPeaks.count - r.peaks.count) <= 1 && Recording.patched(r.peaks, r.cleanPeaks, r.sideMutes, 48000)[300..<500].allSatisfy { $0 < 0.26 } && r.peaks[300..<500].allSatisfy { $0 > 0.26 }, "echo: the waveform shows the cleaned microphone there")
    } else {
        check(r.clean == .nothing && !FileManager.default.fileExists(atPath: r.cleanURL.path) && power(inside) < 1e-6 && power(outside) < 1e-6, "echo: with headphones (nothing of the Mac in the microphone) the microphone is left exactly as recorded")
    }
    if bleed { echoTake = r; continue }           // played further down, once playing is silent
    r.removeFiles(trash: false)
}
// another microphone taking over mid-recording: its sound is brought to the file's rate and channels
do {
    let r = Recording(url: out.appendingPathComponent("work-switch.caf")); r.removeFiles(trash: false)
    for k in 0..<10 { r.append(tone(rate: 48000, channels: 2, from: k * 4800, frames: 4800)) }
    for k in 0..<10 { r.append(tone(rate: 44100, channels: 1, from: k * 4410, frames: 4410)) }
    r.finish()
    let l = samples(r.url, channel: 0), rr = samples(r.url, channel: 1)
    check(r.writeError == nil && abs(r.frames - 96000) < 600 && r.channels == 2 && l.count > 90000, "switch: a 44.1 kHz mono source continues a 48 kHz stereo recording (\(r.frames) frames)")
    if l.count > 90000 {
        let a = level(Array(l[62000..<88000]), 440), b = level(Array(rr[62000..<88000]), 440)
        check(a > 0.3 && b > 0.3, "switch: its sound is in both channels at its own pitch (\(String(format: "%.2f %.2f", a, b)))")
    }
    r.removeFiles(trash: false)
}
// system audio: only counted, never kept or written (the harness's host already holds the screen permission for its pictures)
if CommandLine.arguments.contains("--system-audio") {
    let cap = SystemAudioCapture()
    var frames = 0, rate = 0.0, chans = 0, failure: Error?
    let l = NSLock()
    cap.onFailure = { e in l.lock(); failure = e; l.unlock() }
    try? cap.start { b in l.lock(); frames += Int(b.frameLength); rate = b.format.sampleRate; chans = Int(b.format.channelCount); l.unlock() }
    let until = Date().addingTimeInterval(3); while Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    cap.stop()
    l.lock(); print("system audio:", frames, "frames", rate, "Hz", chans, "ch", failure.map { "failure: \($0.localizedDescription)" } ?? ""); l.unlock()
    check(failure == nil && frames > 48000 && rate == 48000 && chans == 2, "system audio: about 3 s of 48 kHz stereo arrived")
}

// one app's sound: only counted (`--app-audio=com.apple.finder`); a silent app shows whether silence still arrives
if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--app-audio=") }) {
    let cap: AudioCapture = CommandLine.arguments.contains("--sck") ? SystemAudioCapture(bundleID: String(arg.dropFirst(12))) : AppAudioCapture(bundleID: String(arg.dropFirst(12)))
    var frames = 0, failure: Error?, peak: Float = 0
    let l = NSLock()
    cap.onFailure = { e in l.lock(); failure = e; l.unlock() }
    let began = Date()
    try? cap.start { b in
        l.lock(); frames += Int(b.frameLength)
        if let ch = b.floatChannelData { for i in 0..<Int(b.frameLength) { peak = max(peak, abs(ch[0][i])) } }
        l.unlock()
    }
    while Date() < began.addingTimeInterval(4) { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    cap.stop()
    l.lock(); print("app audio:", frames, "frames in 4 s, loudest sample", peak, failure.map { "failure: \(($0 as? LocalizedError)?.errorDescription ?? $0.localizedDescription)" } ?? ""); l.unlock()
}

// 3. the window, recording a tone
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
RecorderWindowController.usesMicrophone = false
RecorderWindowController.makeCapture = { ToneCapture() }
let wc = RecorderWindowController()
let w = wc.window!
let watch = adopt(w)
w.setContentSize(NSSize(width: 640, height: 230))
let cfg = SCStreamConfiguration(); cfg.width = 1280; cfg.height = 460; cfg.showsCursor = false
func shot(_ name: String) {
    guard let img = capture(w, cfg) else { print("capture failed", name); return }
    try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("recorder-\(name).png"))
    print("captured", name, img.width, img.height)
}
for dark in [false, true] {
    app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    spin(0.2); shot("ready-" + (dark ? "dark" : "light"))
}
let finder = RecordingInput.systemApp(bundleID: "com.apple.finder")
wc.setSystem(on: false); wc.chooseMicrophone(.defaultMic); spin(0.1)
check(wc.micOn && !wc.systemOn && RecordingInput.current == .defaultMic, "window: the microphone alone is the source")
check(wc.micMenuTitles.first == "Default Microphone" && wc.micMenuTitles.count == RecordingInput.microphones().count + 1, "window: the microphone switch lists \(wc.micMenuTitles)")
check(wc.sideMenuTitles.first == "System Audio" && Array(wc.sideMenuTitles.dropFirst()) == RecordingInput.apps().map(\.name), "window: the Mac's sound switch lists System Audio and the open apps (\(wc.sideMenuTitles.count - 1))")
wc.setSystem(on: true); wc.chooseSide(finder); spin(0.1)
check(wc.micOn && wc.systemOn && RecordingInput.current == finder && RecordingInput.current.mixesMicrophone && wc.systemTitle == "Finder", "window: both on records the app with the microphone over it")
shot("source-both")
w.setContentSize(NSSize(width: 600, height: 230)); spin(0.1); shot("source-both-narrow"); w.setContentSize(NSSize(width: 640, height: 230))
if let m = RecordingInput.microphones().last {
    wc.chooseMicrophone(.mic(uid: m.uid)); check(RecordingInput.lastMicrophone == .mic(uid: m.uid) && RecordingInput.current == finder, "window: choosing a microphone beside an app keeps the app as the source")
    wc.chooseMicrophone(.defaultMic)
}
wc.setMicrophone(on: false); spin(0.1)
check(!wc.micOn && wc.systemOn && RecordingInput.current == finder && !RecordingInput.current.needsMicrophone, "window: the microphone off leaves the app alone, with no need for the microphone")
shot("source-app")
wc.setSystem(on: false)
check(wc.micOn && !wc.systemOn && RecordingInput.current == .defaultMic, "window: switching the only one off switches the other on")
wc.setMicrophone(on: false)
check(!wc.micOn && wc.systemOn && RecordingInput.current == finder, "window: and the other way round, back to the app chosen last")
wc.setSystem(on: false); spin(0.1)
wc.setGain(6); spin(0.1)
wc.startRecording()
spin(2.5)
check(wc.state == .recording && wc.recording.frames > 48000, "window: recording (\(wc.recording.frames) frames)")
shot("recording-dark")
wc.stopRecording()
spin(0.2)
let total = ClipEdit.length(wc.recording.clips)
check(wc.state == .stopped && total > 48000, "window: stopped with \(total) frames")
check(wc.hasUnsavedAudio, "window: unsaved after stopping")
// pinch, sideways swipe and up/down swipe on the waveform (the handlers the trackpad events call)
do {
    let v = wc.wave, wide = v.bounds.width
    v.zoom(by: 4, atX: wide / 2)
    check(abs(v.zoom - 4) < 0.01 && v.origin > 0, "wave: pinch at the middle zooms 4× around it (origin \(Int(v.origin)))")
    let o = v.origin
    v.pan(byPoints: -wide / 2); check(v.origin > o, "wave: a swipe to the left moves later")
    v.pan(byPoints: 100_000); check(v.origin == 0, "wave: the view stops at the start")
    v.pan(byPoints: -100_000); let end = v.origin
    v.zoom(by: 1000, atX: 0); check(v.zoom > 4 && v.zoom < 1000, "wave: zoom stops at a quarter second (\(Int(v.zoom))×)")
    v.zoom(by: 0.0001, atX: wide); check(v.zoom == 1 && v.origin == 0 && end > 0, "wave: pinching in returns to the whole recording")
    v.scaleHeight(byPoints: 100); let g = v.gain
    v.scaleHeight(byPoints: 10_000); check(g > 2 && v.gain == 20, "wave: swipe up makes the bars taller, to 20×")
    v.zoom(by: 3, atX: wide / 2); spin(0.2); shot("zoomed")
    v.scaleHeight(byPoints: -10_000); v.zoom(by: 0.0001, atX: 0); check(v.gain == 1, "wave: swipe down brings them back")
}
wc.wave.selection = 24000..<72000
wc.refresh(); spin(0.1); shot("selected-dark")
wc.trim(nil)
check(ClipEdit.length(wc.recording.clips) == 48000, "window: trim keeps the 1 s selection")
wc.wave.onSeek?(12000); wc.split(nil)
check(wc.recording.clips.count == 2, "window: split at the playhead makes two clips")
wc.undoEdit(nil)
check(ClipEdit.length(wc.recording.clips) == 48000 && wc.recording.clips.count == 1, "window: one undo takes back the split only")
wc.undoEdit(nil)
check(ClipEdit.length(wc.recording.clips) == total && wc.recording.clips.count == 1, "window: a second undo restores the recording")
wc.redoEdit(nil); wc.redoEdit(nil)
check(wc.recording.clips.count == 2, "window: redo")
app.appearance = NSAppearance(named: .aqua); spin(0.2); shot("split-light")

// the menu bar's recorder items follow the window's state
check(wc.validateMenuItem(NSMenuItem(title: "Start Over", action: #selector(RecorderWindowController.startOver(_:)), keyEquivalent: "")), "menu: Start Over is on once stopped")
let menu = MainMenu.build(AppDelegate())
func menuItem(_ title: String) -> NSMenuItem? { menu.items.compactMap { $0.submenu?.items.first { $0.title.hasPrefix(title) } }.first }
func enabled(_ title: String) -> Bool { menuItem(title).map { wc.validateMenuItem($0) } ?? false }
check(wc.responds(to: #selector(NSMenuItemValidation.validateMenuItem(_:))), "menu: the recorder window answers validateMenuItem")
check(menuItem("Trim") != nil && menuItem("Split") != nil && menuItem("Save") != nil && menuItem("Undo") != nil && menuItem("New Audio Recording") != nil, "menu: recorder items are in the menu bar")
check(!enabled("Trim"), "menu: Trim is off with no selection")
wc.wave.selection = 1000..<20000; check(enabled("Trim"), "menu: Trim is on with a selection"); wc.wave.selection = nil
_ = enabled("Undo"); check(menuItem("Undo")?.title == "Undo Split", "menu: Undo names the last edit (\(menuItem("Undo")?.title ?? "-"))")
// a file the save panel never asked about is not replaced
do {
    let u = out.appendingPathComponent("keep.wav")
    try Data("mine".utf8).write(to: out.appendingPathComponent("keep 1.wav"))
    var threw = false
    do { _ = try wc.recording.export(to: u, format: .wav, separately: true) } catch { threw = true }
    check(threw && (try? Data(contentsOf: out.appendingPathComponent("keep 1.wav"))) == Data("mine".utf8), "save: an existing numbered file is left alone")
}

// playback, silent: the position moves, a selection stops at its end, the end is reported
ClipPlayer.volume = 0
wc.undoEdit(nil)                                  // one clip of 1 s again
wc.wave.onSeek?(0)
wc.wave.selection = 4800..<24000                  // 0.1 s to 0.5 s
wc.wave.onSeek?(4800)
wc.togglePlay(nil)
check(wc.player.isPlaying, "play: started")
spin(0.2)
let mid = wc.player.position
check(mid > 4800 && mid < 24000, "play: position moves inside the selection (\(mid))")
spin(0.6)
check(!wc.player.isPlaying && abs(wc.player.position - 24000) < 480, "play: stops at the end of the selection (\(wc.player.position))")
wc.wave.selection = nil
wc.wave.onSeek?(43200); wc.togglePlay(nil); spin(0.5)
check(!wc.player.isPlaying && wc.player.position == 48000, "play: runs to the end and stops (\(wc.player.position))")
// the Save dialog, timed (--save-sheet): transparent, on the parked window, cancelled at once; nothing is saved
if CommandLine.arguments.contains("--save-sheet") {
    for round in 1...2 {
        let t0 = CFAbsoluteTimeGetCurrent()
        wc.saveDocument(nil)
        let call = CFAbsoluteTimeGetCurrent() - t0
        var shown = -1.0, worst = 0.0, last = CFAbsoluteTimeGetCurrent()
        while CFAbsoluteTimeGetCurrent() - t0 < 8 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            let t = CFAbsoluteTimeGetCurrent(); worst = max(worst, t - last); last = t
            w.attachedSheet?.alphaValue = 0
            if shown < 0, let sh = w.attachedSheet, sh.isVisible { shown = t - t0 }
            if shown >= 0, t - t0 > shown + 1 { break }
        }
        print(String(format: "save sheet round %d: call %.0f ms, up after %.0f ms, longest stall %.0f ms", round, call * 1000, shown * 1000, worst * 1000))
        if let sh = w.attachedSheet { w.endSheet(sh, returnCode: .cancel) }
        spin(0.8)
    }
}
wc.recording.saved = true                    // nothing to ask on close
try? FileManager.default.removeItem(at: wc.recording.url)
watch.forEach(NotificationCenter.default.removeObserver)

// 4. the tour over a player window (second argument: a video)
if CommandLine.arguments.count > 2 {
    w.orderOut(nil)
    let pw = PlayerWindowController(url: URL(fileURLWithPath: CommandLine.arguments[2]))
    let pwin = pw.window!
    let watch2 = adopt(pwin)
    pwin.setContentSize(NSSize(width: 960, height: 540))
    pw.showWindow(nil); adopt(pwin).forEach(NotificationCenter.default.removeObserver)
    spin(2)
    let cfg2 = SCStreamConfiguration(); cfg2.width = 1920; cfg2.height = 1080; cfg2.showsCursor = false
    Tour.start(in: pw)
    check(Tour.current != nil, "tour: started")
    for i in 0..<Tour.steps.count {
        spin(0.3)
        if let img = capture(pwin, cfg2) {
            try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("tour-\(i + 1).png"))
        } else { check(false, "tour: capture \(i + 1)") }
        if let t = Tour.steps[i].target { check(pw.view.tourRect(t) != nil, "tour: step \(i + 1) has its control") }
        check(Tour.current != nil, "tour: step \(i + 1) showing")
        if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: pwin.windowNumber, context: nil,
                                    characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) { Tour.current?.keyDown(with: e) }
    }
    spin(0.2)
    check(Tour.current == nil && Tour.seen && !pw.view.pinControls, "tour: Return on the last step closes it and marks it seen")
    watch2.forEach(NotificationCenter.default.removeObserver)
    UserDefaults.standard.removeObject(forKey: "onboardingSeen")

    // a blank player: the prompt, its click and switch, the tour over it, then a video into the same window
    pwin.orderOut(nil)
    let video = URL(fileURLWithPath: CommandLine.arguments[2])
    let bw = PlayerWindowController(urls: [])
    guard let bwin = bw.window else { fatalError() }
    let watch3 = adopt(bwin)
    bwin.setContentSize(NSSize(width: 960, height: 540))
    bw.showWindow(nil); adopt(bwin).forEach(NotificationCenter.default.removeObserver)
    var asked = 0
    bw.onOpen = { asked += 1 }
    spin(0.5)
    check(bw.isEmpty && bw.url == nil && bw.prompt?.superview != nil && bwin.title == "Flick", "blank: a player with nothing loaded shows the prompt")
    check(((bw.view.tourView(.speed) as? NSButton)?.title ?? "").hasSuffix("×"), "blank: the speed control shows a speed with nothing loaded")
    _ = bw.prompt?.box.accessibilityPerformPress()
    check(asked == 1, "blank: pressing the box asks for the Open panel")
    check(!Launch.opensPanel && bw.prompt?.auto.state == .off, "blank: the Open panel at launch is off to begin with")
    bw.prompt?.auto.performClick(nil)
    check(Launch.opensPanel, "blank: the switch turns the Open panel at launch on")
    bw.prompt?.auto.performClick(nil)
    check(!Launch.opensPanel, "blank: and off again")
    bw.reopen(audio: nil); bw.togglePlaylist(); bw.view.savePosition()
    for (ch, code) in [(" ", UInt16(49)), ("c", 8), ("]", 30)] {
        if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: bwin.windowNumber, context: nil,
                                    characters: ch, charactersIgnoringModifiers: ch, isARepeat: false, keyCode: code) { bw.view.keyDown(with: e) }
    }
    spin(0.2)
    check(bw.isEmpty, "blank: keys and commands with nothing loaded do nothing")
    if let img = capture(bwin, cfg2) { try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("blank.png")) }
    Tour.start(in: bw)
    spin(0.4)
    check(Tour.current != nil, "blank: the tour starts over a blank player")
    for i in 0..<Tour.steps.count {
        if let t = Tour.steps[i].target { check(bw.view.tourRect(t) != nil, "blank: tour step \(i + 1) has its control") }
        if i == 1, let img = capture(bwin, cfg2) { try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("blank-tour-2.png")) }
        if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: bwin.windowNumber, context: nil,
                                    characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) { Tour.current?.keyDown(with: e) }
        spin(0.3)
    }
    check(Tour.current == nil, "blank: the tour closes")
    UserDefaults.standard.removeObject(forKey: "onboardingSeen")
    bw.handleDrop([URL(fileURLWithPath: "/nonexistent/a.srt")])
    check(bw.isEmpty, "blank: a subtitle file alone doesn't fill it")
    bw.show([video])
    spin(1.5)
    check(!bw.isEmpty && bw.url == video && bw.prompt == nil && bw.view.isPlayingNow, "blank: a video opened next plays in the same window, the prompt gone")
    // a video arriving while the tour is over a blank player: the tour keeps the keys, then hands them to the new view
    let bw2 = PlayerWindowController(urls: [])
    guard let bwin2 = bw2.window else { fatalError() }
    let watch4 = adopt(bwin2)
    bw2.showWindow(nil); adopt(bwin2).forEach(NotificationCenter.default.removeObserver)
    spin(0.3)
    Tour.start(in: bw2)
    spin(0.3)
    bw2.show([video])
    spin(1)
    check(Tour.current != nil && bwin2.firstResponder === Tour.current, "blank: a video opened under the tour leaves the tour up with the keys")
    for _ in 0..<Tour.steps.count {
        if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: bwin2.windowNumber, context: nil,
                                    characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) { Tour.current?.keyDown(with: e) }
        spin(0.2)
    }
    check(Tour.current == nil && bwin2.firstResponder === bw2.view, "blank: the tour then closes and the new video has the keys")
    UserDefaults.standard.removeObject(forKey: "onboardingSeen")
    watch4.forEach(NotificationCenter.default.removeObserver)
    bw2.close()
    watch3.forEach(NotificationCenter.default.removeObserver)
    bw.close()
    UserDefaults.standard.removeObject(forKey: Launch.key)
}
do {      // Start Over: the same window, empty and ready, and the old working file gone
    let old = wc.recording.url
    wc.resetRecording(trash: false); spin(0.1)
    check(wc.recording.clips.isEmpty && wc.recording.url != old && !FileManager.default.fileExists(atPath: old.path) && wc.wave.selection == nil, "start over: an empty recording in the same window, the old working file removed")
    check(!wc.validateMenuItem(NSMenuItem(title: "Start Over", action: #selector(RecorderWindowController.startOver(_:)), keyEquivalent: "")), "start over: off again until something is recorded and stopped")
    shot("started-over")
}
do {      // two tracks in the window: recorded apart, switched while running, levelled afterwards
    final class SineCapture: AudioCapture {
        private var timer: Timer?, at = 0
        var onFailure: ((Error) -> Void)?
        func start(_ onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
            timer = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { [self] _ in onBuffer(sine(3000, amp: 0.3, from: at, frames: 960)); at += 960 }
        }
        func stop() { timer?.invalidate() }
    }
    var parts = 0
    RecorderWindowController.makePart = { _ in parts += 1; return ToneCapture() }
    RecorderWindowController.makeCapture = { MixCapture(microphone: ToneCapture(), system: SineCapture()) }
    app.appearance = NSAppearance(named: .darkAqua)
    wc.setGain(0); wc.setSystem(on: true); wc.setMicrophone(on: true); wc.chooseSide(finder); wc.chooseMicrophone(.defaultMic); spin(0.1)
    check(wc.picksShown.mic && wc.picksShown.side, "start over: both switches can be chosen again, each with its menu button")
    shot("ready-both")
    w.setContentSize(NSSize(width: 600, height: 230)); spin(0.1); shot("ready-both-narrow"); w.setContentSize(NSSize(width: 640, height: 230))
    wc.startRecording(); spin(1.0)
    check(wc.state == .recording && wc.picksShown.mic && wc.picksShown.side && wc.wave.lanes == 2, "tracks: recording on two lanes, the choices still open")
    shot("tracks-recording")
    var before = wc.recording.frames
    wc.chooseMicrophone(.mic(uid: "x:y")); spin(0.6)
    check(parts == 1 && wc.state == .recording && wc.recording.frames > before + 9600 && RecordingInput.lastMicrophone == .mic(uid: "x:y"), "tracks: another microphone takes over while recording (\(wc.recording.frames - before) frames on)")
    before = wc.recording.frames
    wc.chooseSide(.system); spin(0.6)
    check(parts == 2 && wc.state == .recording && wc.recording.frames > before + 9600 && RecordingInput.current == .system, "tracks: the Mac's side is switched while recording")
    wc.stopRecording(); spin(0.2)
    check(!wc.cleanBoxShown, "echo: no checkbox while nothing of the Mac's track is deleted")
    check(wc.recording.hasSide && wc.levelsShown && wc.wave.lanes == 2 && FileManager.default.fileExists(atPath: wc.recording.sideURL.path), "tracks: stopped with two tracks and their level sliders")
    shot("tracks-dark")
    w.setContentSize(NSSize(width: 600, height: 230)); spin(0.1); shot("tracks-narrow"); w.setContentSize(NSSize(width: 640, height: 230))
    do {      // one track selected: Delete silences that part of it, Trim the rest of it; the other track and the length stay
        let len = ClipEdit.length(wc.recording.clips), h = wc.wave.bounds.height
        func ev(_ t: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: t, location: wc.wave.convert(NSPoint(x: x, y: y), to: nil), modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        wc.wave.mouseDown(with: ev(.leftMouseDown, 100, h * 0.75)); wc.wave.mouseDragged(with: ev(.leftMouseDragged, 300, h * 0.8))
        check(wc.wave.selection != nil && wc.wave.selectionLane == 1, "select: a drag inside the lower track selects only it")
        spin(0.1); shot("tracks-select-side")
        wc.wave.mouseDragged(with: ev(.leftMouseDragged, 300, h * 0.2))
        check(wc.wave.selection != nil && wc.wave.selectionLane == nil, "select: a drag across both tracks selects both")
        wc.wave.mouseUp(with: ev(.leftMouseUp, 300, h * 0.2)); wc.wave.selection = nil
        check(wc.wave.selectionLane == nil, "select: no selection, no track")
        wc.recording.saved = true
        wc.wave.selection = 24000..<48000; wc.wave.selectionLane = 1; wc.wave.onSelect?(wc.wave.selection)
        wc.deleteSelection(nil); spin(0.1)
        check(ClipEdit.length(wc.recording.clips) == len && wc.recording.sideMutes == [24000..<48000] && wc.recording.micMutes.isEmpty && wc.wave.selection == nil && !wc.recording.saved,
              "silence: Delete on one track silences that part of it and keeps the length")
        shot("tracks-silenced")
        wc.wave.selection = 0..<12000; wc.deleteSelection(nil)
        check(ClipEdit.length(wc.recording.clips) == len - 12000 && wc.recording.sideMutes == [24000..<48000], "silence: a later cut of both tracks leaves the silence where it was")
        wc.undoEdit(nil); wc.undoEdit(nil)
        check(ClipEdit.length(wc.recording.clips) == len && wc.recording.sideMutes.isEmpty, "silence: undo brings the sound back")
        wc.redoEdit(nil); wc.redoEdit(nil)
        check(ClipEdit.length(wc.recording.clips) == len - 12000 && wc.recording.sideMutes == [24000..<48000], "silence: redo silences it again")
        wc.wave.selection = 4800..<9600; wc.wave.selectionLane = 0; wc.trim(nil)
        check(wc.recording.micMutes == [12000..<16800, 21600..<len] && ClipEdit.length(wc.recording.clips) == len - 12000, "silence: Trim on one track silences the rest of it (\(wc.recording.micMutes))")
        wc.wave.onSeek?(0); wc.togglePlay(nil); spin(0.5)
        check(wc.player.isPlaying && wc.player.position > 12000, "silence: the playhead moves through the silenced microphone (\(wc.player.position))")
        wc.togglePlay(nil)
        wc.wave.onSeek?(len - 12000 - 9600); wc.togglePlay(nil); spin(0.7)
        check(!wc.player.isPlaying, "silence: play reaches the end")
        check(wc.cleanBoxShown && !wc.recording.useClean && wc.recording.clean == .none && !wc.cleaning, "echo: the checkbox is there, off, and nothing is cleaned unasked")
        wc.setCleanMicrophone(true); spin(1.0); shot("tracks-clean-box")
        check(RecordingInput.cleanMicrophone && wc.recording.useClean && !wc.cleaning && wc.recording.clean != .none, "echo: the window makes the cleaned microphone in the background (\(wc.recording.clean))")
        wc.undoEdit(nil)
        check(wc.recording.micMutes.isEmpty, "silence: undo of Trim on one track")
        wc.setCleanMicrophone(false)
        check(!RecordingInput.cleanMicrophone && !wc.recording.useClean, "echo: unticking is remembered")
    }
    wc.recording.saved = true
    wc.setLevels(micDB: -6, sideDB: -30)
    check(!wc.recording.saved && wc.recording.sideLevel == 0 && abs(wc.recording.micLevel - 0.501) < 0.01, "tracks: a level change is unsaved work; the left end is off")
    app.appearance = NSAppearance(named: .aqua); spin(0.2); shot("tracks-levels-light")
    wc.wave.onSeek?(0); wc.togglePlay(nil); spin(0.4)
    check(wc.player.isPlaying && wc.player.tracks == 2 && wc.player.position > 4800, "tracks: both play together (\(wc.player.position))")
    wc.togglePlay(nil)
    let side = wc.recording.sideURL
    wc.resetRecording(trash: false); spin(0.1)
    check(!FileManager.default.fileExists(atPath: side.path) && !wc.levelsShown && wc.wave.lanes == 1, "tracks: Start Over removes both working files and the level sliders")
    // one source again in the same window: a switch while recording, then Play with the other format
    RecorderWindowController.makeCapture = { ToneCapture() }
    wc.startRecording(); spin(0.4)
    before = wc.recording.frames
    wc.chooseMicrophone(.defaultMic); spin(0.5)
    check(parts == 3 && wc.state == .recording && wc.recording.frames > before + 9600, "switch: one source is replaced while recording")
    wc.stopRecording(); spin(0.2)
    wc.togglePlay(nil); spin(0.3)
    check(wc.player.isPlaying && wc.player.tracks == 1 && !wc.levelsShown, "play: a one-track take plays after a two-track one in the same window")
    wc.togglePlay(nil)
    wc.recording.saved = true; wc.resetRecording(trash: false)
}
if let r = echoTake {      // Play goes through the cleaned microphone where the Mac's side is silenced (96000..<288000), and out of it again
    let p = ClipPlayer(); var ended = false
    p.onEnd = { ended = true }
    p.load(r)
    p.play(r.clips, from: 91200, to: nil); spin(0.5)
    check(p.isPlaying && p.tracks == 2 && p.position > 100000, "echo: Play runs into the cleaned part (\(p.position))")
    p.stop()
    p.play(r.clips, from: 283200, to: 297600); spin(0.8)
    check(!p.isPlaying && ended, "echo: Play runs out of the cleaned part and ends")
    r.removeFiles(trash: false)
    check(!FileManager.default.fileExists(atPath: r.cleanURL.path) && !FileManager.default.fileExists(atPath: r.url.path), "echo: the cleaned file goes with the others")
}
print(failed == 0 ? "ALL PASSED" : "\(failed) FAILED", "came on screen:", cameOnScreen)
exit(failed == 0 ? 0 : 1)

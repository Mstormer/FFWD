// Subtitles for a TV (AirSubtitles): the text itself, hostile files, and how it lands in a player.
//   zsh Bench/airstream/build.sh Bench/airsubtest/airsubtest Bench/airsubtest/main.swift; airsubtest film.mkv     (any H.264 or HEVC MKV of 3 min or more)
import AppKit
import AVFoundation
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true; PlayerView.noSystemUI = true; AirPlaySession.loopbackOnly = true
setvbuf(stdout, nil, _IOLBF, 0)
Thread.detachNewThread { while true {                             // never more than 2 GB
    var u = rusage_info_v4(); _ = withUnsafeMutablePointer(to: &u) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }
    if u.ri_phys_footprint > 2 << 30 { print("FAIL memory \(u.ri_phys_footprint >> 20) MB"); exit(9) }; usleep(50_000) } }
var fails = 0
func check(_ ok: Bool, _ t: String) { print(ok ? "ok  " : "FAIL", t); if !ok { fails += 1 } }
func wait(_ s: Double = 10, _ c: () -> Bool) -> Bool { let e = CACurrentMediaTime() + s; while !c() { if CACurrentMediaTime() > e { return false }; spin(0.02) }; return true }

struct Got: Equatable { var a, b: Double; var set, text: String }
func read(_ s: AirSubtitles, _ p: String) -> [Got] {
    guard let d = s.respond(p, fromHere: false)?.data else { return [] }
    var out: [Got] = []
    for b in String(decoding: d, as: UTF8.self).components(separatedBy: "\n\n") where b.contains("-->") {
        let l = b.components(separatedBy: "\n"), i = l.firstIndex { $0.contains("-->") }!, w = l[i].components(separatedBy: " ")
        out.append(Got(a: CaptionParser.time(Substring(w[0]))!, b: CaptionParser.time(Substring(w[2]))!, set: w.dropFirst(3).joined(separator: " "), text: l[(i + 1)...].joined(separator: "\n")))
    }
    return out
}
func whole(_ s: AirSubtitles, _ t: Int, _ n: Int) -> [Got] { var o: [Got] = []; for w in 0..<n { for g in read(s, "t\(t)-\(w).vtt") where !o.contains(g) { o.append(g) } }; return o }
func cue(_ a: Double, _ b: Double, _ t: String) -> Cue { Cue(start: a, end: b, text: t) }
func subs(_ c: [[Cue]], duration: Double = 600, offset: Double = 0, lead: Int = 1) -> AirSubtitles {
    AirSubtitles(c.enumerated().map { AirText(title: "T\($0)", language: ["en", "heb", nil][$0 % 3], cues: $1) }, duration: duration, offset: offset, lead: lead) }

print("-- the words")
do {
    let none = AirSubtitles([], duration: 600, offset: 0, lead: 1); check(none.masterLines == "" && none.variantAttribute == "" && none.respond("t0.m3u8", fromHere: false) == nil, "no texts: nothing in the master")
    let s = AirSubtitles([AirText(title: "Eng\"lish\n", language: "eng", cues: [cue(1, 2, "a")]), AirText(title: "Eng'lish", language: "x\",Y=\"", cues: [cue(1, 2, "b")]), AirText(title: "", language: nil, cues: [cue(1, 2, "c")])], duration: 130, offset: 0, lead: 2)
    print(s.masterLines); let l = s.masterLines.split(separator: "\n")
    check(l.count == 3 && Set((0..<3).map { s.name($0)! }).count == 3, "three names, all different: \((0..<3).map { s.name($0)! })")
    check(l[0].contains("LANGUAGE=\"en\"") && l[1].contains("LANGUAGE=\"und\"") && l.allSatisfy { $0.hasSuffix("DEFAULT=NO,AUTOSELECT=NO,FORCED=NO,URI=\"t\(l.firstIndex(of: $0)!).m3u8\"") }, "languages, nothing picked unasked")
    let p = String(decoding: s.respond("t0.m3u8", fromHere: false)!.data, as: UTF8.self); check(p.contains("t0-2.vtt") && !p.contains("t0-3.vtt") && p.contains("#EXTINF:10.000000"), "130 s in three windows")
    check(String(decoding: s.respond("t0-0.vtt", fromHere: false)!.data, as: UTF8.self).hasPrefix("WEBVTT\nX-TIMESTAMP-MAP=MPEGTS:180000,LOCAL:00:00:00.000\n\n"), "the clock carries the lead")
    for p in ["t3.m3u8", "t0-3.vtt", "t0--1.vtt", "t-0.vtt", "t0-1-.vtt", "t+0-1.vtt", "t0-99999999999999999999.vtt", "t0-0-1-1.vtt", "t.m3u8", "t", "t0.mp4", "t0-0.m3u8", "t٣-0.vtt", ".vtt", ""] where s.respond(p, fromHere: false) != nil { check(false, "answers '\(p)'") }
    check(s.respond("t0-0-7.vtt", fromHere: false) != nil, "an older or newer address still gets today's text")
}
print("-- escaping")
do {
    let t = AirSubtitles.text("Tom & <b>Jerry</b> --> 3\u{0}\u{7}\r\n \n\n\u{2028}שלום, עולם\tx\u{85}二行目\u{1B}[0m\n")
    check(t == "Tom &amp; &lt;b&gt;Jerry&lt;/b&gt; --&gt; 3\nשלום, עולם x\n二行目[0m", t.debugDescription)
    check(AirSubtitles.text("\n \t\u{0}\n") == "" && AirSubtitles.text(String(repeating: "x", count: 5_000_000)).count == 1000, "empty and endless ones")
    let g = read(subs([[cue(1, 2, "\n\n"), cue(3, 4, "WEBVTT\n\n00:00 --> 1")]]), "t0-0.vtt"); check(g.count == 1 && g[0].text == "WEBVTT\n00:00 --&gt; 1", "text that looks like a file: \(g)")
}
print("-- edges, overlaps, two tracks")
do {
    let s = subs([[cue(10, 12, "one"), cue(55, 65, "over"), cue(60, 61, "late"), cue(63, 70, "more"), cue(590, 700, "end")]])
    let a = read(s, "t0-0.vtt"), b = read(s, "t0-1.vtt")
    check(a.last == Got(a: 55, b: 60, set: "", text: "over") && b.first == Got(a: 60, b: 61, set: "", text: "over\nlate") && b.map(\.text) == ["over\nlate", "over", "over\nmore", "more"], "cut alike on both sides of the edge: \(a.last!) \(b)")
    check(read(s, "t0-9.vtt").last?.b == 600, "clipped to the film")
    let plain = subs([[cue(55, 65, "over")]]); check(read(plain, "t0-0.vtt") == read(plain, "t0-1.vtt") && read(plain, "t0-0.vtt").count == 1, "a cue over the edge is whole in both windows")
    // random tracks against the overlay's own rule: at any time, the lines up are the cues with start <= t < end, in file order
    var r = SystemRandomNumberGenerator(), bad = 0
    for _ in 0..<60 {
        func track(_ n: String) -> [Cue] { (0..<120).map { i in let x = Double.random(in: -30...650, using: &r); return cue((x * 10).rounded() / 10, (x * 10).rounded() / 10 + Double(Int.random(in: 1...80, using: &r)) / 10, "\(n)\(i)") }.sorted { $0.start < $1.start } }
        let one = track("a"), two = track("b"), delay = Double(Int.random(in: -600...600, using: &r)) / 10, off = Double(Int.random(in: 0...30, using: &r)) / 10
        let s = subs([one, two], offset: off); let k = Int.random(in: 0...3, using: &r)
        _ = s.set(AirLook(delay: delay, second: [nil, .above(1), .below(1), .top(1)][k]))
        for w in 0..<10 {
            let g = read(s, "t0-\(w).vtt")
            for _ in 0..<20 {
                let t = Double(w) * 60 + Double(Int.random(in: 0..<600, using: &r)) / 10 + 0.05, film = t + off - delay
                func up(_ c: [Cue]) -> [String] { c.filter { $0.start <= film && $0.end > film }.map(\.text) }
                let shown = g.filter { $0.a <= t && $0.b > t }, main = shown.filter { $0.set == "" }.map(\.text), top = shown.filter { $0.set != "" }.map(\.text)
                let want = k == 1 ? up(two) + up(one) : k == 2 ? up(one) + up(two) : up(one)
                if main != (want.isEmpty ? [] : [want.prefix(8).joined(separator: "\n")]) || top != (k == 3 && !up(two).isEmpty ? [up(two).prefix(8).joined(separator: "\n")] : []) { bad += 1; if bad < 4 { print("    ", t, k, main, want, top) } }
            }
        }
    }
    check(bad == 0, "12000 random moments, delays to 60 s both ways, offsets, a second track above, below and on top: \(bad) wrong")
    let q = subs([[cue(1, 2, "a")], [cue(1, 2, "b")]]); check(q.set(AirLook(delay: 1)) && !q.set(AirLook(delay: 1)), "the same look twice changes nothing")
    _ = q.set(AirLook(second: .above(0))); check(read(q, "t0-0.vtt").map(\.text) == ["a"], "never itself as the second"); _ = q.set(AirLook(second: .top(9))); check(read(q, "t0-0.vtt").map(\.text) == ["a"], "nor one that isn't there")
    _ = q.set(AirLook(delay: .nan, height: .infinity, width: -5)); check(read(q, "t0-0.vtt").map(\.set) == ["size:10%"], "a look that is nonsense: \(read(q, "t0-0.vtt"))")
}
print("-- added later")
do {
    let a = AirText(title: "A", language: "en", cues: [cue(1, 2, "a")]), b = AirText(title: "A", language: "en", cues: [cue(1, 3, "b")]); let s = AirSubtitles([a], duration: 100, offset: 0, lead: 1)
    check(!s.update([a]) && s.update([b, a]) && s.slot(of: a) == 0 && s.slot(of: b) == 1 && s.count == 2, "a new one is added, none moves"); let e = AirSubtitles([], duration: 100, offset: 0, lead: 1); check(e.update([a]) && e.variantAttribute != "", "from none to one")
    let t = CACurrentMediaTime(); _ = s.respond("t0-0.vtt", fromHere: true); check(!s.fetchedElsewhere(since: t), "this Mac asking isn't the TV"); _ = s.respond("t0.m3u8", fromHere: false); check(!s.fetchedElsewhere(since: t), "nor is the list alone"); _ = s.respond("t0-0.vtt", fromHere: false); check(s.fetchedElsewhere(since: t), "the TV asking for text is")
}
print("-- hostile")
do {
    let t0 = CACurrentMediaTime(), inf = Double.infinity
    let odd = subs([[cue(.nan, 1, "x"), cue(1, .nan, "x"), cue(-inf, inf, "x"), cue(1e300, 1e301, "x"), cue(5, 4, "x"), cue(7, 7, "x"), cue(9, 10, "good"), cue(8, 8.0001, "x")]]); check(read(odd, "t0-0.vtt").map(\.text) == ["good"], "times that aren't: \(read(odd, "t0-0.vtt"))")
    let long = subs([(0..<300_000).map { cue(0, 600, "line \($0) " + String(repeating: "&", count: 900)) }, (0..<50_000).map { cue(Double($0) * 0.01, Double($0) * 0.01 + 300, "x\($0)") }])
    _ = long.set(AirLook(second: .above(1))); var most = 0, slow = 0.0
    for w in 0..<10 { let t = CACurrentMediaTime(); most = max(most, long.respond("t0-\(w).vtt", fromHere: false)!.data.count, long.respond("t1-\(w).vtt", fromHere: false)!.data.count); slow = max(slow, CACurrentMediaTime() - t) }
    check(most <= AirSubtitles.Most.bytes + 100, String(format: "350000 cues at once: at most %d KB, %.2f s for two windows, %.1f s in all", most / 1024, slow, CACurrentMediaTime() - t0))
    for d in [0, -1, .nan, inf, 1e300, 1e-9] { let s = subs([[cue(0, 1, "a")]], duration: d, offset: .nan); _ = s.respond("t0.m3u8", fromHere: false); _ = s.respond("t0-0.vtt", fromHere: false) }; check(true, "lengths that aren't")
    check(AirSubtitles((0..<5000).map { AirText(title: "t", language: nil, cues: [cue(Double($0), 6000, "a")]) }, duration: 60, offset: 0, lead: 1).count == 100, "at most 100 tracks")
    // many threads at once
    let s = subs([(0..<2000).map { cue(Double($0) / 4, Double($0) / 4 + 1, "a\($0)") }, [cue(1, 2, "b")]])
    DispatchQueue.concurrentPerform(iterations: 2000) { i in if i % 7 == 0 { _ = s.set(AirLook(delay: Double(i % 50))) } else if i % 11 == 0 { _ = s.update([AirText(title: "n\(i)", language: nil, cues: [cue(1, 2, "n")])]) } else { _ = s.respond("t\(i % 2)-\(i % 10).vtt", fromHere: false) } }; check(s.count == 100, "asked and changed at once from many threads")
}

print("-- in a player")
/// The file, but FFWD's zero lies half a second before the first picture.
final class Shifted: AirSource {
    let f: AirMKVTable, by: Double; init(_ f: AirMKVTable, _ by: Double) { self.f = f; self.by = by }
    var url: URL { f.url }; var video: AirVideo { f.video }; var zero: Double { f.zero - by }; var first: Double { f.first }; var duration: Double { f.duration }; var copy: AirCopyTable? { f.copy }
    var sounds: [AirSoundTrack] { [] }; var chapters: [Chapter] { [] }; var mkv: MKVFile? { f.mkv }; var index: MediaIndex? { f.index }; func packets(track: Int) -> AirPackets? { nil }; func close() { f.close() }
}
final class Sink: NSObject, AVPlayerItemLegibleOutputPushDelegate {
    var last = "", err: [Double] = []; var late = 0.0
    func legibleOutput(_ o: AVPlayerItemLegibleOutput, didOutputAttributedStrings s: [NSAttributedString], nativeSampleBuffers: [Any], forItemTime t: CMTime) {
        last = s.map(\.string).joined(separator: " | "); for w in last.split(whereSeparator: \.isWhitespace) { if w.first == "=", let e = Double(w.dropFirst()) { err.append(t.seconds - e) } } }
}
if CommandLine.arguments.count > 1 {
    let url = URL(fileURLWithPath: CommandLine.arguments[1]), film = 0.5
    guard let table = AirMKVTable(url: url), let maker = AirCopy(table) else { print("FAIL can't read \(url.lastPathComponent)"); exit(1) }
    // the same film without texts: the master doesn't change by a byte
    let bare = AirStream(source: table, maker: maker, audio: nil, texts: [])!, now = bare.respond(AirRequest(path: "master.m3u8", fromHere: true, stop: Locked(false)))!
    if case .whole(let d) = now.body { let m = String(decoding: d, as: UTF8.self); check(!m.contains("SUBTITLES"), "no texts: the master has none") }
    // each cue says its item time: film time less the offset, plus the delay (0)
    func texts(_ tag: String) -> [Cue] { stride(from: 0.75, to: table.duration, by: 1).map { cue($0 + film, $0 + film + 0.6, String(format: "%@ =%.3f", tag, $0)) } }
    for wrong in [false, true] {
        let src = Shifted(table, film), st = AirStream(source: src, maker: AirCopy(table)!, audio: nil, texts: [AirText(title: "Hebrew", language: "he", cues: texts("A")), AirText(title: "Signs", language: "en", cues: texts("B")), AirText(title: "Signs", language: "en", cues: texts("C"))])!
        check(abs(st.offset - film) < 1e-9, "offset \(st.offset)")
        let server = AirPlayServer(loopbackOnly: true) { r in
            guard let a = st.respond(r) else { return nil }
            guard wrong, r.path.hasSuffix(".vtt"), case .whole(let d) = a.body else { return a }
            return AirAnswer(type: a.type, body: .whole(Data(String(decoding: d, as: UTF8.self).replacingOccurrences(of: "MPEGTS:90000", with: "MPEGTS:180000").utf8)))
        }!
        let sink = Sink(), item = AVPlayerItem(asset: AVURLAsset(url: server.address.appendingPathComponent("master.m3u8"))), o = AVPlayerItemLegibleOutput(); o.setDelegate(sink, queue: .main); o.suppressesPlayerRendering = true; item.add(o)
        let p = AVPlayer(playerItem: item); p.isMuted = true; var g: AVMediaSelectionGroup?; Task { @MainActor in g = try? await item.asset.loadMediaSelectionGroup(for: .legible) }
        check(wait { g != nil && item.status == .readyToPlay }, "opens"); guard let g else { exit(1) }
        if !wrong { print("    options", g.options.map { "\($0.displayName) [\($0.extendedLanguageTag ?? "-")] \(AVMetadataItem.metadataItems(from: $0.commonMetadata, filteredByIdentifier: .commonIdentifierTitle).count)" }); check(g.options.count == 3 && item.currentMediaSelection.selectedMediaOption(in: g) == nil, "three texts, none on by itself") }
        item.select(g.options[0], in: g); p.play(); spin(5); p.seek(to: CMTime(seconds: 100, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero); spin(5)
        let e = sink.err.map(abs).max() ?? 99; if wrong { check(e > 0.9, String(format: "control, a clock 1 s wrong is seen: %.3f s", e)) } else { check(e < 0.001 && sink.err.count > 5, String(format: "%d cues, at most %.5f s off", sink.err.count, e)) }
        p.replaceCurrentItem(with: nil); server.stop(); st.close()
    }
}
print(fails == 0 ? "ALL PASS" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)

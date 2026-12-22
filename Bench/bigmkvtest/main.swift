import AppKit
import AVFoundation
import ScreenCaptureKit
// Large Matroska files: how long the parse and the index take, what the tables cost, and how soon a parked,
// muted player window shows a moving picture; then seeks across the file (also near the end).
//   build: the Bench/build-harness.sh line with Bench/bigmkvtest/OldMKV.swift added (the parser before 2026-12-11)
//   Bench/bigmkvtest/bigmkvtest compare file…  the new tables against the old parser's, packet for packet; every stretch against its slice
//   Bench/bigmkvtest/bigmkvtest stretch file…  (big files with Cues) with the whole table held back (FFWD_MKV_HOLD): seeks across the
//                                              file, 4x play across stretch ends, then a 3 s hold: the hand-over to the whole table while playing
//                                              (clock steps, longest quiet stretch in the tone, subtitles arriving)
//   Bench/bigmkvtest/bigmkvtest lazy file…     times MKVLazy: header and cues, first stretch, stretches across the file, the whole table
//   Bench/bigmkvtest/bigmkvtest parse file…    times MKVFile(url:) and MediaIndex(mkv:), table memory
//   Bench/bigmkvtest/bigmkvtest open file…     open → backend → clock moving; seeks to 1, 10, 50, 95 % and 5 s from the end
// For a cold read, drop the file's pages from the cache first (msync MS_INVALIDATE through a shared mapping, no sudo).
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
UserDefaults.standard.set(false, forKey: "resumeOnOpen")
let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "playback test")
let args = Array(CommandLine.arguments.dropFirst())
guard let mode = args.first else { print("usage: bigmkvtest parse|open file…"); exit(2) }
func now() -> Double { CACurrentMediaTime() }
func mb(_ b: Int) -> String { String(format: "%.1f MB", Double(b) / 1048576) }
var failures = 0
/// MKVLazy.full() from synchronous code (the run loop keeps going meanwhile).
func runFull(_ lz: MKVLazy) -> (MKVFile, MediaIndex)? {
    var out: (MKVFile, MediaIndex)?, done = false
    Task { out = await lz.full(); done = true }
    while !done { spin(0.01) }
    return out
}

func snapshot(_ w: NSWindow) -> [UInt8]? {
    let cfg = SCStreamConfiguration(); cfg.width = 320; cfg.height = 200
    guard let img = capture(w, cfg) else { return nil }
    var px = [UInt8](repeating: 0, count: 32 * 32)
    let ctx = CGContext(data: &px, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 32, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
    ctx.draw(img.cropping(to: CGRect(x: 0, y: img.height / 5, width: img.width, height: img.height * 3 / 5)) ?? img, in: CGRect(x: 0, y: 0, width: 32, height: 32))
    return px
}

// the sound on its way out, before the volume (so it works muted): the peak of every 5 ms
let peaks = Locked([Float]())
let loudAt = Locked(0.0)
AudioOut.probe = { b in
    guard let d = b.floatChannelData else { return }
    let n = Int(b.frameLength), step = max(1, Int(b.format.sampleRate * 0.005))
    var add: [Float] = []
    var i = 0
    while i < n { var m: Float = 0; for j in i..<min(n, i + step) { m = max(m, abs(d[0][j])) }; add.append(m); i += step }
    peaks.value += add
    if add.contains(where: { $0 > 0.01 }) { loudAt.value = CACurrentMediaTime() }
}
/// Longest run of near-silent 5 ms peaks since `from` (an index into peaks), in seconds.
func quiet(since from: Int) -> Double {
    var best = 0, run = 0
    for p in peaks.value.dropFirst(from) { if p < 0.01 { run += 1; best = max(best, run) } else { run = 0 } }
    return Double(best) * 0.005
}
/// Samples the clock every 20 ms for `secs`: largest forward step, any step back, longest time it stood still.
func clockWatch(_ cur: () -> Double, _ secs: Double) -> (moved: Double, maxStep: Double, back: Double, still: Double) {
    var last = cur(), first = last, maxStep = 0.0, back = 0.0, still = 0.0, stillSince = now()
    let t0 = now()
    while now() - t0 < secs {
        spin(0.02)
        let c = cur()
        maxStep = max(maxStep, c - last); back = max(back, last - c)
        if c != last { still = max(still, now() - stillSince); stillSince = now() }
        last = c
    }
    still = max(still, now() - stillSince)
    _ = first
    return (last - first, maxStep, back, still)
}

// bigmkvtest table: the compact packet table against plain values: ordinary sound, large video frames, odd times, uneven durations, out of order
if mode == "table" {
    var g = SystemRandomNumberGenerator()
    func check(_ name: String, _ n: Int, sort: Bool = false, _ make: (Int, inout Int64) -> MKVFile.Packet) {
        var at: Int64 = 4096, plain: [MKVFile.Packet] = []
        let t = PacketTable(), part = PacketTable()
        for i in 0..<n { let p = make(i, &at); plain.append(p); if i < n / 3 { t.append(p) } else { part.append(p) } }
        t.append(contentsOf: part)
        if sort { t.sortByOffset(); plain.sort { $0.offset < $1.offset } }
        func eq(_ a: MKVFile.Packet, _ b: MKVFile.Packet) -> Bool { a.pts == b.pts && a.offset == b.offset && a.size == b.size && a.keyframe == b.keyframe && a.discardable == b.discardable && a.duration == b.duration }
        var ok = t.count == plain.count && !zip(t, plain).contains { !eq($0, $1) }
        for _ in 0..<2000 where n > 0 {
            let p = plain.randomElement(using: &g)!
            let o = p.offset + Int64.random(in: -3...3)
            if t.first(atOrAfter: o) != (plain.firstIndex { $0.offset >= o } ?? n) { ok = false; break }
        }
        if !ok { failures += 1 }
        print("\(ok ? "ok  " : "FAIL") \(name): \(n) packets, \(String(format: "%.1f", Double(t.bytes) / Double(max(1, n)))) bytes each")
    }
    func pk(_ pts: Int64, _ at: inout Int64, _ size: Int32, key: Bool = true, disc: Bool = false, dur: Int32 = 0) -> MKVFile.Packet {
        defer { at += Int64(size) + Int64.random(in: 4...900) }
        return MKVFile.Packet(pts: pts, offset: at, size: size, keyframe: key, discardable: disc, duration: dur)
    }
    for n in [0, 1, 63, 64, 65, 128, 5000] { check("sound", n) { i, at in pk(Int64(i) * 5 / 6, &at, Int32.random(in: 0...4000), key: i % 128 == 0, disc: i % 7 == 0, dur: 1) } }
    check("sound, large", 300_000) { i, at in pk(Int64(i) * 5 / 6, &at, Int32.random(in: 0...65535)) }
    check("video", 9000) { i, at in pk(Int64(i) * 42 + [0, 126, 42, -84][i % 4], &at, Int32.random(in: 0...900_000), key: i % 240 == 0) }
    check("odd times", 9000) { i, at in pk([Int64.min, Int64.max, 0, Int64(i)][Int.random(in: 0...3)], &at, 40) }
    check("edges", 9000) { i, at in pk([0, 32767, -32768, 32768, -32769][i / 64 % 5] * Int64(i % 64 > 0 ? 1 : 0), &at, [65535, 65536, 0][i / 640 % 3]) }
    check("uneven durations", 9000) { i, at in pk(Int64(i) * 21, &at, 300, dur: Int32(i % 500 < 90 ? i % 3 : 21)) }
    check("out of order", 9000, sort: true) { i, at in var p = pk(Int64(i), &at, 300); if i % 50 == 0 { p.offset += 20_000 }; return p }
    exit(failures == 0 ? 0 : 1)
}

for path in args.dropFirst() {
    let url = URL(fileURLWithPath: path)
    let name = url.lastPathComponent
    if mode == "compare" {
        func same(_ a: MKVFile.Packet, _ b: MKVFile.Packet) -> Bool {
            a.pts == b.pts && a.offset == b.offset && a.size == b.size && a.keyframe == b.keyframe && a.discardable == b.discardable && a.duration == b.duration
        }
        guard let old = MKVFileOld(url: url) else { print("\(name): old parser refuses it; new: \(MKVFile(url: url) == nil ? "refuses it too" : "FAIL reads it")"); if MKVFile(url: url) != nil { failures += 1 }; continue }
        guard let new = MKVFile(url: url) else { print("FAIL \(name): new parser refuses it"); failures += 1; continue }
        var bad: [String] = []
        if old.tracks.map(\.number) != new.tracks.map(\.number) { bad.append("tracks") }
        if old.chapters.map(\.start) != new.chapters.map(\.start) { bad.append("chapters") }
        if old.duration != new.duration { bad.append("duration \(old.duration) vs \(new.duration)") }
        if old.timecodeScale != new.timecodeScale { bad.append("scale") }
        for t in old.tracks {
            let a = old.packets[t.number]!, b = new.packets[t.number]!
            if a.count != b.count || zip(a, b).contains(where: { !same($0, $1) }) { bad.append("track \(t.number) \(a.count) vs \(b.count)") }
            if old.totals[t.number]?.bytes != new.totals[t.number]?.bytes { bad.append("totals \(t.number)") }
        }
        var line = "\(name): \(bad.isEmpty ? "same tables" : "FAIL " + bad.joined(separator: ", "))"
        if bad.isEmpty == false { failures += 1 }
        // stretches: each must be its slice of the whole table (from its first offset on; video from its first keyframe)
        if let h = MKVFile(url: url, headerOnly: true), let lz = MKVLazy(header: h) {
            var checked = 0, wrong = 0, frames = 0, frameWrong = 0
            let wholeIndex = MediaIndex(mkv: new, origin: lz.origin, duration: lz.duration)
            for t in stride(from: 0.0, through: lz.duration, by: max(0.5, lz.duration / 97)) {
                // the frame a seek lands on: the same from the stretch around it as from the whole table
                guard let s = lz.stretch(at: t), let wi = wholeIndex else { frameWrong += 1; continue }
                for u in [t, t + 0.4321, max(0, t - 0.9)] where u <= lz.duration {
                    frames += 1
                    let a = s.index.samples[s.index.frame(at: u)], b = wi.samples[wi.frame(at: u)]
                    let g = s.index.samples[s.index.gopStart(for: s.index.frame(at: u))], gw = wi.samples[wi.gopStart(for: wi.frame(at: u))]
                    if a.pts != b.pts || a.offset != b.offset || g.offset != gw.offset { frameWrong += 1 }
                }
            }
            if frameWrong > 0 { failures += 1 }
            line += " | seek frames: \(frames) checked, \(frameWrong) differ"
            for s in [lz.first] + stride(from: 0.0, through: lz.duration, by: max(1, lz.duration / 23)).compactMap({ lz.stretch(at: $0) }) + [lz.stretch(at: lz.duration)].compactMap({ $0 }) {
                for t in old.tracks {
                    guard let part = s.mkv.packets[t.number], let whole = old.packets[t.number] else { continue }
                    guard let f = part.first else { continue }
                    let i = whole.first(atOrAfter: f.offset)
                    if i + part.count > whole.count || (0..<part.count).contains(where: { !same(part[$0], whole[i + $0]) }) { wrong += 1 }
                    checked += 1
                }
                if s.index.duration != lz.duration || s.index.startPTS != lz.origin { wrong += 1 }
            }
            let full = runFull(lz)
            let fullSame = full.map { f in old.tracks.allSatisfy { t in let a = old.packets[t.number]!, b = f.0.packets[t.number]!; return a.count == b.count && !zip(a, b).contains { !same($0, $1) } } } ?? false
            if wrong > 0 || !fullSame { failures += 1 }
            line += " | lazy: \(checked) stretch tables, \(wrong) wrong; whole table in the background \(fullSame ? "same" : "FAIL differs")"
        } else { line += " | read whole (no lazy path)" }
        print(line)
        continue
    }
    if mode == "stretch" {
        setenv("FFWD_MKV_HOLD", "600", 1)
        let wc = PlayerWindowController(url: url)
        let w = wc.window!
        let observers = adopt(w)
        defer { observers.forEach { NotificationCenter.default.removeObserver($0) } }
        let t0 = now()
        while wc.view.backend == nil && !wc.view.openFailed && now() - t0 < 60 { spin(0.005) }
        guard let b = wc.view.backend as? NativePlayback, b.stretches != nil else { print("FAIL \(name): not playing from stretches"); failures += 1; w.orderOut(nil); wc.view.teardown(); continue }
        spin(1)
        let dur = wc.view.duration
        var line = "\(name) held: subs \(wc.view.captionTitlesForTest.count) |"
        for f in [0.3, 0.97, 0.05, 0.6, 0.5, -3.0] {
            let target = f < 0 ? dur + f : dur * f
            var landed = -1.0
            let s0 = now()
            b.seek(to: target) { _ in landed = b.currentSeconds }
            while landed < 0 && now() - s0 < 10 { spin(0.01) }
            let ts = now() - s0
            let p0 = peaks.value.count
            let a = snapshot(w)
            let c = clockWatch({ b.currentSeconds }, 1.0)
            let bsnap = snapshot(w)
            let changed = a != nil && bsnap != nil && zip(a!, bsnap!).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } > 32 * 32
            let ok = landed >= 0 && abs(landed - target) < 0.1 && (target > dur - 1.5 || (c.moved > 0.5 && changed && quiet(since: p0 + 40) < 0.1))
            if !ok { failures += 1 }
            line += String(format: " %@%.0f→%.2f %.2fs +%.2f q%.2f%@", ok ? "" : "FAIL ", target, landed, ts, c.moved, quiet(since: p0 + 40), changed ? "" : " still")
        }
        // 4x from the middle for 20 s: 80 s of video, across at least one stretch's end
        var landed = -1.0
        b.seek(to: dur * 0.5) { _ in landed = b.currentSeconds }
        while landed < 0 { spin(0.01) }
        b.play(rate: 4)
        spin(0.5)
        let p0 = peaks.value.count
        let c = clockWatch({ b.currentSeconds }, 20)
        let q4 = quiet(since: p0)
        let ok4 = c.moved > 70 && c.back < 0.05 && c.still < 0.3 && q4 < 0.1
        if !ok4 { failures += 1 }
        line += String(format: " | 4x %@+%.1f s, step max %.2f back %.2f still %.2f s, quiet %.2f s", ok4 ? "" : "FAIL ", c.moved, c.maxStep, c.back, c.still, q4)
        print(line)
        b.pause()
        w.orderOut(nil); wc.view.teardown()
        spin(0.5)
        // the hand-over: held 3 s while playing from 60 s in at 1x
        setenv("FFWD_MKV_HOLD", "3", 1)
        let wc2 = PlayerWindowController(url: url)
        let w2 = wc2.window!
        let obs2 = adopt(w2)
        defer { obs2.forEach { NotificationCenter.default.removeObserver($0) } }
        while wc2.view.backend == nil && !wc2.view.openFailed { spin(0.005) }
        guard let b2 = wc2.view.backend as? NativePlayback else { print("FAIL no player 2"); failures += 1; continue }
        spin(0.3)
        var l2 = -1.0
        b2.seek(to: 60) { _ in l2 = b2.currentSeconds }
        while l2 < 0 { spin(0.01) }
        b2.play(rate: 1)
        spin(0.3)
        let q0 = peaks.value.count
        let subs0 = wc2.view.captionTitlesForTest.count
        let h = clockWatch({ b2.currentSeconds }, 5)
        let qh = quiet(since: q0)
        let snap1 = snapshot(w2); spin(0.3); let snap2 = snapshot(w2)
        let moving = snap1 != nil && snap2 != nil && zip(snap1!, snap2!).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } > 32 * 32
        let okh = h.moved > 4.5 && h.back < 0.05 && h.still < 0.3 && qh < 0.1 && moving
        if !okh { failures += 1 }
        print(String(format: "%@ hand-over while playing: %@+%.2f s in 5 s, step max %.2f back %.2f still %.2f s, quiet %.2f s, pictures %@, subs %d → %d", name, okh ? "" : "FAIL ",
                     h.moved, h.maxStep, h.back, h.still, qh, moving ? "moving" : "STILL", subs0, wc2.view.captionTitlesForTest.count))
        w2.orderOut(nil); wc2.view.teardown()
        spin(0.3)
        unsetenv("FFWD_MKV_HOLD")
        continue
    }
    if mode == "lazy" {
        let t0 = now()
        guard let h = MKVFile(url: url, headerOnly: true) else { print("FAIL \(name): no header"); failures += 1; continue }
        let t1 = now()
        guard let lz = MKVLazy(header: h) else { print("\(name): no lazy path (small, no cues or no duration)"); continue }
        let t2 = now()
        var line = String(format: "%@: header %.1f ms, cues %d + first stretch %.1f ms (%d frames) |", name, (t1 - t0) * 1000, h.cues.count, (t2 - t1) * 1000, lz.first.index.samples.count)
        for f in [0.5, 0.95, 0.25, 0.999] {
            let s0 = now(); let s = lz.stretch(at: lz.duration * f); let s1 = now()
            line += String(format: " @%.0f%% %.1f ms (%d)", f * 100, (s1 - s0) * 1000, s?.index.samples.count ?? -1)
        }
        let f0 = now(); let full = runFull(lz); let f1 = now()
        let bytes = full.map { f in f.0.packets.values.reduce(0) { $0 + $1.bytes } } ?? 0
        let used = full.map { f in f.0.packets.values.reduce(0) { $0 + $1.count * MemoryLayout<MKVFile.Packet>.stride } } ?? 0
        line += String(format: " | whole table %.0f ms, packets %@ (%@ mapped), index %@", (f1 - f0) * 1000, mb(used), mb(bytes), mb((full?.1.samples.count ?? 0) * (MemoryLayout<Sample>.stride + 9)))
        print(line)
        continue
    }
    if mode == "parse" {
        let t0 = now()
        guard let m = MKVFile(url: url) else { print("FAIL \(name): MKVFile nil"); failures += 1; continue }
        let t1 = now()
        let idx = MediaIndex(mkv: m)
        let t2 = now()
        let stride = MemoryLayout<MKVFile.Packet>.stride
        let counts = m.tracks.map { "\($0.number):\(m.packets[$0.number]?.count ?? 0)" }.joined(separator: " ")
        let pkBytes = m.packets.values.reduce(0) { $0 + $1.count * stride }
        _ = m.packets.values.reduce(0) { $0 + $1.bytes }
        let ixBytes = idx.map { $0.samples.count * (MemoryLayout<Sample>.stride + 4 + 4 + 1) } ?? 0
        print(String(format: "%@: parse %.0f ms, index %.0f ms | dur %.1f s | packets %@ = %@ | index %@ (%d samples)", name, (t1 - t0) * 1000, (t2 - t1) * 1000,
                     m.duration, counts, mb(pkBytes), mb(ixBytes), idx?.samples.count ?? 0))
        continue
    }
    let t0 = now()
    let wc = PlayerWindowController(url: url)
    let w = wc.window!
    let observers = adopt(w)
    defer { observers.forEach { NotificationCenter.default.removeObserver($0) } }
    while wc.view.backend == nil && !wc.view.openFailed && now() - t0 < 120 { spin(0.005) }
    guard let b = wc.view.backend else { print("FAIL \(name): no player"); failures += 1; w.orderOut(nil); wc.view.teardown(); continue }
    let tb = now() - t0
    let c0 = b.currentSeconds
    while abs(b.currentSeconds - c0) < 0.001 && now() - t0 < 120 { spin(0.005) }
    let tm = now() - t0
    spin(1)
    let lit = snapshot(w).map { $0.reduce(0) { $0 + Int($1) } / $0.count > 12 } ?? false
    let dur = wc.view.duration
    var line = String(format: "%@: %@ backend %.3f s, clock moving %.3f s, dur %.1f, audio %d, chapters %d, subs %d%@ |", name, String(describing: type(of: b)), tb, tm, dur,
                      wc.view.audioNames.count, wc.view.chapters.count, wc.view.captionTitlesForTest.count, lit ? "" : " BLACK")
    if !lit { failures += 1 }
    for f in [0.01, 0.1, 0.5, 0.95, -5.0] {
        let target = f < 0 ? dur + f : dur * f
        var landed = -1.0
        let s0 = now()
        let be = wc.view.backend ?? b
        be.seek(to: target) { _ in landed = be.currentSeconds }
        while landed < 0 && now() - s0 < 10 { spin(0.01) }
        let ts = now() - s0
        let l0 = now(); var mv = -1.0
        while (loudAt.value < l0 || mv < 0) && now() - l0 < 6 { spin(0.005); if mv < 0, be.currentSeconds - landed > 0.02 { mv = now() - s0 } }
        let snd = loudAt.value >= l0 ? loudAt.value - s0 : -1
        spin(0.6)
        let moved = be.currentSeconds - landed
        let ok = landed >= 0 && abs(landed - target) < 6 && (moved > 0.1 || target > dur - 1)
        if !ok { failures += 1 }
        line += String(format: " %@%.0f→%.1f pic %.2fs moves %.2fs snd %.2fs +%.2f", ok ? "" : "FAIL ", target, landed, ts, mv, snd, moved)
    }
    print(line)
    w.orderOut(nil); wc.view.teardown()
    spin(0.3)
}
print("failures:", failures)
exit(failures > 0 ? 1 : 0)

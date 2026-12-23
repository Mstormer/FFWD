import AVFoundation
// AirPlayPlan against made-up tracks, then real files. Build and run from the repository:
//   zsh Bench/airstream/build.sh Bench/airplantest/airplantest Bench/airplantest/main.swift Bench/airstream/AirPlayPlan.swift Bench/airstream/FragmentedMP4.swift
//   Bench/airplantest/airplantest stream=a.mkv no=b.mkv any=damaged.mkv …
// `any`: a damaged file, which only has to come through without a crash.

AirPlaySession.converter = nil                                    // the rows say when there is one
var passed = 0, failed = 0
func check(_ what: String, _ plan: AirPlayPlan, _ stream: Bool) {
    let ok: Bool
    switch plan { case .copy: ok = stream; case .convert: ok = false; case .no(let why): ok = !stream && !why.isEmpty; case .system: ok = false }
    if ok { passed += 1 } else { failed += 1 }
    print(ok ? "ok  " : "FAIL", what, "->", plan)
}

/// A High profile parameter set: id 0, then chroma format and both depths, as Exp-Golomb numbers.
func sps(profile: UInt8, chroma: Int = 1, depth: Int = 8) -> [UInt8] {
    var bits = ""
    func ue(_ v: Int) { let s = String(v + 1, radix: 2); bits += String(repeating: "0", count: s.count - 1) + s }
    ue(0)
    if profile >= 100 { ue(chroma); if chroma == 3 { bits += "0" }; ue(depth - 8); ue(depth - 8) }
    bits += "1"
    while bits.count % 8 != 0 { bits += "0" }
    let c = Array(bits)
    return [0x67, profile, 0, 40] + stride(from: 0, to: c.count, by: 8).map { UInt8(String(c[$0..<$0 + 8]), radix: 2)! }
}
func avcC(_ profile: UInt8, _ sets: [[UInt8]]) -> Data {
    Data([1, profile, 0, 40, 0xFF, 0xE0 | UInt8(sets.count)] + sets.flatMap { [0, UInt8($0.count)] + $0 } + [0])
}
func hvcC(_ profile: UInt8, chroma: UInt8 = 1, depth: UInt8 = 8) -> Data {
    var c = [UInt8](repeating: 0, count: 23)
    c[0] = 1; c[1] = profile; c[12] = 120; c[16] = 0xFC | chroma; c[17] = 0xF8 | (depth - 8); c[18] = 0xF8 | (depth - 8); c[21] = 3
    return Data(c)
}
func video(_ codec: String, _ cp: Data?, _ w: Int = 1920, _ h: Int = 1080, _ change: (inout MKVFile.Track) -> Void = { _ in }) -> MKVFile.Track {
    var t = MKVFile.Track()
    t.number = 1; t.type = 1; t.codecID = codec; t.codecPrivate = cp; t.width = w; t.height = h
    change(&t)
    return t
}
let AVC = "V_MPEG4/ISO/AVC", HEVC = "V_MPEGH/ISO/HEVC"
let high = avcC(100, [sps(profile: 100)]), main10 = hvcC(2, depth: 10)
func dovi(_ profile: UInt8, compat: UInt8) -> (atom: String, record: Data) {
    ("dvcC", Data([1, 0, profile << 1, 6 << 3 | 5, compat << 4] + [UInt8](repeating: 0, count: 19)))
}
func run(_ what: String, _ t: [MKVFile.Track], _ stream: Bool, scale: Int64 = 1_000_000) { check(what, AirPlayPlan.plan(tracks: t, timecodeScale: scale), stream) }

run("H.264 High", [video(AVC, high)], true)
run("H.264 Main", [video(AVC, avcC(77, [sps(profile: 77)]))], true)
run("H.264 Baseline", [video(AVC, avcC(66, [sps(profile: 66)]))], true)
for p: UInt8 in [88, 110, 122, 244, 44] { run("H.264 profile \(p)", [video(AVC, avcC(p, [sps(profile: p)]))], false) }
run("H.264 High with a 10-bit set", [video(AVC, avcC(100, [sps(profile: 100, depth: 10)]))], false)
run("H.264 High, monochrome", [video(AVC, avcC(100, [sps(profile: 100, chroma: 0)]))], false)
run("H.264 High record, 4:2:2 set", [video(AVC, avcC(100, [sps(profile: 122, chroma: 2)]))], false)
run("H.264 second set 10-bit", [video(AVC, avcC(100, [sps(profile: 100), sps(profile: 100, depth: 10)]))], false)
run("H.264 no codecPrivate", [video(AVC, nil)], false)
run("H.264 empty codecPrivate", [video(AVC, Data())], false)
run("H.264 one byte", [video(AVC, Data([1]))], false)
run("H.264 no sets", [video(AVC, avcC(100, []))], false)
run("H.264 set cut short", [video(AVC, high.prefix(10))], false)
run("H.264 set length past the end", [video(AVC, Data([1, 100, 0, 40, 0xFF, 0xE1, 0xFF, 0xFF, 0x67]))], false)
run("H.264 endless zeros", [video(AVC, avcC(100, [[0x67, 100, 0, 40] + [UInt8](repeating: 0, count: 40)]))], false)
run("H.264 sliced record", [video(AVC, (Data([9, 9, 9]) + high).dropFirst(3))], true)
run("H.264 start codes", [video(AVC, Data([0, 0, 0, 1, 0x67, 100, 0, 40, 0]))], false)
run("HEVC Main", [video(HEVC, hvcC(1))], true)
run("HEVC Main 10", [video(HEVC, main10)], true)
run("HEVC range extensions", [video(HEVC, hvcC(4, chroma: 2, depth: 10))], false)
run("HEVC Main, 4:4:4", [video(HEVC, hvcC(1, chroma: 3))], false)
run("HEVC 12-bit", [video(HEVC, hvcC(2, depth: 12))], false)
run("HEVC cut short", [video(HEVC, main10.prefix(12))], false)
run("HEVC no codecPrivate", [video(HEVC, nil)], false)
run("HEVC start codes", [video(HEVC, Data([0, 0, 0, 1] + [UInt8](repeating: 0x40, count: 30)))], false)
for (id, private_) in [("V_AV1", high), ("V_VP9", nil), ("V_VP8", nil), ("V_MPEG2", nil), ("V_MS/VFW/FOURCC", high), ("V_PRORES", nil), ("V_SOMETHING", nil), ("", nil)] as [(String, Data?)] {
    run("codec \(id)", [video(id, private_)], false)
}
run("packed (ContentEncodings)", [video(AVC, high) { $0.encoded = true }], false)
for s: Int64 in [1, 1000, 100_000, 1_000_000, 1_000_000_000] { run("timecode scale \(s)", [video(AVC, high)], true, scale: s) }
for s: Int64 in [0, -1, -1_000_000, 3, 999_999, 2_000_000_000, .max, .min] { run("timecode scale \(s)", [video(AVC, high)], false, scale: s) }
run("4096x2304", [video(HEVC, main10, 4096, 2304)], true)
run("4097x2304", [video(HEVC, main10, 4097, 2304)], false)
run("4096x2305", [video(HEVC, main10, 4096, 2305)], false)
run("huge size", [video(HEVC, main10, .max, .max)], false)
run("no size", [video(HEVC, main10, 0, 0)], false)
run("negative size", [video(HEVC, main10, -1, .min)], false)
run("nonsense colour code", [video(HEVC, main10) { $0.transfer = .max }], false)
run("Dolby Vision 5", [video(HEVC, main10) { $0.dovi = dovi(5, compat: 0) }], false)
run("Dolby Vision 7", [video(HEVC, main10) { $0.dovi = dovi(7, compat: 6) }], true)
run("Dolby Vision 8.1", [video(HEVC, main10) { $0.dovi = dovi(8, compat: 1) }], true)
run("Dolby Vision record cut short", [video(HEVC, main10) { $0.dovi = ("dvcC", Data([1])) }], true)
var mystery = MKVFile.Track(); mystery.number = 2; mystery.type = 2; mystery.codecID = "A_NOBODY_KNOWS"; mystery.encoded = true
run("good video, unknown sound", [video(AVC, high), mystery], true)
run("sound first", [mystery, video(AVC, high)], true)
run("sound only", [mystery], false)
run("no tracks", [], false)

// Files that aren't Matroska: every row of the route table, without a converter and with one
func other(_ codec: AirVideo.Codec, _ f: CMVideoFormatDescription?, _ w: Int32 = 1920, _ h: Int32 = 1080, interlaced: Bool = false, rotated: Bool = false, dovi: Int? = nil) -> AirVideo {
    AirVideo(codec: codec, format: f, coded: .init(width: w, height: h), display: CGSize(width: Int(w), height: Int(h)), fps: 25, interlaced: interlaced, rotated: rotated, doviProfile: dovi)
}
let avc = MKVCodecs.videoFormat(video(AVC, high)), hevc = MKVCodecs.videoFormat(video(HEVC, main10)), deep = MKVCodecs.videoFormat(video(AVC, avcC(110, [sps(profile: 110, depth: 10)])))
enum Way { case system, copy, convert, no }
func row(_ what: String, _ v: AirVideo, _ c: String, _ before: Way, _ after: Way, remote: Bool = false) {
    for (on, want) in [(false, before), (true, after)] {
        AirPlaySession.converter = on ? { _, _, _, _ in .failure(.unreadable) } : nil
        let p = AirPlayPlan.plan(v, container: c, remote: remote), ok: Bool
        switch p { case .system: ok = want == .system; case .copy: ok = want == .copy; case .convert: ok = want == .convert; case .no(let why): ok = want == .no && !why.isEmpty }
        if ok { passed += 1 } else { failed += 1 }
        print(ok ? "ok  " : "FAIL", what, on ? "(converter)" : "", "->", p)
    }
}
check("made the formats", avc != nil && hevc != nil ? .copy : .system, true)
for c in ["ts", "m2ts", "MTS", "mpegts", "avi"] { row("H.264 in \(c)", other(.h264, avc), c, .copy, .copy); row("HEVC in \(c)", other(.hevc, hevc), c, .copy, .copy) }
for c in ["flv", "mpg", "vob", "mpeg", "wmv", ""] { row("H.264 in '\(c)'", other(.h264, avc), c, .no, .convert) }
for n in ["VP9", "AV1", "VP8", "MPEG-2", "MPEG-4", "VC-1", "Theora"] { row("\(n) in ts", other(.other(n), nil), "ts", .no, .convert) }
row("ProRes in mov", other(.other("ProRes"), nil), "mov", .no, .convert)
row("ProRes in mov, turned", other(.other("ProRes"), nil, rotated: true), "mov", .no, .no)
row("H.264 in mp4", other(.h264, avc), "mov,mp4,m4a,3gp,3g2,mj2", .system, .system)
row("H.264 in mp4, turned", other(.h264, avc, rotated: true), "mp4", .system, .system)
row("10-bit H.264 in ts", other(.h264, deep), "ts", .no, .convert)
row("interlaced H.264 in ts", other(.h264, avc, interlaced: true), "ts", .no, .convert)
row("interlaced H.264 in mkv", other(.h264, avc, interlaced: true), "mkv", .copy, .convert)
row("Dolby Vision 5 in ts", other(.hevc, hevc, dovi: 5), "ts", .no, .convert)
row("Dolby Vision 8 in ts", other(.hevc, hevc, dovi: 8), "ts", .copy, .copy)
row("8K HEVC in ts", other(.hevc, hevc, 7680, 4320), "ts", .no, .convert)
row("no parameter sets in ts", other(.h264, nil), "ts", .no, .convert)
row("no size", other(.h264, avc, 0, 0), "ts", .no, .no)
row("H.264 in mkv on the web", other(.h264, avc), "mkv", .copy, .copy, remote: true)
row("VP9 in mkv on the web", other(.other("VP9"), nil), "mkv", .no, .no, remote: true)
for c in ["ts", "avi", "flv"] { row("H.264 in \(c) on the web", other(.h264, avc), c, .no, .no, remote: true) }
AirPlaySession.converter = { _, _, _, _ in .failure(.unreadable) }                                     // Matroska on disk with a converter
for (what, t) in [("VP9", video("V_VP9", nil)), ("10-bit H.264", video(AVC, avcC(110, [sps(profile: 110, depth: 10)]))), ("8K", video(HEVC, main10, 7680, 4320)), ("Dolby Vision 5", video(HEVC, main10) { $0.dovi = dovi(5, compat: 0) }), ("packed", video(AVC, high) { $0.encoded = true })] {
    let p = AirPlayPlan.plan(tracks: [t], timecodeScale: 1_000_000); if p == .convert { passed += 1 } else { failed += 1 }; print(p == .convert ? "ok  " : "FAIL", "MKV, \(what) (converter) ->", p)
}
AirPlaySession.converter = nil

var rng = SystemRandomNumberGenerator()
for i in 0..<200_000 {                                             // noise must only ever come back as an answer
    var d = (0..<Int.random(in: 0...60, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) }
    if i & 1 == 0, d.count > 10 { d.replaceSubrange(0..<10, with: [1, 100, 0, 40, 0xFF, 0xE1, 0, UInt8(d.count - 8), 0x67, 100]) }
    _ = AirPlayPlan.plan(tracks: [video(i & 2 == 0 ? AVC : HEVC, Data(d))], timecodeScale: 1_000_000)
}
print("noise: 200000 records, no crash")

// What CoreMedia writes for profile 5 (the plan says no whatever this shows: the TV and the playlist are the other half)
if let f = MKVCodecs.videoFormat(video(HEVC, main10) { $0.dovi = dovi(5, compat: 0) }), let e = FragmentedMP4.entry(f) {
    print("Dolby Vision 5 sample entry:", String(decoding: e.dropFirst(4).prefix(4), as: UTF8.self), "dvcC box:", e.range(of: Data("dvcC".utf8)) != nil)
} else { print("Dolby Vision 5 sample entry: none") }

for a in CommandLine.arguments.dropFirst() {
    let p = a.split(separator: "=", maxSplits: 1).map(String.init)
    guard p.count == 2 else { continue }
    let name = (p[1] as NSString).lastPathComponent
    guard let m = MKVFile(url: URL(fileURLWithPath: p[1]), headerOnly: true) else {
        if p[0] == "any" { passed += 1; print("ok   \(name) -> not opened") } else { failed += 1; print("FAIL \(name): not opened") }
        continue
    }
    let plan = AirPlayPlan.plan(tracks: m.tracks, timecodeScale: m.timecodeScale)
    if p[0] == "any" { passed += 1; print("ok   \(name) ->", plan) } else { check(name, plan, p[0] == "stream") }
}
print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)

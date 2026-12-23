import AVFoundation
let LOOP = Int(CommandLine.arguments[5])!
let u = URL(fileURLWithPath: CommandLine.arguments[1]), out = URL(fileURLWithPath: CommandLine.arguments[2]), port = CommandLine.arguments[3], base: Int64 = Int64(CommandLine.arguments[4])!
let m = MKVFile(url: u)!, i = MediaIndex(mkv: m)!, s = i.samples, ts = Int64(i.timescale), p0 = s[Int(i.byPTS[0])].pts
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let d0 = min(0, s.map { $0.dts }.min()! - p0)          // deepest reorder
var cuts: [Int] = [0]; for k in s.indices where s[k].sync && s[k].pts - s[cuts.last!].pts >= 4 * ts { cuts.append(k) }
print("timescale", ts, "reorder", d0, "pieces", cuts.count, "sync", s.filter { $0.sync }.count)
func w(_ d: Data, _ n: String) { try! d.write(to: out.appendingPathComponent(n)) }
let shift = base - p0
w(FragmentedMP4.initSegment(entry: FragmentedMP4.entry(i.format)!, video: CMVideoFormatDescriptionGetDimensions(i.format), timescale: Int(ts)), "v.mp4")
var pl = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:40\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-INDEPENDENT-SEGMENTS\n#EXT-X-MAP:URI=\"v.mp4\"\n"
for (n, a) in cuts.enumerated() { let b = n + 1 < cuts.count ? cuts[n + 1] : s.count
    let x = (a..<b).map { FragmentedMP4.Sample(dts: s[$0].dts + shift, pts: s[$0].pts + shift, dur: s[$0].dur, sync: s[$0].sync, bytes: UnsafeRawBufferPointer(start: m.base + Int(s[$0].offset), count: Int(s[$0].size))) }
    w(FragmentedMP4.segment(x, number: n + 1), "v\(n).m4s")
    let end = b < s.count ? s[b].pts : (s.map { $0.pts + $0.dur }.max()!)
    pl += String(format: "#EXTINF:%.5f,\nv%d.m4s\n", Double(end - s[a].pts) / Double(ts), n) }
w((pl + "#EXT-X-ENDLIST\n").data(using: .utf8)!, "v.m3u8")
var aud = ""
if let t = m.audioTracks.first, t.codecID.hasPrefix("A_AAC"), let (f, _) = MKVCodecs.audioFormat(t), let e = FragmentedMP4.entry(f) {
    let pk = m.packets[t.number]!, sr = Int64(t.sampleRate)
    w(FragmentedMP4.initSegment(entry: e, video: nil, timescale: Int(sr)), "a.mp4")
    var al = pl.replacingOccurrences(of: "v.mp4", with: "a.mp4").replacingOccurrences(of: "\nv", with: "\na")
    if !al.hasSuffix("ENDLIST\n") { al += "#EXT-X-ENDLIST\n" }
    func t48(_ p: Int64) -> Int64 { (p + shift) * sr / ts }
    var k = 0; let first = t48(pk[0].pts)
    for n in cuts.indices { let end = n + 1 < cuts.count ? s[cuts[n + 1]].pts : .max
        var x: [FragmentedMP4.Sample] = []
        while k < pk.count, pk[k].pts < end { let t = first + Int64(k) * 1024; x.append(.init(dts: t, pts: t, dur: 1024, sync: true, bytes: .init(start: m.base + Int(pk[k].offset), count: Int(pk[k].size)))); k += 1 }
        w(FragmentedMP4.segment(x, number: n + 1), "a\(n).m4s") }
    w(al.data(using: .utf8)!, "a.m3u8"); aud = ",AUDIO=\"a\""
}
let isH = CMFormatDescriptionGetMediaSubType(i.format) == kCMVideoCodecType_H264, c = CMVideoFormatDescriptionGetDimensions(i.format)
w(("#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-INDEPENDENT-SEGMENTS\n" + (aud == "" ? "" : "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"Sound\",DEFAULT=YES,AUTOSELECT=YES,URI=\"a.m3u8\"\n") + "#EXT-X-STREAM-INF:BANDWIDTH=20000000,CODECS=\"\(isH ? "avc1.640028" : "hvc1.1.6.L120.B0")\(aud == "" ? "" : ",mp4a.40.2")\",RESOLUTION=\(c.width)x\(c.height)\(aud)\nv.m3u8\n").data(using: .utf8)!, "master.m3u8")
func barcode(_ px: CVPixelBuffer) -> Int {
    let ft = CVPixelBufferGetPixelFormatType(px); if ft != 875704422 && ft != 875704438 && ft != 2016686640 { print("fmt", String(format: "%08x", ft), CVPixelBufferGetPlaneCount(px)); return -1 }
    CVPixelBufferLockBaseAddress(px, .readOnly); defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
    let w = CVPixelBufferGetWidthOfPlane(px, 0)
    let sx = Double(w) / 3840
    let bpr = CVPixelBufferGetBytesPerRowOfPlane(px, 0)
    let base = CVPixelBufferGetBaseAddressOfPlane(px, 0)!
    let tenBit = CVPixelBufferGetPixelFormatType(px) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
    func y(_ x: Double, _ yy: Double) -> Int {
        let xi = Int(x * sx), yi = Int(yy * sx)
        if tenBit { return Int(base.load(fromByteOffset: yi * bpr + xi * 2, as: UInt16.self) >> 8) }
        return Int(base.load(fromByteOffset: yi * bpr + xi, as: UInt8.self))
    }
    var n = 0
    for b in 0..<16 { let x = 1920 + 48 + Double(b) * 96; if y(x, 624) > y(x, 672) { n |= 1 << b } }
    return n
}
let item = AVPlayerItem(url: URL(string: "http://127.0.0.1:\(port)/master.m3u8")!)
let vo = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]); item.add(vo)
let p = AVPlayer(playerItem: item); p.isMuted = true
var z = 0; while item.status == .unknown, z < 200 { spin(0.05); z += 1 }
print("status", item.status.rawValue, item.error.map { "\($0)" } ?? "", "duration", item.duration.seconds, "index", i.duration, "sound tracks", item.tracks.map { $0.assetTrack?.mediaType.rawValue ?? "?" })
guard item.status == .readyToPlay else { exit(1) }
var bad = 0; srand48(3)
for q in 0..<24 { let k = q == 0 ? 0 : Int(drand48() * Double(s.count - 5)), want = s[Int(i.byPTS[k])]
    let t = Double(want.pts - p0) / Double(ts) + Double(want.dur) / Double(ts) / 2; var done = false; let a = CACurrentMediaTime()
    p.seek(to: CMTime(seconds: t, preferredTimescale: 90000), toleranceBefore: .zero, toleranceAfter: .zero) { _ in done = true }
    while !done, CACurrentMediaTime() - a < 8 { spin(0.01) }; let took = CACurrentMediaTime() - a
    var px: CVPixelBuffer?, shown = CMTime.zero, g = 0; while px == nil, g < 100 { px = vo.copyPixelBuffer(forItemTime: p.currentTime(), itemTimeForDisplay: &shown); spin(0.02); g += 1 }
    let ref = k % LOOP; let got = px.map(barcode) ?? -1
    let ok = got == ref; if !ok { bad += 1 }
    print(ok ? "ok  " : "BAD ", "frame", k, "want", ref, "got", got, String(format: "shown %.3f asked %.3f seek %.2fs", shown.seconds, t, took)) }
let b0 = p.currentTime().seconds; p.seek(to: .zero); spin(0.5); p.play(); spin(6); print("played", p.currentTime().seconds, "from", b0, "stalls", item.accessLog()?.events.map { $0.numberOfStalls } ?? [], item.errorLog()?.events.map { "\($0.errorStatusCode) \($0.errorComment ?? "")" } ?? [])
print(bad == 0 ? "ALL OK" : "\(bad) BAD"); exit(0)

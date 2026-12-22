import AppKit
import VideoToolbox
// Issue 21: MKVs whose video blocks are marked keyframes when they aren't. Every jump must decode the same picture as the
// correctly marked file does.   Bench/marktest/marktest good.mkv bad.mkv…
setenv("FFWD_MKV_LAZY", "1", 1)
var fails = 0
let ci = CIContext()
func decode(_ ix: MediaIndex, from: Int, to d: Int) -> [UInt8]? {
    guard let s = ix.makeSession(realTime: false) else { return nil }
    var out: [UInt8]?
    for i in from...d {
        guard let sb = ix.sampleBuffer(i) else { return nil }
        VTDecompressionSessionDecodeFrame(s, sampleBuffer: sb, flags: [], infoFlagsOut: nil) { st, _, img, _, _ in
            guard i == d, st == noErr, let img else { return }
            // the decoder's pictures may be in the chip's compressed layout: drawn out before they are read
            let w = CVPixelBufferGetWidth(img), h = CVPixelBufferGetHeight(img)
            var px = [UInt8](repeating: 0, count: w * h * 4)
            ci.render(CIImage(cvPixelBuffer: img), toBitmap: &px, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8, colorSpace: nil)
            out = stride(from: 0, to: h, by: 8).flatMap { y in stride(from: 0, to: w, by: 8).map { x in px[(y * w + x) * 4 + 1] } }
        }
    }
    VTDecompressionSessionWaitForAsynchronousFrames(s); VTDecompressionSessionInvalidate(s)
    return out
}
func diff(_ a: [UInt8]?, _ b: [UInt8]?) -> Double { guard let a, let b, a.count == b.count else { return 999 }; return zip(a, b).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(a.count) }
let files = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
let good = MediaIndex(mkv: MKVFile(url: files[0])!)!
let times = [0.5, 7.3, 14.9, 21.2, 33.33, 41.0, 48.7, 55.5]
let truth = times.map { t -> [UInt8]? in decode(good, from: 0, to: good.frame(at: t)) }
for f in files {
    let whole = MediaIndex(mkv: MKVFile(url: f)!)!
    var w = 0.0, l = 0.0, longest = 0
    let lazy = MKVLazy(header: MKVFile(url: f, headerOnly: true)!)
    for (t, ref) in zip(times, truth) {
        let d = whole.frame(at: t), g = whole.gopStart(for: d); longest = max(longest, d - g)
        w = max(w, diff(decode(whole, from: g, to: d), ref))
        if let ix = lazy?.stretch(at: t)?.index { let d = ix.frame(at: t); l = max(l, diff(decode(ix, from: ix.gopStart(for: d), to: d), ref)) } else if lazy != nil { l = 999 }
    }
    let ok = w < 0.5 && l < 0.5; if !ok { fails += 1 }
    print(ok ? "ok  " : "FAIL", f.lastPathComponent, "whole table off by \(w), stretches \(lazy == nil ? "not used" : "off by \(l)"), starts \(whole.samples.filter(\.sync).count), longest run-up \(longest) frames")
}
// the control: starting from a wrongly marked picture is visibly wrong, so the check above means something
// the control: from the marks as the file gives them, up to the frame wanted
if files.count > 1 { let bad = MKVFile(url: files.last!)!, pk = bad.packets[bad.video!.number]!; for (t, ref) in zip(times, truth) { let d = good.frame(at: t); if let k = stride(from: d, through: 0, by: -1).first(where: { pk[$0].keyframe }) { print("control: \(t) s from the file's own mark (\(d - k) before) off by \(diff(decode(good, from: k, to: d), ref))") } } }
print(fails == 0 ? "ALL PASS" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)

import AppKit
// picsubtest file.mkv [out-dir]: lists each picture-subtitle track's cues, decodes every one (in order, then backwards, as a
// jump does) and saves the pictures as PNG; fails when a track has no cue with a picture.
let args = CommandLine.arguments
guard args.count > 1, let mkv = MKVFile(url: URL(fileURLWithPath: args[1])) else { print("usage: picsubtest file.mkv [out-dir]"); exit(2) }
let out = args.count > 2 ? URL(fileURLWithPath: args[2]) : nil
var fail = false
for t in mkv.tracks where t.type == 17 {
    let src = CaptionParser.mkvTrack(mkv, t)
    guard case .cues(let title, let cues) = src else { print("track \(t.number) \(t.codecID): \(src.title) (not shown)"); fail = true; continue }
    var pics = 0
    for (k, c) in (cues + cues.reversed()).enumerated() {
        guard let (d, i) = c.pic, let s = d.picture(i) else { continue }
        pics += 1
        if k < cues.count { print(String(format: "track %d %@ %.2f–%.2f  %dx%d at (%d,%d) on %dx%d", t.number, title, c.start, c.end, s.image.width, s.image.height, Int(s.rect.minX), Int(s.rect.minY), Int(s.canvas.width), Int(s.canvas.height))) }
        if let out, k < cues.count, let png = NSBitmapImageRep(cgImage: s.image).representation(using: .png, properties: [:]) {
            try? png.write(to: out.appendingPathComponent("t\(t.number)-\(k).png"))
        }
    }
    print("track \(t.number) \(t.codecID): \(cues.count) cues, \(pics) pictures decoded (forward and backward)")
    if pics == 0 { fail = true }
}
exit(fail ? 1 : 0)

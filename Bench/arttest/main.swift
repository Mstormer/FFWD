import AppKit
// Now Playing artwork (NowPlaying.artwork): the file's cover when it has one, else a small frame a tenth of the way in, else none.
//   arttest covered.mp4 covered.mkv plain.mp4 plain.mkv song.mp3      (the two covered files carry a solid red cover)
let a = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
var failed = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok   " : "FAIL ", what); if !ok { failed += 1 } }
func centre(_ i: CGImage) -> (Int, Int, Int) {
    var px = [UInt8](repeating: 0, count: 4)
    let c = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.draw(i, in: CGRect(x: -CGFloat(i.width) / 2, y: -CGFloat(i.height) / 2, width: CGFloat(i.width), height: CGFloat(i.height)))
    return (Int(px[0]), Int(px[1]), Int(px[2]))
}
func art(_ u: URL, _ d: Double) -> CGImage? {
    var out: CGImage?; let s = DispatchSemaphore(value: 0)
    Task.detached { out = await NowPlaying.artwork(u, duration: d); s.signal() }
    s.wait(); return out
}
// arttest save out-dir seconds file…: the picture for each file as a PNG
if CommandLine.arguments[1] == "save" {
    for p in CommandLine.arguments.dropFirst(4) {
        let u = URL(fileURLWithPath: p), t0 = Date(), i = art(u, Double(CommandLine.arguments[3])!)
        if let i { try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[2] + "/" + u.lastPathComponent + ".png")) }
        print("\(u.lastPathComponent): \(i.map { "\($0.width)×\($0.height)" } ?? "none") in \(String(format: "%.2f", Date().timeIntervalSince(t0))) s")
    }
    exit(0)
}
for u in a[0...1] {
    let i = art(u, 12); let c = i.map(centre)
    check(i != nil && c!.0 > 200 && c!.1 < 40 && c!.2 < 40, "\(u.lastPathComponent): the red cover (\(i.map { "\($0.width)×\($0.height)" } ?? "none"), centre \(c.map { "\($0)" } ?? "-"))")
}
for u in a[2...3] {
    let i = art(u, 12)
    check(i != nil && max(i!.width, i!.height) <= 600 && max(i!.width, i!.height) >= 100, "\(u.lastPathComponent): a frame, at most 600 px (\(i.map { "\($0.width)×\($0.height)" } ?? "none"))")
}
check(art(a[4], 30) == nil, "\(a[4].lastPathComponent): no cover, no picture: nothing")
print(failed == 0 ? "ALL OK" : "\(failed) FAILED"); exit(failed == 0 ? 0 : 1)

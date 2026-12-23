// ppstest file.mkv: every picture as FFWD's own player decodes it (MediaIndex samples into VideoToolbox) against ffmpeg's.
import AVFoundation
import VideoToolbox
let path = CommandLine.arguments[1]
guard let mkv = MKVFile(url: URL(fileURLWithPath: path)), let index = MediaIndex(mkv: mkv) else { print("can't index"); exit(2) }
var session: VTDecompressionSession?
let want: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
VTDecompressionSessionCreate(allocator: nil, formatDescription: index.format, decoderSpecification: nil, imageBufferAttributes: want as CFDictionary, outputCallback: nil, decompressionSessionOut: &session)
func mean(_ p: UnsafePointer<UInt8>, _ w: Int, _ h: Int, _ row: Int) -> [Int] {     // an 8 x 8 grid of averages
    var g = [Int](repeating: 0, count: 64), n = g
    for y in 0..<h { for x in 0..<w { let k = y * 8 / h * 8 + x * 8 / w; g[k] += Int(p[y * row + x]); n[k] += 1 } }
    return zip(g, n).map { $0 / max(1, $1) }
}
var got: [(Int64, [Int])] = [], errors = 0
for d in 0..<index.samples.count {
    guard let s = index.sampleBuffer(d) else { errors += 1; continue }
    let r = VTDecompressionSessionDecodeFrame(session!, sampleBuffer: s, flags: [], infoFlagsOut: nil) { status, _, image, pts, _ in
        guard status == noErr, let px = image else { errors += 1; return }
        CVPixelBufferLockBaseAddress(px, .readOnly); defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
        got.append((pts.value, mean(CVPixelBufferGetBaseAddressOfPlane(px, 0)!.assumingMemoryBound(to: UInt8.self), CVPixelBufferGetWidthOfPlane(px, 0), CVPixelBufferGetHeightOfPlane(px, 0), CVPixelBufferGetBytesPerRowOfPlane(px, 0))))
    }
    if r != noErr { errors += 1 }
}
VTDecompressionSessionWaitForAsynchronousFrames(session!)
got.sort { $0.0 < $1.0 }
let dim = CMVideoFormatDescriptionGetDimensions(index.format), w = Int(dim.width), h = Int(dim.height)
let p = Process(), pipe = Pipe()
p.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
p.arguments = ["-v", "error", "-i", path, "-map", "0:v:0", "-fps_mode", "passthrough", "-f", "rawvideo", "-pix_fmt", "yuv420p", "-"]
p.standardOutput = pipe; try! p.run()
let raw = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
var bad: [Int] = []
let size = w * h * 3 / 2, n = raw.count / size
for i in 0..<min(n, got.count) {
    let ref = raw.withUnsafeBytes { mean($0.baseAddress!.assumingMemoryBound(to: UInt8.self) + i * size, w, h, w) }
    if zip(ref, got[i].1).map({ abs($0 - $1) }).max()! > 6 { bad.append(i) }
}
print("pictures: ffmpeg \(n), FFWD \(got.count); decode errors \(errors); wrong \(bad.count)\(bad.isEmpty ? "" : ", first at \(bad.prefix(5))")")
exit(bad.isEmpty && errors == 0 ? 0 : 1)

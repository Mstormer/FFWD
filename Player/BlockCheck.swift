import AVFoundation
import VideoToolbox

/// For Help › Submit Bug Report… with an MP4, MOV or Matroska file open (owner 2026-12-23: blocky pictures nobody else can
/// reproduce). The two seconds from the picture on screen are decoded three ways: by Apple's decoder from the keyframe before
/// (as FFWD plays after a jump), by Apple's decoder from one keyframe earlier, and by FFmpeg in software. Where they differ
/// says where the fault is. With it, how the video is put together. Numbers only: no pictures, names or addresses.
enum BlockCheck {
    /// Brightness averages over a 16 × 16 grid: enough to see blocks, nothing of the picture to see.
    private typealias Grid = [Int]
    /// Harnesses: leaves this picture (counted from the keyframe) out of Apple's decoder, so there is a fault to find.
    static var drop: Int?
    private static let cells = 48, apart = 2, most = 240

    /// Heavy: off the main thread. `stopAfter` seconds is the most it spends; what was not reached is said.
    static func text(url: URL, index: MediaIndex, at seconds: Double, screen: CVPixelBuffer?, noScreen: String, stopAfter: Double = 20) -> String {
        var out = "  Picture check (from the picture on screen, 2 s)\n"
        guard !index.byPTS.isEmpty, index.timescale > 0 else { return out + "    not possible: no table of pictures\n" }
        let deadline = CACurrentMediaTime() + stopAfter
        let shown = Int(index.byPTS[max(0, min(index.byPTS.count - 1, index.ordinal(at: seconds)))])
        let key = Int(index.syncOf[shown]), earlier = key > 0 ? Int(index.syncOf[key - 1]) : key
        let from = index.samples[shown].pts, stop = from + Int64(2 * Double(index.timescale))
        var end = shown
        while end + 1 < index.samples.count, end - key < most, index.samples[end + 1].dts <= stop { end += 1 }
        out += structure(index, key..<end + 1) + keyframes(index, deadline: CACurrentMediaTime() + 3)
        out += String(format: "    Keyframe %d pictures before the one on screen; the one before that %d\n", shown - key, shown - earlier)
        if shown - earlier > 2 * most { return out + "    keyframes too far apart to check\n" }

        guard let software = softwarePictures(url, index, from: earlier, to: end, deadline: deadline) else {
            return out + "    FFmpeg could not decode this stretch in software\n"
        }
        out += "    Software reference: \(software.pictures.count) pictures, on the video chip: \(software.onHardware ? "yes (not a reference)" : "no")\n"
        let origin = index.samples[Int(index.byPTS[0])].pts
        let span = Double(index.samples[Int(index.byPTS[index.byPTS.count - 1])].pts - origin) / Double(index.timescale)
        let half = 0.45 * max(0.004, span / Double(max(1, index.byPTS.count - 1)))
        if let screen, let g = converted(screen, to: software.format).flatMap(grid) {
            // paused out of playback, the clock and the picture can be a frame or two apart: the closest of those around counts
            let t = Double(from - origin) / Double(index.timescale)
            let near = software.pictures.filter { abs($0.at - t) < 9 * half }.map { s -> (areas: Int, worst: Int, away: Int) in
                let d = zip(g, s.grid).map { abs($0 - $1) }
                return (d.filter { $0 > apart }.count, d.max() ?? 0, Int(((s.at - t) * 0.45 / half).rounded()))
            }
            if let best = near.min(by: { ($0.areas, abs($0.away)) < ($1.areas, abs($1.away)) }) {
                out += "    The picture on screen: \(best.areas) of \(g.count) areas differ from software, largest difference \(best.worst) (closest is \(best.away) pictures from the clock's)\n"
            } else { out += "    The picture on screen: no software picture of its time\n" }
        } else { out += "    The picture on screen: \(noScreen)\n" }
        func compare(_ name: String, _ start: Int) {
            guard CACurrentMediaTime() < deadline else { out += "    \(name): not reached in time\n"; return }
            let (hard, errors, leading, code) = hardwarePictures(index, start...end, format: software.format, shown: from)
            let wanted = hard.filter { $0.pts >= from && $0.pts <= stop }
            let tail = "\(errors) errors, \(leading) pictures before the screen's that could not be decoded" + (code != 0 ? ", first error \(code)" : "")
            guard !wanted.isEmpty else { out += "    \(name): no pictures, \(tail)\n"; return }
            // both count from their first picture: the index by its table, FFmpeg by the container's start
            var worst = 0, wrong: [Int64] = [], matched = 0, at = 0
            for h in wanted {
                let t = Double(h.pts - origin) / Double(index.timescale)
                while at + 1 < software.pictures.count, abs(software.pictures[at + 1].at - t) <= abs(software.pictures[at].at - t) { at += 1 }
                guard abs(software.pictures[at].at - t) < half else { continue }
                matched += 1
                let d = zip(h.grid, software.pictures[at].grid).map { abs($0 - $1) }.max() ?? 0
                worst = max(worst, d)
                if d > apart { wrong.append(h.pts) }
            }
            var line = "    \(name): \(wrong.count) of \(matched) pictures differ from software (\(wanted.count - matched) unpaired), largest difference \(worst), \(tail)"
            if let first = wrong.first { line += String(format: "; first %.2f s after the picture on screen", Double(first - from) / Double(index.timescale)) }
            out += line + "\n"
        }
        compare("Apple's decoder from the keyframe", key)
        if earlier != key { compare("Apple's decoder from the keyframe before", earlier) }
        return out
    }

    // MARK: how the video is put together

    /// The NAL units' kinds and counts in the stretch, and whether parameter sets in the stream differ from the header's.
    static func structure(_ index: MediaIndex, _ range: Range<Int>) -> String {
        let atoms = CMFormatDescriptionGetExtension(index.format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any]
        let avc = atoms?["avcC"] as? Data, hevc = atoms?["hvcC"] as? Data
        guard let header = avc ?? hevc, header.count > 22 || avc != nil && header.count > 6 else { return "    Structure: not H.264 or HEVC\n" }
        let h = [UInt8](header), isHEVC = avc == nil, length = Int(h[isHEVC ? 21 : 4] & 3) + 1
        var headerSets: [[UInt8]] = [], out = ""
        var o = isHEVC ? 23 : 5
        func take() -> [UInt8]? {
            guard o + 2 <= h.count else { return nil }
            let n = Int(h[o]) << 8 | Int(h[o + 1]); o += 2
            guard o + n <= h.count else { return nil }
            defer { o += n }
            return Array(h[o..<o + n])
        }
        if isHEVC {
            for _ in 0..<Int(h[22]) {
                guard o + 3 <= h.count else { break }
                let count = Int(h[o + 1]) << 8 | Int(h[o + 2]); o += 3
                for _ in 0..<count { if let s = take() { headerSets.append(s) } }
            }
        } else {
            let sps = Int(h[o] & 0x1F); o += 1
            for _ in 0..<sps { if let s = take() { headerSets.append(s) } }
            if o < h.count { let pps = Int(h[o]); o += 1; for _ in 0..<pps { if let s = take() { headerSets.append(s) } } }
            out += "    Header: H.264 profile \(h[1]), level \(h[3]), \(sps) SPS, \(headerSets.count - sps) PPS\n"
        }
        var kinds: [Int: Int] = [:], most = 0, inStream = 0, new = 0, keys = 0, pictures = 0
        for d in range {
            let s = index.samples[d]
            guard s.size > 0, let sb = index.sampleBuffer(d, .now), let block = CMSampleBufferGetDataBuffer(sb) else { continue }
            var bytes = [UInt8](repeating: 0, count: CMBlockBufferGetDataLength(block))
            guard !bytes.isEmpty, CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: &bytes) == noErr else { continue }
            pictures += 1; if s.sync { keys += 1 }
            var p = 0, slices = 0
            while p + length < bytes.count {
                let n = bytes[p..<p + length].reduce(0) { $0 << 8 | Int($1) }; p += length
                guard n > 0, n <= bytes.count - p else { break }
                let type = isHEVC ? Int(bytes[p] >> 1) & 63 : Int(bytes[p]) & 31
                kinds[type, default: 0] += 1
                if isHEVC ? type < 32 : (1...5).contains(type) { slices += 1 }
                if isHEVC ? (32...34).contains(type) : type == 7 || type == 8 {
                    inStream += 1
                    if !headerSets.contains(Array(bytes[p..<p + n])) { new += 1 }
                }
                p += n
            }
            most = max(most, slices)
        }
        out += "    Stretch: \(pictures) pictures, \(keys) keyframes, up to \(most) slices a picture; parameter sets in the stream \(inStream), of them unlike the header's \(new)\n"
        out += "    NAL unit kinds (kind: count): " + kinds.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", ") + "\n"
        return out
    }

    /// Every keyframe's first bytes, for parameter sets that change somewhere else in the file.
    private static func keyframes(_ index: MediaIndex, deadline: Double) -> String {
        var sets = Set<[UInt8]>(), count = 0, looked = 0
        let atoms = CMFormatDescriptionGetExtension(index.format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any]
        let avc = atoms?["avcC"] as? Data, hevc = atoms?["hvcC"] as? Data
        guard let header = avc ?? hevc, header.count > (avc == nil ? 22 : 4) else { return "" }
        let h = [UInt8](header), isHEVC = avc == nil, length = Int(h[isHEVC ? 21 : 4] & 3) + 1
        for d in index.samples.indices where index.samples[d].sync {
            count += 1
            guard CACurrentMediaTime() < deadline, index.samples[d].size > 0, let sb = index.sampleBuffer(d, .now), let block = CMSampleBufferGetDataBuffer(sb) else { continue }
            var bytes = [UInt8](repeating: 0, count: min(4096, CMBlockBufferGetDataLength(block)))
            guard !bytes.isEmpty, CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: &bytes) == noErr else { continue }
            looked += 1
            var p = 0
            while p + length < bytes.count {
                let n = bytes[p..<p + length].reduce(0) { $0 << 8 | Int($1) }; p += length
                guard n > 0, n <= bytes.count - p else { break }
                let type = isHEVC ? Int(bytes[p] >> 1) & 63 : Int(bytes[p]) & 31
                if isHEVC ? (32...34).contains(type) : type == 7 || type == 8 { sets.insert(Array(bytes[p..<p + n])) }
                p += n
            }
        }
        return "    Whole file: \(looked) of \(count) keyframes read, \(sets.count) different parameter sets in them\n"
    }

    // MARK: decoding

    private static func grid(_ px: CVPixelBuffer) -> Grid? {
        CVPixelBufferLockBaseAddress(px, .readOnly); defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
        guard CVPixelBufferIsPlanar(px), let base = CVPixelBufferGetBaseAddressOfPlane(px, 0) else { return nil }
        let w = CVPixelBufferGetWidthOfPlane(px, 0), h = CVPixelBufferGetHeightOfPlane(px, 0), row = CVPixelBufferGetBytesPerRowOfPlane(px, 0)
        let deep = [kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange].contains(CVPixelBufferGetPixelFormatType(px))
        var sum = [Int](repeating: 0, count: cells * cells), n = sum
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        for y in stride(from: 0, to: h, by: 2) {
            let line = bytes + y * row, gy = y * cells / h * cells
            for x in stride(from: 0, to: w, by: 2) {
                let k = gy + x * cells / w
                sum[k] += Int(line[deep ? 2 * x + 1 : x]); n[k] += 1
            }
        }
        return zip(sum, n).map { $0 / max(1, $1) }
    }

    private static func converted(_ px: CVPixelBuffer, to format: OSType) -> CVPixelBuffer? {
        var session: VTPixelTransferSession?, out: CVPixelBuffer?
        guard VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session) == noErr, let session,
              CVPixelBufferCreate(nil, CVPixelBufferGetWidth(px), CVPixelBufferGetHeight(px), format, [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as CFDictionary, &out) == kCVReturnSuccess,
              let out else { return nil }
        CVBufferPropagateAttachments(px, out)          // same colour tags: the values are copied, not converted
        guard VTPixelTransferSessionTransferImage(session, from: px, to: out) == noErr else { return nil }
        return out
    }

    private static func hardwarePictures(_ index: MediaIndex, _ range: ClosedRange<Int>, format: OSType, shown: Int64) -> ([(pts: Int64, grid: Grid)], errors: Int, leading: Int, code: OSStatus) {
        var session: VTDecompressionSession?
        let attrs = [kCVPixelBufferPixelFormatTypeKey: format] as CFDictionary
        guard VTDecompressionSessionCreate(allocator: nil, formatDescription: index.format, decoderSpecification: nil, imageBufferAttributes: attrs,
                                           outputCallback: nil, decompressionSessionOut: &session) == noErr, let session else { return ([], 1, 0, 0) }
        defer { VTDecompressionSessionInvalidate(session) }
        var got: [(Int64, Grid)] = [], errors = 0, leading = 0, code: OSStatus = 0
        for d in range {
            guard index.samples[d].size > 0, drop.map({ d != range.lowerBound + $0 }) ?? true else { continue }
            let early = index.samples[d].pts < shown          // open-GOP pictures at the start can fail without any damage
            if early && index.isDroppable(d) { continue }     // the player leaves these out: fed in, one can stop all that follow
            func failed(_ c: OSStatus = 0) { if code == 0 { code = c }; if early { leading += 1 } else { errors += 1 } }
            guard let s = index.sampleBuffer(d, .now) else { failed(); continue }
            // no asynchronous flag: the handler has run when the call returns
            let r = VTDecompressionSessionDecodeFrame(session, sampleBuffer: s, flags: [], infoFlagsOut: nil) { status, _, image, pts, _ in
                guard status == noErr, let px = image, let g = grid(px) else { failed(status); return }
                got.append((pts.value, g))
            }
            if r != noErr { failed(r) }
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        return (got.sorted { $0.0 < $1.0 }, errors, leading, code)
    }

    /// FFmpeg's pictures of the same stretch in software, timed from the container's start, with the pixel format they came in.
    private static func softwarePictures(_ url: URL, _ index: MediaIndex, from first: Int, to last: Int, deadline: Double) -> (pictures: [(at: Double, grid: Grid)], format: OSType, onHardware: Bool)? {
        guard let v = FFVideo(url: url, software: true) else { return nil }
        let origin = index.samples[Int(index.byPTS[0])].pts, scale = Double(index.timescale)
        let begin = Double(index.samples[first].pts - origin) / scale, finish = Double(index.samples[last].pts - origin) / scale
        v.seek(to: max(0, begin - 0.5), abort: { CACurrentMediaTime() > deadline })
        var out: [(Double, Grid)] = [], format: OSType = 0
        while out.count < 3 * most, CACurrentMediaTime() < deadline, let (px, pts, _) = v.next() {
            let t = pts - v.startSeconds
            if t > finish + 1 { break }
            guard t >= begin - 0.6, let g = grid(px) else { continue }
            format = CVPixelBufferGetPixelFormatType(px)
            out.append((t, g))
        }
        return out.isEmpty ? nil : (out, format, v.onHardware.value)
    }
}

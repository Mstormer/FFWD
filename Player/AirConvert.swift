import AVFoundation
import VideoToolbox

/// Where a converted film is cut and how long each picture stays up. Pieces start every K pictures of the nominal rate, computed from the
/// piece's number, never summed, so any piece can be made on its own. Ticks of `timescale`, 0 is the first picture. Nothing is resampled to
/// a constant rate: a picture keeps its own time, but a piece must start with one, so the picture still up is sent again there.
struct PieceGrid {
    let timescale: Int32
    let starts: [Int64]                                          // then the end; empty: no such film
    private let half: Int64                                      // a picture this close to a piece's start counts as being there
    private let slot: Int64                                      // over 60 pictures a second a TV gives up: at most one is kept in each of these (0: all)

    init(fps: Double, seconds: Double, duration: Double, timescale: Int32) {
        self.timescale = timescale
        let f = max(1, AirVideo.rate(fps)), ts = Double(timescale), step = max(1, (seconds * f).rounded()) / f
        half = Int64(min(0.5 / f, 0.02) * ts)
        slot = f > 60.5 ? Int64(ts / 60) : 0
        guard timescale > 0, seconds > 0, seconds <= AirLimit.piece, duration.isFinite, duration * ts >= 1, duration < AirLimit.film else { starts = []; return }
        // a scrap at the end goes with the piece before it
        let n = max(1, Int(((duration - min(0.5, step / 2)) / step).rounded(.up)))
        starts = (0..<n).map { Int64((Double($0) * step * ts).rounded()) } + [Int64((duration * ts).rounded())]
    }

    /// Lays the pictures of one piece as they come, in order, from the one on screen at its start: each is given back once its end is known.
    struct Layer<P> {
        typealias Laid = (picture: P, pts: Int64, dur: Int64)
        let start, end: Int64
        private let limit, half, slot: Int64                     // from `limit` on they belong to the next piece
        private var up: (picture: P, pts: Int64)?, begun = false, lastSlot: Int64 = 0
        private(set) var full = false                            // a picture of the next piece has come

        init(_ g: PieceGrid, piece n: Int) {
            start = g.starts[n]; end = g.starts[n + 1]; half = g.half; slot = g.slot
            limit = max(start + 1, n + 2 < g.starts.count ? end - g.half : end)
        }

        mutating func add(_ p: P, _ pts: Int64) -> Laid? {
            guard pts < limit else { full = true; if up == nil { up = (p, start) }; return nil }
            guard pts > start else {
                if !begun { up = (p, pts) }                      // the last one at or before the start is the one still up there
                return nil
            }
            guard let u = up else { up = (p, start); begun = true; return nil }       // the film's first picture, late
            if !begun {
                begun = true
                if u.pts < start - half, pts <= start + half { up = (p, start); return nil }      // this one was meant for the start
                up = (u.picture, start)
            }
            if slot > 0 {
                let s = (pts - start + slot / 4) / slot     // (a quarter: times are rounded, to a millisecond in Matroska)
                guard s > lastSlot else { return nil }
                lastSlot = s
            }
            guard let v = up, pts > v.pts else { return nil }
            up = (p, pts)
            return (v.picture, v.pts, pts - v.pts)
        }

        /// The last one, up to the piece's end. nil: no picture came at all.
        mutating func finish() -> Laid? {
            guard let u = up else { return nil }
            up = nil
            let at = max(start, u.pts)
            return (u.picture, at, end - at)
        }
    }

    /// `pts`: rising, from the picture on screen at the start of piece `n`; more than the piece holds is fine.
    func lay(_ pts: [Int64], piece n: Int) -> [(picture: Int, pts: Int64, dur: Int64)] {
        var l = Layer<Int>(self, piece: n), out: [(picture: Int, pts: Int64, dur: Int64)] = []
        for (i, t) in pts.enumerated() where !l.full { if let x = l.add(i, t) { out.append(x) } }
        return out + (l.finish().map { [$0] } ?? [])
    }
}

/// One closed piece of HEVC, dts == pts. Used by AirConvert only, on one thread; `coded` is called on VideoToolbox's.
final class PieceEncoder {
    struct Coded { let pts: Int64; let sync: Bool; let bytes: Data }       // pts in the timescale it was added with
    static let quality = 0.6                                     // every piece starts with it: the parameter sets change with the starting quality
    private let session: VTCompressionSession
    private let cond = NSCondition()
    private var inside = 0, added = 0, failed = false, sizes: [Int] = [], made: CMFormatDescription?
    /// In order. false: stop, the piece is no use.
    var coded: ((Coded, CMFormatDescription) -> Bool)?

    init?(size: CGSize, deep: Bool, fps: Double, colour: AirColour) {
        var s: VTCompressionSession?
        guard VTCompressionSessionCreate(allocator: nil, width: Int32(size.width), height: Int32(size.height), codecType: kCMVideoCodecType_HEVC,
                                         encoderSpecification: [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary,
                                         imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &s) == noErr, let s else { return nil }
        session = s
        func set(_ k: CFString, _ v: Any) -> Bool { VTSessionSetProperty(s, key: k, value: v as CFTypeRef) == noErr }
        // The bits a picture gets come from its quality alone: a bitrate target starts each piece poor, seen as a pulse every two seconds
        let needed = set(kVTCompressionPropertyKey_ProfileLevel, deep ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel)
            && set(kVTCompressionPropertyKey_AllowFrameReordering, false) && set(kVTCompressionPropertyKey_Quality, Self.quality)
            && set(kVTCompressionPropertyKey_ColorPrimaries, colour.primaries) && set(kVTCompressionPropertyKey_TransferFunction, colour.transfer)
            && set(kVTCompressionPropertyKey_YCbCrMatrix, colour.matrix)
        guard needed else { VTCompressionSessionInvalidate(s); return nil }
        _ = set(kVTCompressionPropertyKey_RealTime, false)
        _ = set(kVTCompressionPropertyKey_AllowOpenGOP, false)
        _ = set(kVTCompressionPropertyKey_MaxKeyFrameInterval, 100_000)
        _ = set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 0)
        _ = set(kVTCompressionPropertyKey_ExpectedFrameRate, fps)
        _ = set(kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, true)
        _ = set(kVTCompressionPropertyKey_HDRMetadataInsertionMode, kVTHDRMetadataInsertionMode_None)
        if let d = colour.mastering { _ = set(kVTCompressionPropertyKey_MasteringDisplayColorVolume, d) }
        if let d = colour.light { _ = set(kVTCompressionPropertyKey_ContentLightLevelInfo, d) }
        VTCompressionSessionPrepareToEncodeFrames(s)
    }
    /// (Every picture given in has come back by then: its callback holds this object.)
    deinit { VTCompressionSessionInvalidate(session) }

    var format: CMFormatDescription? { cond.withLock { made } }
    var ok: Bool { cond.withLock { !failed } }
    /// The bytes of each picture that has come out.
    var done: [Int] { cond.withLock { sizes } }

    /// Waits while 6 pictures are inside: VideoToolbox takes no limit of its own here and would hold a whole piece of 4K.
    func add(_ px: CVPixelBuffer, pts: CMTime, duration: CMTime) {
        cond.lock()
        while inside >= 6, !failed { if !cond.wait(until: Date(timeIntervalSinceNow: 10)) { failed = true } }     // the encoder has died
        guard !failed else { cond.unlock(); return }
        inside += 1; added += 1
        cond.unlock()
        let r = VTCompressionSessionEncodeFrame(session, imageBuffer: px, presentationTimeStamp: pts, duration: duration, frameProperties: nil, infoFlagsOut: nil) { status, _, sample in
            self.take(status, sample, pts)
        }
        if r != noErr { take(r, nil, pts) }
    }

    private func take(_ status: OSStatus, _ sample: CMSampleBuffer?, _ pts: CMTime) {
        var c: Coded?
        let f = sample.flatMap(CMSampleBufferGetFormatDescription)
        if status == noErr, let sample, let b = CMSampleBufferGetDataBuffer(sample), CMSampleBufferGetPresentationTimeStamp(sample) == pts {
            var d = Data(count: CMBlockBufferGetDataLength(b))
            let n = d.count
            if n > 0, d.withUnsafeMutableBytes({ CMBlockBufferCopyDataBytes(b, atOffset: 0, dataLength: n, destination: $0.baseAddress!) }) == noErr {
                let at = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]])?.first
                c = Coded(pts: pts.value, sync: at?[kCMSampleAttachmentKey_NotSync] as? Bool != true, bytes: d)
            }
        }
        var good = false
        if ok, let c, let f { good = coded?(c, f) ?? true }
        cond.withLock {
            inside -= 1
            if good, let c { sizes.append(c.bytes.count); if made == nil { made = f } } else { failed = true }
            cond.broadcast()
        }
    }

    /// Only after the first picture: `quality` says why.
    func lower(to q: Double) { VTSessionSetProperty(session, key: kVTCompressionPropertyKey_Quality, value: q as CFNumber) }

    /// Waits for the last picture. false: not every one came out.
    func finish() -> Bool {
        let r = VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        return cond.withLock { r == noErr && !failed && sizes.count == added }
    }
    /// What is inside (6 pictures at most) comes out and is thrown away.
    func cancel() {
        cond.withLock { failed = true; cond.broadcast() }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
    }
}

/// Decodes, scales and encodes one piece at a time at one size: everything of the converter that works, without the waiting and keeping.
/// One thread at a time.
final class AirKitchen {
    let reader: AirReader, grid: PieceGrid, first: Double, fps: Double, size: CGSize, deep: Bool
    /// What `FragmentedMP4.segment` begins with.
    private static let styp: Data = {
        var o = FragmentedMP4.Out()
        o.box("styp") { o in o.d.append(contentsOf: "msdh".utf8); o.u32(0); for b in ["msdh", "msix", "cmfs"] { o.d.append(contentsOf: b.utf8) } }
        return o.d
    }()
    static let lead = 1, timescale: Int32 = 90_000
    /// Bytes a second no piece should pass: Wi-Fi and the TV have to keep up, whatever the film is.
    let budget: Double
    /// Seconds of film made and the time that took, of the piece under way or the last one; the way to its first picture isn't counted.
    let pace = Locked((film: 0.0, spent: 0.0))
    /// Harnesses: seconds every picture of a size takes on top, for a slow Mac.
    static var burden: (CGSize) -> Double = { _ in 0 }
    private var transfer: VTPixelTransferSession?, pool: CVPixelBufferPool?

    init(reader: AirReader, grid: PieceGrid, first: Double, fps: Double, size: CGSize) {
        self.reader = reader; self.grid = grid; self.first = first; self.fps = min(60, fps); self.size = size
        let t = reader.colour.transfer
        deep = reader.deep || t == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ || t == kCVImageBufferTransferFunction_ITU_R_2100_HLG
        budget = (12 + 0.12 * size.width * size.height * self.fps / 1e6) * 1e6 / 8
    }
    deinit { if let t = transfer { VTPixelTransferSessionInvalidate(t) } }

    /// The largest even size with square pixels that fits `long` by `short` either way up; tiny videos grow, the encoder has a smallest size.
    static func fit(_ s: CGSize, _ long: Double, _ short: Double) -> CGSize {
        let w = max(1, s.width), h = max(1, s.height)
        var k = min(1, long / max(w, h), short / min(w, h))
        if min(w, h) * k < 144 { k = 144 / min(w, h) }
        func even(_ v: Double) -> Double { max(144, min(long, (v * k / 2).rounded() * 2)) }
        return CGSize(width: even(w), height: even(h))
    }

    /// The picture as the encoder should get it: its size, square pixels, video range, one set of colours. Mostly the very same buffer.
    private func dressed(_ px: CVPixelBuffer) -> CVPixelBuffer? {
        let type = deep ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, c = reader.colour
        let known = [kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, kCVImageBufferTransferFunction_ITU_R_2100_HLG, c.transfer].map { $0 as String }
        // an odd gamma tag (BT.470's, sRGB) means ordinary video: only the name changes, not the picture
        if let t = CVBufferCopyAttachment(px, kCVImageBufferTransferFunctionKey, nil) as? String, !known.contains(t) { CVBufferSetAttachment(px, kCVImageBufferTransferFunctionKey, c.transfer, .shouldPropagate) }
        func same(_ k: CFString, _ v: CFString) -> Bool { (CVBufferCopyAttachment(px, k, nil) as? String).map { $0 == v as String } ?? true }
        let square = CVBufferCopyAttachment(px, kCVImageBufferPixelAspectRatioKey, nil) == nil
        if square, CVPixelBufferGetWidth(px) == Int(size.width), CVPixelBufferGetHeight(px) == Int(size.height), CVPixelBufferGetPixelFormatType(px) == type,
           same(kCVImageBufferColorPrimariesKey, c.primaries), same(kCVImageBufferTransferFunctionKey, c.transfer), same(kCVImageBufferYCbCrMatrixKey, c.matrix) { return px }
        if transfer == nil {
            VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer)
            guard let t = transfer else { return nil }
            for (k, v) in [(kVTPixelTransferPropertyKey_DestinationColorPrimaries, c.primaries),
                           (kVTPixelTransferPropertyKey_DestinationTransferFunction, c.transfer), (kVTPixelTransferPropertyKey_DestinationYCbCrMatrix, c.matrix)] {
                VTSessionSetProperty(t, key: k, value: v)
            }
            // (else it takes the source's, and bars would come out for pixels of the wrong shape)
            VTSessionSetProperty(t, key: kVTPixelTransferPropertyKey_DestinationPixelAspectRatio, value: [kCVImageBufferPixelAspectRatioHorizontalSpacingKey: 1, kCVImageBufferPixelAspectRatioVerticalSpacingKey: 1] as CFDictionary)
            CVPixelBufferPoolCreate(nil, nil, [kCVPixelBufferPixelFormatTypeKey: type, kCVPixelBufferWidthKey: Int(size.width), kCVPixelBufferHeightKey: Int(size.height),
                                               kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &pool)
        }
        var o: CVPixelBuffer?
        guard let t = transfer, let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &o) == kCVReturnSuccess, let o,
              VTSessionSetProperty(t, key: kVTPixelTransferPropertyKey_ScalingMode, value: odd(px) ? kVTScalingMode_Letterbox : kVTScalingMode_Normal) == noErr,
              VTPixelTransferSessionTransferImage(t, from: px, to: o) == noErr else { return nil }
        for k in [kCVImageBufferPixelAspectRatioKey, kCVImageBufferCleanApertureKey] { CVBufferRemoveAttachment(o, k) }
        return o
    }

    /// A picture of another shape than the film's first one (a broadcast going from 4:3 to 16:9) gets black bars. A rounded size is no other shape.
    private func odd(_ px: CVPixelBuffer) -> Bool {
        let a = CVBufferCopyAttachment(px, kCVImageBufferPixelAspectRatioKey, nil) as? [CFString: Any]
        func n(_ k: CFString) -> Double { (a?[k] as? NSNumber)?.doubleValue ?? 1 }
        let shape = Double(CVPixelBufferGetWidth(px)) * n(kCVImageBufferPixelAspectRatioHorizontalSpacingKey) / max(1, n(kCVImageBufferPixelAspectRatioVerticalSpacingKey) * Double(CVPixelBufferGetHeight(px)))
        return abs(shape / (size.width / size.height) - 1) > 0.02
    }

    /// Piece `n` in fragments of about half a second. `like`: the init segment's format, which the piece's must equal.
    func make(_ n: Int, like: CMFormatDescription?, abort: () -> Bool, _ out: @escaping (Data) -> Void) -> Result<CMFormatDescription, AirFault> {
        pace.value = (0, 0)
        out(Self.styp)                                           // something at once: a player gives up on an answer that says nothing for seconds, and a cold start can take them
        let ts = Self.timescale, start = grid.starts[n], half = Int64(ts) / 2
        guard reader.seek(to: first + Double(start) / Double(ts), abort: abort) else { return .failure(abort() ? .cancelled : .unreadable) }
        guard let e = PieceEncoder(size: size, deep: deep, fps: fps, colour: reader.colour) else { return .failure(.unreadable) }
        var layer = PieceGrid.Layer<CVPixelBuffer>(grid, piece: n)

        // coded pictures gather until half a second is full; how long each lasts was known before it went in
        let lasts = Locked<[Int64: Int64]>([:])
        var held: [PieceEncoder.Coded] = [], part = 0
        func flush() {
            guard !held.isEmpty else { return }
            let bytes = held.reduce(into: Data()) { $0.append($1.bytes) }
            let d = lasts.value
            let s: Data = bytes.withUnsafeBytes { b in
                var at = 0
                return FragmentedMP4.segment(held.map { c in
                    defer { at += c.bytes.count }
                    let t = c.pts + Int64(Self.lead) * Int64(ts)
                    return .init(dts: t, pts: t, dur: d[c.pts] ?? 1, sync: c.sync, bytes: .init(rebasing: b[at..<at + c.bytes.count]))
                }, number: (n &* 16 &+ part &+ 1) & 0x7FFF_FFFF)
            }
            out(Data(s.dropFirst(Self.styp.count)))              // (that went out first)
            part += 1; held = []
        }
        e.coded = { c, f in
            if held.isEmpty, part == 0 {
                guard c.sync, like.map({ Self.same($0, f) }) ?? true else { Trace.log("airplay: piece \(n) came out in another format"); return false }
            }
            if let h = held.first, (c.pts - start) / half != (h.pts - start) / half { flush() }
            held.append(c)
            return true
        }

        let length = Double(grid.starts[n + 1] - start) / Double(ts), room = budget * length
        var quality = PieceEncoder.quality, given = 0, since = 1, turns = 0
        func encode(_ l: (picture: CVPixelBuffer, pts: Int64, dur: Int64)) -> Bool {
            guard let px = dressed(l.picture) else { return false }
            let extra = Self.burden(size); if extra > 0 { Thread.sleep(forTimeInterval: extra) }
            lasts.mutate { $0[l.pts] = l.dur }
            // Over budget the pictures to come get less, never the first one. Three have to show what this scene costs at the quality it
            // has now; the ones inside the encoder at the last change don't count. A picture's bytes fall by a factor e for 0.16 of quality.
            let done = e.done
            if done.count >= since + 3 {
                let left = max(1, Double(grid.starts[n + 1] - l.pts) / Double(ts) * fps), each = Double(done[since...].reduce(0, +)) / Double(done.count - since)
                let share = max(room / left * 0.02, (room - Double(done.reduce(0, +))) / left)
                let q = min(PieceEncoder.quality, max(0.1, quality - 0.16 * log(max(1, each) / share)))
                if abs(q - quality) > 0.02 { quality = q; since = given; turns = 8 }
            }
            // A Max or Ultra codes pictures in turn on several engines, and a change reaches only the one whose turn it is
            if turns > 0 { turns -= 1; e.lower(to: quality) }
            e.add(px, pts: CMTime(value: l.pts, timescale: ts), duration: CMTime(value: l.dur, timescale: ts))
            given += 1
            return e.ok
        }
        var t0 = 0.0
        while !layer.full, let p = reader.next(abort: abort) {
            if t0 == 0 { t0 = CACurrentMediaTime() }
            let at = (p.pts - first) * Double(ts)
            guard at.isFinite, abs(at) < 9e15 else { continue }
            if let l = layer.add(p.px, Int64(at.rounded())) {
                guard encode(l) else { e.cancel(); return .failure(.unreadable) }
                pace.value = (Double(l.pts + l.dur - start) / Double(ts), CACurrentMediaTime() - t0)
            }
            if abort() { break }
        }
        guard !abort(), let l = layer.finish() else { e.cancel(); return .failure(abort() ? .cancelled : .unreadable) }
        guard encode(l), e.finish(), let f = e.format else { e.cancel(); return .failure(.unreadable) }
        flush()                                                  // nothing is inside any more, so nothing else touches these
        pace.value = (length, CACurrentMediaTime() - t0)
        return .success(f)
    }

    /// The same parameter sets: one init segment serves every piece.
    private static func same(_ a: CMFormatDescription, _ b: CMFormatDescription) -> Bool {
        func set(_ f: CMFormatDescription) -> Data? {
            (CMFormatDescriptionGetExtension(f, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any])?["hvcC"] as? Data
        }
        guard let x = set(a), let y = set(b) else { return false }
        return x == y
    }
}

/// Any picture FFWD can decode, made into HEVC for a TV while it plays: pieces of about two seconds, each with an encoder of its own, so
/// one asked for on its own has the same pictures, times and parameter sets as one made in order. One piece is made at a time, one more
/// than asked for is kept ready, and work nobody waits for is dropped.
final class AirConvert: AirMaker {
    enum Failure: Error { case tooSlow(Double), noEncoder, unreadable, cancelled }

    let codecs: String, range: String, size: CGSize, fps: Double, starts: [Double], initSegment: Data
    let rate: AirStream.Rate
    let lead = AirKitchen.lead, live = true
    private let kitchen: AirKitchen, format: CMFormatDescription
    private let canShrink: Bool

    private final class Job {
        let n: Int, ahead: Bool
        var parts: [Data] = [], bytes = 0, listeners = 0, cancelled = false, state: Result<Void, AirFault>?
        init(_ n: Int, ahead: Bool) { self.n = n; self.ahead = ahead }
    }
    private let cond = NSCondition()                             // all below
    private var jobs: [Job] = [], cache: [Job] = []              // unfinished; finished, the one used last at the end
    private var working = false, closed = false
    private var asked = -1, refused = -1                         // the last piece asked for; the one ahead given up for another film's
    private let queue = DispatchQueue(label: "ffwd.airconvert", qos: .userInitiated)
    // whether it keeps up: where playback can be at most, and the last pieces' pace
    private var anchor = (item: 0.0, at: 0.0), idle = 0.0, paces: [(film: Double, spent: Double)] = [], told = false
    private var slow: (() -> Void)?
    /// This Mac falls behind and a smaller picture could help. Any thread, at most once; AirStream turns it into .smaller.
    var onSlow: (() -> Void)? { get { cond.withLock { slow } } set { cond.withLock { slow = newValue } } }

    /// One piece at a time in the whole app: a film's stream can still be up while the next one's is made.
    private enum Gate {
        private static let cond = NSCondition()
        private static var busy = false, queued = 0
        static var wanted: Bool { cond.withLock { queued > 0 } }
        static func enter(_ stop: () -> Bool) -> Bool {
            cond.lock(); defer { cond.unlock() }
            queued += 1; defer { queued -= 1 }
            while busy { if stop() { return false }; cond.wait(until: Date(timeIntervalSinceNow: 0.03)) }
            guard !stop() else { return false }
            busy = true
            return true
        }
        static func leave() { cond.withLock { busy = false; cond.broadcast() } }
    }

    /// Makes the piece at item time `from`, which settles the size and the init segment and is the first the TV asks for. Blocks, for a
    /// second or so. `small`: 1080p at most. How much faster than playback it must go leaves room for busy scenes and a busy Mac.
    static func make(_ source: AirSource, from: Double, small: Bool, stop: Locked<Bool>) -> Result<AirConvert, Failure> {
        guard !stop.value else { return .failure(.cancelled) }
        guard let reader = FFPictures(url: source.url) else { return .failure(.unreadable) }
        let fps = AirVideo.rate(source.video.fps), grid = PieceGrid(fps: fps, seconds: 2, duration: source.duration, timescale: AirKitchen.timescale)
        guard grid.starts.count > 1, source.first.isFinite else { return .failure(.unreadable) }
        let full = AirKitchen.fit(reader.size, 3840, 2160), hd = AirKitchen.fit(reader.size, 1920, 1080)
        let at = Int64((from.isFinite ? max(0, min(from, AirLimit.film)) : 0) * Double(AirKitchen.timescale))
        let n = min(grid.starts.count - 2, max(0, (grid.starts.firstIndex { $0 > at } ?? grid.starts.count) - 1))
        var best = 0.0, broken = false
        // the smallest size gets a second go: one slow second on a busy Mac shouldn't turn a film away
        for size in small || full == hd ? [hd, hd] : [full, hd, hd] {
            let need = size != hd && fps > 31 ? 2 : 1.5
            guard Gate.enter({ stop.value }) else { return .failure(.cancelled) }
            defer { Gate.leave() }
            let k = AirKitchen(reader: reader, grid: grid, first: source.first, fps: fps, size: size), job = Job(n, ahead: false)
            var slow = false
            let r = k.make(n, like: nil, abort: { let p = k.pace.value; slow = p.spent > 1 && p.film < p.spent; return stop.value || slow }) { d in job.parts.append(d); job.bytes += d.count }
            if stop.value { return .failure(.cancelled) }
            let p = k.pace.value, speed = p.film / max(p.spent, 0.001)
            Trace.log(String(format: "airplay conversion at %.0fx%.0f: %.1f times playback", size.width, size.height, speed))
            if case .success(let f) = r, speed >= need {
                job.state = .success(())
                guard let c = AirConvert(k, f, job, canShrink: size != hd) else { return .failure(.noEncoder) }
                return .success(c)
            }
            if case .failure = r, !slow { broken = true; continue }
            best = max(best, speed)
        }
        return .failure(best > 0 || !broken ? .tooSlow(best) : reader.seek(to: source.first, abort: { stop.value }) ? .noEncoder : .unreadable)
    }

    private init?(_ k: AirKitchen, _ f: CMFormatDescription, _ first: Job, canShrink: Bool) {
        guard let entry = FragmentedMP4.numbered(f), let codec = AirStream.codec(f, fps: k.fps) else { return nil }
        kitchen = k; format = f; self.canShrink = canShrink
        codecs = codec; range = AirStream.range(f); size = k.size; fps = k.fps
        starts = k.grid.starts.map { Double($0) / Double(AirKitchen.timescale) }
        initSegment = FragmentedMP4.initSegment(entry: entry, video: CMVideoDimensions(width: Int32(k.size.width), height: Int32(k.size.height)), display: k.size, timescale: Int(AirKitchen.timescale))
        // nothing is made yet, so what a piece may be at most stands for what it is
        var rate = AirStream.Rate()
        for (a, b) in zip(starts, starts.dropFirst()) { rate.add(Int(k.budget * (b - a)), b - a) }
        self.rate = rate
        cache = [first]
    }

    func piece(_ n: Int, stop: Locked<Bool>, _ out: (Data) -> Void) -> Result<Void, AirFault> {
        cond.lock()
        guard !closed, n >= 0, n < starts.count - 1 else { let c = closed; cond.unlock(); return .failure(c ? .cancelled : .unreadable) }
        let now = CACurrentMediaTime()
        if asked < 0 || n < asked || n > asked + 1 { anchor = (starts[n], now); paces = [] }          // a start or a seek: it plays from here at the earliest
        else if !working, now - idle > 1 { anchor = (starts[n] - 10, now); paces = [] }   // the player had enough for a while
        asked = n; refused = -1
        let job: Job
        if let k = cache.firstIndex(where: { $0.n == n }) {
            job = cache.remove(at: k); cache.append(job)
        } else if let j = jobs.first(where: { $0.n == n && !$0.cancelled }) { job = j } else { job = Job(n, ahead: false); jobs.append(job) }
        job.listeners += 1
        // Not every TV closes the connection of a piece it no longer wants
        for j in jobs where j !== job && (j.listeners == 0 || abs(j.n - n) > 3) { j.cancelled = true }
        cond.broadcast()
        wake()
        var sent = 0
        var result: Result<Void, AirFault> = .failure(.cancelled)
        while !stop.value, !closed {
            if sent < job.parts.count {
                let d = job.parts[sent]
                sent += 1
                cond.unlock(); out(d); cond.lock()
                continue
            }
            if let s = job.state { result = s; break }
            if job.cancelled { break }
            cond.wait(until: Date(timeIntervalSinceNow: 0.03))   // `stop` wakes nobody
        }
        job.listeners -= 1
        if job.listeners == 0, job.state == nil { job.cancelled = true }
        cond.unlock()
        return result
    }

    func close() {
        cond.withLock {
            closed = true; slow = nil
            jobs.forEach { $0.cancelled = true }
            cache = []
            cond.broadcast()
        }
    }

    /// (Holding `cond`.)
    private func wake() {
        guard !working, !closed else { return }
        working = true
        queue.async { self.work() }                              // it holds the converter until nothing is left to do
    }

    private func work() {
        while let job = next() {
            // one nobody waits for yet makes way for another film's
            let abort = { [self] in cond.withLock { job.cancelled || closed || job.listeners == 0 && Gate.wanted } }
            var r: Result<Void, AirFault> = .failure(.cancelled)
            if Gate.enter({ [self] in cond.withLock { job.cancelled || closed } }) {
                r = kitchen.make(job.n, like: format, abort: abort) { [self] d in
                    cond.withLock { job.parts.append(d); job.bytes += d.count; cond.broadcast() }
                }.map { _ in }
                Gate.leave()
            }
            finished(job, r)?()
        }
    }

    private func next() -> Job? {
        cond.lock(); defer { cond.unlock() }
        jobs.removeAll { $0.cancelled }
        if !closed {
            if let j = jobs.min(by: { $0.n < $1.n }) { return j }
            let n = asked + 1
            if asked >= 0, n < starts.count - 1, n != refused, cache.contains(where: { $0.n == asked }), !cache.contains(where: { $0.n == n }) {
                let j = Job(n, ahead: true)
                jobs.append(j)
                return j
            }
        }
        working = false; idle = CACurrentMediaTime()
        return nil
    }

    /// What to call once the lock is let go.
    private func finished(_ job: Job, _ r: Result<Void, AirFault>) -> (() -> Void)? {
        cond.lock(); defer { cond.unlock() }
        job.state = r
        jobs.removeAll { $0 === job }
        cond.broadcast()
        guard case .success = r, !closed else {
            if job.ahead, job.listeners == 0 { refused = job.n }  // not again until somebody asks
            return nil
        }
        // the piece just asked for stays at the end, the first to go is at the front: three used last and one ahead
        cache.append(job)
        while cache.count > 4 || cache.count > 1 && cache.reduce(0, { $0 + $1.bytes }) > 64 << 20 { cache.removeFirst() }
        paces.append(kitchen.pace.value)
        if paces.count > 3 { paces.removeFirst() }
        let film = paces.reduce(0) { $0 + $1.film }, spent = paces.reduce(0) { $0 + $1.spent }
        let ahead = starts[job.n + 1] - (anchor.item + CACurrentMediaTime() - anchor.at)
        guard canShrink, !told, let call = slow, paces.count == 3, film < 1.2 * spent, ahead < 6 else { return nil }
        told = true
        Trace.log(String(format: "airplay conversion falls behind: %.2f times playback, %.1f s ahead", film / spent, ahead))
        return call
    }
}

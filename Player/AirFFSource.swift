import CFFmpeg
import CoreMedia
import Foundation

/// A film FFmpeg reads (transport streams, AVI, Matroska at an address, and everything else FFVideo plays) as AirPlay needs it: what its
/// picture is, where it can be cut without reading it whole, its pieces, and its sound tracks' packets.
///
/// Which can be copied: transport streams and AVI on disk, Matroska on disk or at an address, with H.264 or HEVC in them. For everything
/// else, and where no clean cuts are found, `copy` is nil and the picture has to be converted.
final class AirFFSource: AirSource {
    enum Failure: Error { case unreadable, noSeekIndex, brokenTiming, cancelled }

    let url: URL, video: AirVideo, zero: Double, first: Double, duration: Double
    let copy: AirCopyTable?
    let sounds: [AirSoundTrack], chapters: [Chapter]
    /// FFmpeg's name for the container ("mpegts", "avi", "matroska,webm").
    let container: String
    let mkv: MKVFile? = nil, index: MediaIndex? = nil
    private let readers: AirReaders
    private let hearing: AirHearing?

    /// Looking into a recording from its middle has FFmpeg write hundreds of lines about parameter sets it hasn't met yet.
    private static let hush: Void = av_log_set_level(AV_LOG_FATAL)

    /// Never on the main thread. `copying`: false skips the search for cuts (`copy` is nil).
    static func open(_ url: URL, copying: Bool, stop: Locked<Bool>) -> Result<AirFFSource, Failure> {
        // An address can keep a read waiting for a minute with nothing to wake it by while it is being opened. So that goes on by itself
        // when nobody waits any more, and closes what it made.
        guard FFOpen.isRemote(url) else { return make(url, copying, stop) }
        let done = DispatchSemaphore(value: 0), made = Locked<(left: Bool, result: Result<AirFFSource, Failure>?)>((false, nil))
        DispatchQueue.global(qos: .userInitiated).async {
            let r = make(url, copying, stop)
            let left = made.mutate { m -> Bool in m.result = r; return m.left }
            if left, case .success(let s) = r { s.close() }
            done.signal()
        }
        while done.wait(timeout: .now() + 0.05) == .timedOut {
            guard stop.value else { continue }
            // (made at this very moment: still ours to close)
            if case .success(let s)? = made.mutate({ m -> Result<AirFFSource, Failure>? in m.left = true; return m.result }) { s.close() }
            return .failure(.cancelled)
        }
        return made.value.result ?? .failure(.unreadable)
    }

    private static func make(_ url: URL, _ copying: Bool, _ stop: Locked<Bool>) -> Result<AirFFSource, Failure> {
        _ = hush
        let remote = FFOpen.isRemote(url)
        guard let d = FFDemux(url: url, type: AVMEDIA_TYPE_VIDEO), let look = Look(d) else { return .failure(stop.value ? .cancelled : .unreadable) }
        if stop.value { return .failure(.cancelled) }
        let readers = AirReaders(url, d)
        var table: AirFFCopy?, video = look.video
        let kind = look.container.hasPrefix("mpegts") ? AirFFCopy.Kind.bytes : look.container == "avi" ? .order : look.container.hasPrefix("matroska") ? .times : nil
        if copying, let kind, let hevc = look.hevc, !remote || kind == .times, video.doviProfile != 5, !video.rotated {
            switch AirFFCopy.make(d, readers, look, kind, hevc: hevc, stop: { stop.value }) {
            case .success(let t): table = t; video = t.video
            case .failure(.unfit): break
            case .failure(.noIndex): if remote { readers.close(); return .failure(.noSeekIndex) }
            case .failure(.broken): readers.close(); return .failure(.brokenTiming)
            case .failure(.cancelled): readers.close(); return .failure(.cancelled)
            }
        }
        // a copy looks for this itself: two recordings joined, the second one's times starting over, which a converter would leave out
        if table == nil, !remote, kind == .bytes, d.timeBase.den == 90000 {
            let start = d.avStream.pointee.start_time
            if TSCuts(url: url, pid: Int(d.avStream.pointee.id), hevc: false, start: start != ff_nopts() ? start : 0)?.startsOver(duration: d.duration, stop: { stop.value }) == true {
                readers.close(); return .failure(.brokenTiming)
            }
        }
        if !remote { video.interlaced = look.interlaced(d) }
        if stop.value { readers.close(); return .failure(.cancelled) }
        let zero = d.startSeconds, unit = av_q2d(d.timeBase)
        var first = zero, duration = d.duration
        if let table { first = Double(table.begin) * unit; duration = Double(table.finish - table.begin) * unit }
        else {
            // the converter's grid starts at the picture FFWD shows first, so FFWD's own decoder says which that is
            if !remote, let v = FFVideo(url: url, threads: false), let p = v.next(abort: { stop.value }) { first = p.pts }
            if stop.value { readers.close(); return .failure(.cancelled) }
            duration -= first - zero
        }
        guard first.isFinite, duration.isFinite, duration > 0 else { readers.close(); return .failure(.unreadable) }
        let hearing = AirHearing(url, d, first: first, duration: duration, table: table)
        let s = AirFFSource(url, video, zero, first, duration, table, d, look.container, readers, hearing)
        readers.give(d)
        return .success(s)
    }

    private init(_ url: URL, _ video: AirVideo, _ zero: Double, _ first: Double, _ duration: Double, _ table: AirFFCopy?, _ d: FFDemux, _ container: String, _ readers: AirReaders, _ hearing: AirHearing?) {
        self.url = url; self.video = video; self.zero = zero; self.first = first; self.duration = duration; copy = table
        self.container = container; self.readers = readers; self.hearing = hearing
        chapters = d.chapters.map { Chapter(start: max(0, $0.start - zero), title: $0.title) }
        sounds = hearing?.tracks ?? []
    }

    /// Headers and a few pictures, for the button. Never on the main thread.
    static func describe(_ url: URL) -> AirVideo? {
        _ = hush
        guard let d = FFDemux(url: url, type: AVMEDIA_TYPE_VIDEO), let look = Look(d) else { return nil }
        var v = look.video
        guard !FFOpen.isRemote(url) else { return v }
        v.interlaced = look.interlaced(d)
        // pictures with start codes (TS, AVI): the header has no record of them, but the first pictures bring the parameter sets along
        if v.format == nil, let hevc = look.hevc, let p = av_packet_alloc() {
            var q: UnsafeMutablePointer<AVPacket>? = p
            defer { av_packet_free(&q) }
            d.reset(at: d.startSeconds)
            for _ in 0..<300 where v.format == nil && d.next(p) {
                if let b = p.pointee.data, p.pointee.size > 0 {
                    v.format = AirNAL.format(AirNAL.parameterSets(.init(start: b, count: Int(p.pointee.size)), lengthSize: look.lengthSize, hevc: hevc), hevc: hevc, extensions: look.colours)
                }
                av_packet_unref(p)
            }
        }
        return v
    }

    func packets(track: Int) -> AirPackets? { hearing.flatMap { h in h.tracks.indices.contains(track) ? AirFFPackets(h, track) : nil } }
    func close() { readers.close(); hearing?.close() }
    deinit { close() }

    /// What the headers say.
    fileprivate struct Look {
        var video: AirVideo
        let container: String, hevc: Bool?, colours: [CFString: Any]
        let sets: [Data], lengthSize: Int                                      // from the container's record; 0: pictures with start codes

        init?(_ d: FFDemux) {
            let p = d.parameters.pointee
            guard p.width > 0, p.height > 0, p.width <= 32768, p.height <= 32768, d.timeBase.num > 0, d.timeBase.den > 0, let f = d.ctx.pointee.iformat else { return nil }
            container = String(cString: f.pointee.name)
            hevc = p.codec_id == AV_CODEC_ID_H264 ? false : p.codec_id == AV_CODEC_ID_HEVC ? true : nil
            var ext: [CFString: Any] = [:]
            if p.color_primaries != AVCOL_PRI_UNSPECIFIED, let s = CVColorPrimariesGetStringForIntegerCodePoint(Int32(p.color_primaries.rawValue))?.takeUnretainedValue() { ext[kCMFormatDescriptionExtension_ColorPrimaries] = s }
            if p.color_trc != AVCOL_TRC_UNSPECIFIED, let s = CVTransferFunctionGetStringForIntegerCodePoint(Int32(p.color_trc.rawValue))?.takeUnretainedValue() { ext[kCMFormatDescriptionExtension_TransferFunction] = s }
            if p.color_space != AVCOL_SPC_UNSPECIFIED, let s = CVYCbCrMatrixGetStringForIntegerCodePoint(Int32(p.color_space.rawValue))?.takeUnretainedValue() { ext[kCMFormatDescriptionExtension_YCbCrMatrix] = s }
            if p.color_range == AVCOL_RANGE_JPEG { ext[kCMFormatDescriptionExtension_FullRangeVideo] = true }
            let sar = av_guess_sample_aspect_ratio(d.ctx, d.avStream, nil)
            let shaped = sar.num > 0 && sar.den > 0 && sar.num != sar.den && sar.num < 1 << 16 && sar.den < 1 << 16
            if shaped { ext[kCMFormatDescriptionExtension_PixelAspectRatio] = [kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing: Int(sar.num), kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing: Int(sar.den)] }
            colours = ext
            var format: CMVideoFormatDescription?, sets: [Data] = [], size = 0
            if let hevc, let e = p.extradata, p.extradata_size > 0, let r = AirNAL.record(Data(bytes: e, count: Int(p.extradata_size)), hevc: hevc) {
                (sets, size) = r
                format = AirNAL.format(sets, hevc: hevc, extensions: ext)
            }
            self.sets = sets; lengthSize = size
            var dovi: Int?, turned = false
            if let s = av_packet_side_data_get(p.coded_side_data, p.nb_coded_side_data, AV_PKT_DATA_DOVI_CONF), let b = s.pointee.data, s.pointee.size >= MemoryLayout<AVDOVIDecoderConfigurationRecord>.size {
                dovi = Int(UnsafeRawPointer(b).loadUnaligned(as: AVDOVIDecoderConfigurationRecord.self).dv_profile)
            }
            if let s = av_packet_side_data_get(p.coded_side_data, p.nb_coded_side_data, AV_PKT_DATA_DISPLAYMATRIX), let b = s.pointee.data, s.pointee.size >= 36 {
                let m = (0..<9).map { UnsafeRawPointer(b).loadUnaligned(fromByteOffset: $0 * 4, as: Int32.self) }
                turned = m[1] != 0 || m[3] != 0 || m[0] < 0 || m[4] < 0
            }
            let r = av_guess_frame_rate(d.ctx, d.avStream, nil)
            let tops: [AVFieldOrder] = [AV_FIELD_TT, AV_FIELD_BB, AV_FIELD_TB, AV_FIELD_BT]
            video = AirVideo(codec: hevc == nil ? .other(Self.name(p.codec_id)) : hevc! ? .hevc : .h264, format: format,
                             coded: format.map(CMVideoFormatDescriptionGetDimensions) ?? CMVideoDimensions(width: p.width, height: p.height),
                             display: CGSize(width: (Double(p.width) * (shaped ? av_q2d(sar) : 1)).rounded(), height: Double(p.height)),
                             fps: AirVideo.rate(r.num > 0 && r.den > 0 ? av_q2d(r) : 0), interlaced: tops.contains(p.field_order), rotated: turned, doviProfile: dovi)
        }

        private static func name(_ id: AVCodecID) -> String {
            switch id {
            case AV_CODEC_ID_VP9: return "VP9"
            case AV_CODEC_ID_VP8: return "VP8"
            case AV_CODEC_ID_AV1: return "AV1"
            case AV_CODEC_ID_MPEG1VIDEO: return "MPEG-1"
            case AV_CODEC_ID_MPEG2VIDEO: return "MPEG-2"
            case AV_CODEC_ID_MPEG4, AV_CODEC_ID_MSMPEG4V1, AV_CODEC_ID_MSMPEG4V2, AV_CODEC_ID_MSMPEG4V3: return "MPEG-4"
            case AV_CODEC_ID_PRORES: return "Apple ProRes"
            case AV_CODEC_ID_VC1: return "VC-1"
            case AV_CODEC_ID_WMV1, AV_CODEC_ID_WMV2, AV_CODEC_ID_WMV3: return "Windows Media Video"
            case AV_CODEC_ID_THEORA: return "Theora"
            default: return String(cString: avcodec_get_name(id)).uppercased()
            }
        }

        /// Whether the pictures are made of two fields shown one after the other. Headers don't settle it: a progressive Blu-ray may be coded
        /// so that it could hold fields, and many files don't say. The decoder's own word on the first pictures and a few from the middle does.
        /// (Read with `d`, which is somewhere else afterwards.)
        func interlaced(_ d: FFDemux) -> Bool {
            let id = d.parameters.pointee.codec_id
            guard [AV_CODEC_ID_H264, AV_CODEC_ID_MPEG2VIDEO, AV_CODEC_ID_MPEG4, AV_CODEC_ID_VC1, AV_CODEC_ID_WMV3].contains(id), let codec = avcodec_find_decoder(id),
                  let dec = FFDecoder(codec, timeBase: d.timeBase, { avcodec_parameters_to_context($0, d.parameters); $0.pointee.thread_count = 1 }) else { return video.interlaced }
            var asked = 0, fields = 0
            for at in [0, 0.5] {
                if at == 0 { d.reset(at: d.startSeconds) } else {
                    guard d.duration > 20 else { break }
                    d.reset(at: d.startSeconds + d.duration * at)
                }
                dec.flush()
                var fed = 0, here = 0
                while here < 6, fed < 60, d.next(dec.pkt) {
                    fed += 1
                    avcodec_send_packet(dec.ctx, dec.pkt); av_packet_unref(dec.pkt)
                    while avcodec_receive_frame(dec.ctx, dec.frame) >= 0 {
                        here += 1; asked += 1
                        if dec.frame.pointee.flags & AV_FRAME_FLAG_INTERLACED != 0 { fields += 1 }
                        av_frame_unref(dec.frame)
                    }
                }
            }
            return asked == 0 ? video.interlaced : fields * 2 >= asked
        }
    }
}

// MARK: - readers

/// The picture demuxers of one source, two at most: a piece holds one while it is made.
private final class AirReaders {
    let url: URL
    private let c = NSCondition()
    private var idle: [FFDemux] = [], all: [FFDemux], opening = 0, closed = false

    /// `d` counts from the start and is handed in with `give` once it is free.
    init(_ url: URL, _ d: FFDemux) { self.url = url; all = [d] }

    var isClosed: Bool { c.withLock { closed } }

    /// nil: closed, stopped, or the file can't be opened again. (`stop` is asked under the lock: it mustn't ask here.)
    func take(_ stop: () -> Bool) -> FFDemux? {
        c.lock()
        while true {
            if closed || stop() { c.unlock(); return nil }
            if let d = idle.popLast() { c.unlock(); return d }
            if all.count + opening < 2 { break }
            c.wait(until: Date(timeIntervalSinceNow: 0.05))
        }
        opening += 1
        c.unlock()
        let d = FFDemux(url: url, type: AVMEDIA_TYPE_VIDEO)
        return c.withLock {
            opening -= 1
            guard let d, !closed else { return nil }
            all.append(d)
            return d
        }
    }

    func give(_ d: FFDemux) { c.withLock { if !closed { idle.append(d) }; c.broadcast() } }

    /// Reads waiting for the network fail at once. A demuxer in use lives until its piece lets go of it.
    func close() {
        let list = c.withLock { () -> [FFDemux] in
            guard !closed else { return [] }
            closed = true; c.broadcast()
            defer { idle = []; all = [] }
            return all
        }
        for d in list { FFOpen.abort(d.ctx) }
    }

    /// Runs `f`, with `d`'s reads interrupted as soon as `stop` says so: one waiting for the network looks at nothing else.
    static func watched<T>(_ d: FFDemux, remote: Bool, _ stop: () -> Bool, _ f: () -> T) -> T {
        FFOpen.resume(d.ctx)
        guard remote else { return f() }
        return withoutActuallyEscaping(stop) { stop in
            // (the queue's block outlives its last line by a moment, so it holds `stop` in a box that is empty by then)
            let over = DispatchSemaphore(value: 0), gone = DispatchSemaphore(value: 0), box = Locked<(() -> Bool)?>(stop)
            DispatchQueue.global(qos: .userInitiated).async {
                while over.wait(timeout: .now() + 0.05) == .timedOut { if box.mutate({ $0?() ?? true }) { FFOpen.interrupt(d.ctx); over.wait(); break } }
                box.value = nil
                gone.signal()
            }
            defer { over.signal(); gone.wait() }
            return f()
        }
    }
}

// MARK: - the picture

/// Pieces of a film whose container has no table of its pictures, only places to start.
///
/// Times: the container's show times, in ticks of the stream's time base (`num` / `den` seconds; the table's timescale is `den`). Decode
/// times are made up: a piece's show times in rising order, a fixed `delay` earlier. A piece ends where the first shown picture of the next
/// one begins, which can be one stored after its key picture, so decode times go on without a gap or an overlap over every join.
private final class AirFFCopy: AirCopyTable {
    enum Trouble: Error { case unfit, noIndex, broken, cancelled }             // unfit: convert
    /// How a place is found again and known. bytes: by its byte, known by its show time (transport streams). order: by its decode time, the
    /// only one there is (AVI). times: by the index's time, its show time (Matroska).
    enum Kind { case bytes, order, times }
    struct Place { var key: Int64, id: Int64, pos: Int64 }                     // what to seek to; the time it is known by; its byte

    let timescale: Int32, first: Int64, end: Int64, deepest: Int64, cuts: [AirCut]
    let video: AirVideo
    let begin: Int64, finish: Int64                                            // the film's first and last time, in ticks
    private let readers: AirReaders, remote: Bool, kind: Kind, hevc: Bool, lengthSize: Int
    private let places: [Place], start: Int64, late: Int64, delay: Int64, step: Int64, num: Int64
    private let sets: [Data], firm: Bool                                       // firm: every cut has the same picture parameter sets
    private let sizes: [Int], range: ClosedRange<Int64>

    /// One picture as read. `pts` in ticks.
    private struct Raw { var pts: Int64, order: Int, idr: Bool, type: Int, sync: Bool, bytes: NSData }

    /// How the file's own times are read.
    private struct Clock {
        let kind: Kind, start: Int64, range: ClosedRange<Int64>
        /// The time a picture is known by; nil: none, or a nonsensical one.
        func id(_ p: AVPacket) -> Int64? {
            var t = kind == .order ? p.dts : p.pts
            guard t != ff_nopts() else { return nil }
            if kind == .bytes { t = AirTiming.unwrap(t, start: start) }
            return range.contains(t) ? t : nil
        }
    }

    private static func bytes(_ p: UnsafeMutablePointer<AVPacket>) -> UnsafeRawBufferPointer { .init(start: p.pointee.data, count: p.pointee.data == nil ? 0 : Int(max(0, p.pointee.size))) }

    /// `d` may be a demuxer of the sound; `video` is the picture's stream.
    private static func seek(_ d: FFDemux, _ kind: Kind, _ p: Place, video: Int32) {
        FFOpen.seeking(d.ctx) { _ = kind == .bytes ? av_seek_frame(d.ctx, -1, p.key, AVSEEK_FLAG_BYTE) : av_seek_frame(d.ctx, video, p.key, AVSEEK_FLAG_BACKWARD) }
    }
    /// To the start of a piece, for the sound.
    func seek(_ d: FFDemux, piece n: Int, video: Int32) { if places.indices.contains(n) { Self.seek(d, kind, places[n], video: video) } }

    /// The first pictures from a place on: `count`, or until one is shown after the first. Their times, or nil when the place isn't clean.
    private static func head(_ d: FFDemux, _ kind: Kind, _ p: Place, _ clock: Clock, _ lengthSize: Int, _ hevc: Bool, count: Int, _ each: ((AVPacket, UnsafeRawBufferPointer) -> Void)? = nil) -> (pts: [Int64], order: [Int], idr: [Bool])? {
        guard let q = av_packet_alloc() else { return nil }
        var pkt: UnsafeMutablePointer<AVPacket>? = q
        defer { av_packet_free(&pkt) }
        let numbers = kind == .order ? Numbers(d) : nil
        seek(d, kind, p, video: d.stream)
        var out: (pts: [Int64], order: [Int], idr: [Bool]) = ([], [], []), strayed = 0
        while out.pts.count < count, d.next(q) {
            defer { av_packet_unref(q) }
            let b = bytes(q)
            guard b.count > 0 else { continue }
            let t = clock.id(q.pointee)
            if out.pts.isEmpty {
                guard t == p.id else { strayed += 1; if strayed > 3000 { return nil }; continue }
                guard AirNAL.isClean(b, lengthSize: lengthSize, hevc: hevc) else { return nil }
            }
            guard let t else { return nil }
            each?(q.pointee, b)
            let n = numbers?.next(q) ?? 0, type = AirNAL.picture(b, lengthSize: lengthSize, hevc: hevc) ?? -1
            out.pts.append(t); out.order.append(n); out.idr.append(hevc ? type == 19 || type == 20 : type == 5)
            if count == .max, out.pts.count > 1, kind == .order ? n > out.order[0] || out.idr[out.idr.count - 1] : t > out.pts[0] { break }
            if out.pts.count > 300 { break }
        }
        return out.pts.isEmpty ? nil : out
    }

    /// The stream's own picture order numbers, for a container without show times. Made new for every run of pictures: it remembers.
    private final class Numbers {
        private var parser: UnsafeMutablePointer<AVCodecParserContext>?, ctx: UnsafeMutablePointer<AVCodecContext>?
        init(_ d: FFDemux) {
            let id = d.parameters.pointee.codec_id
            parser = av_parser_init(id)
            parser?.pointee.flags |= Int32(PARSER_FLAG_COMPLETE_FRAMES)
            ctx = avcodec_alloc_context3(nil)
            if let ctx { avcodec_parameters_to_context(ctx, d.parameters) }
        }
        deinit { if let parser { av_parser_close(parser) }; avcodec_free_context(&ctx) }
        func next(_ q: UnsafeMutablePointer<AVPacket>) -> Int? {
            guard let parser, let ctx else { return nil }
            var o: UnsafeMutablePointer<UInt8>?, n: Int32 = 0
            av_parser_parse2(parser, ctx, &o, &n, q.pointee.data, q.pointee.size, q.pointee.pts, q.pointee.dts, q.pointee.pos)
            return Int(parser.pointee.output_picture_number)
        }
    }

    static func make(_ d: FFDemux, _ readers: AirReaders, _ look: AirFFSource.Look, _ kind: Kind, hevc: Bool, stop: () -> Bool) -> Result<AirFFCopy, Trouble> {
        let remote = FFOpen.isRemote(readers.url), tb = d.timeBase, unit = av_q2d(tb), num = Int64(tb.num), s = d.avStream.pointee
        let start = s.start_time != ff_nopts() ? s.start_time : 0
        // Every time used lies within the longest film's reach of the start, so sums and products of times can't overflow. (den: a single
        // picture's length has 32 bits.)
        guard tb.den <= 100_000_000, unit > 0, abs(start) < 1 << 56, abs(Double(start)) * unit < 1e9 else { return .failure(.unfit) }
        let reach = Int64(min(AirLimit.film / unit + 1, 1e15))
        guard !(start.magnitude + UInt64(reach) + 1).multipliedReportingOverflow(by: UInt64(num) * 4).overflow else { return .failure(.unfit) }
        let clock = Clock(kind: kind, start: start, range: start - reach...start + reach)
        var places: [Place] = [], sizes: [Int] = [], shown: [Int64] = [], sets = look.sets, firm = true
        let total = d.ctx.pointee.pb.map { avio_size($0) } ?? 0
        guard total > 0 else { return .failure(.unfit) }
        let length = d.duration
        if kind == .bytes {
            guard tb.num == 1, tb.den == 90000, let scan = TSCuts(url: readers.url, pid: Int(s.id), hevc: hevc, start: start) else { return .failure(.unfit) }
            let hits: [TSCuts.Hit]
            switch scan.cuts(duration: length, every: 6, longest: 12, stop: stop) {
            case .failure(.cancelled): return .failure(.cancelled)
            case .failure(.jumps): return .failure(.broken)
            case .failure(.sparse): return .failure(.unfit)
            case .success(let h): hits = h
            }
            places = hits.map { Place(key: $0.pos, id: $0.pts, pos: $0.pos) }
            shown = hits.map(\.pts)
            guard places.allSatisfy({ clock.range.contains($0.id) }) else { return .failure(.broken) }
            // Every picture's size and way of coding is in the first cut's sets; another one later can't be said in one init segment
            let own = hits[0].sets
            func group(_ s: [Data], _ pps: Bool) -> [Data] { s.filter { AirNAL.isPPS(AirNAL.type($0[$0.startIndex], hevc: hevc), hevc: hevc) == pps } }
            if !group(own, false).isEmpty, !group(own, true).isEmpty { sets = own }
            guard hits.allSatisfy({ group($0.sets, false).allSatisfy(sets.contains) }) else { return .failure(.unfit) }
            firm = hits.allSatisfy { group($0.sets, true).allSatisfy(sets.contains) }
        } else {
            // The index is there once the first seek has been made. One made up from what was read so far doesn't reach far.
            FFOpen.seeking(d.ctx) { _ = av_seek_frame(d.ctx, d.stream, start + Int64(min(max(1 / unit, 1), 1e12)), AVSEEK_FLAG_BACKWARD) }
            if stop() { return .failure(.cancelled) }
            let n = avformat_index_get_entries_count(d.avStream)
            struct Entry { var t, pos: Int64; var size: Int; var key: Bool }
            let list = (0..<min(n, 20_000_000)).compactMap { i -> Entry? in
                guard let e = avformat_index_get_entry(d.avStream, i)?.pointee, clock.range.contains(e.timestamp), e.pos >= 0 else { return nil }
                return Entry(t: e.timestamp, pos: e.pos, size: Int(e.size), key: e.flags & AVINDEX_KEYFRAME != 0)
            }
            let apart = max(1, Int64(4 / unit)), most = remote ? 60.0 : 20.0
            var refused = 0
            for e in list where e.key && (places.last.map { e.t - $0.id >= apart } ?? true) {
                if stop() { return .failure(.cancelled) }
                let p = Place(key: e.t, id: e.t, pos: e.pos)
                // over the network a cut is looked at when its piece is made: a look at each here would be hundreds of requests
                if remote, !places.isEmpty { places.append(p); shown.append(e.t); continue }
                guard let h = head(d, kind, p, clock, look.lengthSize, hevc, count: .max) else {
                    if stop() { return .failure(.cancelled) }
                    refused += 1
                    if refused > 200, refused > places.count { return .failure(.unfit) }
                    continue
                }
                var t = e.t
                if kind == .order {                                            // shown after as many as are stored behind it but shown before it
                    let before = h.order.dropFirst().prefix { $0 < h.order[0] }.count
                    if !h.idr[0], before < h.pts.count { t = h.pts.sorted()[before] }
                }
                places.append(p); shown.append(t)
            }
            guard let last = places.last else { return .failure(refused > 0 ? .unfit : .noIndex) }
            let gaps = zip(places.dropFirst(), places).map { Double($0.id - $1.id) * unit }
            guard gaps.max() ?? 0 <= most, Double(start) * unit + length - Double(last.id) * unit <= most, Double(places[0].id - start) * unit <= most else { return .failure(remote ? .noIndex : .unfit) }
            if kind == .order {
                var i = 0
                sizes = places.indices.map { n in
                    let to = n + 1 < places.count ? places[n + 1].id : .max
                    var sum = 0
                    while i < list.count, list[i].t < to { sum += max(0, list[i].size) + 48; i += 1 }
                    return sum + FragmentedMP4.overhead
                }
            }
        }
        guard !places.isEmpty else { return .failure(.unfit) }

        // the first pictures: parameter sets where the container has none, the rate, and what is shown first
        var brought: [Data] = [], types: [Int] = []
        guard let h = head(d, kind, places[0], clock, look.lengthSize, hevc, count: 48, { _, b in
            if brought.isEmpty { brought = AirNAL.parameterSets(b, lengthSize: look.lengthSize, hevc: hevc) }
            types.append(AirNAL.picture(b, lengthSize: look.lengthSize, hevc: hevc) ?? -1)
        }) else { return .failure(stop() ? .cancelled : .unfit) }
        var format = AirNAL.format(sets, hevc: hevc, extensions: look.colours)
        if format == nil { sets = brought; format = AirNAL.format(sets, hevc: hevc, extensions: look.colours) }
        guard let format else { return .failure(.unfit) }
        var video = look.video
        video.format = format; video.coded = CMVideoFormatDescriptionGetDimensions(format)
        video.display = CMVideoFormatDescriptionGetPresentationDimensions(format, usePixelAspectRatio: true, useCleanAperture: false)
        var pts = h.pts
        if kind == .order { guard let p = AirTiming.presentation(dts: h.pts, order: h.order, idr: h.idr) else { return .failure(.unfit) }; pts = p }
        // the rate the times show, where the stated one isn't it (H.264 in a transport stream can state twice its own)
        let rising = pts.sorted(), steps = zip(rising.dropFirst(), rising).map { $0 - $1 }.sorted()
        if steps.count >= 8, let a = rising.first, let b = rising.last, b > a {
            let real = Double(steps.count) / (Double(b - a) * unit), usual = Double(steps[steps.count / 2]) * unit
            let shown = abs(real * usual - 1) < 0.05 ? real : 1 / max(usual, 1e-9)       // (a hole among them)
            let common = [24 / 1.001, 24, 25, 30 / 1.001, 30, 50, 60 / 1.001, 60]
            // times rounded to a millisecond make 30.3 of 29.97
            if abs(shown / video.fps - 1) > 0.05 || !common.contains(where: { abs($0 / video.fps - 1) < 0.0002 }) {
                let near = common.min { abs($0 - shown) < abs($1 - shown) }!
                video.fps = AirVideo.rate(abs(near / shown - 1) < 0.003 ? near : shown)
            }
        }
        let step = max(1, Int64((1 / video.fps / unit).rounded())), reorder = Int64(max(0, min(16, d.parameters.pointee.video_delay)))
        let delay = max(reorder + 1, 5) * step
        // AVI: a picture is stored `reorder` places before it can be shown, and FFWD's own decoder counts it so too
        let late = kind == .order ? reorder * step : 0
        let kept = leading(pts, types, hevc: hevc)
        guard let begin = zip(pts, kept).filter(\.1).map(\.0).min().map({ $0 + late }) else { return .failure(.unfit) }

        let t = AirFFCopy(readers, remote, kind, hevc, look.lengthSize, places, start, late, delay, step, num, sets, firm, clock.range)
        // the end: the last piece's pictures, or over the network what the container says
        var finish = length.isFinite && length > 0 && length < AirLimit.film ? start + Int64((length / unit).rounded()) : begin
        if !remote {
            switch t.read(places.count - 1, d, stop: stop) {
            case .success(let r): finish = (r.list.map(\.pts).max() ?? begin) + step
            case .failure(.cancelled): return .failure(.cancelled)
            case .failure: return .failure(.unfit)
            }
        }
        shown = shown.map { $0 + late }
        finish = max(finish, (shown.last ?? begin) + step)
        // a scrap at the end goes with the piece before it
        if places.count > 1, Double(finish - shown[shown.count - 1]) * unit < 1 {
            places.removeLast(); shown.removeLast()
            if sizes.count > 1 { let s = sizes.removeLast(); sizes[sizes.count - 1] += s }
        }
        if sizes.isEmpty {
            sizes = places.indices.map { n in
                let to = n + 1 < places.count ? places[n + 1].pos : total, seconds = Double((n + 1 < places.count ? shown[n + 1] : finish) - shown[n]) * unit
                return FragmentedMP4.overhead + Int(max(0, min(to - places[n].pos, 1 << 40))) + Int(max(0, min(seconds, 1e6)) * video.fps) * 32
            }
        }
        let starts = shown.dropFirst().map { $0 - begin } + [finish - begin]
        guard zip(starts, [0] + starts).allSatisfy({ $0 > $1 && Double($0 - $1) * unit < AirLimit.piece }), Double(finish - begin) * unit < AirLimit.film,
              sizes.allSatisfy({ $0 < AirLimit.bytes }) else { return .failure(.unfit) }
        return .success(AirFFCopy(t, places, sizes, shown, begin, finish, video, tb.den))
    }

    /// Which of the first piece's pictures can be shown: those stored behind its key picture and shown before it need ones the file doesn't
    /// have. (HEVC says which do; H.264's IDR has none.)
    private static func leading(_ pts: [Int64], _ types: [Int], hevc: Bool) -> [Bool] {
        guard let key = pts.first else { return [] }
        return zip(pts, types).map { t, type in t >= key || (hevc ? !(8...9).contains(type) : types[0] == 5) }
    }

    /// A reader for `make`, before the film's times are known.
    private init(_ readers: AirReaders, _ remote: Bool, _ kind: Kind, _ hevc: Bool, _ lengthSize: Int, _ places: [Place], _ start: Int64, _ late: Int64, _ delay: Int64, _ step: Int64, _ num: Int64, _ sets: [Data], _ firm: Bool, _ range: ClosedRange<Int64>) {
        self.readers = readers; self.remote = remote; self.kind = kind; self.hevc = hevc; self.lengthSize = lengthSize; self.places = places; self.start = start
        self.late = late; self.delay = delay; self.step = step; self.num = num; self.sets = sets; self.firm = firm; self.range = range
        timescale = 1; first = 0; end = 0; deepest = 0; cuts = []; begin = 0; finish = .max; sizes = []
        video = AirVideo(codec: .h264, format: nil, coded: .init(), display: .zero, fps: 30, interlaced: false, rotated: false, doviProfile: nil)
    }

    private init(_ t: AirFFCopy, _ places: [Place], _ sizes: [Int], _ shown: [Int64], _ begin: Int64, _ finish: Int64, _ video: AirVideo, _ den: Int32) {
        readers = t.readers; remote = t.remote; kind = t.kind; hevc = t.hevc; lengthSize = t.lengthSize; start = t.start; late = t.late; delay = t.delay; step = t.step
        num = t.num; sets = t.sets; firm = t.firm; range = t.range
        self.places = places; self.sizes = sizes; self.begin = begin; self.finish = finish; self.video = video
        timescale = den; first = begin * num; end = finish * num; deepest = delay * num
        cuts = zip(shown, places).map { AirCut(time: $0 * t.num, place: $1.pos) }
    }

    func bytes(ofPiece n: Int) -> Int { sizes.indices.contains(n) ? sizes[n] : 0 }

    func pictures(_ n: Int, stop: () -> Bool) -> Result<AirPictures, AirFault> {
        guard places.indices.contains(n) else { return .failure(.unreadable) }
        func halt() -> Bool { stop() || readers.isClosed }
        guard let d = readers.take(stop) else { return .failure(halt() ? .cancelled : .unreadable) }
        defer { readers.give(d) }
        let r = AirReaders.watched(d, remote: remote, halt) { read(n, d, stop: halt) }
        switch r {
        case .failure(let f): return .failure(halt() ? .cancelled : f)
        case .success((let list, let begins)):
            let dts = AirTiming.decodeTimes(pts: list.map(\.pts), delay: delay)
            guard let last = dts.last else { return .failure(.unreadable) }
            // where the next piece's decode times begin
            let to = begins.map { $0 - delay } ?? max(finish - delay, last + 1)
            guard to > last else { return .failure(.changed) }
            return .success(AirPictures(list.enumerated().map { i, p in
                AirPicture(pts: p.pts * num, dts: dts[i] * num, dur: ((i + 1 < dts.count ? dts[i + 1] : to) - dts[i]) * num, sync: p.sync,
                           bytes: UnsafeRawBufferPointer(start: p.bytes.bytes, count: p.bytes.length))
            }, keeping: list.map(\.bytes)))
        }
    }

    /// The pictures of piece `n` in decode order, read on past its end until it is known where the next one begins (`to`; nil for the last).
    private func read(_ n: Int, _ d: FFDemux, stop: () -> Bool) -> Result<(list: [Raw], to: Int64?), AirFault> {
        guard let q = av_packet_alloc() else { return .failure(.unreadable) }
        var pkt: UnsafeMutablePointer<AVPacket>? = q
        defer { av_packet_free(&pkt) }
        let clock = Clock(kind: kind, start: start, range: range), next = n + 1 < places.count ? places[n + 1] : nil
        let numbers = kind == .order ? Numbers(d) : nil
        var out: [Raw] = [], bytes = 0, strayed = 0, after: [Int64] = [], ended = false
        var pps: [Int: Data] = [:], changed = false
        let known = sets.filter { AirNAL.isPPS(AirNAL.type($0[$0.startIndex], hevc: hevc), hevc: hevc) }
        // Picture parameter sets may change on the way (Blu-ray discs do that). Where they do, each piece brings all of its own; where they
        // never do, the init segment's are enough.
        if firm { for s in known { if let k = s.withUnsafeBytes({ AirNAL.ppsNumber($0, hevc: hevc) }) { pps[k] = s } } }
        Self.seek(d, kind, places[n], video: d.stream)
        while true {
            if stop() { return .failure(.cancelled) }
            guard d.next(q) else { break }
            defer { av_packet_unref(q) }
            let b = Self.bytes(q)
            guard b.count > 0 else { continue }                                // AVI's dropped pictures: the one before stays up
            let t = clock.id(q.pointee)
            if out.isEmpty {
                guard t == places[n].id else { strayed += 1; if strayed > 3000 { return .failure(.unreadable) }; continue }
                guard AirNAL.isClean(b, lengthSize: lengthSize, hevc: hevc) else { return .failure(.changed) }
            }
            guard let t else { return .failure(.changed) }
            if let next, t == next.id || !after.isEmpty {
                if after.isEmpty, !AirNAL.isClean(b, lengthSize: lengthSize, hevc: hevc) { return .failure(.changed) }
                after.append(t)
                // stored times only: the next piece's first is its key picture's own
                if kind == .order || t > after[0] { ended = true; break }
                if after.count > 300 { return .failure(.changed) }
                continue
            }
            guard let type = AirNAL.picture(b, lengthSize: lengthSize, hevc: hevc) else { continue }       // no picture in it
            // a player starts at any clean picture, not only at a piece's first: each brings the sets it needs
            let sync = out.isEmpty || AirNAL.isClean(b, lengthSize: lengthSize, hevc: hevc), held = pps
            if !firm, sync { pps = [:] }
            var data = AirNAL.lengthPrefixed(b, lengthSize: lengthSize, hevc: hevc) { kind, u in
                guard AirNAL.isPPS(kind, hevc: hevc) else {
                    if !sets.contains(where: { $0.count == u.count && $0.elementsEqual(u) }) { changed = true }
                    return false
                }
                guard let k = AirNAL.ppsNumber(u, hevc: hevc) else { return false }
                let s = Data(u)
                if pps[k] == s { return false }
                if firm { changed = true }                                     // the pieces after this one count on the init segment's
                pps[k] = s
                return true
            }
            if changed { return .failure(.changed) }
            if !firm, sync {
                let missing = held.filter { pps[$0.key] == nil }.sorted { $0.key < $1.key }
                pps.merge(missing.map { ($0.key, $0.value) }) { $1 }
                guard !pps.isEmpty else { return .failure(.changed) }
                data = missing.reduce(into: Data()) { d, s in withUnsafeBytes(of: UInt32(s.value.count).bigEndian) { d.append(contentsOf: $0) }; d.append(s.value) } + data
            }
            bytes += data.count + 16
            guard bytes < AirLimit.bytes, out.count < 200_000 else { return .failure(.tooLarge) }
            out.append(Raw(pts: t, order: numbers?.next(q) ?? 0, idr: hevc ? type == 19 || type == 20 : type == 5, type: type,
                           sync: sync, bytes: data as NSData))
        }
        if FFOpen.stopped(d.ctx) { return .failure(.cancelled) }
        guard !out.isEmpty else { return .failure(.unreadable) }
        // The file stopped before the next cut, which was there when it was opened; or the network did, which mustn't pass for the end
        if next != nil, !ended, after.isEmpty { return .failure(.unreadable) }
        if next == nil, remote, let pb = d.ctx.pointee.pb, pb.pointee.error < 0, pb.pointee.error != ff_eof() { return .failure(.unreadable) }
        if kind == .order {
            guard let p = AirTiming.presentation(dts: out.map(\.pts), order: out.map(\.order), idr: out.map(\.idr)) else { return .failure(.changed) }
            for i in out.indices { out[i].pts = p[i] }
        }
        // the piece's own first time by the same rule its neighbour uses, so both agree
        let begins = AirTiming.begin(out.map(\.pts))
        if n == 0 {
            let keep = Self.leading(out.map(\.pts), out.map(\.type), hevc: hevc)
            out = zip(out, keep).filter(\.1).map(\.0)
        } else if out.map(\.pts).min() != begins { return .failure(.changed) }
        // A picture far from where its time belongs: not a decoder's reordering (16 at most) but two recordings joined. Counted in pictures: in
        // a film with a hole, one stored before it can be shown long after. Nothing may lie past the piece's end either.
        var to: Int64?
        let rank = out.indices.sorted { (out[$0].pts, $0) < (out[$1].pts, $1) }
        guard zip(rank, rank.indices).allSatisfy({ abs($0 - $1) <= 17 }), let top = rank.last.map({ out[$0].pts }) else { return .failure(.changed) }
        if next != nil {
            guard let e = AirTiming.begin(after), top < e else { return .failure(.changed) }
            to = e + late
        }
        for i in out.indices { out[i].pts += late }
        return .success((out, to))
    }
}


// MARK: - the sound

/// Every sound track's packets, read together: a stretch of the film (a piece) at a time, the last six kept, so four tracks asked for one
/// after the other don't read the film four times.
private final class AirHearing {
    struct Packet { var t: Double; var at: Range<Int> }
    /// A stretch's packets by track, and a little before and after it: where two stretches meet, which side a packet is on can depend on a
    /// tick of rounding.
    final class Stretch { var tracks: [[Packet]]; var data = Data(); init(_ n: Int) { tracks = .init(repeating: [], count: n) } }
    static let margin = 0.05, limit = 64 << 20

    private(set) var tracks: [AirSoundTrack]                                   // fixed once made
    let edges: [Double]                                                        // item time of each stretch, then the end
    /// Times within this are one time. MPEG's are told only once for several packets, and counted on with rounding from wherever reading began.
    let same: Double
    private let url: URL, remote: Bool, table: AirFFCopy?, video: Int32, streams: [Int32], first: Double, start: Int64, mpeg: Bool
    private let lock = NSLock(), closed = Locked(false), live = Locked<FFDemux?>(nil)
    private var demux: FFDemux?, recent: [(n: Int, s: Stretch)] = []           // under `lock`
    private var strips: [Bool], spans: [Double]                                // the track's packets lose their headers; seconds in a packet

    init?(_ url: URL, _ d: FFDemux, first: Double, duration: Double, table: AirFFCopy?) {
        // the same streams FFWD's own Audio menu lists
        let streams = (0..<Int(d.ctx.pointee.nb_streams)).filter { i in
            let p = d.ctx.pointee.streams[i]!.pointee.codecpar.pointee
            return p.codec_type == AVMEDIA_TYPE_AUDIO && avcodec_find_decoder(p.codec_id) != nil && d.ctx.pointee.streams[i]!.pointee.disposition & AV_DISPOSITION_ATTACHED_PIC == 0
        }.map(Int32.init)
        guard !streams.isEmpty else { return nil }
        let name = String(cString: d.ctx.pointee.iformat.pointee.name), matroska = name.hasPrefix("matroska")
        self.url = url; remote = FFOpen.isRemote(url); self.table = table; self.streams = streams; self.first = first; video = d.stream
        mpeg = name.hasPrefix("mpegts"); same = name.hasPrefix("mpeg") ? 0.0003 : 0
        start = d.avStream.pointee.start_time != ff_nopts() ? d.avStream.pointee.start_time : 0
        if let table { let s = Double(table.timescale); edges = table.cuts.enumerated().map { $0 == 0 ? 0 : Double($1.time - table.first) / s } + [duration] }
        else { let n = max(1, Int(min(duration, AirLimit.film) / 6)); edges = (0..<n).map { Double($0) * 6 } + [max(duration, Double(n - 1) * 6 + 0.001)] }
        var list = streams.map { i -> AirSoundTrack in
            let st = d.ctx.pointee.streams[Int(i)]!, p = st.pointee.codecpar.pointee
            func tag(_ k: String) -> String { av_dict_get(st.pointee.metadata, k, nil, 0).flatMap { $0.pointee.value.map { String(cString: $0) } } ?? "" }
            let hz = Int(p.sample_rate)
            // Matroska holds AAC, AC-3 and MP3 at the times of their packets, a decoder's run-up not counted, unless it states one (which FFmpeg
            // takes off itself): the same as for a file on disk (AirSound). Everywhere else the packets' times are those of their sound.
            let late = !matroska || p.initial_padding > 0 ? 0 : p.codec_id == AV_CODEC_ID_AAC ? 1024 : p.codec_id == AV_CODEC_ID_AC3 || p.codec_id == AV_CODEC_ID_EAC3 ? 256 : p.codec_id == AV_CODEC_ID_MP3 ? 529 : 0
            return AirSoundTrack(codec: p.codec_id, extra: p.extradata.flatMap { p.extradata_size > 0 && p.extradata_size <= 16 << 20 ? Data(bytes: $0, count: Int(p.extradata_size)) : nil },
                                 hz: hz, channels: Int(p.ch_layout.nb_channels), blockAlign: Int(p.block_align), bitRate: Int(clamping: p.bit_rate), bits: Int(p.bits_per_coded_sample),
                                 name: tag("title"), language: tag("language"), isDefault: st.pointee.disposition & AV_DISPOSITION_DEFAULT != 0, delay: Double(late) / Double(max(hz, 1000)))
        }
        tracks = list; strips = list.map { _ in false }; spans = list.map(Self.span)
        // AAC with a header on each packet: what it says becomes the track's description, and the headers go. And a track that begins late can
        // keep FFmpeg's own look at the file from finding out any track's rate: then its first packets are decoded for it.
        func bare(_ i: Int) -> Bool { list[i].codec == AV_CODEC_ID_AAC && list[i].extra == nil }
        func unknown(_ i: Int) -> Bool { list[i].hz < 1000 || list[i].channels < 1 }
        guard list.indices.contains(where: { bare($0) || unknown($0) }) else { return }
        for n in 0..<min(10, edges.count - 1) {
            guard let s = stretch(n) else { break }
            for i in list.indices where bare(i) || unknown(i) {
                guard let p = s.tracks[i].first else { continue }
                if unknown(i), let k = Self.kind(d.ctx.pointee.streams[Int(streams[i])]!, s.tracks[i].prefix(8).map { s.data[$0.at] }) { (list[i].hz, list[i].channels) = k }
                if bare(i), let c = Self.adts(s.data[p.at])?.config { list[i].extra = c; strips[i] = true }
            }
            if !list.indices.contains(where: { bare($0) || unknown($0) }) { break }
        }
        recent = []                                                            // they were kept with their headers, and maybe without times
        tracks = list
        spans = list.map(Self.span)
    }

    /// Seconds in a packet, for those FFmpeg gives no length; 0: unknown.
    private static func span(_ t: AirSoundTrack) -> Double {
        let n = t.codec == AV_CODEC_ID_AAC ? 1024 : t.codec == AV_CODEC_ID_AC3 || t.codec == AV_CODEC_ID_EAC3 ? 1536 : t.codec == AV_CODEC_ID_MP2 ? 1152 : t.codec == AV_CODEC_ID_MP3 ? (t.hz < 32000 ? 576 : 1152) : 0
        return t.hz >= 1000 ? Double(n) / Double(t.hz) : 0
    }

    /// Rate and channels, by decoding.
    private static func kind(_ st: UnsafeMutablePointer<AVStream>, _ list: [Data]) -> (Int, Int)? {
        guard let par = st.pointee.codecpar, let codec = avcodec_find_decoder(par.pointee.codec_id), let dec = FFDecoder(codec, timeBase: st.pointee.time_base, { avcodec_parameters_to_context($0, par) }) else { return nil }
        for d in list {
            guard av_new_packet(dec.pkt, Int32(clamping: d.count)) >= 0 else { return nil }
            d.copyBytes(to: dec.pkt.pointee.data, count: d.count)
            avcodec_send_packet(dec.ctx, dec.pkt); av_packet_unref(dec.pkt)
            if avcodec_receive_frame(dec.ctx, dec.frame) >= 0 {
                defer { av_frame_unref(dec.frame) }
                let hz = Int(dec.frame.pointee.sample_rate), ch = Int(dec.frame.pointee.ch_layout.nb_channels)
                if hz >= 1000, ch > 0 { return (hz, ch) }
            }
        }
        return nil
    }

    /// An ADTS header: the AudioSpecificConfig it amounts to, and its own length. nil: none, or a form that can't go without it.
    static func adts(_ d: Data) -> (config: Data, length: Int)? {
        let b = [UInt8](d.prefix(9))
        guard b.count > 7, b[0] == 0xFF, b[1] & 0xF6 == 0xF0, b[6] & 3 == 0 else { return nil }      // (one block of sound in it)
        let kind = Int(b[2] >> 6) + 1, rate = Int(b[2] >> 2 & 15), ch = Int(b[2] & 1) << 2 | Int(b[3] >> 6), n = b[1] & 1 == 1 ? 7 : 9
        guard rate < 13, ch > 0, d.count > n else { return nil }
        return (Data([UInt8(kind << 3 | rate >> 1), UInt8((rate & 1) << 7 | ch << 3)]), n)
    }

    func close() {
        closed.value = true
        live.mutate { if let d = $0 { FFOpen.abort(d.ctx) }; $0 = nil }
    }

    /// Stretch `n`'s packets; nil: closed, stopped, or the file can't be read. Only whole ones are kept.
    func stretch(_ n: Int, stop: () -> Bool = { false }) -> Stretch? {
        guard n >= 0, n < edges.count - 1 else { return nil }
        func halt() -> Bool { stop() || closed.value }
        while !lock.lock(before: Date(timeIntervalSinceNow: 0.03)) { if halt() { return nil } }
        defer { lock.unlock() }
        return withoutActuallyEscaping(halt) { halt -> Stretch? in
            guard !halt() else { return nil }
            if let i = recent.firstIndex(where: { $0.n == n }) { let r = recent.remove(at: i); recent.append(r); return r.s }
            if demux == nil {
                // (opened for its picture: a file whose only sound begins late has, to FFmpeg, no sound stream worth opening yet)
                guard let d = FFDemux(url: url, type: AVMEDIA_TYPE_VIDEO) else { return nil }
                guard Int(d.ctx.pointee.nb_streams) > Int(max(streams.max()!, video)) else { return nil }
                for i in 0..<Int(d.ctx.pointee.nb_streams) { d.ctx.pointee.streams[i]!.pointee.discard = i == Int(video) || streams.contains(Int32(i)) ? AVDISCARD_DEFAULT : AVDISCARD_ALL }
                demux = d; live.value = d
                if closed.value { FFOpen.abort(d.ctx); return nil }
            }
            guard let d = demux, let s = AirReaders.watched(d, remote: remote, halt, { read(n, d, halt) }) else { return nil }
            recent.append((n, s))
            if recent.count > 6 { recent.removeFirst() }
            return s
        }
    }

    private func read(_ n: Int, _ d: FFDemux, _ halt: () -> Bool) -> Stretch? {
        guard let q = av_packet_alloc() else { return nil }
        var pkt: UnsafeMutablePointer<AVPacket>? = q
        defer { av_packet_free(&pkt) }
        let from = edges[n] - Self.margin, to = edges[n + 1] + Self.margin, last = n + 2 == edges.count
        // Sound lies a little behind the picture it belongs to. Where a track's first packet met is already past the stretch's start, there
        // may have been earlier ones: once more, from farther back.
        for back in 0..<3 {
            let begin = table != nil ? n - back <= 0 : edges[n] - [1.0, 4, 15][back] <= 0
            if let table { table.seek(d, piece: max(0, n - back), video: video) } else { aim(edges[n] - [1.0, 4, 15][back], d, halt) }
            let out = Stretch(streams.count)
            var before = [Bool](repeating: false, count: streams.count), past = before, ends = [Double?](repeating: nil, count: streams.count)
            while true {
                if halt() { return nil }
                guard av_read(d, q, halt) else {
                    // the network gone mustn't pass for the end: silence would be sent, and kept
                    if remote, let pb = d.ctx.pointee.pb, pb.pointee.error < 0, pb.pointee.error != ff_eof() { return nil }
                    break
                }
                defer { av_packet_unref(q) }
                let i = q.pointee.stream_index, st = d.ctx.pointee.streams[Int(i)]!.pointee
                if i == video {
                    if let t = time(q.pointee.dts != ff_nopts() ? q.pointee.dts : q.pointee.pts, st.time_base), !last, t > to + 3 { break }
                    continue
                }
                guard let k = streams.firstIndex(of: i), q.pointee.size > 0, let bytes = q.pointee.data else { continue }
                // (a packet without a time of its own follows the one before it)
                guard let t = time(q.pointee.pts != ff_nopts() ? q.pointee.pts : q.pointee.dts, st.time_base) ?? ends[k] else { continue }
                ends[k] = t + (q.pointee.duration > 0 ? Double(q.pointee.duration) * av_q2d(st.time_base) : spans[k])
                if t < from { before[k] = true; continue }
                if t >= to, !last { past[k] = true; if past.allSatisfy({ $0 }) { break }; continue }
                guard out.data.count + Int(q.pointee.size) <= Self.limit else { break }
                var b = Data(bytes: bytes, count: Int(q.pointee.size))
                if strips[k] {
                    // a stream that changes its kind of sound on the way can't be described by one header: that part is left out, silent
                    guard let h = Self.adts(b), h.config == tracks[k].extra else { continue }
                    b = Data(b.dropFirst(h.length))
                }
                let at = out.data.count
                out.data.append(b)
                out.tracks[k].append(Packet(t: t, at: at..<at + b.count))
            }
            if halt() || FFOpen.stopped(d.ctx) { return nil }
            if begin || back == 2 || before.allSatisfy({ $0 }) { return out }
        }
        return nil
    }

    private func av_read(_ d: FFDemux, _ q: UnsafeMutablePointer<AVPacket>, _ halt: () -> Bool) -> Bool {
        for _ in 0..<1000 {
            let r = av_read_frame(d.ctx, q)
            if r >= 0 { return true }
            if r == ff_eof() || d.ctx.pointee.pb?.pointee.eof_reached != 0 || halt() { return false }
        }
        return false
    }

    /// Item time.
    private func time(_ t: Int64, _ tb: AVRational) -> Double? {
        guard t != ff_nopts() else { return nil }
        let s = Double(mpeg ? AirTiming.unwrap(t, start: start) : t) * av_q2d(tb) - first
        return s.isFinite && abs(s) < AirLimit.film * 2 ? s : nil
    }

    /// A container without cuts: to a place at or before `item`. Some guess from bytes and land late.
    private func aim(_ item: Double, _ d: FFDemux, _ halt: () -> Bool) {
        guard let q = av_packet_alloc() else { return }
        var pkt: UnsafeMutablePointer<AVPacket>? = q
        defer { av_packet_free(&pkt) }
        let unit = av_q2d(d.ctx.pointee.streams[Int(video)]!.pointee.time_base)
        for back in [0.0, 2, 8, 30] {
            let t = item - back
            guard t > 0, unit > 0 else { break }
            let go = { FFOpen.seeking(d.ctx) { av_seek_frame(d.ctx, self.video, Int64(max(-1e15, min(1e15, (t + self.first) / unit))), AVSEEK_FLAG_BACKWARD) } >= 0 }
            guard go() else { continue }
            var landed: Double?
            for _ in 0..<200 where landed == nil && av_read(d, q, halt) {
                let st = d.ctx.pointee.streams[Int(q.pointee.stream_index)]!.pointee
                landed = time(q.pointee.pts != ff_nopts() ? q.pointee.pts : q.pointee.dts, st.time_base)
                av_packet_unref(q)
            }
            if let l = landed, l <= item + 0.5, go() { return }
        }
        // the very start
        if FFOpen.seeking(d.ctx, { av_seek_frame(d.ctx, -1, d.ctx.pointee.start_time != ff_nopts() ? d.ctx.pointee.start_time : 0, AVSEEK_FLAG_BACKWARD) }) < 0 {
            _ = FFOpen.seeking(d.ctx) { av_seek_frame(d.ctx, -1, 0, AVSEEK_FLAG_BYTE) }
        }
    }
}

/// One track read on from any place. The same packets with the same bytes wherever reading began.
private final class AirFFPackets: AirPackets {
    var until = Double.infinity
    var stop: (() -> Bool)?
    private(set) var broken = false
    private let h: AirHearing, track: Int
    private var n = 0, i = 0, s: AirHearing.Stretch?, last = -Double.infinity, over = false

    init(_ h: AirHearing, _ track: Int) { self.h = h; self.track = track }     // (nothing is read before it is asked for)

    private func enter(_ k: Int) { n = k; i = 0; s = h.stretch(k, stop: stop ?? { false }); broken = s == nil }

    /// To the last packet starting at or before `item`, looked for in the stretch it lies in and the one before; else the next one after.
    func seek(_ item: Double) {
        over = false; last = -.infinity
        let item = item.isFinite ? item : 0
        var lo = 0, hi = h.edges.count - 2
        while lo < hi { let m = (lo + hi + 1) / 2; if h.edges[m] <= item { lo = m } else { hi = m - 1 } }
        for k in [lo, lo - 1] where k >= 0 {
            enter(k)
            guard let p = s?.tracks[track] else { return }
            // (of several at one time, the first)
            if let at = p.lastIndex(where: { $0.t <= item + h.same }) { i = p.firstIndex { $0.t >= p[at].t - h.same } ?? at; return }
        }
        if n != lo { enter(lo) }
    }

    func next(_ body: (_ item: Double, _ bytes: UnsafeRawBufferPointer) -> Void) -> Bool {
        if s == nil, !broken { enter(0) }
        while !over, let s {
            let p = s.tracks[track], final = n + 2 >= h.edges.count
            // this stretch's own packets, then the next stretch's from where these stopped
            if i < p.count, final || p[i].t < h.edges[n + 1] {
                guard p[i].t < until else { return false }
                let at = p[i].at
                last = p[i].t; i += 1
                s.data.withUnsafeBytes { body(last, UnsafeRawBufferPointer(rebasing: $0[at])) }
                return true
            }
            if final { over = true; break }
            if h.edges[n + 1] - AirHearing.margin >= until { return false }
            enter(n + 1)
            if let p = self.s?.tracks[track] { i = p.firstIndex { $0.t > last + h.same } ?? p.count }
        }
        return false
    }
}

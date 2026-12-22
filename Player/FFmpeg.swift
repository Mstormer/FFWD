import AVFoundation
import Accelerate
import CFFmpeg
import VideoToolbox

// Formats macOS can't open or decode (AVI, VOB, MPEG-TS, Ogg/Opus, FLV, RealMedia, WMV/VC-1, WMA, DTS,
// TrueHD, Vorbis, VP9 the hardware decoder refuses, damaged MP4s AVFoundation turns down…), through the
// bundled LGPL FFmpeg libraries (Tools/build-ffmpeg.sh). Everything here decodes in software, so it only
// runs for files nothing else can play.

/// A value shared between the feed queue and the main thread.
final class Locked<T> {
    private let lock = NSLock()
    private var v: T
    init(_ v: T) { self.v = v }
    var value: T { get { lock.withLock { v } } set { lock.withLock { v = newValue } } }
}

/// An Int several threads read and one writes: lets a running decode notice a newer seek and stop.
final class Latest {
    private let lock = NSLock()
    private var v = 0
    var value: Int { lock.withLock { v } }
    @discardableResult func bump() -> Int { lock.withLock { v &+= 1; return v } }
}

// MARK: - Shared

/// A timestamp in seconds, or nil where the file left it unset.
func ffSeconds(_ ts: Int64, _ tb: AVRational) -> Double? { ts != ff_nopts() ? Double(ts) * av_q2d(tb) : nil }

/// An opened decoder with its packet and frame, freed together (a failed init runs no deinit, so nothing is
/// allocated before it is known to open), and the receive/send loop both decoders share. One queue only.
final class FFDecoder {
    let ctx: UnsafeMutablePointer<AVCodecContext>
    let pkt: UnsafeMutablePointer<AVPacket>
    let frame: UnsafeMutablePointer<AVFrame>
    private var drained = false                     // the flush packet is in: what is left comes out, then the end
    private var errors = 0                          // decode errors in a row
    /// The decoder has put out its last frame (or gave nothing but errors for a long stretch).
    private(set) var atEnd = false

    init?(_ codec: UnsafePointer<AVCodec>, timeBase: AVRational, _ configure: (UnsafeMutablePointer<AVCodecContext>) -> Void) {
        var c = avcodec_alloc_context3(codec), p = av_packet_alloc(), f = av_frame_alloc()
        if let c { configure(c); c.pointee.pkt_timebase = timeBase }
        guard let c0 = c, let p0 = p, let f0 = f, avcodec_open2(c0, codec, nil) >= 0 else {
            avcodec_free_context(&c); av_packet_free(&p); av_frame_free(&f); return nil
        }
        ctx = c0; pkt = p0; frame = f0
    }

    deinit {
        var c: UnsafeMutablePointer<AVCodecContext>? = ctx, p: UnsafeMutablePointer<AVPacket>? = pkt, f: UnsafeMutablePointer<AVFrame>? = frame
        avcodec_free_context(&c); av_packet_free(&p); av_frame_free(&f)
    }

    func flush() { avcodec_flush_buffers(ctx); drained = false; errors = 0; atEnd = false }

    /// Decodes until a frame is in `frame` (true; the caller unrefs it) or there are no more (false): the end,
    /// a long run of errors, or `abort`.
    func receive(_ read: (UnsafeMutablePointer<AVPacket>) -> Bool, abort: () -> Bool = { false }) -> Bool {
        while !abort() {
            let r = avcodec_receive_frame(ctx, frame)
            if r >= 0 { errors = 0; return true }
            if r == ff_eof() { atEnd = true; return false }
            if r != ff_eagain() {
                // a damaged packet: threaded decoding reports it here, frames later. Carry on like any player;
                // only a long run of nothing else (a file of garbage) is taken as the end
                errors += 1
                if errors > 250 { atEnd = true; return false }
                continue
            }
            if drained { atEnd = true; return false }
            if read(pkt) {
                avcodec_send_packet(ctx, pkt)        // a damaged packet is skipped, like any player would
                av_packet_unref(pkt)
            } else {
                avcodec_send_packet(ctx, nil)
                drained = true
            }
        }
        return false
    }
}

extension Playback {
    /// The half-second watch a backend on a render synchronizer runs while playing (main thread): stop and
    /// report once `currentSeconds` reaches `end`, then `steer` (keep the picture clock on the sound).
    /// Invalidates `old`; the caller keeps the returned timer and invalidates it on pause.
    func endWatch(replacing old: Timer?, end: @escaping (Self) -> Double, steer: @escaping (Self) -> Void) -> Timer {
        old?.invalidate()
        let t = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, self.isPlaying else { return }
            if self.currentSeconds >= end(self) - 0.02 {
                self.pause()
                self.onEnd?()
            }
            steer(self)
        }
        t.tolerance = 0.1
        return t
    }
}

// MARK: - Audio

/// Compressed audio packets for FFAudio, from the Matroska table or from libavformat.
protocol PacketFeed: AnyObject {
    var timeBase: AVRational { get }
    func reset(at seconds: Double)
    /// Fills `pkt` with the next packet; false at the end.
    func next(_ pkt: UnsafeMutablePointer<AVPacket>) -> Bool
}

/// Decoded to interleaved Float32 for AudioOut. Used on one queue only.
final class FFAudio: AudioSource {
    let format: CMAudioFormatDescription
    private let dec: FFDecoder
    let feed: PacketFeed
    private let channels: Int
    private let rate: Int32
    private var layout: AVChannelLayout             // the output's speakers (the first frame's), for frames that differ
    private var nextTime = 0.0
    private var skipBefore = -Double.infinity      // after a reset: audio before the target is dropped, not played early
    /// Decoder delay the packets' times don't include (Opus pre-skip and AAC priming from Matroska): taken off
    /// every time, so the first samples fall before 0 and are trimmed like a seek's.
    var delay = 0.0
    /// Where the decoded sound stopped, once the decoder has put out its last frame (truncated files end
    /// before their stated length).
    let soundEnd = Locked(Double.infinity)

    convenience init?(codec id: AVCodecID, extradata: Data?, sampleRate: Int, channels ch: Int,
                      blockAlign: Int = 0, bitRate: Int = 0, bitsPerSample: Int = 0, feed: PacketFeed) {
        guard let codec = avcodec_find_decoder(id) else { return nil }
        self.init(codec: codec, feed: feed) { c in
            c.pointee.sample_rate = Int32(clamping: sampleRate)
            c.pointee.block_align = Int32(clamping: blockAlign)       // ADPCM and WMA need these from the file's WAVEFORMATEX
            c.pointee.bit_rate = Int64(bitRate)
            c.pointee.bits_per_coded_sample = Int32(clamping: bitsPerSample)
            av_channel_layout_default(&c.pointee.ch_layout, Int32(clamping: ch))
            if let e = extradata, !e.isEmpty, e.count <= 16 << 20, let p = av_mallocz(e.count + Int(AV_INPUT_BUFFER_PADDING_SIZE)) {     // cap: CodecPrivate comes from the file, and Int32() below traps past 2 GB
                e.copyBytes(to: p.assumingMemoryBound(to: UInt8.self), count: e.count)
                c.pointee.extradata = p.assumingMemoryBound(to: UInt8.self)
                c.pointee.extradata_size = Int32(e.count)
            }
        }
    }

    convenience init?(parameters par: UnsafePointer<AVCodecParameters>, feed: PacketFeed) {
        guard let codec = avcodec_find_decoder(par.pointee.codec_id) else { return nil }
        self.init(codec: codec, feed: feed) { avcodec_parameters_to_context($0, par) }
    }

    private init?(codec: UnsafePointer<AVCodec>, feed: PacketFeed, _ configure: (UnsafeMutablePointer<AVCodecContext>) -> Void) {
        guard let d = FFDecoder(codec, timeBase: feed.timeBase, { configure($0); $0.pointee.request_sample_fmt = AV_SAMPLE_FMT_FLTP })
        else { return nil }
        // the real channel layout and rate are only known once a frame is out
        feed.reset(at: 0)
        var l = AVChannelLayout(), r: Int32 = 0, tries = 0
        while r == 0 && tries < 64 && feed.next(d.pkt) {
            tries += 1
            if avcodec_send_packet(d.ctx, d.pkt) >= 0, avcodec_receive_frame(d.ctx, d.frame) >= 0,
               d.frame.pointee.sample_rate > 0, d.frame.pointee.ch_layout.nb_channels > 0,
               av_channel_layout_copy(&l, &d.frame.pointee.ch_layout) >= 0 {
                r = d.frame.pointee.sample_rate
            }
            av_packet_unref(d.pkt)
            av_frame_unref(d.frame)
        }
        guard r > 0, let f = Self.format(l, r) else { av_channel_layout_uninit(&l); return nil }
        d.flush()
        dec = d
        self.feed = feed
        channels = Int(l.nb_channels)
        rate = r
        layout = l
        format = f
    }

    deinit { av_channel_layout_uninit(&layout) }

    private static func format(_ l: AVChannelLayout, _ rate: Int32) -> CMAudioFormatDescription? {
        let ch = Int(l.nb_channels), mask = l.order == AV_CHANNEL_ORDER_NATIVE ? l.u.mask : 0
        var asbd = AudioStreamBasicDescription(mSampleRate: Double(rate), mFormatID: kAudioFormatLinearPCM,
                                               mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                               mBytesPerPacket: UInt32(4 * ch), mFramesPerPacket: 1,
                                               mBytesPerFrame: UInt32(4 * ch), mChannelsPerFrame: UInt32(ch),
                                               mBitsPerChannel: 32, mReserved: 0)
        // FFmpeg's channel mask uses the same bits, in the same sample order, as Core Audio's channel bitmap
        var layout = AudioChannelLayout()
        if ch == 1 { layout.mChannelLayoutTag = kAudioChannelLayoutTag_Mono }
        else if ch == 2 { layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo }
        else if mask != 0, mask <= UInt64(UInt32.max), mask.nonzeroBitCount == ch {
            layout.mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelBitmap
            layout.mChannelBitmap = AudioChannelBitmap(rawValue: UInt32(mask))
        } else { layout.mChannelLayoutTag = kAudioChannelLayoutTag_DiscreteInOrder | UInt32(ch) }
        var f: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: MemoryLayout<AudioChannelLayout>.size, layout: &layout,
                                             magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &f) == noErr
        else { return nil }
        return f
    }

    func reset(at seconds: Double) {
        dec.flush()
        feed.reset(at: seconds)
        nextTime = seconds
        skipBefore = seconds
        soundEnd.value = .infinity
    }

    func next() -> CMSampleBuffer? {
        while dec.receive({ feed.next($0) }) {
            defer { av_frame_unref(dec.frame) }
            if let sb = buffer() { return sb }
        }
        if dec.atEnd { soundEnd.value = nextTime }
        return nil
    }

    private func buffer() -> CMSampleBuffer? {
        let fr = dec.frame
        let n0 = Int(fr.pointee.nb_samples), fch = Int(fr.pointee.ch_layout.nb_channels), frameRate = Int(fr.pointee.sample_rate)
        guard n0 > 0, fch > 0, frameRate > 0 else { return nil }
        // a stream can change speakers or rate partway (broadcast recordings switch between 5.1 and stereo):
        // other speakers are mapped onto the output's; another rate has no resampler here, so it plays as
        // silence of the same length, which keeps the clock and the rest of the sound going
        let sameRate = frameRate == Int(rate)
        let total = sameRate ? n0 : Int((Double(n0) * Double(rate) / Double(frameRate)).rounded())
        guard total > 0 else { return nil }
        var t = ffSeconds(fr.pointee.best_effort_timestamp, feed.timeBase).map { $0 - delay } ?? nextTime
        nextTime = t + Double(total) / Double(rate)
        // the demuxer can only land on a packet boundary (or, without an audio index, well before): trim to the target
        var from = 0
        if t < skipBefore {
            guard nextTime > skipBefore else { return nil }
            from = min(total - 1, Int(((skipBefore - t) * Double(rate)).rounded(.down)))
            t += Double(from) / Double(rate)
        }
        skipBefore = -Double.infinity
        let n = total - from
        let bytes = n * channels * 4
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: bytes,
                                                 flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block else { return nil }
        var raw: UnsafeMutablePointer<CChar>?
        CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: nil, dataPointerOut: &raw)
        guard let raw else { return nil }
        let out = UnsafeMutableRawPointer(raw).assumingMemoryBound(to: Float.self)
        if !sameRate { memset(out, 0, bytes) }
        else if fch == channels && av_channel_layout_compare(&layout, &fr.pointee.ch_layout) == 0 {
            Self.interleave(fr, n0, channels, from: from, into: out)
        } else {
            let tmp = UnsafeMutablePointer<Float>.allocate(capacity: n * fch)
            defer { tmp.deallocate() }
            Self.interleave(fr, n0, fch, from: from, into: tmp)
            remix(tmp, n, fch, into: out)
        }
        var sb: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: n,
                                                             presentationTimeStamp: CMTime(seconds: t, preferredTimescale: rate),
                                                             packetDescriptions: nil, sampleBufferOut: &sb)
        return sb
    }

    /// A frame whose speakers differ from the output's: each output speaker from the same one in the frame
    /// (by position where either side has no names), the centre folded into front left and right when the
    /// output has none (that is where the dialogue is), everything averaged into a mono output.
    private func remix(_ src: UnsafePointer<Float>, _ n: Int, _ fch: Int, into out: UnsafeMutablePointer<Float>) {
        var fl = dec.frame.pointee.ch_layout
        let named = fl.order != AV_CHANNEL_ORDER_UNSPEC && layout.order != AV_CHANNEL_ORDER_UNSPEC
        let speakers = (0..<channels).map { av_channel_layout_channel_from_index(&layout, UInt32($0)) }
        let map = (0..<channels).map { c in named ? Int(av_channel_layout_index_from_channel(&fl, speakers[c])) : (c < fch ? c : -1) }
        let centre = named && !speakers.contains(AV_CHAN_FRONT_CENTER) ? Int(av_channel_layout_index_from_channel(&fl, AV_CHAN_FRONT_CENTER)) : -1
        let front = speakers.map { $0 == AV_CHAN_FRONT_LEFT || $0 == AV_CHAN_FRONT_RIGHT }
        for i in 0..<n {
            let s = src + i * fch, d = out + i * channels
            if channels == 1 {
                var sum: Float = 0
                for k in 0..<fch { sum += s[k] }
                d[0] = sum / Float(fch)
                continue
            }
            for c in 0..<channels {
                var v: Float = map[c] >= 0 ? s[map[c]] : 0
                if centre >= 0 && front[c] { v += 0.7071 * s[centre] }
                d[c] = v
            }
        }
    }

    /// Any of the sample formats these decoders put out, as interleaved Float32.
    private static func interleave(_ f: UnsafeMutablePointer<AVFrame>, _ total: Int, _ ch: Int, from: Int, into out: UnsafeMutablePointer<Float>) {
        let n = total - from
        let fmt = AVSampleFormat(rawValue: f.pointee.format)
        let planar = av_sample_fmt_is_planar(fmt) != 0
        let bytesPer = Int(av_get_bytes_per_sample(fmt))
        for c in 0..<(planar ? ch : 1) {
            let src = UnsafeMutableRawPointer((f.pointee.extended_data[planar ? c : 0])!) + from * bytesPer * (planar ? 1 : ch)
            let count = planar ? n : n * ch
            let stride = planar ? ch : 1
            let dst = out + (planar ? c : 0)
            func put<T>(_: T.Type, _ conv: (T) -> Float) {
                let s = src.assumingMemoryBound(to: T.self)
                for i in 0..<count { dst[i * stride] = conv(s[i]) }
            }
            switch fmt {
            case AV_SAMPLE_FMT_FLTP, AV_SAMPLE_FMT_FLT: put(Float.self) { $0 }
            case AV_SAMPLE_FMT_S16P, AV_SAMPLE_FMT_S16: put(Int16.self) { Float($0) / 32768 }
            case AV_SAMPLE_FMT_S32P, AV_SAMPLE_FMT_S32: put(Int32.self) { Float($0) / 2_147_483_648 }
            case AV_SAMPLE_FMT_U8P, AV_SAMPLE_FMT_U8: put(UInt8.self) { (Float($0) - 128) / 128 }
            case AV_SAMPLE_FMT_S64P, AV_SAMPLE_FMT_S64: put(Int64.self) { Float(Double($0) / 9_223_372_036_854_775_808) }
            case AV_SAMPLE_FMT_DBLP, AV_SAMPLE_FMT_DBL: put(Double.self) { Float($0) }
            default: for i in 0..<count { dst[i * stride] = 0 }
            }
        }
    }
}

/// Matroska audio packets (already split from their laces) for FFAudio.
final class MKVPacketFeed: PacketFeed, MKVPacketHolder {
    private let mkv: MKVFile
    private let cursor: MKVPacketCursor              // a big file swaps its tables while playing (MKVLazy)
    let timeBase: AVRational

    init(_ mkv: MKVFile, track: MKVFile.Track) {
        self.mkv = mkv
        cursor = MKVPacketCursor(mkv, track: track.number)
        // exactly timecodeScale / 1e9 s (a scale that doesn't divide 1e9 would drift; one above it, divide by zero)
        var n: Int32 = 0, d: Int32 = 0
        av_reduce(&n, &d, max(1, mkv.timecodeScale), 1_000_000_000, Int64(Int32.max))
        timeBase = AVRational(num: max(1, n), den: max(1, d))
    }

    func reset(at seconds: Double) {
        // the packet playing at `seconds`; FFAudio trims it to the exact sample
        let u = seconds / av_q2d(timeBase), t = u.isFinite ? Int64(max(-9e18, min(9e18, u))) : 0   // Int64() of NaN traps
        cursor.reset { pk in pk.first(ptsAbove: t) - 1 }
    }

    func replace(from tables: [Int: MKVFile.Packets]) { cursor.replace(from: tables) }
    func expectMore(_ on: Bool) { cursor.expectMore(on) }

    func next(_ pkt: UnsafeMutablePointer<AVPacket>) -> Bool {
        guard let p = cursor.next() else { return false }
        guard av_new_packet(pkt, p.size) >= 0 else { return false }
        memcpy(pkt.pointee.data, mkv.base + Int(p.offset), Int(p.size))
        pkt.pointee.pts = p.pts
        pkt.pointee.dts = p.pts
        return true
    }
}

extension MKVCodecs {
    /// Matroska audio only FFmpeg decodes here.
    static func ffAudioCodec(_ t: MKVFile.Track) -> AVCodecID? {
        switch t.codecID {
        case let id where id.hasPrefix("A_DTS"): return AV_CODEC_ID_DTS
        case "A_TRUEHD": return AV_CODEC_ID_TRUEHD
        case "A_MLP": return AV_CODEC_ID_MLP
        case "A_VORBIS": return AV_CODEC_ID_VORBIS
        case "A_ALAC": return AV_CODEC_ID_ALAC
        case "A_OPUS": return AV_CODEC_ID_OPUS            // surround Opus (the system's decoder is silent on it)
        case let id where id.hasPrefix("A_AAC"): return AV_CODEC_ID_AAC   // HE-AAC v2 (see aacNeedsFFmpeg)
        case "A_MS/ACM": return acm(t)?.id
        default: return nil
        }
    }

    /// A_MS/ACM: CodecPrivate is a WAVEFORMATEX (WMA, MS ADPCM, PCM… in a Windows-style track).
    static func acm(_ t: MKVFile.Track) -> (id: AVCodecID, extra: Data?, blockAlign: Int, bitRate: Int, bits: Int)? {
        guard let c = t.codecPrivate, c.count >= 16 else { return nil }
        let b = [UInt8](c.prefix(18))
        func u16(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
        let tag = u16(0), block = u16(12), bits = u16(14)
        let rate = (Int(b[8]) | Int(b[9]) << 8 | Int(b[10]) << 16 | Int(b[11]) << 24) * 8
        var extra: Data? = nil
        if b.count >= 18 {
            let n = min(u16(16), c.count - 18)
            if n > 0 { extra = c.subdata(in: c.startIndex + 18 ..< c.startIndex + 18 + n) }
        }
        let id: AVCodecID
        switch tag {
        case 1: id = [8: AV_CODEC_ID_PCM_U8, 16: AV_CODEC_ID_PCM_S16LE, 24: AV_CODEC_ID_PCM_S24LE, 32: AV_CODEC_ID_PCM_S32LE][bits] ?? AV_CODEC_ID_NONE
        case 3: id = bits == 64 ? AV_CODEC_ID_PCM_F64LE : AV_CODEC_ID_PCM_F32LE
        default:
            let tables: [OpaquePointer?] = [avformat_get_riff_audio_tags()]   // AVCodecTag is opaque in Swift
            id = av_codec_get_id(tables, UInt32(tag))
        }
        guard id != AV_CODEC_ID_NONE, avcodec_find_decoder(id) != nil else { return nil }
        return (id, extra, block, rate, bits)
    }

    /// Video the native player can take (hardware or VideoToolbox decoders); anything else goes to FFmpeg.
    static func mayPlayNatively(_ t: MKVFile.Track) -> Bool {
        !t.encoded && ["V_MPEG4/ISO/AVC", "V_MPEGH/ISO/HEVC", "V_AV1", "V_VP9"].contains(t.codecID)
    }

    /// FFmpeg can read this file as it plays, with no packet table: every audio track has an FFmpeg decoder
    /// here and there are no Matroska subtitles (those are read from the table).
    static func ffmpegReadsAll(_ mkv: MKVFile) -> Bool {
        !mkv.tracks.contains { $0.type == 17 }
            && mkv.audioTracks.allSatisfy { $0.codecID.hasPrefix("A_PCM") || ffAudioCodec($0) != nil }
    }

    /// The audio to play from a Matroska file: track `index` (the Audio menu), else the default track if anything
    /// here decodes it, else the first track that decodes. The system's decoders first, FFmpeg's for the rest.
    static func audioSource(_ mkv: MKVFile, index: Int? = nil) -> AudioSource? { audioChoice(mkv, index: index)?.0 }

    /// The source and which of `mkv.audioTracks` it is.
    static func audioChoice(_ mkv: MKVFile, index: Int? = nil) -> (AudioSource, Int)? {
        let tracks = mkv.audioTracks
        func make(_ t: MKVFile.Track) -> AudioSource? {
            if audioFormat(t) != nil { return MKVAudio(mkv, track: t) }
            if t.codecID == "A_MS/ACM", let a = acm(t) {
                return FFAudio(codec: a.id, extradata: a.extra, sampleRate: Int(t.sampleRate), channels: t.channels,
                               blockAlign: a.blockAlign, bitRate: a.bitRate, bitsPerSample: a.bits, feed: MKVPacketFeed(mkv, track: t))
            }
            guard let id = ffAudioCodec(t) else { return nil }
            var extra = t.codecPrivate
            // Matroska keeps ALAC's bare 24-byte config; FFmpeg wants it inside its 'alac' atom
            if id == AV_CODEC_ID_ALAC, let c = extra, c.count == 24 { extra = Data([0, 0, 0, 36]) + Data("alac".utf8) + Data(count: 4) + c }
            let a = FFAudio(codec: id, extradata: extra, sampleRate: Int(t.sampleRate), channels: t.channels,
                            feed: MKVPacketFeed(mkv, track: t))
            // the same delays MKVAudio takes off for the system's decoders
            a?.delay = id == AV_CODEC_ID_OPUS ? Double(t.codecDelay) / 1e9 : id == AV_CODEC_ID_AAC ? 1024 / max(1, t.sampleRate) : 0
            return a
        }
        if let index, tracks.indices.contains(index), let s = make(tracks[index]) { return (s, index) }
        for t in tracks.filter(\.isDefault) + tracks { if let s = make(t), let i = tracks.firstIndex(where: { $0.number == t.number }) { return (s, i) } }
        return nil
    }

    /// Menu names of a Matroska file's audio tracks.
    static func audioNames(_ mkv: MKVFile) -> [String] {
        mkv.audioTracks.enumerated().map { n, t in
            TrackName.make(n + 1, title: t.name.isEmpty ? nil : t.name, language: MediaInfo.language(t.language),
                           codec: MediaInfo.mkvCodec(t.codecID), channels: t.channels)
        }
    }
}

// MARK: - Demuxing

/// One stream of a file through libavformat; every other stream is skipped at the demuxer.
final class FFDemux: PacketFeed {
    let ctx: UnsafeMutablePointer<AVFormatContext>
    let stream: Int32
    let timeBase: AVRational

    /// The usable streams of `type`, in file order (what a track menu lists), and which one this reads.
    private(set) var siblings: [Int32] = []
    private(set) var ordinal = 0

    /// `nth` picks the nth usable stream of the type (the Audio menu); otherwise the best one.
    /// `streamID`: the stream with that container ID (an MP4 or MOV track ID) or nothing: a caller that must have that very
    /// track (the waveform of the track AVPlayer is playing) gets no other one instead.
    init?(url: URL, type: CFFmpeg.AVMediaType, nth: Int? = nil, streamID: Int32? = nil) {
        var c: UnsafeMutablePointer<AVFormatContext>?
        guard FFOpen.open(&c, url) >= 0, let c0 = c else { return nil }
        // damaged files: the probe can fail on a broken stretch and still have found the streams
        guard avformat_find_stream_info(c0, nil) >= 0 || c0.pointee.nb_streams > 0 else { FFOpen.close(&c); return nil }
        // the best stream something here decodes (a file's first audio can be in a format with no decoder), and
        // never cover art: libavformat offers it as video, and an Ogg or APE file with a cover would play as one
        // picture that ends at once
        let usable = (0..<Int(c0.pointee.nb_streams)).filter { i in
            let p = c0.pointee.streams[i]!.pointee.codecpar.pointee
            return p.codec_type == type && avcodec_find_decoder(p.codec_id) != nil
                && c0.pointee.streams[i]!.pointee.disposition & AV_DISPOSITION_ATTACHED_PIC == 0
        }.map { Int32($0) }
        var s = av_find_best_stream(c0, type, -1, -1, nil, 0)
        if let streamID {
            guard let m = usable.first(where: { c0.pointee.streams[Int($0)]!.pointee.id == streamID }) else { FFOpen.close(&c); return nil }
            s = m
        } else if let nth, usable.indices.contains(nth) { s = usable[nth] }
        else if s >= 0, avcodec_find_decoder(c0.pointee.streams[Int(s)]!.pointee.codecpar.pointee.codec_id) == nil
            || c0.pointee.streams[Int(s)]!.pointee.disposition & AV_DISPOSITION_ATTACHED_PIC != 0 {
            s = usable.first ?? -1
        }
        guard s >= 0 else { FFOpen.close(&c); return nil }
        siblings = usable
        ordinal = usable.firstIndex(of: s) ?? 0
        for i in 0..<Int(c0.pointee.nb_streams) where i != Int(s) { c0.pointee.streams[i]!.pointee.discard = AVDISCARD_ALL }
        ctx = c0
        stream = s
        timeBase = c0.pointee.streams[Int(s)]!.pointee.time_base
    }

    deinit { var c: UnsafeMutablePointer<AVFormatContext>? = ctx; FFOpen.close(&c) }

    /// Menu names of `siblings` ("Track 2 · English · AC-3 5.1"): language and title from the file's tags.
    var siblingNames: [String] {
        siblings.enumerated().map { n, i in
            let st = ctx.pointee.streams[Int(i)]!
            func tag(_ k: String) -> String? { av_dict_get(st.pointee.metadata, k, nil, 0).flatMap { $0.pointee.value.map { String(cString: $0) } } }
            let p = st.pointee.codecpar.pointee
            let codec = String(cString: avcodec_get_name(p.codec_id)).uppercased()
            let ch = Int(p.ch_layout.nb_channels)
            let lang = tag("language").flatMap { $0 == "und" ? nil : Locale.current.localizedString(forLanguageCode: $0) ?? $0 }
            return TrackName.make(n + 1, title: tag("title"), language: lang, codec: codec, channels: ch)
        }
    }

    /// Chapters from the container header alone (no stream probing): MP4 and MOV keep them in the header.
    static func chapters(of url: URL) -> [Chapter] {
        var c: UnsafeMutablePointer<AVFormatContext>?
        guard FFOpen.open(&c, url) >= 0, let c0 = c else { return [] }
        defer { FFOpen.close(&c) }
        return chapters(c0).map { Chapter(start: max(0, $0.start), title: $0.title) }
    }

    /// The file's chapters (start seconds, title), by libavformat; empty when it has none.
    var chapters: [Chapter] { Self.chapters(ctx) }

    /// Chapters in time order: containers may store them out of order (Matroska, hand-edited chpl), and Next/Previous Chapter and the scrubber marks assume ascending starts.
    private static func chapters(_ c: UnsafeMutablePointer<AVFormatContext>) -> [Chapter] {
        let n = Int(min(c.pointee.nb_chapters, 10_000))
        guard n > 0, let list = c.pointee.chapters else { return [] }
        return (0..<n).compactMap { i in
            guard let ch = list[i], let t = ffSeconds(ch.pointee.start, ch.pointee.time_base) else { return nil }
            let title = av_dict_get(ch.pointee.metadata, "title", nil, 0).flatMap { $0.pointee.value.map { String(cString: $0) } }
            return Chapter(start: t, title: title ?? "")
        }.sorted { $0.start < $1.start }
    }

    var parameters: UnsafeMutablePointer<AVCodecParameters> { ctx.pointee.streams[Int(stream)]!.pointee.codecpar }
    var avStream: UnsafeMutablePointer<AVStream> { ctx.pointee.streams[Int(stream)]! }

    /// File duration in seconds.
    var duration: Double {
        let s = avStream.pointee
        if s.duration > 0 { return Double(s.duration) * av_q2d(s.time_base) }
        return ctx.pointee.duration > 0 ? Double(ctx.pointee.duration) / Double(AV_TIME_BASE) : 0
    }

    var startSeconds: Double {
        let s = avStream.pointee
        return ffSeconds(s.start_time, s.time_base) ?? 0
    }

    /// To the keyframe at or before `seconds` (stream time). Containers without an index (MPEG program and
    /// transport streams, damaged AVI…) seek by guessing from bytes and timestamps and can land well after the
    /// target (seconds late, which would hold the picture until the clock caught up): where it landed is
    /// checked, and it steps back until it is at or before the target, or goes to the start of the file.
    func reset(at seconds: Double) {
        let begin = startSeconds
        var aim = seconds
        for _ in 0..<6 {
            seek(aim)
            // No keyframe after the landing point (a short clip with a single keyframe at its start, such as HEVC in
            // MPEG-TS, whose parameter sets are in-band, only at that keyframe): decoding from here gives nothing
            // ("PPS id out of range"), so it counts as landing late and steps back, in the end to the file's start.
            // A target past the last keyframe steps back to that keyframe the same way.
            guard let landed = firstTime() ?? (duration > 0 && seconds >= duration - 0.5 ? nil : seconds + 2) else { seek(aim); return }   // at the very end: nothing to find, as before
            if landed <= seconds + 0.1 { seek(aim); return }
            if aim <= begin { break }
            aim = max(begin, aim - max(1, 2 * (landed - seconds)))
        }
        // still late: from the very beginning (the decoder skips forward to the target)
        if av_seek_frame(ctx, -1, 0, AVSEEK_FLAG_BYTE) < 0 { seek(begin) }
    }

    /// To a packet's byte position (from FFKeyIndex), where the container allows it.
    fileprivate func seek(byte pos: Int64) -> Bool {
        guard pos >= 0, ctx.pointee.iformat.pointee.flags & AVFMT_NO_BYTE_SEEK == 0 else { return false }
        return av_seek_frame(ctx, -1, pos, AVSEEK_FLAG_BYTE) >= 0
    }

    fileprivate func seek(_ seconds: Double) {
        let ts = Int64((seconds / av_q2d(timeBase)).rounded(.down))
        if avStream.pointee.codecpar.pointee.codec_type == AVMEDIA_TYPE_AUDIO {
            // audio rarely has its own index (ASF has none): seek by the container's default stream instead
            let us = Int64(seconds * Double(AV_TIME_BASE))
            if av_seek_frame(ctx, -1, us, AVSEEK_FLAG_BACKWARD) >= 0 { return }
        }
        if av_seek_frame(ctx, stream, ts, AVSEEK_FLAG_BACKWARD) < 0 { av_seek_frame(ctx, stream, ts, AVSEEK_FLAG_BACKWARD | AVSEEK_FLAG_ANY) }
    }

    /// The time of the first keyframe of this stream from here: where decoding can really start (a seek can
    /// land mid-GOP, and everything before the next keyframe is undecodable). Reads ahead; seek again after.
    private func firstTime() -> Double? {
        guard let pkt = av_packet_alloc() else { return nil }
        var p: UnsafeMutablePointer<AVPacket>? = pkt
        defer { av_packet_free(&p) }
        for _ in 0..<3000 {
            guard next(pkt) else { return nil }
            defer { av_packet_unref(pkt) }
            guard pkt.pointee.flags & AV_PKT_FLAG_KEY != 0 else { continue }
            if let t = ffSeconds(pkt.pointee.pts, timeBase) ?? ffSeconds(pkt.pointee.dts, timeBase) { return t }
        }
        return nil
    }

    func next(_ pkt: UnsafeMutablePointer<AVPacket>) -> Bool {
        var errors = 0
        while true {
            let r = av_read_frame(ctx, pkt)
            if r >= 0 {
                if pkt.pointee.stream_index == stream { return true }
                av_packet_unref(pkt)
                continue
            }
            // a damaged stretch: the demuxer resyncs on the next good data; only the end (or a dead file) stops
            if r == ff_eof() || ctx.pointee.pb?.pointee.eof_reached != 0 { return false }
            errors += 1
            if errors > 1000 { return false }
        }
    }
}

/// Decodes one video stream to IOSurface-backed NV12 (or P010) pixel buffers.
extension FFDemux {
    /// Whether FFmpeg finds a video stream it can read (opened and closed again).
    static func hasVideo(_ url: URL) -> Bool { FFDemux(url: url, type: AVMEDIA_TYPE_VIDEO) != nil }
    static func hasSound(_ url: URL) -> Bool { FFDemux(url: url, type: AVMEDIA_TYPE_AUDIO) != nil }
}

final class FFVideo {
    let demux: FFDemux
    private let dec: FFDecoder
    private var ctx: UnsafeMutablePointer<AVCodecContext> { dec.ctx }
    private var frame: UnsafeMutablePointer<AVFrame> { dec.frame }
    private var pool: CVPixelBufferPool?
    private var poolKey = (0, 0, OSType(0))
    private var lastPts = -Double.infinity
    private var unshowable = 0
    /// Keyframe times met so far (stream seconds, sorted; a few bytes each): filled from packets as they go by, never by reading ahead.
    /// A drag uses them to tell whether the pointer is still in the stretch being decoded.
    fileprivate private(set) var keys: [Double] = []
    let url: URL
    private var sws: UnsafeMutablePointer<SwsContext>?               // other pixel formats (DV's 4:1:1, RGB, palette, 12-bit…) to 4:2:0
    private var converted: UnsafeMutablePointer<AVFrame>?            // swscale's output, made on first use
    let width: Int, height: Int
    let displaySize: CGSize
    let frameDuration: Double
    private let p5: Bool?                                            // the stream's Dolby Vision record: profile 5 (nil: none)
    private var dovi: DoviMapper?

    init?(url: URL, threads: Bool = true) {
        guard let d = FFDemux(url: url, type: AVMEDIA_TYPE_VIDEO) else { return nil }
        let par = d.parameters
        guard par.pointee.width > 0, par.pointee.height > 0, let codec = avcodec_find_decoder(par.pointee.codec_id),
              let dc = FFDecoder(codec, timeBase: d.timeBase, { c in
                  avcodec_parameters_to_context(c, par)
                  c.pointee.thread_count = threads ? 0 : 1
                  c.pointee.thread_type = threads ? FF_THREAD_FRAME | FF_THREAD_SLICE : FF_THREAD_SLICE
              }) else { return nil }
        demux = d
        dec = dc
        self.url = url
        width = Int(par.pointee.width); height = Int(par.pointee.height)
        let sar = av_guess_sample_aspect_ratio(d.ctx, d.avStream, nil)
        let aspect = sar.num > 0 && sar.den > 0 ? av_q2d(sar) : 1
        displaySize = CGSize(width: (Double(width) * aspect).rounded(), height: Double(height))
        // a guessed rate can be absurd (1000 fps from a millisecond time base, or a frame a minute): it sets how
        // many pictures are decoded ahead and how often, so it is kept to what film and video use
        let fr = av_guess_frame_rate(d.ctx, d.avStream, nil)
        frameDuration = fr.num > 0 && fr.den > 0 ? min(1, max(1.0 / 240, 1 / av_q2d(fr))) : 1.0 / 30
        p5 = DoviMapper.isProfile5(par)
    }

    deinit {
        av_frame_free(&converted)
        sws_freeContext(sws)
    }

    static let eightBit = [AV_PIX_FMT_YUV420P, AV_PIX_FMT_YUVJ420P, AV_PIX_FMT_YUV422P, AV_PIX_FMT_YUVJ422P, AV_PIX_FMT_YUV444P, AV_PIX_FMT_YUVJ444P]

    /// Whether this file's pictures can be shown: any software pixel format (others go through swscale).
    var supported: Bool {
        let f = AVPixelFormat(rawValue: ctx.pointee.pix_fmt.rawValue)
        guard f != AV_PIX_FMT_NONE else { return true }       // known once the first frame is out
        guard let d = av_pix_fmt_desc_get(f) else { return false }
        return d.pointee.flags & UInt64(AV_PIX_FMT_FLAG_HWACCEL) == 0
    }

    /// Frees the pixel buffers the pool keeps for reuse (a drag leaves several 4K ones behind); playing makes them again.
    /// `.excessBuffers`: all spare ones now (a plain flush drops only those idle past the pool's age limit).
    func trimPool() { if let pool { CVPixelBufferPoolFlush(pool, .excessBuffers) } }

    func seek(to seconds: Double) {
        dec.flush()
        demux.reset(at: seconds)
        lastPts = -Double.infinity
        unshowable = 0
    }

    /// The next picture in display order, or nil at the end (or when `abort` says a newer request came in).
    /// Frames `skip` turns down are decoded for their references but never converted.
    func next(skip: (Double, Double) -> Bool = { _, _ in false }, abort: () -> Bool = { false }) -> (CVPixelBuffer, pts: Double, dur: Double)? {
        while dec.receive({ demux.next($0) && { note($0); return true }($0) }, abort: abort) {
            defer { av_frame_unref(frame) }
            let f = frame.pointee
            let dur = f.duration > 0 ? Double(f.duration) * av_q2d(demux.timeBase) : frameDuration
            // damaged or oddly muxed files: a picture without a time follows the one before it
            guard let pts = ffSeconds(f.best_effort_timestamp, demux.timeBase) ?? (lastPts.isFinite ? lastPts + frameDuration : nil)
            else { continue }
            lastPts = pts
            if skip(pts, dur) { continue }
            // a picture that can't be converted is skipped; a stream of them means nothing here shows it
            guard let px = pixelBuffer() else { unshowable += 1; if unshowable > 120 { return nil }; continue }
            unshowable = 0
            return (px, pts, dur)
        }
        return nil
    }

    /// The frame as one of the layouts below: unusual pixel formats are converted to planar 4:2:0 first,
    /// keeping its colour tags and field order.
    private func normalized() -> AVFrame? {
        let f = frame.pointee
        let fmt = AVPixelFormat(rawValue: f.format)
        if fmt == AV_PIX_FMT_YUV420P10LE || Self.eightBit.contains(fmt) { return f }
        guard f.width > 0, f.height > 0, let desc = av_pix_fmt_desc_get(fmt) else { return nil }
        let deep = Int(desc.pointee.comp.0.depth) > 8
        let to = deep ? AV_PIX_FMT_YUV420P10LE : AV_PIX_FMT_YUV420P
        sws = sws_getCachedContext(sws, f.width, f.height, fmt, f.width, f.height, to, Int32(SWS_BICUBIC.rawValue), nil, nil, nil)
        if converted == nil { converted = av_frame_alloc() }
        guard let sws, let c = converted else { return nil }
        if c.pointee.width != f.width || c.pointee.height != f.height || c.pointee.format != to.rawValue {
            av_frame_unref(c)
            c.pointee.width = f.width; c.pointee.height = f.height; c.pointee.format = to.rawValue
            guard av_frame_get_buffer(c, 0) >= 0 else { return nil }
        }
        guard av_frame_make_writable(c) >= 0 else { return nil }
        let o = c.pointee
        let src: [UnsafePointer<UInt8>?] = [f.data.0, f.data.1, f.data.2, f.data.3].map { $0.map { UnsafePointer($0) } }
        let srcStride = [f.linesize.0, f.linesize.1, f.linesize.2, f.linesize.3]
        let dst: [UnsafeMutablePointer<UInt8>?] = [o.data.0, o.data.1, o.data.2, o.data.3]
        let dstStride = [o.linesize.0, o.linesize.1, o.linesize.2, o.linesize.3]
        guard sws_scale(sws, src, srcStride, 0, f.height, dst, dstStride) > 0 else { return nil }
        var out = c.pointee
        out.flags = f.flags
        out.color_range = desc.pointee.flags & UInt64(AV_PIX_FMT_FLAG_RGB) != 0 ? AVCOL_RANGE_MPEG : f.color_range
        out.colorspace = desc.pointee.flags & UInt64(AV_PIX_FMT_FLAG_RGB) != 0 ? AVCOL_SPC_SMPTE170M : f.colorspace   // swscale's RGB matrix
        out.color_primaries = f.color_primaries
        out.color_trc = f.color_trc
        return out
    }

    private func pixelBuffer() -> CVPixelBuffer? {
        guard let f = normalized() else { return nil }
        let w = Int(f.width), h = Int(f.height)
        let fmt = AVPixelFormat(rawValue: f.format)
        let ten = fmt == AV_PIX_FMT_YUV420P10LE
        guard ten || Self.eightBit.contains(fmt), w > 0, h > 0, let desc = av_pix_fmt_desc_get(fmt) else { return nil }
        let full = [AV_PIX_FMT_YUVJ420P, AV_PIX_FMT_YUVJ422P, AV_PIX_FMT_YUVJ444P].contains(fmt) || f.color_range == AVCOL_RANGE_JPEG
        let type = ten ? (full ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
                       : (full ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        if pool == nil || poolKey != (w, h, type) {
            let attrs = [kCVPixelBufferPixelFormatTypeKey: type, kCVPixelBufferWidthKey: w, kCVPixelBufferHeightKey: h,
                         kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
                         kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary
            pool = nil                                  // a failed create must not leave the old size's pool
            CVPixelBufferPoolCreate(nil, nil, attrs, &pool)
            poolKey = (w, h, type)
        }
        var out: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) == kCVReturnSuccess, let px = out else { return nil }
        CVPixelBufferLockBaseAddress(px, [])
        defer { CVPixelBufferUnlockBaseAddress(px, []) }
        let cw = (w + 1) / 2, ch = (h + 1) / 2
        let y = CVPixelBufferGetBaseAddressOfPlane(px, 0)!, yStride = CVPixelBufferGetBytesPerRowOfPlane(px, 0)
        let uv = CVPixelBufferGetBaseAddressOfPlane(px, 1)!, uvStride = CVPixelBufferGetBytesPerRowOfPlane(px, 1)
        let src = (f.data.0!, f.data.1!, f.data.2!)
        let ls = (Int(f.linesize.0), Int(f.linesize.1), Int(f.linesize.2))
        if !ten {
            // interlaced (VC-1 broadcast, DVD-sourced WMV): a [1 2 1] vertical blend hides the combing
            let interlaced = f.flags & AV_FRAME_FLAG_INTERLACED != 0
            func plane(_ p: UnsafeMutablePointer<UInt8>, _ stride: Int, _ pw: Int, _ ph: Int) -> vImage_Buffer {
                vImage_Buffer(data: p, height: vImagePixelCount(ph), width: vImagePixelCount(pw), rowBytes: stride)
            }
            func blend(_ from: inout vImage_Buffer, _ to: inout vImage_Buffer) {
                let kernel: [Int16] = [1, 2, 1]
                vImageConvolve_Planar8(&from, &to, nil, 0, 0, kernel, 3, 1, 4, 0, vImage_Flags(kvImageEdgeExtend))
            }
            var yIn = plane(src.0, ls.0, w, h), yOut = plane(y.assumingMemoryBound(to: UInt8.self), yStride, w, h)
            if interlaced { blend(&yIn, &yOut) } else { for r in 0..<h { memcpy(y + r * yStride, src.0 + r * ls.0, w) } }
            // chroma at 4:2:0 size: 4:2:2 and 4:4:4 are averaged down
            let sx = Int(desc.pointee.log2_chroma_w), sy = Int(desc.pointee.log2_chroma_h)
            var temps: [UnsafeMutablePointer<UInt8>] = []
            defer { temps.forEach { $0.deallocate() } }
            func chroma(_ p: UnsafeMutablePointer<UInt8>, _ stride: Int) -> vImage_Buffer {
                var b: vImage_Buffer
                if sx == 1 && sy == 1 { b = plane(p, stride, cw, ch) }
                else {
                    let t = UnsafeMutablePointer<UInt8>.allocate(capacity: cw * ch); temps.append(t)
                    let fw = sx == 1 ? 1 : 2, fh = sy == 1 ? 1 : 2
                    let pw = (w + (1 << sx) - 1) >> sx, ph = (h + (1 << sy) - 1) >> sy
                    for r in 0..<ch { for c in 0..<cw {
                        var sum = 0, n = 0
                        for dy in 0..<fh { for dx in 0..<fw {
                            let rr = min(ph - 1, r * fh + dy), cc = min(pw - 1, c * fw + dx)
                            sum += Int(p[rr * stride + cc]); n += 1
                        } }
                        t[r * cw + c] = UInt8((sum + n / 2) / n)
                    } }
                    b = plane(t, cw, cw, ch)
                }
                guard interlaced else { return b }
                let t = UnsafeMutablePointer<UInt8>.allocate(capacity: cw * ch); temps.append(t)
                var o = plane(t, cw, cw, ch)
                blend(&b, &o)
                return o
            }
            var u = chroma(src.1, ls.1), v = chroma(src.2, ls.2)
            withUnsafePointer(to: &u) { up in withUnsafePointer(to: &v) { vp in
                var planes: [UnsafePointer<vImage_Buffer>?] = [up, vp]
                var dest: [UnsafeMutableRawPointer?] = [uv, uv + 1]
                vImageConvert_PlanarToChunky8(&planes, &dest, 2, 2, vImagePixelCount(cw), vImagePixelCount(ch), uvStride, vImage_Flags(kvImageNoFlags))
            } }
        } else {
            // 10-bit little-endian in the low bits → P010 (high bits)
            for r in 0..<h {
                let s = UnsafeRawPointer(src.0 + r * ls.0).assumingMemoryBound(to: UInt16.self)
                let d = (y + r * yStride).assumingMemoryBound(to: UInt16.self)
                for i in 0..<w { d[i] = s[i] << 6 }
            }
            for r in 0..<ch {
                let su = UnsafeRawPointer(src.1 + r * ls.1).assumingMemoryBound(to: UInt16.self)
                let sv = UnsafeRawPointer(src.2 + r * ls.2).assumingMemoryBound(to: UInt16.self)
                let d = (uv + r * uvStride).assumingMemoryBound(to: UInt16.self)
                for i in 0..<cw { d[2 * i] = su[i] << 6; d[2 * i + 1] = sv[i] << 6 }
            }
        }
        // colour: the stream's own tags (ISO/IEC 23091-4 code points), else BT.601 for SD and BT.709 above
        let sd = h < 720
        let matrix = f.colorspace != AVCOL_SPC_UNSPECIFIED ? Int32(f.colorspace.rawValue) : (sd ? 6 : 1)
        let prim = f.color_primaries != AVCOL_PRI_UNSPECIFIED ? Int32(f.color_primaries.rawValue) : (sd ? 6 : 1)
        let trc = f.color_trc != AVCOL_TRC_UNSPECIFIED ? Int32(f.color_trc.rawValue) : 1
        for (key, value) in [(kCVImageBufferYCbCrMatrixKey, CVYCbCrMatrixGetStringForIntegerCodePoint(matrix)),
                             (kCVImageBufferColorPrimariesKey, CVColorPrimariesGetStringForIntegerCodePoint(prim)),
                             (kCVImageBufferTransferFunctionKey, CVTransferFunctionGetStringForIntegerCodePoint(trc))] {
            if let v = value?.takeUnretainedValue() { CVBufferSetAttachment(px, key, v, .shouldPropagate) }
        }
        DisplayTone.apply(px)
        if displaySize.width != CGFloat(width) {
            CVBufferSetAttachment(px, kCVImageBufferPixelAspectRatioKey,
                                  [kCVImageBufferPixelAspectRatioHorizontalSpacingKey: Int(displaySize.width),
                                   kCVImageBufferPixelAspectRatioVerticalSpacingKey: width] as CFDictionary, .shouldPropagate)
        }
        // Dolby Vision profile 5: IPT colour, mapped to an HDR10 picture with the RPU that came with it (issue 7)
        if ten, p5 != false, !DoviMapper.off, let p = DoviMapper.params(frame, profile5: p5) {
            if dovi == nil { dovi = DoviMapper() }
            if let m = dovi?.map(px, p) { return m }
        }
        return px
    }
}

// MARK: - Scrubbing

extension FFVideo {
    /// A packet's time: its pts, else its dts (AVI often keeps only those).
    fileprivate func time(_ p: UnsafeMutablePointer<AVPacket>) -> Double? { ffSeconds(p.pointee.pts, demux.timeBase) ?? ffSeconds(p.pointee.dts, demux.timeBase) }

    fileprivate func note(_ p: UnsafeMutablePointer<AVPacket>) {
        guard p.pointee.flags & AV_PKT_FLAG_KEY != 0, let t = time(p) else { return }
        note(key: t)
    }
    fileprivate func note(key t: Double) {
        guard t.isFinite, keys.count < 200_000 else { return }
        var lo = 0, hi = keys.count
        while lo < hi { let m = (lo + hi) / 2; if keys[m] < t { lo = m + 1 } else { hi = m } }
        if lo < keys.count && keys[lo] - t < 0.0005 || lo > 0 && t - keys[lo - 1] < 0.0005 { return }
        keys.insert(t, at: lo)
    }

    /// The first keyframe met after `t` (from `keys`), if one is known.
    fileprivate func key(after t: Double) -> Double? {
        var lo = 0, hi = keys.count
        while lo < hi { let m = (lo + hi) / 2; if keys[m] <= t + 0.0005 { lo = m + 1 } else { hi = m } }
        return lo < keys.count ? keys[lo] : nil
    }

    /// Dragging: the keyframe at or before `seconds`, decoded on its own (by `hardware` when given and it works): its
    /// packet, then the decoder drained, so a frame-threaded decoder hands it back without starting on the frames after
    /// it (a 4K HEVC keyframe is about 70 ms here; decoding on to the exact frame can be ten times that). The picture is
    /// nil, with nothing decoded, when the keyframe is the one `shown` or comes before `closer` (a picture nearer the
    /// pointer is up: going back to the keyframe would flash a step backwards), or when it would not decode alone.
    /// Leaves the decoder flushed: `seek` before decoding on. nil when no keyframe was found.
    fileprivate func keyframe(near seconds: Double, shown: Double?, closer: Double? = nil, at known: (t: Double, pos: Int64)? = nil, hardware: FFKeyVT? = nil) -> (px: CVPixelBuffer?, pts: Double)? {
        dec.flush(); lastPts = -.infinity; unshowable = 0
        let pkt = dec.pkt
        if let known {                                   // from the index: nothing to decode if it is up already, else straight to it
            if let shown, abs(known.t - shown) < 0.0005 { return (nil, known.t) }
            if let closer, known.t < closer - 0.0005 { return (nil, known.t) }
        }
        func read(noting: Bool) -> Double? {
            for _ in 0..<3000 {                          // a damaged file may have none for a long way: give up rather than read it all
                guard demux.next(pkt) else { return nil }
                if noting { note(pkt) }
                if pkt.pointee.flags & AV_PKT_FLAG_KEY != 0, let t = time(pkt) { return t }
                av_packet_unref(pkt)
            }
            return nil
        }
        var k: Double?
        if let known, demux.seek(byte: known.pos) {
            k = read(noting: false)                      // nothing noted until it is known to be where the index said
            if let t = k, abs(t - known.t) > 0.002 { av_packet_unref(pkt); k = nil }       // not there: seek as usual
            Trace.log(String(format: "scrub byte seek for %.2f %@", known.t, k == nil ? "missed" : "landed"))
        }
        if k == nil {
            demux.reset(at: seconds)                     // checked to land at or before the target (TS and PS seeks can land seconds late)
            k = read(noting: true)
        }
        guard let k else { return nil }
        if let shown, abs(k - shown) < 0.0005 { av_packet_unref(pkt); return (nil, k) }
        if let closer, k < closer - 0.0005 { av_packet_unref(pkt); return (nil, k) }
        if let hardware, hardware.failures < 3, let data = pkt.pointee.data, pkt.pointee.size > 0, let px = hardware.decode(data, Int(pkt.pointee.size)) {
            av_packet_unref(pkt); return (px, k)
        }
        avcodec_send_packet(ctx, pkt); av_packet_unref(pkt)
        avcodec_send_packet(ctx, nil)
        var px: CVPixelBuffer?
        for _ in 0..<16 {
            let r = avcodec_receive_frame(ctx, frame)
            if r == ff_eof() || r == ff_eagain() { break }
            guard r >= 0 else { continue }               // damaged: threaded decoding reports it here
            if px == nil { px = pixelBuffer() }
            av_frame_unref(frame)
        }
        dec.flush()
        return (px, k)
    }
}

/// Every keyframe of a video stream (time and byte position), read once on a demuxer of its own at utility priority,
/// for drags on slow streams (FFPlayback makes it at the second slow jump, never at open): a jump then goes straight to
/// the keyframe before the pointer instead of seeking by guesswork (a TS seek on a 10 s keyframe spacing landed on the
/// file's first keyframe for anything in the first 20 s), and a chase knows whether the pointer is still in its stretch.
/// 16 bytes a keyframe; the demuxer is closed when the read ends (about a second a gigabyte here).
final class FFKeyIndex {
    private let found = Locked<(keys: [(t: Double, pos: Int64)], upTo: Double)>(([], -.infinity))
    private let stop = Locked(false)

    init(url: URL) {
        DispatchQueue.global(qos: .utility).async { [found, stop] in
            let t0 = CACurrentMediaTime()
            guard let d = FFDemux(url: url, type: AVMEDIA_TYPE_VIDEO), let pkt = av_packet_alloc() else { return }
            var p: UnsafeMutablePointer<AVPacket>? = pkt
            defer { av_packet_free(&p) }
            var keys: [(t: Double, pos: Int64)] = [], last = -Double.infinity, told = CACurrentMediaTime(), n = 0
            while !stop.value, keys.count < 500_000, d.next(pkt) {
                defer { av_packet_unref(pkt) }
                guard let t = ffSeconds(pkt.pointee.pts, d.timeBase) ?? ffSeconds(pkt.pointee.dts, d.timeBase), t.isFinite else { continue }
                if pkt.pointee.flags & AV_PKT_FLAG_KEY != 0, t > (keys.last?.t ?? -.infinity) + 0.0005 { keys.append((t, pkt.pointee.pos)) }
                last = max(last, t); n += 1
                if n % 256 == 0, CACurrentMediaTime() - told > 0.2 { told = CACurrentMediaTime(); found.value = (keys, last) }     // usable as it goes
            }
            found.value = (keys, stop.value || keys.count >= 500_000 ? last : .infinity)     // cut short at the cap: not complete past `last`
            Trace.log(String(format: "scrub index %d keyframes to %.1f s in %.0f ms%@", keys.count, last, (CACurrentMediaTime() - t0) * 1000, stop.value ? " (stopped)" : ""))
        }
    }

    deinit { stop.value = true }
    func cancel() { stop.value = true }

    /// The keyframe at or before `t`, once the read has got past `t` (nil before: the caller seeks as before).
    func key(atOrBefore t: Double) -> (t: Double, pos: Int64)? {
        let f = found.value
        guard t < f.upTo else { return nil }
        var lo = 0, hi = f.keys.count
        while lo < hi { let m = (lo + hi) / 2; if f.keys[m].t <= t + 0.0005 { lo = m + 1 } else { hi = m } }
        return lo > 0 ? f.keys[lo - 1] : nil
    }
}

/// Lone keyframes of H.264 and HEVC through VideoToolbox, for a drag: a 4K HEVC keyframe takes about 60 ms in FFmpeg
/// (one thread: frame threading doesn't split a single picture, and broadcast streams carry one slice). Only made
/// once software jumps prove slow (FFPlayback.costKey), and dropped soon after the drag like ScrubEngine's sessions:
/// a 4K session holds a good deal of memory in the decoder service. Annex B packets (TS, PS, raw streams: parameter
/// sets in the stream or in the extradata) or length-prefixed ones under an avcC/hvcC record (FLV, AVI from MP4 tools).
/// Any failure returns nil and the caller decodes in software.
final class FFKeyVT {
    private let hevc: Bool
    private let size: (w: Int32, h: Int32)
    private let record: [UInt8]?                  // avcC/hvcC: packets are length-prefixed already
    private var sets: [[UInt8]] = []              // Annex B: the newest parameter sets, kept in order of type
    private var format: CMVideoFormatDescription?
    private var session: VTDecompressionSession?
    private(set) var failures = 0

    init?(_ par: UnsafeMutablePointer<AVCodecParameters>) {
        let id = par.pointee.codec_id
        guard id == AV_CODEC_ID_H264 || id == AV_CODEC_ID_HEVC else { return nil }
        hevc = id == AV_CODEC_ID_HEVC
        size = (par.pointee.width, par.pointee.height)
        guard VTIsHardwareDecodeSupported(hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264) else { return nil }
        let n = Int(par.pointee.extradata_size)
        let extra = n > 0 && n < 1 << 20 ? par.pointee.extradata.map { Array(UnsafeBufferPointer(start: $0, count: n)) } ?? [] : []
        if extra.first == 1, extra.count > (hevc ? 22 : 6) { record = extra }
        else { record = nil; extra.withUnsafeBufferPointer { b in if let p = b.baseAddress { take(p, Self.units(p, b.count)) } } }
    }

    deinit { if let s = session { VTDecompressionSessionInvalidate(s) } }

    /// NAL units of an Annex B buffer (start codes and trailing zeros left out).
    private static func units(_ p: UnsafePointer<UInt8>, _ n: Int) -> [Range<Int>] {
        var out: [Range<Int>] = [], i = 0, begin = -1
        while i + 2 < n {
            if p[i] == 0 && p[i + 1] == 0 && p[i + 2] == 1 {
                if begin >= 0 { var e = i; while e > begin && p[e - 1] == 0 { e -= 1 }; if e > begin { out.append(begin..<e) } }
                i += 3; begin = i
            } else { i += 1 }
        }
        if begin >= 0 && begin < n { var e = n; while e > begin && p[e - 1] == 0 { e -= 1 }; if e > begin { out.append(begin..<e) } }
        return out
    }
    private func type(_ b: UInt8) -> Int { hevc ? Int(b >> 1) & 0x3F : Int(b) & 0x1F }
    private func isSet(_ t: Int) -> Bool { hevc ? (32...34).contains(t) : t == 7 || t == 8 }

    /// Parameter sets among Annex B units: a new set of a type replaces the ones of that type seen before.
    private func take(_ p: UnsafePointer<UInt8>, _ us: [Range<Int>]) {
        let found = us.filter { isSet(type(p[$0.lowerBound])) && $0.count < 1 << 16 }.prefix(32).map { Array(UnsafeBufferPointer(start: p + $0.lowerBound, count: $0.count)) }
        guard !found.isEmpty else { return }
        let types = Set(found.map { type($0[0]) })
        sets = (sets.filter { !types.contains(type($0[0])) } + found).sorted { type($0[0]) < type($1[0]) }
    }

    private func makeFormat() -> CMVideoFormatDescription? {
        var f: CMVideoFormatDescription?
        if let record {
            let ext = [kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: [hevc ? "hvcC" : "avcC": Data(record)]] as CFDictionary
            CMVideoFormatDescriptionCreate(allocator: nil, codecType: hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264, width: size.w, height: size.h, extensions: ext, formatDescriptionOut: &f)
        } else {
            guard sets.contains(where: { type($0[0]) == (hevc ? 33 : 7) }) else { return nil }
            let ptrs = sets.map { s -> UnsafeMutablePointer<UInt8> in let p = UnsafeMutablePointer<UInt8>.allocate(capacity: s.count); p.initialize(from: s, count: s.count); return p }
            defer { ptrs.forEach { $0.deallocate() } }
            let cp = ptrs.map { UnsafePointer($0) }
            if hevc { CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: sets.count, parameterSetPointers: cp, parameterSetSizes: sets.map(\.count), nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &f) }
            else { CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: sets.count, parameterSetPointers: cp, parameterSetSizes: sets.map(\.count), nalUnitHeaderLength: 4, formatDescriptionOut: &f) }
        }
        return f.map(DisplayTone.format)            // the same look as the hardware path's pictures of MP4 and Matroska
    }

    /// One keyframe's packet, decoded on its own; nil if anything fails.
    func decode(_ p: UnsafePointer<UInt8>, _ n: Int) -> CVPixelBuffer? {
        var bytes: [UInt8]
        if record != nil { bytes = Array(UnsafeBufferPointer(start: p, count: n)) }
        else {
            let us = Self.units(p, n)
            let old = sets
            take(p, us)
            if sets != old { format = nil }
            bytes = []; bytes.reserveCapacity(n + 64)
            for u in us where !isSet(type(p[u.lowerBound])) && type(p[u.lowerBound]) != (hevc ? 35 : 9) {   // access unit delimiters left out
                let c = u.count
                bytes += [UInt8(c >> 24 & 0xFF), UInt8(c >> 16 & 0xFF), UInt8(c >> 8 & 0xFF), UInt8(c & 0xFF)]
                bytes += UnsafeBufferPointer(start: p + u.lowerBound, count: c)
            }
        }
        if format == nil {
            if let s = session { VTDecompressionSessionInvalidate(s); session = nil }
            format = makeFormat()
        }
        guard let format, !bytes.isEmpty else { failures += 1; return nil }
        if session == nil {
            let spec = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: true] as CFDictionary
            let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary
            var s: VTDecompressionSession?
            guard VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: spec, imageBufferAttributes: attrs,
                                               outputCallback: nil, decompressionSessionOut: &s) == noErr, let s else { failures += 1; self.format = nil; return nil }
            session = s
        }
        guard let session else { return nil }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes.count, blockAllocator: nil, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: bytes.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block, CMBlockBufferReplaceDataBytes(with: bytes, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes.count) == noErr else { return nil }
        var size = bytes.count, sb: CMSampleBuffer?
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
                                  sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sb)
        guard let sb else { return nil }
        var out: CVPixelBuffer?
        let st = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sb, flags: [], infoFlagsOut: nil) { status, _, img, _, _ in if status == noErr, let img { out = img } }
        VTDecompressionSessionFinishDelayedFrames(session)          // a decoder that reorders holds its first picture back otherwise
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        if st != noErr || out == nil {
            failures += 1
            if st == kVTInvalidSessionErr { VTDecompressionSessionInvalidate(session); self.session = nil }
            return nil
        }
        failures = 0
        return out
    }
}

// MARK: - Playback

/// Software-decoded video into a sample-buffer display layer, with audio from FFAudio (or the Matroska
/// path), both on one render synchronizer, like NativePlayback. Times are stream seconds throughout.
final class FFPlayback: Playback {
    private let video: FFVideo
    private let display = AVSampleBufferDisplayLayer()
    private var sound: SyncedAudio?
    private let sync = AVSampleBufferRenderSynchronizer()
    private let q = DispatchQueue(label: "ffwd.ff.video", qos: .userInitiated)
    private let wanted = Latest()                  // newest seek; a decode for an older one stops
    // on q
    private var hideBefore = -Double.infinity      // pictures that end before this are decoded, not shown
    private var queued: [Double] = []              // pts of pictures the layer holds that aren't on screen yet
    private var shown: [(at: Double, pts: Double)] = []   // handed to the layer, newest last (to know what's on screen)
    private var ended = false
    private var lastEnd = -Double.infinity         // end of the latest picture ever decoded
    private let dataEnd = Locked(Double.infinity)  // where the pictures really stop (truncated files), once known
    private var pumpPending = false
    private var flushedGen = -1
    private var targetQueuedGen = -1
    private var endTimer: Timer?
    private let pace = Locked((rate: Float(1), playing: false))   // set on main, read on q too
    private(set) var isPlaying: Bool { get { pace.value.playing } set { pace.value.playing = newValue } }
    private var rate: Float { get { pace.value.rate } set { pace.value.rate = newValue } }
    let duration: Double
    let start: Double
    let displaySize: CGSize
    /// Pictures a second, from the stream's average (else its base) rate; 0 when the file doesn't say. The info panel's
    /// frame number on a file with no frame table is this × the time.
    let frameRate: Double
    var frameDuration: Double { video.frameDuration }
    var onEnd: (() -> Void)?
    /// Harnesses: each picture handed to the layer (its stream time), on the decode queue.
    static var probe: ((Double) -> Void)?
    var layer: CALayer { display }
    var isSuspended: Bool { false }
    func suspend() {}                              // SD software decode holds a few small frames only

    /// Opens and probes the file (tens of ms, so off the main thread); for Matroska the caller can pass the
    /// audio it already has.
    static func open(_ url: URL, audio source: AudioSource? = nil, audioIndex: Int? = nil) -> (FFVideo, AudioSource?, FFExtras)? {
        guard let v = FFVideo(url: url), v.supported else { return nil }
        var x = FFExtras(chapters: v.demux.chapters.map { Chapter(start: max(0, $0.start - v.demux.startSeconds), title: $0.title) })
        if let source { return (v, source, x) }
        let d = FFDemux(url: url, type: AVMEDIA_TYPE_AUDIO, nth: audioIndex)
        if let d { x.audioNames = d.siblingNames; x.audioIndex = d.ordinal }
        return (v, d.flatMap { d in FFAudio(parameters: d.parameters, feed: d) }, x)
    }

    /// On the main thread: it makes the layers.
    init(video v: FFVideo, audio source: AudioSource?) {
        video = v
        start = v.demux.startSeconds
        duration = v.demux.duration
        displaySize = v.displaySize
        let st = v.demux.avStream.pointee
        let fr = st.avg_frame_rate.num > 0 && st.avg_frame_rate.den > 0 ? st.avg_frame_rate : st.r_frame_rate
        frameRate = fr.num > 0 && fr.den > 0 ? min(1000, av_q2d(fr)) : 0
        display.videoGravity = .resizeAspect; display.allowHDR()
        sync.addRenderer(display.sampleBufferRenderer)
        sound = source.flatMap { SyncedAudio(source: $0, sync: sync) }
        sync.delaysRateChangeUntilHasSufficientMediaData = false
        go(to: 0)
    }

    var supportsAudioDelay: Bool { sound != nil }
    func setAudioDelay(_ d: Double) { sound?.setDelay(d, at: sync.currentTime().seconds, playing: isPlaying, rate: rate) }

    var currentSeconds: Double { max(0, sync.currentTime().seconds - start) }
    /// Where the pictures really stop: the stated length, or sooner when the file is cut short.
    private var end: Double { min(duration, dataEnd.value - start) }
    private var level: (volume: Float, muted: Bool) = (1, false)       // kept when there's no audio
    var volume: Float { get { sound?.volume ?? level.volume } set { level.volume = newValue; sound?.volume = newValue } }
    var isMuted: Bool { get { sound?.isMuted ?? level.muted } set { level.muted = newValue; sound?.isMuted = newValue } }

    func play(rate r: Float) {
        rate = r
        if currentSeconds >= end - 0.05 { seek(to: 0) { _ in } }
        isPlaying = true
        endTimer = endWatch(replacing: endTimer, end: { $0.end }, steer: { $0.sound?.steer(rate: $0.rate) })
        if sound == nil { sync.setRate(r, time: sync.currentTime()) }
        let g = wanted.value
        q.async { [self] in sound?.playNow(rate: r); pump(g) }       // after any reset queued by a seek
    }

    func pause() {
        isPlaying = false
        sync.rate = 0
        sound?.pause()
        endTimer?.invalidate()
    }

    func setRate(_ r: Float) {
        rate = r
        if let sound { sound.setRate(r, playing: isPlaying) } else if isPlaying { sync.rate = r }
        let g = wanted.value
        q.async { [self] in pump(g) }
    }

    func cancelSeeks() { wanted.bump() }

    func seek(to seconds: Double, completion: @escaping (Bool) -> Void) {
        let wasPlaying = isPlaying
        sync.rate = 0
        go(to: seconds) { [weak self] ok in
            guard let self else { return }
            if wasPlaying && self.isPlaying {
                if let s = self.sound { self.q.async { s.seekLanded(rate: self.rate) } }
                else { self.sync.setRate(self.rate, time: self.sync.currentTime()) }
            }
            completion(ok)
        }
    }

    /// One frame forward or back from the picture on screen.
    func step(_ n: Int) {
        let now = sync.currentTime().seconds
        let onScreen = q.sync { shown.last { $0.at <= now + 0.001 }?.pts } ?? now
        seek(to: onScreen - start + Double(n) * frameDuration + frameDuration * 0.5) { _ in }
    }

    func teardown() {
        pause()
        wanted.bump()
        q.async { [self] in hardware = nil; index?.cancel(); if let t = shrink { VTPixelTransferSessionInvalidate(t); shrink = nil } }
        display.sampleBufferRenderer.stopRequestingMediaData()
        sound?.stop()
    }

    // MARK: dragging

    // Dragging the seek bar (PlayerView, for files with no frame index: TS, AVI, VOB…). Before, every move was a full
    // seek (keyframe, then decode on to the exact frame) that the next move cut short, so a 4K HEVC drag showed nothing
    // until the pointer stopped. Now the pictures come from this player's own decoder, so a drag holds no memory beyond
    // playing: a jump shows the keyframe before the pointer, decoded alone; while the pointer is still, or moves on
    // within reach, decoding carries on toward the exact frame (SD MPEG-2 and H.264 keep up with a drag that way). A
    // picture being decoded is finished even when the pointer has moved on, then the newest position is taken.
    private let aim = Locked<(t: Double, n: Int)?>(nil)     // newest pointer position (stream seconds) and its number; main writes
    private var scrubGen: Int?                               // main: the drag's generation (`wanted`) until the next seek
    // on q
    private var scrubRunning = false
    private var scrubDone = 0                                // number of the newest position handled
    private var shownKey: Double?                            // the keyframe whose picture is up
    private var shownAt = -Double.infinity                   // time of the picture that is up
    private var chase: (pos: Double, key: Double, goal: Double)?   // decoding on from `key` toward `goal`, the last frame out at `pos`
    private var costKey = 0.02, costFrame = 0.004            // seconds: a jump; one frame decoded on (running means)
    private var slowJumps = 0                                // software jumps over 30 ms: two and H.264/HEVC keyframes go to the hardware
    private var noHardware = false                           // not H.264/HEVC, no hardware decoder, or it failed on this stream
    private var index: FFKeyIndex?                           // long keyframe spacing: every keyframe, read once in the background
    private var stretchKey: Double?                          // the last jump found this keyframe again: the pointer is still in its stretch
    private var hardware: FFKeyVT?                           // made for a drag, dropped 1.5 s after the last jump
    private var release: DispatchWorkItem?
    private var shrink: VTPixelTransferSession?              // drag pictures made small for the preview bubble
    /// The seek bar's preview bubble during a drag (main thread): each drag picture, small. FFThumbnailer would decode
    /// every one again on a second decoder (twice the CPU, and on 4K HEVC some 120 MB that stayed after the drag).
    var onDragPicture: ((CGImage) -> Void)?

    /// One drag position (main thread); `seek` ends the drag and lands on the exact frame. Pause first.
    func scrub(to seconds: Double) {
        let t = start + min(max(0, seconds), max(0, duration - 0.001))
        let g: Int
        if let s = scrubGen { g = s } else { g = wanted.bump(); scrubGen = g }       // stops a pump or seek under way
        sync.setRate(0, time: CMTime(seconds: t, preferredTimescale: 90000))       // the clock (and the time shown) follows the pointer
        aim.value = (t, (aim.value?.n ?? 0) + 1)
        q.async { [self] in if !scrubRunning { scrubLoop(g) } }
    }

    /// Worth decoding on from the chase to `a` rather than jumping: ahead, and short of where the chase set out for
    /// (a jump already showed that keyframe; the pointer holding or edging along must not restart it), or past it
    /// with no keyframe known in between and the extra frames costing less than two jumps.
    private func reachable(_ c: (pos: Double, key: Double, goal: Double), _ a: Double) -> Bool {
        let fd = video.frameDuration
        guard a >= c.pos - fd * 0.5 else { return false }
        if a <= c.goal + fd * 0.5 { return true }
        if let k = video.key(after: c.key), k <= a { return false }
        // slow to decode (4K): when the keyframe before the pointer is the chase's own, a jump would only start over from
        // it, so decoding on is the way forward (the index knows, once it has read that far)
        if let k = index?.key(atOrBefore: a) { return abs(k.t - c.key) < 0.0005 }
        // until the index has read that far: a jump that found the chase's keyframe again says the stretch is long; the
        // chase notes keyframes as it reads (`key(after:)` above), so it stops at the next one
        if let s = stretchKey, abs(s - c.key) < 0.0005 { return true }
        return (a - max(c.pos, c.goal)) / fd * costFrame <= 2 * costKey
    }

    private func scrubLoop(_ g: Int) {
        scrubRunning = true
        release?.cancel()
        defer {
            scrubRunning = false
            // the hardware session goes soon after the drag (as ScrubEngine's do): its memory is the drag's, not playing's
            let w = DispatchWorkItem { [weak self] in
                guard let self else { return }
                hardware = nil; video.trimPool()
                if let t = shrink { VTPixelTransferSessionInvalidate(t); shrink = nil }
            }
            release = w
            q.asyncAfter(deadline: .now() + 1.5, execute: w)
        }
        while g == wanted.value, let (a, n) = aim.value, n != scrubDone || chase.map({ $0.pos + video.frameDuration * 0.5 < a }) == true {
            if let c = chase, reachable(c, a) { chaseOn(g); continue }
            let t0 = CACurrentMediaTime()
            chase = nil
            if hardware == nil, slowJumps >= 2, !noHardware { hardware = FFKeyVT(video.demux.parameters); noHardware = hardware == nil }
            if let h = hardware, h.failures >= 3 { hardware = nil; noHardware = true }       // not for this stream: software from now on
            let soft = hardware == nil
            guard let (px, k) = video.keyframe(near: a, shown: shownKey, closer: shownAt <= a ? shownAt : nil, at: index?.key(atOrBefore: a), hardware: hardware) else { scrubDone = n; continue }
            let took = CACurrentMediaTime() - t0
            Trace.log(String(format: "scrub jump %.2f → key %.2f %@ %.1f ms%@", a - start, k - start, px == nil ? "same" : "shown", took * 1000, soft ? "" : " hw"))
            if let px {
                costKey = costKey * 0.7 + took * 0.3; show(px, k, g); shownKey = k; stretchKey = nil
                if soft, took > 0.03 { slowJumps += 1 }
            } else {
                stretchKey = k
                // two seconds or more from its keyframe: the spacing is long enough for the index to pay
                if index == nil, a - k > 2, !FFOpen.isRemote(video.url) { index = FFKeyIndex(url: video.url) }
            }
            scrubDone = n
            // the exact frame is further on: decode on from the keyframe, unless the pointer has already moved. Where
            // decoding is slow (4K HEVC: ten threads busy, and the next jump waits for them to stop) only once it rests,
            // unless the jump had nothing new to show (long keyframe spacing): decoding on is all there is then.
            if a > k + video.frameDuration * 0.5 || px == nil, aim.value?.n == n {
                let fd = video.frameDuration
                if slowJumps >= 2, px != nil {
                    q.asyncAfter(deadline: .now() + 0.15) { [self] in
                        guard g == wanted.value, aim.value?.n == n, chase == nil else { return }
                        video.seek(to: k); chase = (k - fd, k, a)
                        if !scrubRunning { scrubLoop(g) }
                    }
                } else { video.seek(to: k); chase = (k - fd, k, a) }
            }
        }
    }

    /// Decodes on toward the newest position: frames before it are decoded for their references only, except one
    /// every 0.1 s on a long run; the frame at it goes up. Returns there, at the end, or when the pointer goes out of reach.
    private func chaseOn(_ g: Int) {
        var lastShow = CACurrentMediaTime()
        while g == wanted.value, let c = chase, let (a, n) = aim.value, reachable(c, a) {
            if c.pos + video.frameDuration * 0.5 >= a { scrubDone = n; return }          // there already
            let t0 = CACurrentMediaTime()
            var frames = 0
            let got = video.next(skip: { [aim] p, d in
                frames += 1
                guard p + d <= (aim.value?.t ?? a) + 0.0005 else { return false }
                return CACurrentMediaTime() - lastShow < 0.1 || p < self.shownAt      // never a step back from the picture that is up
            }, abort: { [self, wanted] in g != wanted.value || aim.value.map { !reachable(c, $0.t) } ?? true })
            Trace.log(String(format: "scrub chase to %.2f got %@ after %d frames %.1f ms", a - start, got.map { String(format: "%.2f", $0.pts - start) } ?? "nil", frames, (CACurrentMediaTime() - t0) * 1000))
            guard let (px, pts, dur) = got else { chase = nil; scrubDone = n; return }   // the end, damage, or out of reach: the loop jumps
            costFrame = costFrame * 0.7 + (CACurrentMediaTime() - t0) / Double(max(1, frames)) * 0.3
            show(px, pts, g); shownKey = nil; lastShow = CACurrentMediaTime()
            chase = (pts, c.key, max(c.goal, a))
            if pts + dur > a, aim.value?.n == n { scrubDone = n; return }
        }
    }

    /// A drag picture, up at once whatever the clock says.
    private func show(_ px: CVPixelBuffer, _ pts: Double, _ g: Int) {
        guard g == wanted.value else { return }
        if !sawHDR, VividRenderer.isHDR(px) { sawHDR = true }
        let px = vivid.process(px)                        // Vivid, as playing pictures get it (on q, like `enqueue`)
        ambientTap?.offer(px)
        var f: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: px, formatDescriptionOut: &f)
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(seconds: pts, preferredTimescale: 90000), decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        guard let f else { return }
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: px, formatDescription: f, sampleTiming: &timing, sampleBufferOut: &sb)
        guard let sb else { return }
        if let a = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true) as? [NSMutableDictionary], let d = a.first {
            d[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        // pictures queued ahead for playing must not show as the clock is moved about
        display.sampleBufferRenderer.flush(removingDisplayedImage: false, completionHandler: nil)
        display.sampleBufferRenderer.enqueue(sb)
        Self.probe?(pts)
        shownAt = pts
        queued = []; shown = [(pts, pts)]
        let size = (w: CVPixelBufferGetWidth(px), h: CVPixelBufferGetHeight(px))
        let bw = min(384, Int(displaySize.width)) & ~1, bh = max(2, bw * Int(displaySize.height) / max(1, Int(displaySize.width))) & ~1
        guard size.w > 0, bw > 0 else { return }
        if shrink == nil { VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &shrink) }
        var small: CVPixelBuffer?, img: CGImage?
        CVPixelBufferCreate(nil, bw, bh, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &small)
        guard let shrink, let small, VTPixelTransferSessionTransferImage(shrink, from: px, to: small) == noErr else { return }
        VTCreateCGImageFromCVPixelBuffer(small, options: nil, imageOut: &img)
        if let img { DispatchQueue.main.async { [weak self] in if g == self?.wanted.value { self?.onDragPicture?(img) } } }
    }

    // MARK: feeding

    private func go(to seconds: Double, completion: ((Bool) -> Void)? = nil) {
        scrubGen = nil
        let g = wanted.bump()
        let target = start + min(max(0, seconds), max(0, duration - 0.001))
        q.async { [self] in
            guard g == wanted.value else { DispatchQueue.main.async { completion?(false) }; return }
            display.sampleBufferRenderer.stopRequestingMediaData()
            flushedGen = -1
            // keep the last picture up until the new one is decoded: removing it showed black through a whole drag
            display.sampleBufferRenderer.flush(removingDisplayedImage: false) { [weak self] in self?.q.async { self?.flushedGen = g } }
            sync.setRate(0, time: CMTime(seconds: target, preferredTimescale: 90000))
            queued = []; shown = []
            chase = nil; shownKey = nil; shownAt = -.infinity; stretchKey = nil
            ended = false
            pumpPending = false
            hideBefore = target
            video.seek(to: target)
            // audio waits (paused) at the exact target until play resumes
            sound?.pause()
            sound?.reset(at: target)
            pump(g)
            if let completion { waitForPicture(g, deadline: CACurrentMediaTime() + 3, completion) }
        }
    }

    private var lead: Int { max(3, Int((0.1 * Double(max(rate, 1)) / frameDuration).rounded(.up))) }

    private func pump(_ g: Int, timer: Bool = false) {
        if timer { pumpPending = false }
        guard g == wanted.value else { return }
        let now = sync.currentTime().seconds
        queued.removeAll { $0 <= now }
        if shown.count > 64 { shown.removeFirst(shown.count - 64) }
        while !ended && queued.count < lead {
            let hide = hideBefore
            var seen = -Double.infinity
            guard let (px, pts, dur) = video.next(skip: { p, d in seen = max(seen, p + d); return p + d <= hide + 0.0005 },
                                                  abort: { [wanted] in g != wanted.value })
            else {
                guard g == wanted.value else { break }
                ended = true
                lastEnd = max(lastEnd, seen)
                dataEnd.value = lastEnd
                // nothing at or after the target (the file stops before its stated length): show the last picture
                if targetQueuedGen != g && lastEnd > start && hideBefore > lastEnd - 0.001 {
                    let back = lastEnd - frameDuration * 1.5
                    hideBefore = back
                    video.seek(to: back)
                    ended = false
                    continue
                }
                break
            }
            lastEnd = max(lastEnd, pts + dur)
            enqueue(px, pts, dur, g)
        }
        // playing, not only while the clock runs: after Play the clock starts once the sound is heard
        // (a quarter second later), and a pump that waited for it would never come back
        if (sync.rate > 0 || isPlaying) && !pumpPending && !ended {
            pumpPending = true
            let wait = Double(max(1, lead / 2)) * frameDuration / Double(max(sync.rate, rate, 0.25))
            q.asyncAfter(deadline: .now() + wait) { [weak self] in self?.pump(g, timer: true) }
        }
    }

    private let vivid = VividRenderer()
    /// Ambient mode's copy of the pictures (set by the player; cheap while ambient mode is off).
    var ambientTap: AmbientTap?
    /// A PQ or HLG picture has gone through (the HUD names the mode "HDR: …" only then).
    private(set) var sawHDR = false
    private func enqueue(_ px: CVPixelBuffer, _ pts: Double, _ dur: Double, _ g: Int) {
        if !sawHDR, VividRenderer.isHDR(px) { sawHDR = true }
        let px = vivid.process(px)                        // Vivid HDR (a no-op otherwise)
        ambientTap?.offer(px)
        var f: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: px, formatDescriptionOut: &f)
        // the first picture after a seek can start a little before the target: show it at the target
        let t = targetQueuedGen == g ? pts : max(pts, hideBefore)
        var timing = CMSampleTimingInfo(duration: CMTime(seconds: dur, preferredTimescale: 90000),
                                        presentationTimeStamp: CMTime(seconds: t, preferredTimescale: 90000), decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        guard let f else { return }
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: px, formatDescription: f, sampleTiming: &timing, sampleBufferOut: &sb)
        guard let sb else { return }
        FrameStats.note(late: sync.rate > 0 && t < sync.currentTime().seconds)
        display.sampleBufferRenderer.enqueue(sb)
        Self.probe?(pts)
        queued.append(t)
        shown.append((t, pts))
        targetQueuedGen = g
    }

    private func waitForPicture(_ g: Int, deadline: Double, _ completion: @escaping (Bool) -> Void) {
        guard g == wanted.value else { DispatchQueue.main.async { completion(false) }; return }
        let done: Bool
        if #available(macOS 14.4, *) {
            done = flushedGen == g && targetQueuedGen == g && display.sampleBufferRenderer.displayedPixelBuffer() != nil
        } else { done = targetQueuedGen == g && flushedGen == g }
        if done || ended || CACurrentMediaTime() > deadline {
            DispatchQueue.main.async { completion(true) }
            return
        }
        q.asyncAfter(deadline: .now() + 0.004) { [weak self] in self?.waitForPicture(g, deadline: deadline, completion) }
    }
}


// MARK: - Sound only

/// Files with no pictures (MP3, M4A, FLAC, Opus, Ogg, APE, DTS…; also the ones macOS could play, for a speed change with no gap): FFAudio through the same audio output, clocked by a
/// render synchronizer with no renderers so the seek bar and speed work as for video.
final class FFAudioPlayback: Playback {
    private let source: FFAudio                    // keeps its demuxer
    private let sound: SyncedAudio
    private let sync = AVSampleBufferRenderSynchronizer()
    private let host = CALayer()
    private var endTimer: Timer?
    private(set) var isPlaying = false
    private var rate: Float = 1
    let duration: Double
    let start: Double
    var onEnd: (() -> Void)?
    var layer: CALayer { host }
    var isSuspended: Bool { false }
    func suspend() {}

    /// Opens and probes the file off the main thread.
    static func open(_ url: URL, audioIndex: Int? = nil, trackID: Int32? = nil) -> (FFDemux, FFAudio)? {
        guard let d = FFDemux(url: url, type: AVMEDIA_TYPE_AUDIO, nth: audioIndex, streamID: trackID), let a = FFAudio(parameters: d.parameters, feed: d) else { return nil }
        return (d, a)
    }

    init?(demux d: FFDemux, audio a: FFAudio) {
        guard let s = SyncedAudio(source: a, sync: sync) else { return nil }
        source = a
        sound = s
        start = d.startSeconds
        duration = d.duration
        sync.setRate(0, time: CMTime(seconds: start, preferredTimescale: 1_000_000_000))
        // queued on the audio queue now, so a seek made right after opening (resuming) lands after it
        sound.reset(at: start)
    }

    var currentSeconds: Double { max(0, sync.currentTime().seconds - start) }
    var volume: Float { get { sound.volume } set { sound.volume = newValue } }
    var isMuted: Bool { get { sound.isMuted } set { sound.isMuted = newValue } }
    /// Where the sound really stops: the stated length, or sooner when the file is cut short.
    private var end: Double { min(duration > 0 ? duration : .infinity, source.soundEnd.value - start) }

    // SyncedAudio queues every call on its own queue in order, so a play always follows the reset before it

    func play(rate r: Float) {
        rate = r
        if currentSeconds >= end - 0.05 { seek(to: 0) { _ in } }
        isPlaying = true
        endTimer = endWatch(replacing: endTimer, end: { $0.end }, steer: { $0.sound.steer(rate: $0.rate) })
        sound.play(rate: r)
    }

    func pause() {
        isPlaying = false
        sound.cancelClock()
        sync.rate = 0
        sound.pause()
        endTimer?.invalidate()
    }

    func setRate(_ r: Float) {
        rate = r
        sound.setRate(r, playing: isPlaying)
    }

    func cancelSeeks() {}

    func seek(to seconds: Double, completion: @escaping (Bool) -> Void) {
        let wasPlaying = isPlaying
        sound.cancelClock()
        let target = start + min(max(0, seconds), max(0, (duration > 0 ? duration : seconds) - 0.001))
        sync.setRate(0, time: CMTime(seconds: target, preferredTimescale: 1_000_000_000))
        sound.pause()
        sound.reset(at: target)
        if wasPlaying { sound.play(rate: rate) }
        DispatchQueue.main.async { completion(true) }
    }

    func teardown() {
        pause()
        sound.stop()
    }
}

// MARK: - Preview pictures

/// Thumbnails for the seek bar from FFmpeg-only files: the keyframe before the asked-for time, scaled by
/// a VideoToolbox pixel transfer. Same rules as Thumbnailer: latest request only, a few cached, all
/// released after a few idle seconds.
final class FFThumbnailer: PreviewSource {
    private let url: URL
    private let q = DispatchQueue(label: "ffwd.ff.thumbs", qos: .userInitiated)
    private let targetWidth: Int
    // on q
    private var video: FFVideo?
    private var transfer: VTPixelTransferSession?
    private var cache: [Int: CGImage] = [:]
    private var order: [Int] = []
    private var wanted: (Double, (CGImage, Int) -> Void)?
    private var busy = false
    private var idle: DispatchWorkItem?
    var spacing: Double = 0

    init(url: URL, width: Int = 384) { self.url = url; targetWidth = width }

    deinit { if let t = transfer { VTPixelTransferSessionInvalidate(t) } }

    func request(seconds t: Double, _ done: @escaping (CGImage, Int) -> Void) {
        let gap = spacing
        q.async { [self] in
            let k = key(t)
            if let k, let img = cache[k] { DispatchQueue.main.async { done(img, k) }; return }
            wanted = (t, done)
            if !busy { busy = true; q.async { [self] in next(gap) } }   // a later block, so waiting requests replace `wanted` first (see Thumbnailer)
        }
    }

    /// The keyframe's time in ms, when the demuxer's index already knows it.
    private func key(_ t: Double) -> Int? {
        guard let v = video else { return nil }
        let s = v.demux.avStream
        let ts = Int64((v.demux.startSeconds + t) / av_q2d(v.demux.timeBase))
        guard let e = avformat_index_get_entry_from_timestamp(s, ts, AVSEEK_FLAG_BACKWARD) else { return nil }
        return Int(Double(e.pointee.timestamp) * av_q2d(v.demux.timeBase) * 1000)
    }

    private func next(_ gap: Double) {
        guard let (t, done) = wanted else { busy = false; scheduleIdle(); return }
        wanted = nil
        busy = true
        if video == nil { video = FFVideo(url: url, threads: false) }
        if let v = video {
            v.seek(to: v.demux.startSeconds + t)
            // streaming (cached-only): a seek into bytes not fetched fails and the demuxer goes on from where it was, so a
            // picture far from the time is not the one asked for
            if let (px, pts, _) = v.next(), url.fragment != FFOpen.offlineMark || abs(pts - v.demux.startSeconds - t) < 12, let img = image(px, v) {
                let k = key(t) ?? Int(pts * 1000)
                cache[k] = img
                if let i = order.firstIndex(of: k) { order.remove(at: i) }
                order.append(k)
                while order.count > 24 { cache[order.removeFirst()] = nil }
                DispatchQueue.main.async { done(img, k) }
            }
        }
        if gap > 0 { q.asyncAfter(deadline: .now() + gap) { [self] in next(spacing) } } else { q.async { [self] in next(0) } }
    }

    private lazy var dovi = VividRenderer()            // Dolby Vision converted here: mapped as on screen (DoviMapper.mark)
    private func image(_ px: CVPixelBuffer, _ v: FFVideo) -> CGImage? {
        let px = DoviMapper.marked(px) ? dovi.process(px, to: .init(edr: false, peak: 203)) : px
        let w = min(targetWidth, Int(v.displaySize.width)) & ~1
        let h = (w * Int(v.displaySize.height) / max(1, Int(v.displaySize.width))) & ~1
        if transfer == nil { VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer) }
        var out: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &out)
        guard let t = transfer, let out, VTPixelTransferSessionTransferImage(t, from: px, to: out) == noErr else { return nil }
        var img: CGImage?
        VTCreateCGImageFromCVPixelBuffer(out, options: nil, imageOut: &img)
        return img
    }

    private func scheduleIdle() {
        idle?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, !self.busy else { return }
            self.video = nil
            if let t = self.transfer { VTPixelTransferSessionInvalidate(t) }
            self.transfer = nil
            self.cache = [:]; self.order = []
        }
        idle = w
        q.asyncAfter(deadline: .now() + 4, execute: w)
    }
}

/// One exact picture for a screenshot: seeks to the keyframe before `t`, then decodes forward to the frame
/// shown at `t`, and returns it at the video's own size (its square-pixel display size). Off the main thread.
enum FFStill {
    /// `vividOnly`: the picture tone-mapped as Vivid does for an SDR screen, or nil if the video isn't PQ/HLG.
    /// The frame on screen at `t` through the hardware decoder and the player's own table: the fallback for a Dolby Vision
    /// file FFmpeg can't read. Its pictures carry the RPU only as an attachment for the screen, so profile 5 comes out as its
    /// raw IPT here (FFmpeg applies the RPU since 2026-12-17). Decodes from the keyframe to the frame, showing only that one;
    /// nil if the decoder refuses it.
    static func frame(index: MediaIndex, at t: Double, vividOnly: Bool = false) -> CGImage? {
        let d = index.frame(at: t), k = index.gopStart(for: d)
        guard d - k < 2000, let s = index.makeSession(realTime: false) else { return nil }
        defer { VTDecompressionSessionInvalidate(s) }
        final class Box { var px: CVPixelBuffer? }
        let box = Box()
        for i in k...d {
            guard let sb = index.sampleBuffer(i) else { continue }
            let flags: VTDecodeFrameFlags = i == d ? [] : [._DoNotOutputFrame]
            VTDecompressionSessionDecodeFrame(s, sampleBuffer: sb, flags: flags, infoFlagsOut: nil) { st, _, img, _, _ in
                if i == d, st == noErr, let img { box.px = img }
            }
        }
        VTDecompressionSessionWaitForAsynchronousFrames(s)
        guard let px = box.px else { return nil }
        let sz = CMVideoFormatDescriptionGetPresentationDimensions(index.format, usePixelAspectRatio: true, useCleanAperture: false)
        return image(px, width: Int(sz.width.rounded()), height: Int(sz.height.rounded()), vividOnly: vividOnly)
    }

    /// Dolby Vision as described to the hardware decoder (MP4 dvh1/dvhe, Matroska profile 5).
    static func isDolbyVision(_ f: CMFormatDescription) -> Bool {
        let t = CMFormatDescriptionGetMediaSubType(f)
        return t == 0x64766831 || t == 0x64766865
    }

    /// `threads: false` for a background still (Now Playing artwork): frame threading on a 4K file allocates and frees
    /// ~400 MB of per-thread buffers that malloc then keeps (measured 2026-12-21: footprint 624 → see NowPlaying).
    static func frame(url: URL, at t: Double, vividOnly: Bool = false, threads: Bool = true) -> CGImage? {
        guard let v = FFVideo(url: url, threads: threads), v.supported else { return nil }
        let want = v.demux.startSeconds + max(0, t)
        v.seek(to: want)
        // the picture on screen at `t` is the last one that starts at or before it (the next one isn't up yet)
        var last: CVPixelBuffer?
        var n = 0
        while n < 20_000, let (px, pts, _) = v.next() {
            n += 1
            if pts > want + 0.002 { if last == nil { last = px }; break }
            last = px
        }
        guard let px = last else { return nil }
        return image(px, width: Int(v.displaySize.width), height: Int(v.displaySize.height), vividOnly: vividOnly)
    }

    /// A decoded picture as a screenshot at `width`×`height`: Vivid's SDR mapping first when `vividOnly` (nil for an SDR picture).
    static func image(_ px: CVPixelBuffer, width: Int, height: Int, vividOnly: Bool) -> CGImage? {
        var px = px
        if !vividOnly, DoviMapper.marked(px) {      // Dolby Vision converted here: FFWD's mapping, as on screen (DoviMapper.mark)
            px = VividRenderer().process(px, to: .init(edr: false, peak: 203))
        }
        if vividOnly {
            guard VividRenderer.isHDR(px) else { return nil }
            px = VividRenderer().process(px, to: .init(edr: false, peak: 203))
            guard !VividRenderer.isHDR(px) else { return nil }
        }
        let w = max(2, width) & ~1, h = max(2, height) & ~1
        var session: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session)
        var out: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &out)
        defer { if let session { VTPixelTransferSessionInvalidate(session) } }
        guard let session, let out, VTPixelTransferSessionTransferImage(session, from: px, to: out) == noErr else { return nil }
        var img: CGImage?
        VTCreateCGImageFromCVPixelBuffer(out, options: nil, imageOut: &img)
        return img
    }
}

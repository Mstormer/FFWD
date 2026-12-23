import AVFoundation
import CFFmpeg

// A film for AirPlay, whatever container it is in: what its picture is, where it can be cut, its sound and its clock.
// `AirMaker` makes the picture's pieces from it and `AirStream` the rest.

struct AirVideo {
    enum Codec: Equatable { case h264, hevc, other(String) }     // other: the name shown to the user
    var codec: Codec
    var format: CMVideoFormatDescription?                        // the file's own colours, never DisplayTone's; nil: can't be copied
    var coded: CMVideoDimensions
    var display: CGSize                                          // square pixels
    var fps: Double                                              // always > 0; 30 when unknown
    var interlaced: Bool
    var rotated: Bool
    var doviProfile: Int?

    /// `f` where it can be a frame rate, else 30.
    static func rate(_ f: Double) -> Double { f.isFinite && f > 0 && f < 1000 ? f : 30 }
}

/// A place a decoder can start. `time` in the table's timescale, exact.
struct AirCut { var time: Int64; var place: Int64 }              // place: byte position, table index or container time; the source's own
struct AirPicture { var pts, dts, dur: Int64; var sync: Bool; var bytes: UnsafeRawBufferPointer }
final class AirPictures {
    let list: [AirPicture]
    private let keeping: Any?
    /// `keeping`: whatever the bytes point into.
    init(_ list: [AirPicture], keeping: Any?) { self.list = list; self.keeping = keeping }
}

enum AirFault: Error {
    case cancelled, unreadable, tooLarge
    case changed                                                 // parameter sets or timing the copy can't carry: convert instead
}

/// What AirCopy needs. nil on a source whose video can't be copied. All times are the container's own, unshifted.
protocol AirCopyTable: AnyObject {
    var timescale: Int32 { get }
    var first: Int64 { get }                                     // the first shown picture (`AirSource.first`, exact): item time 0
    var cuts: [AirCut] { get }                                   // rising, at least one; the first piece starts at `first` whatever its cut says
    var end: Int64 { get }                                       // end of the last picture
    var deepest: Int64 { get }                                   // most a dts lies before `first`, 0 or more; decides `lead`
    func bytes(ofPiece n: Int) -> Int                            // exact, or an upper bound: as sent, so FragmentedMP4.overhead and 16 a picture too
    /// Decode order. dts of the first picture == dts + durations of the piece before, for every n.
    func pictures(_ n: Int, stop: () -> Bool) -> Result<AirPictures, AirFault>
}

/// What isn't sent: a film over 48 h, or a piece over 10 minutes or 512 MB (all of it is held in memory, its sound too, and an 'mdat'
/// states its size in 32 bits).
enum AirLimit { static let film = 48.0 * 3600, piece = 600.0, bytes = 512 << 20 }

struct AirSoundTrack {
    var codec: AVCodecID; var extra: Data?
    var hz, channels, blockAlign, bitRate, bits: Int
    var name, language: String; var isDefault: Bool
    var delay: Double                                            // seconds the decoded sound runs behind its packets' times
}
/// One track's packets in item time. One thread at a time.
protocol AirPackets: AnyObject {
    /// `next` gives false, and reads the file no further, once nothing before this is left: a track that is silent for an hour, or has
    /// ended, must not have the rest of the film read for it. After that false, a `seek` starts it again.
    var until: Double { get set }
    /// Nobody waits any more: what is being read for this reader ends within a moment, also one waiting for the network. nil after use.
    var stop: (() -> Bool)? { get set }
    /// The last `next` or `seek` ended because reading failed or was stopped, not because there was nothing more. A `seek` tries again.
    var broken: Bool { get }
    func seek(_ item: Double)                                    // at or before
    /// ADTS headers already stripped. false: the end, or stopped.
    func next(_ body: (_ item: Double, _ bytes: UnsafeRawBufferPointer) -> Void) -> Bool
}

extension AirPackets {                                           // a reader that knows no limit and never waits
    var until: Double { get { .infinity } set {} }
    var stop: (() -> Bool)? { get { nil } set {} }
    var broken: Bool { false }
}

/// Thread-safe. Everything but the readers is fixed at open.
protocol AirSource: AnyObject {
    var url: URL { get }
    var video: AirVideo { get }
    var zero: Double { get }                                     // FFWD's film time 0, in container seconds
    var first: Double { get }                                    // the first shown picture, in container seconds
    var duration: Double { get }                                 // from `first`
    var copy: AirCopyTable? { get }
    var sounds: [AirSoundTrack] { get }                          // empty when `mkv` is there: AirSound reads that one's tracks itself
    var chapters: [Chapter] { get }                              // FFWD film time
    var mkv: MKVFile? { get }                                    // only AirMKVTable; AirSound then keeps today's code path
    var index: MediaIndex? { get }
    func packets(track: Int) -> AirPackets?                      // a new reader; nil for AirMKVTable
    func close()                                                 // any thread; waiting reads fail
}

/// Any MKV on disk, copyable or not (`copy` is nil for VP9 and the like). Its whole table is read at once and samples come straight
/// from the file's mapping.
final class AirMKVTable: AirSource {
    let url: URL, video: AirVideo, zero: Double, first: Double, duration: Double
    let copy: AirCopyTable?
    let sounds: [AirSoundTrack] = []
    let file: MKVFile, index: MediaIndex?
    var mkv: MKVFile? { file }
    var chapters: [Chapter] { file.chapters }

    init?(url: URL) {
        guard let m = MKVFile(url: url), let v = m.video else { return nil }
        let index = MediaIndex(mkv: m)
        self.url = url; file = m; self.index = index
        let avc = v.codecID == "V_MPEG4/ISO/AVC", hevc = v.codecID == "V_MPEGH/ISO/HEVC"
        var format: CMVideoFormatDescription?
        // not index.format: that one is retagged for this Mac's screen (DisplayTone), and the TV should see the file's own colours
        if avc || hevc, !v.encoded, v.doviProfile != 5, let head = index?.samples.first(where: \.sync), let plain = MKVCodecs.videoFormat(v) {
            format = MKVCodecs.inBandHEVC(plain, first: UnsafeRawBufferPointer(start: m.base + Int(head.offset), count: Int(head.size)))
        }
        let table = index.flatMap { AirMKVCopy($0, m) }
        copy = format == nil ? nil : table
        if let index {
            // FFWD's own zero is the first picture too, so item time and film time are the same here
            first = Double(index.startPTS) / Double(index.timescale); zero = first
            duration = table.map { Double($0.end - $0.first) / Double($0.timescale) } ?? index.duration
        } else {
            // FFmpeg plays these at home (MPEG-2, MPEG-4…), and counts from the stream's start: its zero, and the picture it shows first
            let ff = FFVideo(url: url, threads: false), start = ff?.demux.startSeconds ?? 0
            let shown = ff?.next()?.1 ?? start
            zero = start; first = shown
            // the header's length can be the last time instead, in a part cut out with its times kept
            let step = m.frameStep(v) > 0 ? m.frameStep(v) : Int64((ff?.frameDuration ?? 0) * 1e9 / Double(max(1, m.timecodeScale)))
            let last = m.packets[v.number].flatMap { p in p.indices.map { p[$0].pts &+ (p[$0].duration > 0 ? Int64(p[$0].duration) : step) }.max() }.map(m.seconds)
            duration = last.map { $0 - shown }.flatMap { $0 > 0 && $0 < m.duration ? $0 : nil } ?? m.duration
        }
        var fps = v.defaultDuration > 0 ? 1e9 / Double(v.defaultDuration) : 0
        if fps == 0, let index, duration > 0 { fps = Double(index.samples.count) / duration }
        let shown = format.map { CMVideoFormatDescriptionGetPresentationDimensions($0, usePixelAspectRatio: true, useCleanAperture: false) }
        video = AirVideo(codec: avc ? .h264 : hevc ? .hevc : .other(MediaInfo.mkvCodec(v.codecID)), format: format,
                         coded: format.map(CMVideoFormatDescriptionGetDimensions) ?? CMVideoDimensions(width: Int32(clamping: v.width), height: Int32(clamping: v.height)),
                         display: shown ?? CGSize(width: v.displayWidth > 0 ? v.displayWidth : v.width, height: v.displayHeight > 0 ? v.displayHeight : v.height),
                         fps: AirVideo.rate(fps), interlaced: false,       // not looked at yet: interlaced MKV is still copied
                         rotated: false, doviProfile: v.doviProfile)
    }

    func packets(track: Int) -> AirPackets? { nil }
    func close() {}                                                        // reads are memory, there is nothing to wake
}

/// The copy's table of a Matroska file: `MediaIndex`'s samples, in pieces.
private final class AirMKVCopy: AirCopyTable {
    let timescale: Int32, first: Int64, end: Int64, deepest: Int64, cuts: [AirCut]
    private let samples: [Sample], mkv: MKVFile                 // decode order; the mapping every sample points into

    init?(_ index: MediaIndex, _ m: MKVFile) {
        let s = index.samples, ts = Int64(index.timescale), p0 = index.startPTS
        let end = s.reduce(Int64.min) { max($0, $1.pts + $1.dur) }
        guard end > p0 else { return nil }
        // Pieces start where a decoder can, at least 4 s apart; a scrap at the end goes with the piece before it.
        var cuts = [0]
        for k in s.indices where s[k].sync && s[k].pts - s[cuts[cuts.count - 1]].pts >= 4 * ts { cuts.append(k) }
        if cuts.count > 1, end - s[cuts[cuts.count - 1]].pts < ts { cuts.removeLast() }
        // a damaged time makes a piece hours long
        let starts = cuts.enumerated().map { $0 == 0 ? 0 : Double(s[$1].pts - p0) / Double(ts) } + [Double(end - p0) / Double(ts)]
        guard starts[starts.count - 1] < AirLimit.film, zip(starts.dropFirst(), starts).allSatisfy({ $0 - $1 < AirLimit.piece }),
              zip(cuts, cuts.dropFirst() + [s.count]).allSatisfy({ a, b in (a..<b).reduce(0) { $0 + Int(s[$1].size) } < AirLimit.bytes }) else { return nil }
        timescale = index.timescale; first = p0; self.end = end; samples = s; mkv = m
        deepest = -s.reduce(Int64(0)) { min($0, $1.dts - p0) }
        self.cuts = cuts.map { AirCut(time: s[$0].pts, place: Int64($0)) }
    }

    private func range(_ n: Int) -> Range<Int> { Int(cuts[n].place)..<(n + 1 < cuts.count ? Int(cuts[n + 1].place) : samples.count) }

    func bytes(ofPiece n: Int) -> Int { range(n).reduce(FragmentedMP4.overhead) { $0 + Int(samples[$1].size) + 16 } }

    func pictures(_ n: Int, stop: () -> Bool) -> Result<AirPictures, AirFault> {
        guard cuts.indices.contains(n) else { return .failure(.unreadable) }
        return .success(AirPictures(range(n).map { k in
            let s = samples[k]
            return AirPicture(pts: s.pts, dts: s.dts, dur: s.dur, sync: s.sync, bytes: .init(start: mkv.base + Int(s.offset), count: Int(s.size)))
        }, keeping: mkv))
    }
}

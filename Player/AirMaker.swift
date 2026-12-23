import AVFoundation

/// The bytes of a piece, the only maker of its stream. Thread-safe; blocks.
protocol AirMaker: AnyObject {
    var codecs: String { get }                                   // "avc1…", "hvc1…"
    var range: String { get }                                    // SDR | PQ | HLG
    var size: CGSize { get }; var fps: Double { get }            // written as RESOLUTION and FRAME-RATE
    var starts: [Double] { get }                                 // item time of each piece, starts[0] == 0, then the end
    var lead: Int { get }                                        // whole seconds; media time = item time + lead
    var rate: AirStream.Rate { get }
    var live: Bool { get }                                       // answers go out as they are made
    var initSegment: Data { get }
    /// Whole moof+mdat fragments, in order. Same pictures, times and parameter sets for every request order.
    func piece(_ n: Int, stop: Locked<Bool>, _ out: (Data) -> Void) -> Result<Void, AirFault>
    func close()
    /// Called once, from any thread, when it can't keep up with the film. AirCopy never calls it.
    var onSlow: (() -> Void)? { get set }
}
extension AirMaker { var onSlow: (() -> Void)? { get { nil } set {} } }

/// The file's own picture, untouched, cut where a decoder can start. Nothing is kept between pieces, so each is byte for byte the same
/// whatever order they are asked for. Calls `out` once a piece.
///
/// Times: everything is shifted by the same whole seconds (`lead`) less the first picture's time, so decode times are never negative and
/// the player's time 0 is the first picture.
final class AirCopy: AirMaker {
    let codecs: String, range: String, size: CGSize, fps: Double, starts: [Double], lead: Int, initSegment: Data
    let rate: AirStream.Rate
    let live = false
    private let table: AirCopyTable, shift: Int64
    private let closed = Locked(false)

    init?(_ source: AirSource) {
        guard let t = source.copy, let format = source.video.format, let entry = FragmentedMP4.numbered(format), t.timescale > 0, !t.cuts.isEmpty, t.end > t.first,
              let codec = AirStream.codec(format, fps: source.video.fps) else { return nil }
        let ts = Int64(t.timescale)
        // One second is more than any stream reorders its pictures by, but the file's times decide
        let lead = max(1, (t.deepest + ts - 1) / ts)
        table = t; shift = lead * ts - t.first; self.lead = Int(lead)
        starts = t.cuts.enumerated().map { $0 == 0 ? 0 : Double($1.time - t.first) / Double(ts) } + [Double(t.end - t.first) / Double(ts)]
        codecs = codec; range = AirStream.range(format); fps = source.video.fps
        size = CMVideoFormatDescriptionGetPresentationDimensions(format, usePixelAspectRatio: true, useCleanAperture: false)
        initSegment = FragmentedMP4.initSegment(entry: entry, video: CMVideoFormatDescriptionGetDimensions(format), display: size, timescale: Int(ts))
        var rate = AirStream.Rate()
        for n in t.cuts.indices { rate.add(t.bytes(ofPiece: n), starts[n + 1] - starts[n]) }
        self.rate = rate
    }

    func piece(_ n: Int, stop: Locked<Bool>, _ out: (Data) -> Void) -> Result<Void, AirFault> {
        guard n >= 0, n + 1 < starts.count else { return .failure(.unreadable) }
        return table.pictures(n, stop: { stop.value || closed.value }).flatMap { p in
            // a time the boxes can't hold would come out as another one: the copy doesn't fit
            guard let first = p.list.first, first.dts >= -shift, p.list.allSatisfy({ $0.dts < Int64.max / 4 && $0.pts < Int64.max / 4 && $0.dur > 0 && abs($0.pts - $0.dts) < 1 << 31 && $0.dur < 1 << 32 }) else { return .failure(.changed) }
            out(FragmentedMP4.segment(p.list.map { .init(dts: $0.dts + shift, pts: $0.pts + shift, dur: $0.dur, sync: $0.sync, bytes: $0.bytes) }, number: n + 1))
            withExtendedLifetime(p) {}                           // its bytes were read just now
            return .success(())
        }
    }

    func close() { closed.value = true }
}

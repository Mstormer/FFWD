import AVFoundation
import CFFmpeg

/// What a converted picture is tagged with. `mastering`, `light`: HDR10's, as CoreVideo has them (big-endian ST 2086 and CTA-861.3).
struct AirColour { var primaries, transfer, matrix: CFString; var mastering, light: Data? }

/// Decoded pictures in display order, container seconds. One queue only.
protocol AirReader: AnyObject {
    var size: CGSize { get }; var deep: Bool { get }; var colour: AirColour { get }; var fps: Double { get }
    /// The next picture out is the one on screen at `t`, even if it began earlier (the film's first one when none did). No seek when `t` is
    /// where it stopped. false: aborted, or no picture there at all.
    func seek(to t: Double, abort: () -> Bool) -> Bool
    /// nil: the end, or aborted. Times rise from one picture to the next.
    func next(abort: () -> Bool) -> (px: CVPixelBuffer, pts: Double)?
}

/// `FFVideo`'s pictures for a TV, in hardware or software as it sees fit.
final class FFPictures: AirReader {
    typealias Picture = (px: CVPixelBuffer, pts: Double)
    let size: CGSize, deep: Bool, colour: AirColour, fps: Double
    private let video: FFVideo, begin: Double
    private var queue: [Picture] = []                            // to give out before the decoder's next
    private var recent: [Picture] = []                           // the decoder's last two, in order; empty: it stands nowhere known
    private var last = -Double.infinity                          // the last time out of the decoder, or passed over
    private var ended = false
    private var tail: Picture?                                   // the film's last picture, once a seek past it has found nothing later

    init?(url: URL) {
        guard !FFOpen.isRemote(url), let v = FFVideo(url: url, forTV: true), v.supported, let p = v.next() else { return nil }
        video = v
        size = v.displaySize; fps = AirVideo.rate(1 / v.frameDuration); begin = v.demux.startSeconds
        let type = CVPixelBufferGetPixelFormatType(p.0)
        deep = type == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange || type == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        colour = Self.colour(p.0)
        guard size.width >= 1, size.height >= 1 else { return nil }
        last = p.1; recent = [(p.0, p.1)]
    }

    /// The picture's own tags where a TV knows them, else BT.709: the encoder takes nothing outside these lists.
    private static func colour(_ px: CVPixelBuffer) -> AirColour {
        func tag(_ k: CFString, _ known: [CFString], _ other: CFString) -> CFString {
            let v = CVBufferCopyAttachment(px, k, nil) as? String
            return known.first { $0 as String == v } ?? other
        }
        return AirColour(primaries: tag(kCVImageBufferColorPrimariesKey, [kCVImageBufferColorPrimaries_ITU_R_709_2, kCVImageBufferColorPrimaries_EBU_3213, kCVImageBufferColorPrimaries_SMPTE_C,
                                                                          kCVImageBufferColorPrimaries_P3_D65, kCVImageBufferColorPrimaries_ITU_R_2020], kCVImageBufferColorPrimaries_ITU_R_709_2),
                         transfer: tag(kCVImageBufferTransferFunctionKey, [kCVImageBufferTransferFunction_ITU_R_709_2, kCVImageBufferTransferFunction_SMPTE_240M_1995, kCVImageBufferTransferFunction_ITU_R_2020,
                                                                           kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, kCVImageBufferTransferFunction_ITU_R_2100_HLG], kCVImageBufferTransferFunction_ITU_R_709_2),
                         matrix: tag(kCVImageBufferYCbCrMatrixKey, [kCVImageBufferYCbCrMatrix_ITU_R_709_2, kCVImageBufferYCbCrMatrix_ITU_R_601_4, kCVImageBufferYCbCrMatrix_SMPTE_240M_1995,
                                                                    kCVImageBufferYCbCrMatrix_ITU_R_2020], kCVImageBufferYCbCrMatrix_ITU_R_709_2),
                         mastering: CVBufferCopyAttachment(px, kCVImageBufferMasteringDisplayColorVolumeKey, nil) as? Data,
                         light: CVBufferCopyAttachment(px, kCVImageBufferContentLightLevelInfoKey, nil) as? Data)
    }

    func next(abort: () -> Bool) -> Picture? { queue.isEmpty ? pull(abort) : queue.removeFirst() }

    /// The decoder's next picture; one that doesn't come after the one before it is left out.
    private func pull(_ abort: () -> Bool, skip: (Double, Double) -> Bool = { _, _ in false }) -> Picture? {
        while !ended {
            guard let p = video.next(skip: skip, abort: abort) else {
                if abort() { recent = [] } else { ended = true }  // stopped halfway: the next seek starts afresh
                return nil
            }
            guard p.pts.isFinite, p.pts > last else { continue }
            last = p.pts
            if recent.count > 1 { recent.removeFirst() }
            recent.append((p.0, p.pts))
            return recent[recent.count - 1]
        }
        return nil
    }

    func seek(to t: Double, abort: () -> Bool) -> Bool {
        queue = []
        guard t.isFinite, !abort() else { return false }
        if let e = tail, e.pts <= t { queue = [e]; recent = [e]; last = e.pts; ended = true; return true }
        // it stands there already, or a little before
        if let a = recent.first, let b = recent.last, a.pts <= t || a.pts <= begin + 0.001, t - b.pts < 2 {
            queue = b.pts <= t ? [b] : recent
            return true
        }
        // A cold decoder needs a run-up: aimed at `t` itself it can give its first picture after it. Further back each time, in the end
        // from the start of the film.
        for back in [0.5, 2, 6, 30, .infinity] {
            let aim = max(begin, t - back)
            for skipping in [true, false] {                      // pictures well before `t` aren't converted, unless one of them is still up at `t`
                var held: Picture?, passed = false
                video.seek(to: aim, abort: abort)
                recent = []; last = -.infinity; ended = false
                while true {
                    guard let p = pull(abort, skip: { at, dur in
                        guard skipping, at + 3 * dur < t else { return false }
                        passed = true; return true
                    }) else {
                        if abort() { recent = []; return false }
                        if let held { tail = held; queue = [held]; return true }
                        break
                    }
                    if p.pts <= t { held = p; continue }
                    if let held { queue = [held, p]; return true }
                    if !passed, aim <= begin { queue = [p]; return true }     // the film's first picture
                    break
                }
                if !passed { break }
            }
            if aim <= begin { break }
        }
        recent = []
        return false
    }
}

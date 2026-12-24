import AppKit
import CFFmpeg

/// Picture subtitles (Blu-ray PGS, DVD VobSub, DVB) in a Matroska track, decoded by FFmpeg when shown (a user's remux
/// listed ten PGS tracks and FFWD could show none, 2026-12-12). Only the cue being shown is decoded and kept, so a film's
/// worth of bitmaps never sits in memory. Display sets can lean on the ones before them (a palette or object update), so
/// a jump decodes from a few packets back.
final class PicSubDecoder {
    struct Shown { let image: CGImage; let rect: CGRect; let canvas: CGSize }   // rect in canvas pixels, top-left origin
    private let mkv: MKVFile
    let track: Int
    private let info: MKVFile.Track
    private(set) var failed = 0                    // pictures that could not be unpacked or decoded, for the bug report
    private let ctx: UnsafeMutablePointer<AVCodecContext>
    private let pkt: UnsafeMutablePointer<AVPacket>
    private var last = -2                          // the packet decoded last
    private var cache: (Int, Shown?) = (-1, nil)
    private let lock = NSLock()

    static func codec(for id: String) -> AVCodecID? {
        switch id {
        case "S_HDMV/PGS": return AV_CODEC_ID_HDMV_PGS_SUBTITLE
        case "S_VOBSUB": return AV_CODEC_ID_DVD_SUBTITLE
        case "S_DVBSUB": return AV_CODEC_ID_DVB_SUBTITLE
        default: return nil
        }
    }

    init?(mkv: MKVFile, track t: MKVFile.Track, width: Int, height: Int) {
        guard let id = Self.codec(for: t.codecID), let codec = avcodec_find_decoder(id),
              let c = avcodec_alloc_context3(codec), let p = av_packet_alloc() else { return nil }
        if let e = t.codecPrivate, !e.isEmpty, e.count <= 1 << 20, let x = av_mallocz(e.count + Int(AV_INPUT_BUFFER_PADDING_SIZE)) {
            e.copyBytes(to: x.assumingMemoryBound(to: UInt8.self), count: e.count)    // VobSub's palette and size, DVB's page ids
            c.pointee.extradata = x.assumingMemoryBound(to: UInt8.self); c.pointee.extradata_size = Int32(e.count)
        }
        c.pointee.width = Int32(clamping: width); c.pointee.height = Int32(clamping: height)
        c.pointee.pkt_timebase = AVRational(num: 1, den: 1000)
        guard avcodec_open2(c, codec, nil) >= 0 else { var cc: UnsafeMutablePointer<AVCodecContext>? = c; avcodec_free_context(&cc); var pp: UnsafeMutablePointer<AVPacket>? = p; av_packet_free(&pp); return nil }
        track = t.number; info = t; ctx = c; pkt = p
        self.mkv = mkv
    }
    deinit { var c: UnsafeMutablePointer<AVCodecContext>? = ctx; avcodec_free_context(&c); var p: UnsafeMutablePointer<AVPacket>? = pkt; av_packet_free(&p) }

    /// The picture of packet `i` of the track (nil: a clearing display set, or nothing decodable).
    func picture(_ i: Int) -> Shown? {
        lock.lock(); defer { lock.unlock() }
        if cache.0 == i { return cache.1 }
        guard let pk = mkv.packets[track], i >= 0, i < pk.count else { return nil }
        var from = i == last + 1 ? i : max(0, i - 4)
        if from != i, from <= last, last < i { from = last + 1 }
        if i != last + 1 { avcodec_flush_buffers(ctx) }
        var out: Shown?
        for j in from...i { out = decode(pk[j]) }
        last = i; cache = (i, out)
        return out
    }

    private func note(_ what: String) {
        failed += 1
        if failed <= 3 { PlaybackProblems.add("subtitle picture, track \(track) (\(info.codecID)): \(what)") }
    }

    private func decode(_ p: MKVFile.Packet) -> Shown? {
        guard var bytes = mkv.frame(p, of: info) else { note("could not be unpacked (\(info.storage))"); return nil }
        let size = bytes.count
        bytes.append(contentsOf: repeatElement(0, count: Int(AV_INPUT_BUFFER_PADDING_SIZE)))
        var sub = AVSubtitle(), got: Int32 = 0
        let r = bytes.withUnsafeMutableBytes { raw -> Int32 in
            pkt.pointee.data = raw.bindMemory(to: UInt8.self).baseAddress; pkt.pointee.size = Int32(size); pkt.pointee.pts = p.pts
            defer { pkt.pointee.data = nil; pkt.pointee.size = 0 }
            return avcodec_decode_subtitle2(ctx, &sub, &got, pkt)
        }
        if r < 0 { note("could not be decoded (\(r))") }
        guard r >= 0, got != 0 else { return nil }
        defer { avsubtitle_free(&sub) }
        let canvas = CGSize(width: max(1, Int(ctx.pointee.width)), height: max(1, Int(ctx.pointee.height)))
        // all rects of the set into one image over their union
        var rects: [UnsafeMutablePointer<AVSubtitleRect>] = []
        for k in 0..<Int(sub.num_rects) { if let r = sub.rects[k], r.pointee.type == SUBTITLE_BITMAP, r.pointee.w > 0, r.pointee.h > 0, r.pointee.w <= 8192, r.pointee.h <= 8192 { rects.append(r) } }
        guard !rects.isEmpty else { return nil }
        let u = rects.map { CGRect(x: Int($0.pointee.x), y: Int($0.pointee.y), width: Int($0.pointee.w), height: Int($0.pointee.h)) }.reduce(CGRect.null) { $0.union($1) }
        let W = Int(u.width), H = Int(u.height)
        guard W > 0, H > 0, W * H <= 8192 * 4096 else { return nil }
        var px = [UInt32](repeating: 0, count: W * H)        // premultiplied BGRA, little-endian
        for r in rects {
            let x0 = Int(r.pointee.x) - Int(u.minX), y0 = Int(r.pointee.y) - Int(u.minY), w = Int(r.pointee.w), h = Int(r.pointee.h)
            guard let idx = r.pointee.data.0, let pal = r.pointee.data.1 else { continue }
            let ls = Int(r.pointee.linesize.0), pal32 = UnsafeRawPointer(pal).assumingMemoryBound(to: UInt32.self)
            let n = max(1, min(256, Int(r.pointee.nb_colors)))
            for y in 0..<h { for x in 0..<w {
                let c = pal32[min(Int(idx[y * ls + x]), n - 1)]               // ARGB in native order
                let a = (c >> 24) & 255
                guard a > 0 else { continue }
                let rr = ((c >> 16) & 255) * a / 255, gg = ((c >> 8) & 255) * a / 255, bb = (c & 255) * a / 255
                px[(y0 + y) * W + x0 + x] = (a << 24) | (rr << 16) | (gg << 8) | bb
            } }
        }
        let data = px.withUnsafeBytes { Data($0) } as CFData
        guard let prov = CGDataProvider(data: data),
              let img = CGImage(width: W, height: H, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                provider: prov, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return Shown(image: img, rect: u, canvas: canvas)
    }
}

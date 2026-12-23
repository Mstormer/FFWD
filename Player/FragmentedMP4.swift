import AVFoundation

/// Fragmented MP4 (CMAF) written by hand: an init segment, and media segments made from any run of samples. Nothing is kept between
/// segments, so one made after a seek is byte for byte the one made in order, and a single EXT-X-MAP fits them all.
enum FragmentedMP4 {
    struct Sample { var dts: Int64, pts: Int64, dur: Int64; var sync: Bool; var bytes: UnsafeRawBufferPointer }

    struct Out {
        var d = Data()
        mutating func u8(_ v: Int) { d.append(UInt8(truncatingIfNeeded: v)) }
        mutating func u16(_ v: Int) { withUnsafeBytes(of: UInt16(truncatingIfNeeded: v).bigEndian) { d.append(contentsOf: $0) } }
        mutating func u32(_ v: Int) { withUnsafeBytes(of: UInt32(truncatingIfNeeded: v).bigEndian) { d.append(contentsOf: $0) } }
        mutating func u64(_ v: Int64) { withUnsafeBytes(of: v.bigEndian) { d.append(contentsOf: $0) } }
        mutating func zero(_ n: Int) { d.append(Data(count: n)) }
        mutating func box(_ t: String, _ body: (inout Out) -> Void) {
            let at = d.count; u32(0); d.append(contentsOf: t.utf8); body(&self)
            let n = UInt32(d.count - at).bigEndian; withUnsafeBytes(of: n) { d.replaceSubrange(at..<at + 4, with: $0) }
        }
        mutating func full(_ t: String, _ version: Int, _ flags: Int, _ body: (inout Out) -> Void) { box(t) { $0.u32(version << 24 | flags); body(&$0) } }
    }

    /// The ISO sample entry ('avc1', 'hvc1', 'mp4a'…) CoreMedia writes for a format.
    static func entry(_ f: CMFormatDescription) -> Data? {
        var b: CMBlockBuffer?
        let r = CMFormatDescriptionGetMediaType(f) == kCMMediaType_Video
            ? CMVideoFormatDescriptionCopyAsBigEndianImageDescriptionBlockBuffer(allocator: nil, videoFormatDescription: f, stringEncoding: CFStringBuiltInEncodings.UTF8.rawValue, flavor: .isoFamily, blockBufferOut: &b)
            : CMAudioFormatDescriptionCopyAsBigEndianSoundDescriptionBlockBuffer(allocator: nil, audioFormatDescription: f, flavor: .isoFamily, blockBufferOut: &b)
        guard r == noErr, let b else { return nil }
        var d = Data(count: CMBlockBufferGetDataLength(b))
        let ok = d.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(b, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
        return ok == noErr ? d : nil
    }

    static func initSegment(entry: Data, video: CMVideoDimensions?, display: CGSize? = nil, timescale: Int, language: String = "und") -> Data {
        var o = Out()
        func matrix(_ o: inout Out) { for v in [0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x40000000] { o.u32(v) } }
        o.box("ftyp") { $0.d.append(contentsOf: "iso6".utf8); $0.u32(1); for b in ["iso6", "mp41", "cmfc", "dash"] { $0.d.append(contentsOf: b.utf8) } }
        o.box("moov") { o in
            o.full("mvhd", 0, 0) { $0.u32(0); $0.u32(0); $0.u32(timescale); $0.u32(0); $0.u32(0x10000); $0.u16(0x100); $0.zero(10); matrix(&$0); $0.zero(24); $0.u32(2) }
            o.box("trak") { o in
                o.full("tkhd", 0, 7) { $0.u32(0); $0.u32(0); $0.u32(1); $0.u32(0); $0.u32(0); $0.zero(8); $0.u16(0); $0.u16(0); $0.u16(video == nil ? 0x100 : 0); $0.u16(0); matrix(&$0)
                    let s = display ?? video.map { CGSize(width: Int($0.width), height: Int($0.height)) } ?? .zero
                    $0.u32(Int(s.width * 65536)); $0.u32(Int(s.height * 65536)) }
                o.box("mdia") { o in
                    let l = language.utf8.count == 3 && language.utf8.allSatisfy { (0x61...0x7A).contains($0) } ? Array(language.utf8) : Array("und".utf8)
                    o.full("mdhd", 0, 0) { $0.u32(0); $0.u32(0); $0.u32(timescale); $0.u32(0); $0.u16(Int(l[0] - 0x60) << 10 | Int(l[1] - 0x60) << 5 | Int(l[2] - 0x60)); $0.u16(0) }
                    o.full("hdlr", 0, 0) { $0.u32(0); $0.d.append(contentsOf: (video == nil ? "soun" : "vide").utf8); $0.zero(13) }
                    o.box("minf") { o in
                        if video == nil { o.full("smhd", 0, 0) { $0.u32(0) } } else { o.full("vmhd", 0, 1) { $0.zero(8) } }
                        o.box("dinf") { $0.full("dref", 0, 0) { $0.u32(1); $0.full("url ", 0, 1) { _ in } } }
                        o.box("stbl") { o in
                            o.full("stsd", 0, 0) { $0.u32(1); $0.d.append(entry) }
                            o.full("stts", 0, 0) { $0.u32(0) }; o.full("stsc", 0, 0) { $0.u32(0) }
                            o.full("stsz", 0, 0) { $0.u32(0); $0.u32(0) }; o.full("stco", 0, 0) { $0.u32(0) }
                        }
                    }
                }
            }
            o.box("mvex") { $0.full("trex", 0, 0) { for v in [1, 1, 0, 0, 0] { $0.u32(v) } } }
        }
        return o.d
    }

    /// `number` from 1. Decode times must be 0 or later and rising; the caller shifts them.
    static func segment(_ s: [Sample], number: Int) -> Data {
        guard let first = s.first else { return Data() }
        var o = Out(), at = 0
        let bytes = s.reduce(0) { $0 + $1.bytes.count }
        o.d.reserveCapacity(bytes + s.count * 16 + 256)
        o.box("styp") { $0.d.append(contentsOf: "msdh".utf8); $0.u32(0); for b in ["msdh", "msix", "cmfs"] { $0.d.append(contentsOf: b.utf8) } }
        let moof = o.d.count
        o.box("moof") { o in
            o.full("mfhd", 0, 0) { $0.u32(number) }
            o.box("traf") { o in
                o.full("tfhd", 0, 0x20000) { $0.u32(1) }
                o.full("tfdt", 1, 0) { $0.u64(first.dts) }
                o.full("trun", 1, 0xF01) { o in
                    o.u32(s.count); at = o.d.count; o.u32(0)
                    for (i, x) in s.enumerated() {
                        o.u32(Int(i + 1 < s.count ? s[i + 1].dts - x.dts : x.dur)); o.u32(x.bytes.count)
                        o.u32(x.sync ? 0x2000000 : 0x1010000); o.u32(Int(x.pts - x.dts))
                    }
                }
            }
        }
        let off = UInt32(o.d.count - moof + 8).bigEndian; withUnsafeBytes(of: off) { o.d.replaceSubrange(at..<at + 4, with: $0) }
        o.u32(bytes + 8); o.d.append(contentsOf: "mdat".utf8)
        for x in s { o.d.append(contentsOf: x.bytes) }
        return o.d
    }
}

import AudioToolbox
import CoreMedia
import CoreVideo
import AVFoundation
import CoreImage
import VideoToolbox
import QuartzCore

/// Matroska codec IDs → CoreMedia format descriptions. Anything returning nil falls back to the remuxer.
enum MKVCodecs {
    /// VideoToolbox's VP9 decoder (hardware on Apple silicon) is opt-in per process.
    static let vp9Registered: Void = VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9)

    /// An HEVC or Dolby Vision description with no parameter sets in its hvcC gets them from the first keyframe (4-byte
    /// length-prefixed NAL units: VPS 32, SPS 33, PPS 34). The Dolby Vision record (dvcC/dvvC) and colour tags are kept.
    static func inBandHEVC(_ f: CMVideoFormatDescription, first: UnsafeRawBufferPointer?) -> CMVideoFormatDescription {
        let sub = CMFormatDescriptionGetMediaSubType(f)
        guard [kCMVideoCodecType_HEVC, 0x68657631, 0x64766831, 0x64766865].contains(sub), let first, first.count > 8 else { return f }   // hvc1 hev1 dvh1 dvhe
        let ext = (CMFormatDescriptionGetExtensions(f) as? [CFString: Any]) ?? [:]
        var atoms = (ext[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms] as? [String: Any]) ?? [:]
        if let h = atoms["hvcC"] as? Data, h.count > 22, h[h.startIndex + 22] > 0 { return f }      // already has them
        var sets: [[UInt8]] = [], o = 0
        while o + 4 <= first.count, sets.count < 16 {
            let n = Int(first[o]) << 24 | Int(first[o + 1]) << 16 | Int(first[o + 2]) << 8 | Int(first[o + 3]); o += 4
            guard n > 1, n <= first.count - o else { break }
            let t = (first[o] >> 1) & 0x3F
            if t >= 32 && t <= 34, n <= 0xFFFF { sets.append(Array(first[o..<o + n])) }
            o += n
        }
        guard sets.count >= 3, let h = atoms["hvcC"] as? Data, h.count >= 23 else { return f }
        // the same record with the sets filled in: its 22-byte header (profile, level, length size) stays as the file wrote it
        var rec = [UInt8](h.prefix(22)); rec.append(UInt8(Set(sets.map { ($0[0] >> 1) & 0x3F }).count))
        for t: UInt8 in [32, 33, 34] {
            let group = sets.filter { ($0[0] >> 1) & 0x3F == t }
            guard !group.isEmpty else { continue }
            rec += [0x80 | t, UInt8(group.count >> 8), UInt8(group.count & 0xFF)]
            for g in group { rec += [UInt8(g.count >> 8), UInt8(g.count & 0xFF)] + g }
        }
        atoms["hvcC"] = Data(rec)
        var keep = ext
        keep[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms] = atoms
        keep[kCMFormatDescriptionExtension_VerbatimISOSampleEntry] = nil          // the file's own entry still has the empty record
        let code: CMVideoCodecType = sub == 0x64766831 || sub == 0x64766865 ? 0x64766831 : kCMVideoCodecType_HEVC   // dvh1 keeps the Dolby Vision decode
        var out: CMVideoFormatDescription?, d = CMVideoFormatDescriptionGetDimensions(f)
        guard CMVideoFormatDescriptionCreate(allocator: nil, codecType: code, width: d.width, height: d.height,
                                             extensions: keep as CFDictionary, formatDescriptionOut: &out) == noErr, let out else { return f }
        _ = d
        return out
    }

    /// The colour tags in an HEVC stream's own parameter sets (its VUI), read by CoreMedia from the hvcC record.
    static func hevcColour(_ hvcC: Data) -> [CFString: Any]? {
        let d = [UInt8](hvcC)
        guard d.count > 23 else { return nil }
        var o = 23, sets: [[UInt8]] = []
        for _ in 0..<Int(d[22]) {
            guard o + 3 <= d.count else { return nil }
            let n = Int(d[o + 1]) << 8 | Int(d[o + 2]); o += 3
            for _ in 0..<n {
                guard o + 2 <= d.count else { return nil }
                let len = Int(d[o]) << 8 | Int(d[o + 1]); o += 2
                guard len > 0, o + len <= d.count else { return nil }
                sets.append(Array(d[o..<o + len])); o += len
            }
        }
        guard !sets.isEmpty, sets.count <= 64 else { return nil }
        var f: CMFormatDescription?
        let ok: OSStatus = sets.withUnsafeBufferPointer { _ in
            let ptrs = sets.map { s -> UnsafePointer<UInt8> in let p = UnsafeMutablePointer<UInt8>.allocate(capacity: s.count); p.initialize(from: s, count: s.count); return UnsafePointer(p) }
            defer { ptrs.forEach { UnsafeMutablePointer(mutating: $0).deallocate() } }
            return CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: sets.count, parameterSetPointers: ptrs,
                                                                       parameterSetSizes: sets.map(\.count), nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &f)
        }
        guard ok == noErr, let f, let e = CMFormatDescriptionGetExtensions(f) as? [CFString: Any] else { return nil }
        let keys = [kCMFormatDescriptionExtension_ColorPrimaries, kCMFormatDescriptionExtension_TransferFunction, kCMFormatDescriptionExtension_YCbCrMatrix]
        let out = e.filter { keys.contains($0.key) }
        return out.isEmpty ? nil : out
    }

    /// `firstFrame` is the first video packet: VP9 keeps its profile and bit depth there, not in the header.
    static func videoFormat(_ t: MKVFile.Track, firstFrame: UnsafeRawBufferPointer? = nil) -> CMVideoFormatDescription? {
        let (codec, atom): (CMVideoCodecType, String)
        var cp = t.codecPrivate
        switch t.codecID {
        case "V_MPEG4/ISO/AVC": (codec, atom) = (kCMVideoCodecType_H264, "avcC")
        case "V_MPEGH/ISO/HEVC": (codec, atom) = (kCMVideoCodecType_HEVC, "hvcC")
        case "V_AV1": (codec, atom) = (kCMVideoCodecType_AV1, "av1C")
        case "V_VP9":
            _ = vp9Registered
            (codec, atom) = (kCMVideoCodecType_VP9, "vpcC")
            cp = vpcC(t, firstFrame)
        default: return nil
        }
        // sizes and colour codes come straight from the file; out of range they would trap in Int32() or the products below
        guard let cp, (1...16384).contains(t.width), (1...16384).contains(t.height), [t.primaries, t.transfer, t.matrix].allSatisfy({ (0...255).contains($0) }) else { return nil }
        var atoms: [String: Any] = [atom: cp]
        var code = codec
        // Dolby Vision profile 5 (owner relayed 2026-12-15: green and purple pictures): its colours are IPT, not Y'CbCr, and
        // only VideoToolbox's Dolby Vision decode ('dvh1' with the record, as in MP4) turns them into a picture. Other
        // profiles have an HDR10 or HLG picture underneath, which plain HEVC shows: that is the fallback, kept as it was.
        if codec == kCMVideoCodecType_HEVC, let d = t.dovi, t.doviProfile == 5 { code = 0x64766831; atoms[d.atom] = d.record }   // 'dvh1'
        var ext: [CFString: Any] = [kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: atoms]
        if codec == kCMVideoCodecType_HEVC, t.transfer == 2 || t.primaries == 2, let vui = hevcColour(cp) {   // many muxers (ffmpeg's among them) leave HDR tags only in the stream
            for (k, v) in vui where ext[k] == nil { ext[k] = v }
        }
        if t.primaries != 2, let p = CVColorPrimariesGetStringForIntegerCodePoint(Int32(t.primaries))?.takeUnretainedValue() {
            ext[kCMFormatDescriptionExtension_ColorPrimaries] = p
        }
        if t.transfer != 2, let p = CVTransferFunctionGetStringForIntegerCodePoint(Int32(t.transfer))?.takeUnretainedValue() {
            ext[kCMFormatDescriptionExtension_TransferFunction] = p
        }
        if t.matrix != 2, let p = CVYCbCrMatrixGetStringForIntegerCodePoint(Int32(t.matrix))?.takeUnretainedValue() {
            ext[kCMFormatDescriptionExtension_YCbCrMatrix] = p
        }
        if t.range == 2 { ext[kCMFormatDescriptionExtension_FullRangeVideo] = true }
        if (1...65536).contains(t.displayWidth), (1...65536).contains(t.displayHeight), t.displayWidth * t.height != t.displayHeight * t.width {
            ext[kCMFormatDescriptionExtension_PixelAspectRatio] = [
                kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing: t.displayWidth * t.height,
                kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing: t.displayHeight * t.width]
        }
        var f: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreate(allocator: nil, codecType: code, width: Int32(t.width), height: Int32(t.height),
                                             extensions: ext as CFDictionary, formatDescriptionOut: &f) == noErr else { return nil }
        return f
    }

    /// The 'vpcC' box body (VP Codec Configuration, version 1) from the track's CodecPrivate features and
    /// the first keyframe's colour config.
    private static func vpcC(_ t: MKVFile.Track, _ frame: UnsafeRawBufferPointer?) -> Data? {
        var profile = -1, level = 0, depth = 0, chroma = -1
        if let cp = t.codecPrivate {                    // ID, length, value…
            var i = cp.startIndex
            while i + 2 <= cp.endIndex {
                let id = cp[i], n = Int(cp[i + 1])
                guard n >= 1, i + 2 + n <= cp.endIndex else { break }
                let v = Int(cp[i + 2])
                switch id { case 1: profile = v; case 2: level = v; case 3: depth = v; case 4: chroma = v; default: break }
                i += 2 + n
            }
        }
        var space = 0, fullRange = t.range == 2
        if let f = frame, f.count >= 4 {
            var bit = 0
            func read(_ n: Int) -> Int {
                var v = 0
                for _ in 0..<n {
                    guard bit / 8 < f.count else { return v << 1 }
                    v = v << 1 | Int(f[bit / 8] >> (7 - bit % 8) & 1); bit += 1
                }
                return v
            }
            if read(2) == 2 {
                let low = read(1), high = read(1)
                let p = high << 1 | low
                if p == 3 { _ = read(1) }
                if read(1) == 0, read(1) == 0 {        // not show_existing_frame; a keyframe
                    _ = read(2)                         // show_frame, error_resilient_mode
                    if read(24) == 0x498342 {
                        profile = p
                        depth = p >= 2 ? (read(1) == 1 ? 12 : 10) : 8
                        space = read(3)
                        if space != 7 {
                            fullRange = read(1) == 1
                            if p == 1 || p == 3 { let x = read(1), y = read(1); chroma = x == 1 ? (y == 1 ? 0 : 2) : 3 }
                            else { chroma = 0 }
                        } else { fullRange = true; chroma = 3 }
                    }
                }
            }
        }
        guard profile >= 0 else { return nil }
        if depth == 0 { depth = profile >= 2 ? 10 : 8 }
        if chroma < 0 { chroma = 0 }
        if level == 0 { let px = t.width.multipliedReportingOverflow(by: t.height); let a = px.overflow ? Int.max : px.partialValue      // sizes are untrusted
            level = a <= 1280 * 720 ? 31 : a <= 1920 * 1080 ? 41 : a <= 4096 * 2176 ? 51 : 61 }
        // colour: the track's Colour element first, else the bitstream's colour space
        let fromSpace = [1: 6, 2: 1, 3: 6, 4: 7, 5: 9, 7: 0][space] ?? 2
        let matrix = t.matrix != 2 ? t.matrix : fromSpace
        let prim = t.primaries != 2 ? t.primaries : (space == 5 ? 9 : space == 2 ? 1 : 2)
        let trc = t.transfer != 2 ? t.transfer : (space == 5 ? 14 : space == 2 ? 1 : 2)
        guard [profile, level, prim, trc, matrix].allSatisfy({ (0...255).contains($0) }), (0...15).contains(depth), (0...3).contains(chroma) else { return nil }   // untrusted CodecPrivate/Colour values
        return Data([1, 0, 0, 0, UInt8(profile), UInt8(level), UInt8(depth << 4 | chroma << 1 | (fullRange ? 1 : 0)),
                     UInt8(prim), UInt8(trc), UInt8(matrix), 0, 0])
    }

    /// Audio the system decoders handle. `isPCM` tells the feeder to build sample buffers per frame.
    static func audioFormat(_ t: MKVFile.Track) -> (CMAudioFormatDescription, isPCM: Bool)? {
        if t.encoded { return nil }                       // stored compressed: FFmpeg's audio path undoes it
        guard (1...64).contains(t.channels), (0...64).contains(t.bitDepth) else { return nil }   // untrusted counts would trap in UInt32()
        var asbd = AudioStreamBasicDescription()
        asbd.mSampleRate = t.sampleRate
        asbd.mChannelsPerFrame = UInt32(t.channels)
        var cookie: Data? = nil
        var pcm = false
        switch t.codecID {
        case let id where id.hasPrefix("A_AAC"):
            if let c = t.codecPrivate, aacNeedsFFmpeg(c, channels: t.channels) { return nil }
            asbd.mFormatID = kAudioFormatMPEG4AAC
            asbd.mFramesPerPacket = 1024
            cookie = t.codecPrivate.map(esds) ?? esds(asc(t))
        case "A_AC3": asbd.mFormatID = kAudioFormatAC3; asbd.mFramesPerPacket = 1536
        case "A_EAC3": asbd.mFormatID = kAudioFormatEnhancedAC3; asbd.mFramesPerPacket = 1536
        case "A_MPEG/L3": asbd.mFormatID = kAudioFormatMPEGLayer3; asbd.mFramesPerPacket = 1152
        case "A_MPEG/L2": asbd.mFormatID = kAudioFormatMPEGLayer2; asbd.mFramesPerPacket = 1152
        case "A_OPUS":
            if t.channels > 2 { return nil }   // the system's Opus decoder plays surround Opus as silence (GitHub issue 6)
            asbd.mFormatID = kAudioFormatOpus
            asbd.mSampleRate = 48000
            asbd.mFramesPerPacket = 960
            cookie = t.codecPrivate
        case "A_FLAC":
            asbd.mFormatID = kAudioFormatFLAC
            cookie = t.codecPrivate.map(flacCookie)
            if let c = cookie, c.count >= 4 + 4 + 18 {
                // STREAMINFO: max block size (frames per packet) and bits per sample
                let si = c.startIndex + 8
                asbd.mFramesPerPacket = UInt32(c[si + 2]) << 8 | UInt32(c[si + 3])
                let bps = Int((c[si + 12] & 0x01) << 4 | c[si + 13] >> 4) + 1
                asbd.mFormatFlags = [16: 1, 20: 2, 24: 3, 32: 4][bps] ?? 1
            }
        case "A_ALAC":
            return nil   // FFmpeg's decoder (AudioToolbox's rejects Matroska's packets)
        case "A_PCM/INT/LIT", "A_PCM/INT/BIG", "A_PCM/FLOAT/IEEE":
            pcm = true
            let bits = t.bitDepth > 0 ? t.bitDepth : 16
            guard bits % 8 == 0 else { return nil }
            asbd.mFormatID = kAudioFormatLinearPCM
            // Matroska's 8-bit PCM is unsigned, as in WAV; every other integer depth is signed
            asbd.mFormatFlags = t.codecID.contains("FLOAT") ? kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked
                              : bits == 8 ? kAudioFormatFlagIsPacked : kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked
            if t.codecID.hasSuffix("BIG") { asbd.mFormatFlags |= kAudioFormatFlagIsBigEndian }
            asbd.mBitsPerChannel = UInt32(bits)
            asbd.mBytesPerFrame = UInt32(bits / 8 * t.channels)
            asbd.mBytesPerPacket = asbd.mBytesPerFrame
            asbd.mFramesPerPacket = 1
        default:
            return nil   // DTS, TrueHD, Vorbis…: not decodable by the system
        }
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = [1: kAudioChannelLayoutTag_Mono, 2: kAudioChannelLayoutTag_Stereo,
                                    6: kAudioChannelLayoutTag_MPEG_5_1_A, 8: kAudioChannelLayoutTag_MPEG_7_1_C][t.channels]
                                    ?? (kAudioChannelLayoutTag_DiscreteInOrder | UInt32(t.channels))
        var f: CMAudioFormatDescription?
        let status: OSStatus = cookie.map { c in
            c.withUnsafeBytes { b in
                CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: MemoryLayout<AudioChannelLayout>.size, layout: &layout,
                                               magicCookieSize: c.count, magicCookie: b.baseAddress, extensions: nil, formatDescriptionOut: &f)
            }
        } ?? CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: MemoryLayout<AudioChannelLayout>.size, layout: &layout,
                                            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &f)
        guard status == noErr, let f else { return nil }
        return (f, pcm)
    }

    /// HE-AAC v2 (parametric stereo: a mono core, or object type 29) plays as silence through the system's
    /// decoder in Matroska, so FFmpeg's decodes it.
    static func aacNeedsFFmpeg(_ asc: Data, channels: Int) -> Bool {
        let b = [UInt8](asc.prefix(6))
        guard b.count >= 2 else { return false }
        var pos = 0
        func bits(_ n: Int) -> Int? {
            var v = 0
            for _ in 0..<n { guard pos / 8 < b.count else { return nil }; v = v << 1 | Int(b[pos / 8] >> (7 - pos % 8) & 1); pos += 1 }
            return v
        }
        guard let obj = bits(5) else { return false }
        if obj == 29 { return true }
        guard obj != 31, let idx = bits(4) else { return false }
        if idx == 15 { guard bits(24) != nil else { return false } }
        guard let cc = bits(4) else { return false }
        return cc == 1 && channels == 2
    }

    /// AudioSpecificConfig for legacy "A_AAC/MPEG4/LC"-style IDs that carry no CodecPrivate.
    private static func asc(_ t: MKVFile.Track) -> Data {
        let rates: [Double] = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000]
        let idx = rates.firstIndex(of: t.sampleRate) ?? 4
        let obj: UInt16 = t.codecID.contains("SBR") ? 5 : 2
        let v = obj << 11 | UInt16(idx) << 7 | UInt16(t.channels & 0xF) << 3
        return Data([UInt8(v >> 8), UInt8(v & 0xFF)])
    }

    /// Wrap an AudioSpecificConfig in the MPEG-4 ES descriptor AudioToolbox expects as an AAC cookie.
    private static func esds(_ asc: Data) -> Data {
        func desc(_ tag: UInt8, _ body: Data) -> Data {
            var d = Data([tag]); var n = body.count
            var len: [UInt8] = []
            repeat { len.insert(UInt8(n & 0x7F), at: 0); n >>= 7 } while n > 0
            for i in 0..<(len.count - 1) { len[i] |= 0x80 }
            d.append(contentsOf: len); d.append(body); return d
        }
        let dsi = desc(0x05, asc)
        var dcd = Data([0x40, 0x15, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]); dcd.append(dsi)
        var es = Data([0, 0, 0]); es.append(desc(0x04, dcd)); es.append(desc(0x06, Data([0x02])))
        return desc(0x03, es)
    }

    /// Matroska stores "fLaC" + metadata blocks; AudioToolbox wants the MP4 'dfLa' body:
    /// version/flags, then just the STREAMINFO block marked as the last one.
    private static func flacCookie(_ cp: Data) -> Data {
        var blocks = Data(cp.starts(with: Array("fLaC".utf8)) ? cp.dropFirst(4) : cp)
        guard blocks.count >= 38 else { return blocks }
        blocks = blocks.prefix(38)
        blocks[blocks.startIndex] = 0x80        // STREAMINFO, last-metadata-block flag set
        return Data([0, 0, 0, 0]) + blocks
    }
}

/// A block buffer over `n` bytes of a mapped file, not copied (whoever holds the mapping outlives the buffer).
func mappedBlock(_ p: UnsafeRawPointer, _ n: Int) -> CMBlockBuffer? {
    var block: CMBlockBuffer?
    guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: UnsafeMutableRawPointer(mutating: p), blockLength: n,
                                             blockAllocator: kCFAllocatorNull, customBlockSource: nil, offsetToData: 0,
                                             dataLength: n, flags: 0, blockBufferOut: &block) == noErr else { return nil }
    return block
}

/// How SDR pictures meet the display. Tagged BT.709 (or untagged), macOS converts the camera curve
/// scene-referred, which lifts shadows and mid-tones: video looks washed out next to IINA/mpv and VLC, which
/// put the encoded values on the display's own curve. Retagged, macOS does the same (measured with a grey
/// ramp: within 1 level of mpv on average, Bench/colortest). HDR (PQ, HLG) and unusual tags stay as they are.
/// Each path honours a different tag: software pictures the sRGB curve, VideoToolbox's a plain gamma.
enum DisplayTone {
    static let sdr: Set<String> = [kCVImageBufferTransferFunction_ITU_R_709_2 as String,
                                           kCVImageBufferTransferFunction_SMPTE_240M_1995 as String,
                                           kCVImageBufferTransferFunction_ITU_R_2020 as String]

    /// The stream's description for VideoToolbox: its pictures carry the description's colour tags, so
    /// playback and scrubbing both come out right.
    static func format(_ f: CMVideoFormatDescription) -> CMVideoFormatDescription {
        // 'hev1' (parameter sets may also sit in the stream) is HEVC all the same, but VideoToolbox makes no session for that
        // code: 4K HDR10+ files tagged so went to software decoding. Same description under the plain HEVC code.
        // 'dvhe' is Dolby Vision's 'hev1': plain 'dvh1' keeps the Dolby Vision decode (profile 5 needs it, or the colours go green)
        if CMFormatDescriptionGetMediaSubType(f) == 0x64766865 {   // 'dvhe'
            var out: CMVideoFormatDescription?, d = CMVideoFormatDescriptionGetDimensions(f)
            if CMVideoFormatDescriptionCreate(allocator: nil, codecType: 0x64766831, width: d.width, height: d.height,      // 'dvh1'
                                              extensions: CMFormatDescriptionGetExtensions(f), formatDescriptionOut: &out) == noErr, let out { _ = d; return format(out) }
        }
        if CMFormatDescriptionGetMediaSubType(f) == 0x68657631 {   // 'hev1'
            var out: CMVideoFormatDescription?, d = CMVideoFormatDescriptionGetDimensions(f)
            if CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_HEVC, width: d.width, height: d.height,
                                              extensions: CMFormatDescriptionGetExtensions(f), formatDescriptionOut: &out) == noErr, let out { _ = d; return format(out) }
        }
        if let t = CMFormatDescriptionGetExtension(f, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String,
           !sdr.contains(t) { return f }
        var ext = (CMFormatDescriptionGetExtensions(f) as? [CFString: Any]) ?? [:]
        ext[kCMFormatDescriptionExtension_TransferFunction] = kCVImageBufferTransferFunction_UseGamma
        ext[kCMFormatDescriptionExtension_GammaLevel] = 2.2
        var out: CMVideoFormatDescription?
        let d = CMVideoFormatDescriptionGetDimensions(f)
        guard CMVideoFormatDescriptionCreate(allocator: nil, codecType: CMFormatDescriptionGetMediaSubType(f), width: d.width, height: d.height,
                                             extensions: ext as CFDictionary, formatDescriptionOut: &out) == noErr, let out else { return f }
        return out
    }

    /// A picture FFmpeg decoded (tagged by FFPlayback just before).
    static func apply(_ px: CVImageBuffer) {
        if let t = CVBufferCopyAttachment(px, kCVImageBufferTransferFunctionKey, nil) as? String, !sdr.contains(t) { return }
        CVBufferSetAttachment(px, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
    }
}

/// FFWD's gamma for the SDR pictures AVPlayer draws (rotated phone videos, embedded captions, several video tracks…): macOS
/// shows BT.709 lighter than mpv and IINA (about 1.96), and FFWD's own players retag such pictures (DisplayTone), but AVPlayer's
/// can't be retagged. A Core Image video composition remaps each picture instead: a 64³ cube in CoreMedia's own 709 space
/// takes a value v to the one that macOS's 709 curve turns into v^gamma. Measured through AVAssetImageGenerator on a ramp:
/// within 2 levels of the same pixels tagged gamma 2.2, and a rotated file keeps its turn (the composition applies it).
/// Not for streams (AVFoundation runs no composition on HLS), AirPlay (the receiver plays the file), PQ, HLG or Dolby Vision.
enum Retone {
    /// 2.2 as DisplayTone; Vivid's 2.4 (`richSDR`) when no picture preset is chosen. Read per picture, so a switch applies at once.
    static var gamma: Double { HDRMode.current == .vivid && Picture.active == nil ? 2.4 : 2.2 }
    private static let space = CVImageBufferCreateColorSpaceFromAttachments([kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
        kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2, kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2] as CFDictionary)?.takeRetainedValue()
    private static let cubes = Locked<[Double: Data]>([:])
    private static func cube(_ g: Double, _ cs: CGColorSpace) -> Data? {
        if let d = cubes.value[g] { return d }
        let n = 64
        guard let lin = CGColorSpace(name: CGColorSpace.linearSRGB) else { return nil }
        let m = (0..<n).map { i -> Float in
            let l = pow(Double(i) / Double(n - 1), g)
            return Float(CGColor(colorSpace: lin, components: [l, l, l, 1])?.converted(to: cs, intent: .relativeColorimetric, options: nil)?.components?[0] ?? CGFloat(l))
        }
        var d = [Float](); d.reserveCapacity(n * n * n * 4)
        for b in 0..<n { for gg in 0..<n { for r in 0..<n { d += [m[r], m[gg], m[b], 1] } } }
        let data = d.withUnsafeBufferPointer { Data(buffer: $0) }
        cubes.value[g] = data
        return data
    }
    /// The composition for `asset`, or nil when it has none to make (see above).
    static func composition(for asset: AVAsset) async -> AVVideoComposition? {
        guard let cs = space, let v = try? await asset.loadTracks(withMediaType: .video), v.count == 1,
              let f = try? await v[0].load(.formatDescriptions).first, !FFStill.isDolbyVision(f) else { return nil }
        if let t = CMFormatDescriptionGetExtension(f, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String, !DisplayTone.sdr.contains(t) { return nil }
        _ = cube(2.2, cs)
        return try? await AVVideoComposition.videoComposition(with: asset) { req in
            guard let data = cube(gamma, cs), let f = CIFilter(name: "CIColorCubeWithColorSpace", parameters: [kCIInputImageKey: req.sourceImage, "inputCubeDimension": 64,
                  "inputCubeData": data, "inputColorSpace": cs]), let out = f.outputImage else { req.finish(with: req.sourceImage, context: nil); return }
            req.finish(with: out.cropped(to: req.sourceImage.extent), context: nil)
        }
    }
}

extension CALayer {
    /// PQ and HLG pictures shown with the display's extra brightness and macOS's tone mapping, as AVPlayer does; SDR is unchanged.
    func allowHDR() {
        if #available(macOS 26.0, *) { preferredDynamicRange = .high } else { wantsExtendedDynamicRangeContent = true }
    }
}

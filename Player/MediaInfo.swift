import AppKit
import AVFoundation
import CFFmpeg

/// What the I key shows: the file, then each video, audio and subtitle track. Read with whatever can open
/// the file: AVFoundation for MP4/MOV, the Matroska parser for MKV/WebM, libavformat for the rest.
struct MediaInfo {
    struct Section { var title: String; var rows: [(String, String)] }
    var sections: [Section] = []

    /// `name`: shown instead of the file name (a web video's title).
    @MainActor static func load(_ url: URL, mkv: MKVFile?, decoder: String, name: String? = nil) async -> MediaInfo {
        let rv = try? url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey])
        let size = rv?.fileSize.map(Int64.init) ?? 0
        var info: MediaInfo
        var container = rv?.contentType?.localizedDescription ?? (url.pathExtension.lowercased() == "m3u8" ? L("HLS stream") : url.pathExtension.uppercased())
        var duration = 0.0
        let asset = AVURLAsset(url: url)
        let playable = (try? await asset.load(.isPlayable)) == true
        var m = mkv
        if !playable && m == nil { m = await Task.detached { MKVFile(url: url) }.value }
        if playable {
            (info, duration) = await fromAsset(asset)
        } else if let m {
            (info, duration) = fromMKV(m)
            container = url.pathExtension.lowercased() == "webm" ? "WebM" : "Matroska"
        } else {
            (info, duration, container) = await Task.detached { fromFFmpeg(url) }.value
        }
        var general: [(String, String)] = [(L("Name"), name ?? url.lastPathComponent), (L("Container"), container)]
        if size > 0 { general.append((L("Size"), bytes(size))) }              // (a web address has no file size)
        if duration > 0 {
            general.append((L("Duration"), ControlBar.fmt(duration)))
            if size > 0 { general.append((L("Bitrate"), rate(Double(size) * 8 / duration))) }
        }
        general.append((L("Decoding"), decoder))
        // video, then audio, then subtitles, whatever order the file stores its streams in
        let order = [L("Video"): 0, L("Audio"): 1, L("Subtitles"): 2]
        info.sections = info.sections.enumerated().sorted { (order[$0.element.title] ?? 3, $0.offset) < (order[$1.element.title] ?? 3, $1.offset) }.map(\.element)
        info.sections.insert(Section(title: L("File"), rows: general), at: 0)
        if url.isFileURL {                                    // a song's own tags, right after the file (owner, 2026-12-27)
            let tags = await Task.detached { songTags(url) }.value
            if !tags.isEmpty { info.sections.insert(Section(title: L("Tags"), rows: tags), at: 1) }
        }
        return info
    }

    /// A sound file's tags, from the header. Empty for anything with moving pictures (a cover is not one): a video's tags are
    /// mostly its encoder's leftovers. Ogg and Opus keep theirs on the stream.
    static func songTags(_ url: URL) -> [(String, String)] {
        var c: UnsafeMutablePointer<AVFormatContext>?
        guard FFOpen.open(&c, url) >= 0, let c0 = c else { return [] }
        defer { FFOpen.close(&c) }
        var dicts = [c0.pointee.metadata]
        for i in 0..<Int(min(c0.pointee.nb_streams, 64)) {
            guard let st = c0.pointee.streams[i] else { continue }
            let kind = st.pointee.codecpar.pointee.codec_type
            if kind == AVMEDIA_TYPE_VIDEO, st.pointee.disposition & AV_DISPOSITION_ATTACHED_PIC == 0 { return [] }
            if kind == AVMEDIA_TYPE_AUDIO, dicts.count == 1 { dicts.append(st.pointee.metadata) }
        }
        let wanted = [(L("Title"), "title"), (L("Artist"), "artist"), (L("Album artist"), "album_artist"), (L("Album"), "album"),
                      (L("Track"), "track"), (L("Year"), "date"), (L("Genre"), "genre"), (L("Composer"), "composer")]
        return wanted.compactMap { label, key in
            for d in dicts {
                guard let v = av_dict_get(d, key, nil, 0)?.pointee.value else { continue }
                var s = String(cString: v).components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
                if key == "date", s.count > 4, s.prefix(4).allSatisfy(\.isNumber) { s = String(s.prefix(4)) }   // 1969-09-26T… is the year
                if !s.isEmpty { return (label, String(s.prefix(200))) }
            }
            return nil
        }
    }

    // MARK: AVFoundation

    private static func fromAsset(_ a: AVURLAsset) async -> (MediaInfo, Double) {
        var info = MediaInfo()
        let duration = (try? await a.load(.duration).seconds) ?? 0
        for t in (try? await a.loadTracks(withMediaType: .video)) ?? [] {
            guard let f = try? await t.load(.formatDescriptions).first else { continue }
            var rows = [(L("Codec"), videoCodec(f))]
            let size = (try? await t.load(.naturalSize)) ?? .zero
            rows.append((L("Resolution"), "\(Int(size.width)) × \(Int(size.height))"))
            if let fps = try? await t.load(.nominalFrameRate), fps > 0 { rows.append((L("Frame rate"), frames(Double(fps)))) }
            rows += colour(f)
            if let r = try? await t.load(.estimatedDataRate), r > 0 { rows.append((L("Bitrate"), rate(Double(r)))) }
            info.sections.append(Section(title: L("Video"), rows: rows))
        }
        let audios = (try? await a.loadTracks(withMediaType: .audio)) ?? []
        for t in audios {
            guard let f = try? await t.load(.formatDescriptions).first else { continue }
            var rows = [(L("Codec"), audioCodec(f))]
            if let d = CMAudioFormatDescriptionGetStreamBasicDescription(f)?.pointee {
                rows.append((L("Channels"), layoutName(f) ?? channels(Int(d.mChannelsPerFrame))))
                rows.append((L("Sample rate"), hz(d.mSampleRate)))
                if d.mFormatID == kAudioFormatLinearPCM, d.mBitsPerChannel > 0 { rows.append((L("Bit depth"), String(format: L("%d-bit"), Int(d.mBitsPerChannel)))) }
                if [kAudioFormatAppleLossless, kAudioFormatFLAC].contains(d.mFormatID), let b = [1: 16, 2: 20, 3: 24, 4: 32][Int(d.mFormatFlags)] {
                    rows.append((L("Bit depth"), String(format: L("%d-bit"), b)))
                }
            }
            if let r = try? await t.load(.estimatedDataRate), r > 0 { rows.append((L("Bitrate"), rate(Double(r)))) }
            var lang = try? await t.load(.extendedLanguageTag)
            if lang == nil { lang = try? await t.load(.languageCode) }
            if let l = lang ?? nil, let name = language(l) { rows.append((L("Language"), name)) }
            if audios.count > 1 { rows.append((L("Playing"), (try? await t.load(.isEnabled)) == true ? L("Yes") : L("No"))) }
            info.sections.append(Section(title: L("Audio"), rows: rows))
        }
        let subs = (try? await a.loadMediaSelectionGroup(for: .legible))?.embeddedCaptions.map(\.displayName) ?? []
        if !subs.isEmpty { info.sections.append(Section(title: L("Subtitles"), rows: [(L("Tracks"), subs.joined(separator: ", "))])) }
        return (info, duration)
    }

    private static func atom(_ f: CMFormatDescription, _ key: String) -> Data? {
        (CMFormatDescriptionGetExtension(f, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any])?[key] as? Data
    }

    static func videoCodec(_ f: CMFormatDescription) -> String {
        let sub = CMFormatDescriptionGetMediaSubType(f)
        switch fourCC(sub) {
        case "avc1", "avc3": return avc(atom(f, "avcC"))
        case "hvc1", "hev1", "dvh1", "dvhe":
            var s = hevc(atom(f, "hvcC"))
            if let d = atom(f, "dvcC") ?? atom(f, "dvvC"), d.count > 2 { s += String(format: L(", Dolby Vision profile %d"), Int(d[d.startIndex + 2] >> 1)) }
            else if ["dvh1", "dvhe"].contains(fourCC(sub)) { s += ", Dolby Vision" }
            return s
        case "av01":
            guard let c = atom(f, "av1C"), c.count > 1 else { return "AV1" }
            return "AV1 " + (["Main", "High", "Professional"][safe: Int(c[c.startIndex + 1] >> 5)] ?? "")
        case "vp09":
            guard let c = atom(f, "vpcC"), c.count > 6 else { return "VP9" }
            return "VP9 Profile \(c[c.startIndex + 4]), \(c[c.startIndex + 6] >> 4)-bit"
        case "vp08": return "VP8"
        case "apch": return "Apple ProRes 422 HQ"
        case "apcn": return "Apple ProRes 422"
        case "apcs": return "Apple ProRes 422 LT"
        case "apco": return "Apple ProRes 422 Proxy"
        case "ap4h": return "Apple ProRes 4444"
        case "ap4x": return "Apple ProRes 4444 XQ"
        case "aprn", "aprh": return "Apple ProRes RAW"
        case "mp4v": return "MPEG-4 Part 2"
        case "mp2v", "mpg2", "hdv1", "hdv2", "hdv3", "xdv7", "xdva": return "MPEG-2"
        case "mp1v": return "MPEG-1"
        case "jpeg", "mjpa", "mjpb": return "Motion JPEG"
        case "h263", "s263": return "H.263"
        default: return fourCC(sub)
        }
    }

    /// Profile and level from an avcC record (MP4 'avcC' box or Matroska CodecPrivate).
    static func avc(_ c: Data?) -> String {
        guard let c, c.count > 3 else { return "H.264 (AVC)" }
        let p = [66: "Baseline", 77: "Main", 88: "Extended", 100: "High", 110: "High 10", 122: "High 4:2:2", 244: "High 4:4:4"][Int(c[c.startIndex + 1])]
        return "H.264 (AVC)" + (p.map { " \($0)" } ?? "") + String(format: " @ L%.1f", Double(c[c.startIndex + 3]) / 10)
    }

    /// The same from an hvcC record.
    static func hevc(_ c: Data?) -> String {
        guard let c, c.count > 12 else { return "H.265 (HEVC)" }
        let p = [1: "Main", 2: "Main 10", 3: "Main Still Picture", 4: "Range Extensions"][Int(c[c.startIndex + 1] & 0x1F)]
        return "H.265 (HEVC)" + (p.map { " \($0)" } ?? "") + String(format: " @ L%g", Double(c[c.startIndex + 12]) / 30)
    }

    static func audioCodec(_ f: CMFormatDescription) -> String {
        let id = CMFormatDescriptionGetMediaSubType(f)
        switch id {
        case kAudioFormatMPEG4AAC:
            var size = 0
            guard let p = CMAudioFormatDescriptionGetMagicCookie(f, sizeOut: &size), size > 0 else { return "AAC" }
            return aac(Data(bytes: p, count: size))
        case kAudioFormatMPEG4AAC_HE: return "HE-AAC"
        case kAudioFormatMPEG4AAC_HE_V2: return "HE-AAC v2"
        case kAudioFormatMPEG4AAC_LD, kAudioFormatMPEG4AAC_ELD: return "AAC (low delay)"
        case kAudioFormatAppleLossless: return "Apple Lossless (ALAC)"
        case kAudioFormatAC3: return "Dolby Digital (AC-3)"
        case kAudioFormatEnhancedAC3: return "Dolby Digital Plus (E-AC-3)"
        case kAudioFormatOpus: return "Opus"
        case kAudioFormatFLAC: return "FLAC"
        case kAudioFormatMPEGLayer3: return "MP3"
        case kAudioFormatMPEGLayer2: return "MPEG Layer II"
        case kAudioFormatLinearPCM: return "PCM"
        case kAudioFormatAppleIMA4: return "IMA 4:1"
        default: return fourCC(id)
        }
    }

    /// The AAC profile from an AudioSpecificConfig (first 5 bits), found inside an MPEG-4 ES descriptor
    /// (MP4 'esds' cookie: the DecoderSpecificInfo, tag 5) or given bare (Matroska CodecPrivate).
    static func aac(_ d: Data) -> String {
        let b = [UInt8](d)
        var i = 0
        func length() -> Int {                              // descriptor size: 7 bits per byte, high bit = more
            var n = 0
            while i < b.count { let x = b[i]; i += 1; n = n << 7 | Int(x & 0x7F); if x & 0x80 == 0 { break } }
            return n
        }
        var asc = 0
        if b.first == 0x03 {                                // ES_Descriptor → DecoderConfigDescriptor → DecoderSpecificInfo
            i = 1; _ = length()
            guard i + 3 <= b.count else { return "AAC" }
            let flags = b[i + 2]; i += 3
            if flags & 0x80 != 0 { i += 2 }
            if flags & 0x40 != 0, i < b.count { i += 1 + Int(b[i]) }
            if flags & 0x20 != 0 { i += 2 }
            guard i < b.count, b[i] == 0x04 else { return "AAC" }
            i += 1; _ = length(); i += 13
            guard i < b.count, b[i] == 0x05 else { return "AAC" }
            i += 1; _ = length()
            asc = i
        }
        guard asc < b.count else { return "AAC" }
        let names = [1: "AAC Main", 2: "AAC-LC", 3: "AAC SSR", 4: "AAC LTP", 5: "HE-AAC", 23: "AAC-LD", 29: "HE-AAC v2", 39: "AAC-ELD"]
        return names[Int(b[asc] >> 3)] ?? "AAC"
    }

    /// The channel layout's own name ("5.1 (L R C LFE Ls Rs)"), when the file declares one.
    private static func layoutName(_ f: CMAudioFormatDescription) -> String? {
        var size = 0
        guard let l = CMAudioFormatDescriptionGetChannelLayout(f, sizeOut: &size), size > 0 else { return nil }
        var name: Unmanaged<CFString>?
        var n = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioFormatGetProperty(kAudioFormatProperty_ChannelLayoutName, UInt32(size), l, &n, &name) == noErr,
              let s = name?.takeRetainedValue() as String?, !s.isEmpty else { return nil }
        return s
    }

    /// Bit depth and HDR from the format description's colour tags.
    private static func colour(_ f: CMFormatDescription) -> [(String, String)] {
        var rows: [(String, String)] = []
        if let d = CMFormatDescriptionGetExtension(f, extensionKey: kCMFormatDescriptionExtension_BitsPerComponent) as? Int { rows.append((L("Bit depth"), String(format: L("%d-bit"), d))) }
        let tf = CMFormatDescriptionGetExtension(f, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
        let prim = CMFormatDescriptionGetExtension(f, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries) as? String
        if tf == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String) { rows.append((L("HDR"), "HDR10 (PQ)")) }
        else if tf == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String) { rows.append((L("HDR"), "HLG")) }
        if let prim { rows.append((L("Colour"), prim.replacingOccurrences(of: "ITU_R_", with: "BT.").replacingOccurrences(of: "_", with: " "))) }
        return rows
    }

    // MARK: Matroska

    private static func fromMKV(_ m: MKVFile) -> (MediaInfo, Double) {
        var info = MediaInfo()
        let d = m.duration
        func bitrate(_ t: MKVFile.Track) -> String? {
            guard d > 0, let n = m.totals[t.number], n.count > 0 else { return nil }
            return rate(Double(n.bytes) * 8 / d)
        }
        // the track NativePlayback plays: the default one if anything decodes it, else the first that decodes
        let audio = m.audioTracks
        let decodes = { (t: MKVFile.Track) in MKVCodecs.audioFormat(t) != nil || MKVCodecs.ffAudioCodec(t) != nil }
        let playing = (audio.filter(\.isDefault) + audio).first(where: decodes)?.number
        for t in m.tracks {
            var rows: [(String, String)] = []
            switch t.type {
            case 1:
                // the format description playback builds carries profile, level, bit depth and colour
                let first = m.totals[t.number]?.first.map { UnsafeRawBufferPointer(start: m.base + Int($0.offset), count: Int($0.size)) }
                if let f = MKVCodecs.videoFormat(t, firstFrame: first) {
                    // profiles other than 5 play as plain HEVC, so their record isn't in the description: named from the track
                    let c = videoCodec(f)
                    rows.append((L("Codec"), c.contains("Dolby Vision") ? c : c + (t.doviProfile.map { String(format: L(", Dolby Vision profile %d"), $0) } ?? "")))
                } else {
                    rows.append((L("Codec"), t.codecID == "V_MS/VFW/FOURCC" ? vfw(t.codecPrivate) : mkvCodec(t.codecID)))
                }
                rows.append((L("Resolution"), "\(t.width) × \(t.height)"))
                if t.displayWidth > 0, t.displayHeight > 0, Double(t.displayWidth) * Double(t.height) != Double(t.displayHeight) * Double(t.width) {   // Double: sizes from the file can overflow Int
                    rows.append((L("Display size"), "\(t.displayWidth) × \(t.displayHeight)"))
                }
                if t.defaultDuration > 0 { rows.append((L("Frame rate"), frames(1e9 / Double(t.defaultDuration)))) }
                else if let n = m.totals[t.number]?.count, n > 1, d > 0 { rows.append((L("Frame rate"), frames(Double(n) / d))) }
                if t.transfer == 16 { rows.append((L("HDR"), "HDR10 (PQ)")) } else if t.transfer == 18 { rows.append((L("HDR"), "HLG")) }
                if t.primaries == 9 { rows.append((L("Colour"), "BT.2020")) }
                if let b = bitrate(t) { rows.append((L("Bitrate"), b)) }
                info.sections.append(Section(title: L("Video"), rows: rows))
            case 2:
                rows.append((L("Codec"), t.codecID.hasPrefix("A_AAC") && t.codecPrivate?.isEmpty == false ? aac(t.codecPrivate!) : mkvCodec(t.codecID)))
                rows.append((L("Channels"), channels(t.channels)))
                rows.append((L("Sample rate"), hz(t.sampleRate)))
                // bit depth means something only for lossless audio
                if t.bitDepth > 0, ["A_FLAC", "A_ALAC", "A_TRUEHD", "A_MLP", "A_DTS/LOSSLESS"].contains(t.codecID) || t.codecID.hasPrefix("A_PCM") {
                    rows.append((L("Bit depth"), String(format: L("%d-bit"), Int(t.bitDepth))))
                }
                if let b = bitrate(t) { rows.append((L("Bitrate"), b)) }
                // read from the header alone, FFmpeg demuxes and decodes everything (see ffmpegReadsAll)
                let ff = m.headerOnly && MKVCodecs.ffmpegReadsAll(m)
                rows.append((L("Decoder"), !ff && MKVCodecs.audioFormat(t) != nil ? "macOS" : ff || MKVCodecs.ffAudioCodec(t) != nil ? "FFmpeg" : L("Not supported")))
                rows += trackLabels(t)
                if audio.count > 1 { rows.append((L("Playing"), t.number == playing ? L("Yes") : L("No"))) }
                info.sections.append(Section(title: L("Audio"), rows: rows))
            case 17:
                rows.append((L("Format"), mkvCodec(t.codecID)))
                rows += trackLabels(t)
                info.sections.append(Section(title: L("Subtitles"), rows: rows))
            default: break
            }
        }
        // a large file is read in stretches (`MKVLazy`): `d` is the stretch's span, right for the per-track bitrates above, while
        // the file's length is its stated Duration (a 25.66 GB film showed 0:39 at 5,137 Mb/s, user report 2026-12-21)
        return (info, m.statedDuration > 0 ? max(d, m.statedDuration) : d)
    }

    /// Video for Windows in Matroska: the codec is the FourCC in the BITMAPINFOHEADER (biCompression).
    private static func vfw(_ cp: Data?) -> String {
        guard let cp, cp.count >= 20 else { return "Video for Windows" }
        let b = cp.startIndex + 16
        let cc = String(bytes: cp[b..<b + 4], encoding: .ascii)?.uppercased() ?? "?"
        switch cc {
        case "WVC1", "WMVA": return "VC-1"
        case "WMV3": return "Windows Media Video 9"
        case "WMV2": return "Windows Media Video 8"
        case "WMV1": return "Windows Media Video 7"
        case "XVID", "DIVX", "DX50", "FMP4", "MP4V": return "MPEG-4 Part 2 (\(cc))"
        case "MP42", "MP43", "DIV3": return "Microsoft MPEG-4 (\(cc))"
        case "H264", "AVC1", "X264": return "H.264 (AVC)"
        case "MJPG": return "Motion JPEG"
        default: return "Video for Windows (\(cc))"
        }
    }

    private static func trackLabels(_ t: MKVFile.Track) -> [(String, String)] {
        var rows: [(String, String)] = []
        if let l = language(t.language) { rows.append((L("Language"), l)) }
        if !t.name.isEmpty { rows.append((L("Title"), t.name)) }
        if t.isDefault { rows.append((L("Default"), L("Yes"))) }
        return rows
    }

    static func mkvCodec(_ id: String) -> String {
        switch id {
        case "V_MPEG4/ISO/AVC": return "H.264 (AVC)"
        case "V_MPEGH/ISO/HEVC": return "H.265 (HEVC)"
        case "V_AV1": return "AV1"
        case "V_VP9": return "VP9"
        case "V_VP8": return "VP8"
        case "V_MPEG2": return "MPEG-2"
        case "V_MPEG1": return "MPEG-1"
        case "V_MS/VFW/FOURCC": return "VFW (VC-1, MPEG-4 or other)"
        case let s where s.hasPrefix("V_MPEG4/ISO/"): return "MPEG-4 Part 2"
        case let s where s.hasPrefix("V_PRORES"): return "Apple ProRes"
        case let s where s.hasPrefix("A_AAC"): return "AAC"
        case "A_AC3": return "Dolby Digital (AC-3)"
        case "A_EAC3": return "Dolby Digital Plus (E-AC-3)"
        case "A_DTS": return "DTS"
        case "A_DTS/EXPRESS": return "DTS Express"
        case "A_DTS/LOSSLESS": return "DTS-HD Master Audio"
        case "A_TRUEHD": return "Dolby TrueHD"
        case "A_MLP": return "MLP"
        case "A_OPUS": return "Opus"
        case "A_VORBIS": return "Vorbis"
        case "A_FLAC": return "FLAC"
        case "A_ALAC": return "Apple Lossless (ALAC)"
        case "A_MPEG/L3": return "MP3"
        case "A_MPEG/L2": return "MPEG Layer II"
        case let s where s.hasPrefix("A_PCM"): return "PCM"
        case "S_TEXT/UTF8": return "SubRip (SRT)"
        case "S_TEXT/ASS", "S_TEXT/SSA", "S_ASS", "S_SSA": return "ASS/SSA"
        case "S_TEXT/WEBVTT": return "WebVTT"
        case "S_HDMV/PGS": return L("PGS (Blu-ray, picture-based)")
        case "S_VOBSUB": return L("VobSub (DVD, picture-based)")
        default: return id
        }
    }

    // MARK: libavformat (WMV/ASF)

    private static func fromFFmpeg(_ url: URL) -> (MediaInfo, Double, String) {
        var info = MediaInfo()
        var c: UnsafeMutablePointer<AVFormatContext>?
        guard FFOpen.open(&c, url) >= 0, let ctx = c else { return (info, 0, url.pathExtension.uppercased()) }
        defer { FFOpen.close(&c) }
        _ = FFOpen.streamInfo(ctx)
        let container = ctx.pointee.iformat.map { String(cString: $0.pointee.long_name) } ?? url.pathExtension.uppercased()
        let duration = ctx.pointee.duration > 0 ? Double(ctx.pointee.duration) / Double(AV_TIME_BASE) : 0
        for i in 0..<Int(ctx.pointee.nb_streams) {
            guard let s = ctx.pointee.streams[i] else { continue }
            let p = s.pointee.codecpar.pointee
            var codec = avcodec_descriptor_get(p.codec_id).map { String(cString: $0.pointee.long_name) } ?? String(cString: avcodec_get_name(p.codec_id))
            if let prof = avcodec_profile_name(p.codec_id, p.profile) { codec += " " + String(cString: prof) }
            var rows = [(L("Codec"), codec)]
            switch p.codec_type {
            case AVMEDIA_TYPE_VIDEO:
                rows.append((L("Resolution"), "\(p.width) × \(p.height)"))
                let fr = s.pointee.avg_frame_rate.num > 0 ? s.pointee.avg_frame_rate : s.pointee.r_frame_rate
                if fr.num > 0, fr.den > 0 { rows.append((L("Frame rate"), frames(av_q2d(fr)))) }
                if p.field_order != AV_FIELD_PROGRESSIVE && p.field_order != AV_FIELD_UNKNOWN { rows.append((L("Scan"), L("Interlaced"))) }
                if p.bit_rate > 0 { rows.append((L("Bitrate"), rate(Double(p.bit_rate)))) }
                info.sections.append(Section(title: L("Video"), rows: rows))
            case AVMEDIA_TYPE_AUDIO:
                var layout = p.ch_layout
                var buf = [CChar](repeating: 0, count: 64)
                let described = av_channel_layout_describe(&layout, &buf, buf.count) > 0 && layout.order == AV_CHANNEL_ORDER_NATIVE
                let n = Int(p.ch_layout.nb_channels)
                let name = String(cString: buf)
                rows.append((L("Channels"), described && n > 2 && name != channels(n) ? "\(channels(n)) (\(name))" : channels(n)))
                rows.append((L("Sample rate"), hz(Double(p.sample_rate))))
                if p.bits_per_raw_sample > 0 { rows.append((L("Bit depth"), String(format: L("%d-bit"), Int(p.bits_per_raw_sample)))) }
                if p.bit_rate > 0 { rows.append((L("Bitrate"), rate(Double(p.bit_rate)))) }
                info.sections.append(Section(title: L("Audio"), rows: rows))
            case AVMEDIA_TYPE_SUBTITLE:
                info.sections.append(Section(title: L("Subtitles"), rows: [(L("Format"), codec)]))
            default: break
            }
        }
        return (info, duration, container)
    }

    /// Duration only, cheaply (for the playlist): AVFoundation, else the container header via libavformat.
    static func duration(_ url: URL) async -> Double? {
        let a = AVURLAsset(url: url)
        if (try? await a.load(.isPlayable)) == true, let d = try? await a.load(.duration).seconds, d > 0 { return d }
        return await Task.detached {
            var c: UnsafeMutablePointer<AVFormatContext>?
            guard FFOpen.open(&c, url) >= 0, let ctx = c else { return nil }
            defer { FFOpen.close(&c) }
            if ctx.pointee.duration <= 0 { _ = FFOpen.streamInfo(ctx) }
            return ctx.pointee.duration > 0 ? Double(ctx.pointee.duration) / Double(AV_TIME_BASE) : nil
        }.value
    }

    // MARK: formatting

    static func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
    static func rate(_ bps: Double) -> String { bps >= 1e6 ? String(format: "%.1f Mb/s", bps / 1e6) : String(format: "%.0f kb/s", bps / 1e3) }
    static func hz(_ r: Double) -> String { r.truncatingRemainder(dividingBy: 1000) == 0 ? String(format: "%.0f kHz", r / 1000) : String(format: "%.1f kHz", r / 1000) }
    static func frames(_ f: Double) -> String { abs(f - f.rounded()) < 0.005 ? String(format: "%.0f fps", f) : String(format: "%.3f fps", f) }
    static func channels(_ n: Int) -> String { [1: L("Mono"), 2: L("Stereo"), 6: "5.1", 8: "7.1"][n] ?? String(format: L("%d channels"), n) }
    static func language(_ code: String) -> String? {
        guard !code.isEmpty, code != "und" else { return nil }
        return Locale.current.localizedString(forIdentifier: code) ?? Locale.current.localizedString(forLanguageCode: code) ?? code
    }
    static func fourCC(_ v: FourCharCode) -> String {
        let s = String(bytes: [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)], encoding: .macOSRoman) ?? "?"
        return s.trimmingCharacters(in: .whitespaces)
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// The info overlay (top right): sections of label/value rows on a dark rounded panel.
/// A click on a row shows only that row (under its heading), a click on a heading only that section; the same click again,
/// or hiding the info, shows everything (owner 2026-12-15). A pinned row drops its heading and the label column's gap (its
/// value follows 10 pt after its label), the file name shows its value alone; the panel then narrows to its text and
/// `PlayerView.layout` slides it into the corner, as far from the top as from the right (owner, same day: compact). The text is not selectable: a selectable label swapped in the
/// field editor on a click, which dropped the fonts, colours and tab column until the click went elsewhere (owner's report).
/// The info panel as the user left it, kept across videos, windows, quits and updates (owner 2026-12-21): shown or not, pinned
/// (⇧I), and the section or row a click picked (the compact one-line panel). Names are the shown (translated) titles.
enum InfoMemory {
    static var shown: Bool { get { UserDefaults.standard.bool(forKey: "infoShown") } set { UserDefaults.standard.set(newValue, forKey: "infoShown") } }
    static var pinned: Bool { get { UserDefaults.standard.bool(forKey: "infoPinned") } set { UserDefaults.standard.set(newValue, forKey: "infoPinned") } }
    static var row: (section: String, key: String?)? {
        get { (UserDefaults.standard.array(forKey: "infoRow") as? [String]).flatMap { $0.isEmpty ? nil : ($0[0], $0.count > 1 ? $0[1] : nil) } }
        set { if let r = newValue { UserDefaults.standard.set([r.section] + (r.key.map { [$0] } ?? []), forKey: "infoRow") } else { UserDefaults.standard.removeObject(forKey: "infoRow") } }
    }
    /// Rows picked together with ⌥ (section, key pairs).
    static var rows: [(section: String, key: String)] {
        get { ((UserDefaults.standard.array(forKey: "infoRows") as? [[String]]) ?? []).compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil } }
        set { if newValue.isEmpty { UserDefaults.standard.removeObject(forKey: "infoRows") } else { UserDefaults.standard.set(newValue.map { [$0.section, $0.key] }, forKey: "infoRows") } }
    }
}

final class InfoPanel: NSView {
    /// A text view (not a label, which needs the field editor to take clicks) that only reports which character was clicked.
    private final class Lines: NSTextView {
        var onClick: ((Int) -> Void)?
        override func mouseDown(with e: NSEvent) {
            guard e.clickCount == 1 else { return }       // a double-click is one pin, not a pin and its undoing
            let i = characterIndexForInsertion(at: convert(e.locationInWindow, from: nil))
            onClick?(min(max(0, i), max(0, (textStorage?.length ?? 1) - 1)))
        }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
        override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
        override var acceptsFirstResponder: Bool { false }
    }
    private let text = Lines(frame: .zero)
    private let effect = NSVisualEffectView()
    private let scroll = NSScrollView()
    private let doc = FlippedView()
    private var content: NSScrollView { scroll }
    private final class FlippedView: NSView { override var isFlipped: Bool { true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        Glass.style(effect)
        appearance = NSAppearance(named: .darkAqua)
        addSubview(effect)
        text.isEditable = false; text.isSelectable = false; text.drawsBackground = false
        text.textContainerInset = .zero; text.textContainer?.lineFragmentPadding = 0
        text.textContainer?.widthTracksTextView = false; text.isVerticallyResizable = false; text.isHorizontallyResizable = false
        text.onClick = { [weak self] in self?.clicked($0) }
        scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay; scroll.verticalScrollElasticity = .allowed
        // macOS insets a scroll view under the title bar by its height: the pill, flush at the top, had its line pushed 32 pt down, out
        // of sight, when the window took a new video's shape (owner 2026-12-22: "a blank compact info panel")
        scroll.automaticallyAdjustsContentInsets = false
        doc.addSubview(text); scroll.documentView = doc
        addSubview(scroll)
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("File info"))
        setAccessibilityHelp(L("Click a line to show only that line; click it again to show everything."))
    }
    required init?(coder: NSCoder) { fatalError() }

    static let width: CGFloat = 340
    /// For a harness: the view that takes clicks, and what is pinned.
    var textForTest: NSView { text }
    var pinnedForTest: (section: String, key: String?)? { pin }
    /// One row pinned: the panel narrows to its text and sits in the corner.
    /// Rows pinned together: picked with ⌥-clicks, shown when ⌥ is let go (owner 2026-12-21). Empty: `pin` decides.
    var rows: [(section: String, key: String)] = InfoMemory.rows
    /// Rows ⌥-clicked so far while ⌥ is still down; marked in the accent colour until it is let go.
    private var picking: [(section: String, key: String)] = []
    private var flagsMonitor: Any?
    var isPinnedRow: Bool { pin?.key != nil || !rows.isEmpty }
    /// For a harness: what ⌥ being let go does.
    func optionUpForTest() { optionUp() }
    func clickForTest(line: String) {
        guard let r = (text.string as NSString).range(of: line) as NSRange?, r.location != NSNotFound else { return }
        clicked(r.location)
    }

    private var info: MediaInfo?
    /// The frame on screen, as a row above the file's own (owner, 2026-12-14: for stepping with , and .); nil: no row.
    private var frameLine: String?
    /// What a click left showing: a section (key nil) or one row of it. Matched by names, so a pinned Frame row keeps updating.
    var pin: (section: String, key: String?)? = InfoMemory.row
    /// Character ranges of the text as drawn, each with the section and row (nil: the heading) it shows.
    private var spans: [(range: NSRange, section: String, key: String?)] = []

    func setFrame(_ line: String?) {
        guard line != frameLine else { return }
        frameLine = line
        if let info { show(info) }
    }
    /// Until the file has been read: its name, when that is among the pinned rows; else nothing at all, rather than an empty pill.
    func opening(_ name: String) {
        guard info == nil else { return }
        let file = L("File"), key = L("Name")
        if rows.contains(where: { $0.section == file && $0.key == key }) || rows.isEmpty && pin?.section == file && pin?.key == key {
            let all = rows
            show(MediaInfo(sections: [MediaInfo.Section(title: file, rows: [(key, name)])]))
            rows = all; info = nil                        // the file's own rows, and the frame, come with `show`
        } else { effect.isHidden = true }
    }
    /// Nothing to show yet, and nothing drawn.
    var blankForTest: Bool { effect.isHidden }
    /// Everything shows again (the info was hidden).
    func unpin() {
        endPicking()
        guard pin != nil || !rows.isEmpty else { return }
        pin = nil; rows = []; InfoMemory.rows = []; if let info { show(info) }
    }
    private func endPicking() { if let m = flagsMonitor { NSEvent.removeMonitor(m); flagsMonitor = nil }; picking = [] }
    /// ⌥-click: the row joins (or leaves) the pick, the list stays as it is until ⌥ is let go.
    private func pick(_ s: (range: NSRange, section: String, key: String?)) {
        // a heading picks its section's rows
        let add: [(section: String, key: String)] = s.key.map { [(s.section, $0)] } ?? spans.compactMap { $0.section == s.section ? $0.key.map { (s.section, $0) } : nil }
        if picking.isEmpty, !rows.isEmpty { picking = rows }   // ⌥-clicks on a compact list add to it
        if add.allSatisfy({ a in picking.contains { $0 == a } }) { picking.removeAll { p in add.contains { $0 == p } } }
        else { for a in add where !picking.contains(where: { $0 == a }) { picking.append(a) } }
        if flagsMonitor == nil {
            flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
                if !e.modifierFlags.contains(.option) { self?.optionUp() }; return e }
        }
        if !NSEvent.modifierFlags.contains(.option), !Self.testing { optionUp(); return }   // let go before the monitor was up
        if let info { show(info) }
    }
    static var testing = false
    /// ⌥ let go: the picked rows become the compact list (one row is a plain pin, none shows everything).
    private func optionUp() {
        let p = picking; endPicking()
        let from = frame
        switch p.count {
        case 0: rows = []; pin = nil
        case 1: rows = []; pin = (p[0].section, p[0].key)
        default: rows = p; pin = nil
        }
        InfoMemory.rows = rows; InfoMemory.row = pin
        relayout(from: from)
    }

    private func clicked(_ i: Int) {
        // a click on the blank line between sections counts for the line nearest it
        guard let s = spans.first(where: { NSLocationInRange(i, $0.range) }) ?? spans.min(by: {
            min(abs(i - $0.range.location), abs(i - NSMaxRange($0.range))) < min(abs(i - $1.range.location), abs(i - NSMaxRange($1.range))) }) else { return }
        if NSEvent.modifierFlags.contains(.option) || Self.testingOption { pick(s); return }
        if !rows.isEmpty { rows = []; InfoMemory.rows = []; pin = nil }       // a click on a compact list shows everything
        else { pin = pin.map { $0.section == s.section && $0.key == s.key } == true ? nil : (s.section, s.key) }
        InfoMemory.row = pin                              // a file without that row shows everything, and the choice stays for the next
        relayout(from: frame)
    }
    static var testingOption = false
    private func relayout(from: NSRect) {
        superview?.superview?.needsLayout = true          // the playlist on the right keeps clear of a pinned row
        if let info { show(info) }
        guard let sv = superview, Motion.d(0.24) > 0 else { superview?.needsLayout = true; return }
        // Size and place follow what shows, slid there by hand, a step per screen refresh: AppKit's animation of the frame
        // let the frosted backing, the scroll view and the text each move on their own and the panel jumped (owner, 2026-12-15).
        slide = (from, CACurrentMediaTime(), Motion.d(0.24))
        content.alphaValue = 0
        if link == nil { link = displayLink(target: self, selector: #selector(step)); link?.add(to: .main, forMode: .common) }
        // a window that isn't drawing (minimised, covered, off screen) gets no refreshes: the slide still ends on time
        let s0 = slide!.start
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.d(0.24) + 0.05) { [weak self] in
            guard let self, self.slide?.start == s0 else { return }
            self.place(self.goal)
        }
        sv.needsLayout = true; sv.layoutSubtreeIfNeeded()
    }

    /// A click anywhere on the panel is a click on the line nearest it (before, the margins passed the click to the video,
    /// where a single click plays or pauses: owner, 2026-12-15).
    override func mouseDown(with e: NSEvent) {
        guard e.clickCount == 1, text.textStorage?.length ?? 0 > 0 else { return }
        var p = text.convert(e.locationInWindow, from: nil)
        p.x = min(max(p.x, 0), text.bounds.width - 1); p.y = min(max(p.y, 0), text.bounds.height - 1)
        clicked(min(max(0, text.characterIndexForInsertion(at: p)), (text.textStorage?.length ?? 1) - 1))
    }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    /// Picture in Picture with the touch button off: clicks go through to the video like every other gesture there.
    var locked = false
    override func hitTest(_ point: NSPoint) -> NSView? { locked ? nil : super.hitTest(point) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    /// The slide after a pin: where it set out from, when, and how long.
    private var slide: (from: NSRect, start: CFTimeInterval, length: Double)?
    private var link: CADisplayLink?
    /// Where `PlayerView.layout` wants the panel; during a slide the frame is on its way there.
    private var goal = NSRect.zero
    func place(_ r: NSRect) {
        goal = r
        guard let s = slide else { frame = r; return }
        let p = min(1, (CACurrentMediaTime() - s.start) / s.length)
        let e = p < 0.5 ? 4 * p * p * p : 1 - pow(-2 * p + 2, 3) / 2          // ease in and out
        // each edge on its own way, rounded on its own: rounding the origin and the size apart wobbled the top edge a point
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { (a + (b - a) * CGFloat(e)).rounded() }
        let x0 = mix(s.from.minX, r.minX), x1 = mix(s.from.maxX, r.maxX), y0 = mix(s.from.minY, r.minY), y1 = mix(s.from.maxY, r.maxY)
        frame = NSRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        content.alphaValue = CGFloat(min(1, max(0, (p - 0.25) / 0.6)))          // the new lines fade in as it settles
        if p >= 1 { slide = nil; link?.invalidate(); link = nil; frame = r; content.alphaValue = 1 }
    }
    @objc private func step() { place(goal) }
    /// For a harness: whether a slide is under way.
    var slidingForTest: Bool { slide != nil }

    func show(_ info: MediaInfo) {
        self.info = info
        effect.isHidden = false
        var info = info
        if let f = frameLine { info.sections.insert(MediaInfo.Section(title: L("Position"), rows: [(L("Frame"), f)]), at: 0) }
        if !rows.isEmpty {                                // several rows: those of them this file has, in the info's order
            let secs = info.sections.compactMap { sec -> MediaInfo.Section? in
                var t = sec; t.rows = sec.rows.filter { r in rows.contains { $0.section == sec.title && $0.key == r.0 } }; return t.rows.isEmpty ? nil : t }
            if secs.isEmpty { rows = [] } else { info.sections = secs; pin = nil }
        }
        if rows.isEmpty, let p = pin {                    // a pin that this file doesn't have shows everything
            if let i = info.sections.firstIndex(where: { $0.title == p.section }) {
                var sec = info.sections[i]
                if let k = p.key { sec.rows = sec.rows.filter { $0.0 == k } }
                if sec.rows.isEmpty && p.key != nil { pin = nil } else { info.sections = [sec] }
            } else { pin = nil }
        }
        let s = NSMutableAttributedString()
        spans = []
        let head: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.labelColor]
        let key: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]
        let val: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor.labelColor]
        let one = pin?.key != nil || !rows.isEmpty        // pinned rows: no heading; the file name without its label
        let marked: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.controlAccentColor]
        for (i, sec) in info.sections.enumerated() {
            if i > 0, rows.isEmpty { s.append(NSAttributedString(string: "\n", attributes: head)) }
            let h = s.length
            if !one {
                s.append(NSAttributedString(string: sec.title + "\n", attributes: head))
                spans.append((NSRange(location: h, length: s.length - h), sec.title, nil))
            }
            for (k, v) in sec.rows {
                let r = s.length
                if !(one && k == L("Name")) { s.append(NSAttributedString(string: k + "\t", attributes: key)) }
                s.append(NSAttributedString(string: v + "\n", attributes: picking.contains { $0.section == sec.title && $0.key == k } ? marked : val))
                spans.append((NSRange(location: r, length: s.length - r), sec.title, k))
            }
        }
        if s.length > 0 { s.deleteCharacters(in: NSRange(location: s.length - 1, length: 1)) }
        // the label column: 88 pt for the list; one row: just past its label, so nothing is left empty (a value alone: 0)
        let col: CGFloat = !one ? 88 : s.string.contains("\t") ? (s.string.components(separatedBy: "\n").map { l in l.contains("\t") ? ceil(NSAttributedString(string: l.components(separatedBy: "\t")[0], attributes: key).size().width) + 10 : 0 }.max() ?? 0) : 0
        let para = NSMutableParagraphStyle()
        para.tabStops = [NSTextTab(textAlignment: .left, location: col)]
        para.headIndent = col                             // a long value wraps under itself
        para.paragraphSpacing = 2
        // one pinned row never wraps: narrower than its text (a PiP window resized small) it was pushed onto a second line the
        // 24 pt pill doesn't show, and the pill went blank (owner 2026-12-20); it loses its middle instead
        if one { para.lineBreakMode = .byTruncatingMiddle }
        s.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: s.length))
        text.textStorage?.setAttributedString(s)
        setAccessibilityValue(s.string)
        needsLayout = true
    }

    /// The text's height at width `w`.
    private func textHeight(_ w: CGFloat) -> CGFloat {
        guard let lm = text.layoutManager, let tc = text.textContainer else { return 0 }
        tc.containerSize = NSSize(width: w, height: .greatestFiniteMagnitude)
        lm.ensureLayout(for: tc)
        return ceil(lm.usedRect(for: tc).height)
    }
    /// One row in Picture in Picture: a pill as tall as the window's buttons (24 pt, `PiPChrome`), text centred (owner 2026-12-16).
    /// Compact: only the top right and bottom left corners round (owner 2026-12-21).
    var compact = false { didSet { guard compact != oldValue else { return }
        effect.layer?.cornerRadius = compact ? 12 : 10
        effect.layer?.maskedCorners = compact ? [.layerMaxXMaxYCorner, .layerMinXMinYCorner] : [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        needsLayout = true } }
    /// Lines in a compact list (several pinned rows).
    private var lineCount: Int { max(1, (text.string as NSString).components(separatedBy: "\n").count) }
    private var sidePad: CGFloat { compact ? 10 : 14 }
    /// Height for the current text at the panel's width.
    // the full panel: 6 pt above the first heading (owner 2026-12-21: half the old 12), 12 below the last line
    var fittingHeight: CGFloat { compact ? (lineCount > 1 ? textHeight(fittingWidth - 2 * sidePad) + 12 : 24) : textHeight(fittingWidth - 28) + 18 }
    /// The panel's width: the full width, or with one row pinned just its text (up to the full width).
    var fittingWidth: CGFloat {
        guard isPinnedRow, let s = text.textStorage else { return Self.width }
        let r = s.boundingRect(with: NSSize(width: Self.width - 28, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return min(Self.width, ceil(r.width) + 2 * sidePad + 2)
    }

    override func layout() {
        super.layout()
        effect.frame = bounds
        scroll.frame = compact ? bounds : bounds.insetBy(dx: 0, dy: 4)
        // during a slide the text keeps the width it ends at (no rewrapping on the way) and the panel clips it
        let w = (slide == nil ? bounds.width : goal.width) - 2 * sidePad
        let h = textHeight(w)
        let top: CGFloat = compact ? max(0, ((slide == nil ? bounds.height : goal.height) - h) / 2).rounded() : 2
        // The panel and its backing slide (a pin's animation); the text inside never does: animated inside the scroll
        // view, the document shrank under a clip view left scrolled down, and a pinned line showed cut off at the bottom
        // with a scroller (owner's screenshot, 2026-12-15). Text that fits starts at the top with no scroller.
        let fits = slide != nil || compact || h + top + 8 <= scroll.contentSize.height + 1
        NSAnimationContext.runAnimationGroup { c in
            c.duration = 0; c.allowsImplicitAnimation = false
            CATransaction.begin(); CATransaction.setDisableActions(true)
            scroll.hasVerticalScroller = !fits
            doc.frame = NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: max(compact ? h + 2 * top : h + top + 8, scroll.contentSize.height))
            text.frame = NSRect(x: sidePad, y: top, width: w, height: h)
            if fits || isPinnedRow { scroll.contentView.scroll(to: .zero); scroll.reflectScrolledClipView(scroll.contentView) }
            CATransaction.commit()
        }
    }
    /// For a harness: how far the list is scrolled, and whether a scroller is offered.
    var scrollForTest: (offset: CGFloat, scroller: Bool) { (scroll.contentView.bounds.origin.y, scroll.hasVerticalScroller) }
}

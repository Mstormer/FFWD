import CoreMedia
import Foundation

/// Whether a file's picture can go to a TV as it is. Decided from the headers alone, before anything is served:
/// a copied video is untouched, so whatever the TV can't decode has to be said here, in words, not found out as a black screen.
/// Sound never decides it (the stream handles sound, or leaves out a track nobody can decode).
enum AirPlayPlan: Equatable {
    case system, copy, convert, no(String /* localized reason */)

    /// Whether FFWD can turn a picture into one a TV plays. While it can't, `plan` says no, in words, where it would say convert.
    static var canConvert: Bool { AirPlaySession.converter != nil }

    /// What a container is to AirPlay, by its file extension or FFmpeg's name for it ("mov,mp4,m4a").
    private enum Kind { case matroska, apple, copied, other }
    private static func kind(_ container: String) -> Kind {
        let n = Set(container.lowercased().split(separator: ",").map(String.init))
        return !n.isDisjoint(with: ["mkv", "webm", "mk3d", "matroska"]) ? .matroska
            : !n.isDisjoint(with: ["mp4", "m4v", "mov", "qt", "3gp", "3g2"]) ? .apple
            : !n.isDisjoint(with: ["ts", "m2ts", "mts", "m2t", "tp", "trp", "mpegts", "avi", "divx"]) ? .copied : .other
    }

    /// For files read by something other than FFWD's own Matroska reader. `container`: the file's extension or FFmpeg's name for it.
    /// `.copy` is a hope: whether the picture can be cut into pieces is known only once the source is open.
    static func plan(_ v: AirVideo, container: String, remote: Bool) -> AirPlayPlan {
        let kind = kind(container)
        if kind == .apple, v.codec == .h264 || v.codec == .hevc, v.format.flatMap(plays) != false { return .system }
        guard v.coded.width > 0, v.coded.height > 0 else { return .no(L("This file is missing details AirPlay needs about its video")) }
        /// Converted, or the reason why not.
        func convert(_ why: String) -> AirPlayPlan { remote ? .no(L("AirPlay can't send this kind of video from the web yet")) : canConvert ? .convert : .no(why) }
        // a phone's sideways ProRes would arrive lying down: nothing here turns the picture
        if v.rotated { return .no(L("AirPlay can't send this video yet")) }
        let words: String, atom: String
        switch v.codec {
        case .other(let n): return convert(String(format: L("AirPlay can't send this video's format (%@) yet"), n))
        case .h264: (words, atom) = ("H.264", "avcC")
        case .hevc: (words, atom) = ("HEVC", "hvcC")
        }
        if kind == .other || remote && kind != .matroska { return convert(L("AirPlay can't send this kind of file yet")) }
        if v.doviProfile == 5 { return convert(L("AirPlay can't send this kind of Dolby Vision video yet")) }
        guard v.coded.width <= 4096, v.coded.height <= 2304 else { return convert(L("This video is too large for AirPlay (the most is 4096 × 2304)")) }
        // Matroska's is copied as it always was until it can be converted
        if v.interlaced, kind != .matroska || canConvert, !(remote && kind == .matroska) { return convert(L("AirPlay can't send interlaced video yet")) }
        let atoms = v.format.flatMap { CMFormatDescriptionGetExtension($0, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any] }
        guard let set = (atoms?[atom] as? Data).map([UInt8].init), let ok = v.codec == .h264 ? avcPlays(set) : hevcPlays(set) else {
            return convert(L("This file is missing details AirPlay needs about its video"))
        }
        return ok ? .copy : convert(String(format: L("A TV can't play this kind of %@ video"), words))
    }

    /// Whether a TV decodes this kind of H.264 or HEVC; nil: another codec, or no telling.
    static func plays(_ f: CMFormatDescription) -> Bool? {
        let atoms = CMFormatDescriptionGetExtension(f, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any]
        return (atoms?["avcC"] as? Data).flatMap { avcPlays([UInt8]($0)) } ?? (atoms?["hvcC"] as? Data).flatMap { hevcPlays([UInt8]($0)) }
    }

    /// Never `.system`: AVPlayer can't open Matroska.
    static func plan(tracks: [MKVFile.Track], timecodeScale: Int64) -> AirPlayPlan {
        // the first video track, the one the player and the stream use
        guard let v = tracks.first(where: { $0.type == 1 }) else { return .no(L("There is no video in this file for AirPlay to send")) }
        let avc = v.codecID == "V_MPEG4/ISO/AVC"
        /// Converted, or the reason why not. (One FFWD can't decode either fails when the converter opens it.)
        func convert(_ why: String) -> AirPlayPlan { canConvert ? .convert : .no(why) }
        guard avc || v.codecID == "V_MPEGH/ISO/HEVC" else {
            return convert(String(format: L("AirPlay can't send this video's format (%@) yet"), name(v.codecID)))
        }
        guard !v.encoded else { return convert(L("This file packs its video in a way AirPlay can't send yet")) }
        // a timestamp unit that doesn't divide a second can't be an MP4 timescale
        guard timecodeScale > 0, 1_000_000_000 % timecodeScale == 0 else { return convert(L("This file's timing is unusual, so AirPlay can't send it yet")) }
        guard v.width <= 4096, v.height <= 2304 else { return convert(L("This video is too large for AirPlay (the most is 4096 × 2304)")) }
        let unreadable = convert(L("This file is missing details AirPlay needs about its video"))
        // nonsense sizes or colour codes: no format description can be made from them
        guard v.width > 0, v.height > 0, [v.primaries, v.transfer, v.matrix].allSatisfy({ (0...255).contains($0) }),
              let cp = v.codecPrivate, let ok = avc ? avcPlays([UInt8](cp)) : hevcPlays([UInt8](cp)) else { return unreadable }
        guard ok else {
            return convert(String(format: L("A TV can't play this kind of %@ video"), name(v.codecID)))
        }
        // profile 5 has no ordinary picture underneath (a TV would show green and purple); 7 and 8 do
        if !avc, v.doviProfile == 5 { return convert(L("AirPlay can't send this kind of Dolby Vision video yet")) }
        return .copy
    }

    private static func name(_ id: String) -> String {
        id == "V_MS/VFW/FOURCC" ? L("an older Windows format") : id.hasPrefix("V_") ? MediaInfo.mkvCodec(id) : L("unknown")
    }

    /// An avcC record: true for 8-bit 4:2:0 Baseline, Main and High, false for what TVs don't decode, nil when it can't be read.
    private static func avcPlays(_ c: [UInt8]) -> Bool? {
        guard c.count > 6, c[0] == 1 else { return nil }
        let profiles: Set<UInt8> = [66, 77, 100]
        guard profiles.contains(c[1]) else { return false }
        var o = 6
        let count = Int(c[5] & 0x1F)
        guard count > 0 else { return nil }
        for _ in 0..<count {
            guard o + 2 <= c.count else { return nil }
            let n = Int(c[o]) << 8 | Int(c[o + 1]); o += 2
            guard n >= 4, n <= c.count - o, c[o] & 0x1F == 7 else { return nil }
            var r = Bits(c[(o + 1)..<(o + n)]); o += n
            guard let profile = r.read(8), r.read(16) != nil, r.golomb() != nil else { return nil }   // constraints and level, id
            guard profiles.contains(UInt8(profile)) else { return false }
            guard profile == 100 else { continue }                                  // Baseline and Main are 8-bit 4:2:0 by definition
            // High also allows monochrome, and muxers have labelled deeper streams with it: the set itself says
            guard let chroma = r.golomb() else { return nil }
            guard chroma == 1 else { return false }
            guard let luma = r.golomb(), let colour = r.golomb() else { return nil }
            guard luma == 0, colour == 0 else { return false }
        }
        return true
    }

    /// An hvcC record's fixed header: true for Main and Main 10 in 4:2:0.
    private static func hevcPlays(_ c: [UInt8]) -> Bool? {
        guard c.count >= 23, c[0] <= 1, c[1] != 0 else { return nil }      // byte 1 is 0 in start-code (Annex B) data
        return c[1] >> 6 == 0 && (1...2).contains(c[1] & 0x1F)             // profile space, Main or Main 10
            && c[16] & 3 == 1 && c[17] & 7 <= 2 && c[18] & 7 <= 2          // 4:2:0, 8 to 10 bits
    }

    /// Bits of a parameter set, the 00 00 03 escapes taken out; nil past the end.
    private struct Bits {
        private var d: [UInt8] = []
        private var at = 0
        init(_ s: ArraySlice<UInt8>) {
            var zeros = 0
            for b in s.prefix(64) {                                         // all that is read sits at the very front
                if zeros >= 2, b == 3 { zeros = 0; continue }
                zeros = b == 0 ? zeros + 1 : 0
                d.append(b)
            }
        }
        mutating func read(_ n: Int) -> Int? {
            guard n <= d.count * 8 - at else { return nil }
            var v = 0
            for _ in 0..<n { v = v << 1 | Int(d[at / 8] >> (7 - at % 8) & 1); at += 1 }
            return v
        }
        /// An unsigned Exp-Golomb number.
        mutating func golomb() -> Int? {
            var zeros = 0
            while true {
                guard let b = read(1) else { return nil }
                if b == 1 { break }
                zeros += 1
                if zeros > 31 { return nil }
            }
            guard let rest = read(zeros) else { return nil }
            return 1 << zeros - 1 + rest
        }
    }
}

import AVFoundation
import Accelerate
import CFFmpeg

/// One request as the server hands it on. `fromHere`: the peer is this Mac, not the TV. `stop` turns true when nobody waits for the answer any more.
struct AirRequest { let path: String; let fromHere: Bool; let stop: Locked<Bool> }
/// live: handed out as it is made; false: failed or stopped.
enum AirBody { case whole(Data), live((_ out: (Data) -> Void) -> Bool) }
struct AirAnswer { let type: String; let body: AirBody }

/// A film as HLS (fragmented MP4) made on request, for AirPlay: AVPlayer can't open Matroska and the like, so FFWD serves it an address
/// instead and the TV fetches the pieces from the Mac. The picture comes from one `AirMaker`, copied untouched wherever a TV can play it.
/// Sound that a TV takes as it is (AAC-LC, AC-3, E-AC-3) is copied too; the rest is decoded by FFWD's own FFmpeg source and encoded to
/// stereo AAC. Nothing is written to disk. Thread-safe; `respond` blocks, on the server's queues.
///
/// Clock, owned here: FFWD's film time - `offset` = item time (the player's; 0 is the first picture), and item time + `lead` = the times
/// inside the pieces, never negative. Nothing else converts between them.
final class AirStream {
    enum Remedy { case convert, smaller, fail(String) }          // fail: a localized sentence
    let source: AirSource
    let duration: Double, starts: [Double], lead: Int
    let offset: Double                                           // source.first - source.zero
    /// The sound track sent, as an index into the file's audio tracks (nil: none that can be decoded).
    let chosen: Int?
    let subtitles: AirSubtitles
    let audioNames: [String]                                 // as the Audio menu lists them, every track of the file
    private let maker: AirMaker
    var converted: Bool { maker.live }                       // for harnesses
    private let lengths: [Double], videoList: Data
    private let head: String, variants: [String]                 // the master, without what subtitles add to it
    private let sounds: [String: AirSound]
    private let target: Int                                      // the longest piece of any playlist, whole seconds
    private let closed = Locked(false)
    private let trouble = Locked<(told: Bool, call: ((Remedy) -> Void)?)>((false, nil))
    /// The stream can't go on as it is. Any thread, at most once.
    var onTrouble: ((Remedy) -> Void)? { get { trouble.value.call } set { trouble.mutate { $0.call = newValue } } }

    func item(_ film: Double) -> Double { film - offset }
    func film(_ item: Double) -> Double { item + offset }

    /// A Matroska file on disk, its picture copied.
    convenience init?(url: URL, audio: Int?) {
        guard let s = AirMKVTable(url: url), let m = AirCopy(s) else { return nil }
        self.init(source: s, maker: m, audio: audio, texts: [])
    }

    /// nil when the maker has nothing to send. `audio`: index of the track to be the default (nil, or one nothing here decodes: FFWD's
    /// usual choice, the first default track that plays, else the first that plays).
    init?(source: AirSource, maker: AirMaker, audio: Int?, texts: [AirText]) {
        let starts = maker.starts
        guard starts.count > 1, maker.lead > 0 else { return nil }
        self.source = source; self.maker = maker; self.starts = starts; lead = maker.lead
        duration = starts[starts.count - 1]; offset = source.first - source.zero
        let lengths = zip(starts.dropFirst(), starts).map { $0 - $1 }, rate = maker.rate
        self.lengths = lengths

        // Sound: each track a rendition of its own, in AAC; AC-3 and E-AC-3 also as they are, for a TV with surround
        var all: [Int: (aac: AirSound, surround: AirSound?)] = [:], names: [String] = [], tracks: [(language: String, isDefault: Bool)] = []
        let gate = NSLock()
        if let m = source.mkv {
            let list = m.audioTracks
            names = MKVCodecs.audioNames(m); tracks = list.map { ($0.language, $0.isDefault) }
            let first = source.copy?.first ?? source.index?.startPTS ?? Int64((source.first * 1e9 / Double(m.timecodeScale)).rounded())
            let film = AirSound.Film(mkv: m, first: first, lead: lead, starts: starts)
            DispatchQueue.concurrentPerform(iterations: list.count) { i in
                guard let a = AirSound(film, track: list[i], index: i, id: "a\(i)", surround: false) else { return }
                let b = AirSound(film, track: list[i], index: i, id: "s\(i)", surround: true)
                gate.withLock { all[i] = (a, b) }
            }
        } else {
            let list = source.sounds, film = AirSound.Plain(source: source, lead: lead, starts: starts)
            names = list.enumerated().map { i, t in
                TrackName.make(i + 1, title: t.name, language: t.language == "und" ? nil : Locale.current.localizedString(forLanguageCode: t.language) ?? t.language, codec: String(cString: avcodec_get_name(t.codec)).uppercased(), channels: t.channels)
            }
            tracks = list.map { ($0.language, $0.isDefault) }
            DispatchQueue.concurrentPerform(iterations: list.count) { i in
                guard let h = AirSound.Head(film, list[i], index: i), let a = AirSound(film, h, id: "a\(i)", surround: false) else { return }
                let b = AirSound(film, h, id: "s\(i)", surround: true)
                gate.withLock { all[i] = (a, b) }
            }
        }
        let order = all.keys.sorted()
        let chosen = audio.flatMap { all[$0] == nil ? nil : $0 } ?? order.first { tracks[$0].isDefault } ?? order.first
        var out = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-INDEPENDENT-SEGMENTS\n", variants: [String] = []
        func add(_ group: String?, _ list: [AirSound]) {
            for r in list {
                let on = r.index == chosen
                out += "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"\(group ?? "")\",NAME=\"\(Self.quoted(names[r.index]))\"" + (Self.language(tracks[r.index].language).map { ",LANGUAGE=\"\($0)\"" } ?? "")
                    // only the chosen track may be picked unasked: AUTOSELECT on the others would let the TV's own language win over FFWD's choice
                    + ",DEFAULT=\(on ? "YES" : "NO"),AUTOSELECT=\(on ? "YES" : "NO"),CHANNELS=\"\(r.channels)\",URI=\"\(r.id).m3u8\"\n"
            }
            let codecs = ([maker.codecs] + list.map(\.codec)).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            variants.append("#EXT-X-STREAM-INF:BANDWIDTH=\(rate.peak + (list.map(\.rate.peak).max() ?? 0)),AVERAGE-BANDWIDTH=\(rate.average + (list.map(\.rate.average).max() ?? 0))"
                + ",CODECS=\"\(codecs.joined(separator: ","))\",RESOLUTION=\(Int(maker.size.width.rounded()))x\(Int(maker.size.height.rounded()))"
                // always there: AVPlayer refuses an HDR master without it (-1002)
                + String(format: ",FRAME-RATE=%.3f", locale: Locale(identifier: "en_US_POSIX"), AirVideo.rate(maker.fps)) + ",VIDEO-RANGE=\(maker.range)"
                + (group.map { ",AUDIO=\"\($0)\"" } ?? ""))
        }
        add(order.isEmpty ? nil : "aac", order.map { all[$0]!.aac })
        if order.contains(where: { all[$0]!.surround != nil }) { add("surround", order.map { all[$0]!.surround ?? all[$0]!.aac }) }
        self.chosen = chosen; audioNames = names
        // one target for every playlist, as HLS asks: a sound's longest piece can be a few ms over the picture's
        let target = max(1, Int((lengths + all.values.flatMap { $0.aac.lengths + ($0.surround?.lengths ?? []) }).max()!.rounded(.up)))
        self.target = target
        videoList = Self.playlist("v.mp4", lengths, target) { "v\($0).m4s" }
        head = out; self.variants = variants
        subtitles = AirSubtitles(texts, duration: duration, offset: offset, lead: lead)
        sounds = Dictionary(uniqueKeysWithValues: all.values.flatMap { [$0.aac] + ($0.surround.map { [$0] } ?? []) }.map { ($0.id, $0) })
    }

    /// "master.m3u8", "v.m3u8", "v.mp4", "v12.m4s", for sound "a0.m3u8", "a0.mp4", "a0-12.m4s" (surround: "s0…"), for text "t0.m3u8",
    /// "t0-12.vtt". nil: no such thing, it couldn't be made, or closed.
    func respond(_ r: AirRequest) -> AirAnswer? {
        guard !closed.value else { return nil }
        let a = answer(r)
        return closed.value ? nil : a
    }

    /// Later calls give nil. A call under way ends early; it holds this object, and so the file, until it has.
    func close() {
        closed.value = true
        onTrouble = nil
        maker.close(); source.close()
        sounds.values.forEach { $0.close() }
    }

    private func answer(_ r: AirRequest) -> AirAnswer? {
        let list = "application/vnd.apple.mpegurl", path = r.path
        func whole(_ type: String, _ d: Data) -> AirAnswer { AirAnswer(type: type, body: .whole(d)) }
        switch path {
        case "master.m3u8": return whole(list, master)
        case "v.m3u8": return whole(list, videoList)
        case "v.mp4": return whole("video/mp4", maker.initSegment)
        default: break
        }
        guard let dot = path.lastIndex(of: ".") else { return nil }
        let name = path[..<dot], ext = path[path.index(after: dot)...]
        if ext == "m4s", name.first == "v", let n = Self.number(name.dropFirst()), n < lengths.count { return piece(n, r.stop).map { AirAnswer(type: "video/mp4", body: $0) } }
        if name.first == "t" { return subtitles.respond(path, fromHere: r.fromHere).map { whole($0.type, $0.data) } }
        let part = name.split(separator: "-", omittingEmptySubsequences: false)
        guard let first = part.first, let a = sounds[String(first)] else { return nil }
        switch (ext, part.count) {
        case ("m3u8", 1): return whole(list, Self.playlist("\(a.id).mp4", a.lengths, target) { "\(a.id)-\($0).m4s" })
        case ("mp4", 1): return whole("audio/mp4", a.initSegment)
        case ("m4s", 2): return Self.number(part[1]).flatMap { a.piece($0, stop: r.stop) }.map { whole("audio/mp4", $0) }
        default: return nil
        }
    }

    /// Put together at each request: the texts can change while the film plays.
    private var master: Data {
        let on = subtitles.variantAttribute
        return Data((head + subtitles.masterLines + variants.map { $0 + on + "\nv.m3u8\n" }.joined()).utf8)
    }

    private func piece(_ n: Int, _ stop: Locked<Bool>) -> AirBody? {
        if maker.live { return .live { [self] out in !closed.value && make(n, stop, out) } }
        var d: Data?
        guard make(n, stop, { if d == nil { d = $0 } else { d!.append($0) } }), let d else { return nil }
        return .whole(d)
    }

    private func make(_ n: Int, _ stop: Locked<Bool>, _ out: (Data) -> Void) -> Bool {
        switch maker.piece(n, stop: stop, out) {
        case .success: return true
        case .failure(let f):
            // what the copy can't carry, a converter can; before there is one, or from one, there is nothing else to try
            if f == .changed || f == .tooLarge, !closed.value { tell(maker.live || !AirPlayPlan.canConvert ? .fail(L("AirPlay can't send this video yet")) : .convert) }
            return false
        }
    }

    /// The maker can't keep up with the film.
    func slow() { if !closed.value { tell(.smaller) } }

    private func tell(_ r: Remedy) {
        let call = trouble.mutate { t -> ((Remedy) -> Void)? in
            guard !t.told, let c = t.call else { return nil }
            t.told = true
            return c
        }
        call?(r)
    }

    /// Digits only: Int() also takes "+1" and "-1".
    private static func number(_ s: Substring) -> Int? { !s.isEmpty && s.utf8.allSatisfy { (48...57).contains($0) } ? Int(s) : nil }

    // MARK: the playlists' words

    /// Bits a second as HLS counts them: the largest single piece's, and the whole's.
    struct Rate {
        private(set) var peak = 0
        private var bytes = 0, seconds = 0.0
        var average: Int { seconds > 0 ? Int((Double(bytes) * 8 / seconds).rounded(.up)) : 0 }
        mutating func add(_ n: Int, _ s: Double) {
            guard s > 0 else { return }
            bytes += n; seconds += s
            peak = max(peak, Int((Double(n) * 8 / s).rounded(.up)))
        }
    }

    private static func playlist(_ map: String, _ lengths: [Double], _ target: Int, _ name: (Int) -> String) -> Data {
        var s = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:\(target)\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-INDEPENDENT-SEGMENTS\n#EXT-X-MAP:URI=\"\(map)\"\n"
        for (n, l) in lengths.enumerated() { s += String(format: "#EXTINF:%.6f,\n", locale: Locale(identifier: "en_US_POSIX"), l) + name(n) + "\n" }
        return Data((s + "#EXT-X-ENDLIST\n").utf8)
    }

    /// The CODECS name of the picture: avc1.PPCCLL from the avcC record, hvc1… from the hvcC (ISO/IEC 14496-15, Annex E). Some encoders claim
    /// level 6 and up for ordinary 4K, and AVPlayer turns such a name down unseen ("cannot be used on this computer") while it decodes the
    /// very same picture: past 5.2 the name states the level the size and rate really need.
    static func codec(_ f: CMVideoFormatDescription, fps: Double) -> String? {
        let d = CMVideoFormatDescriptionGetDimensions(f), pixels = Double(d.width) * Double(d.height), rate = pixels * fps
        /// 0: past 5.2 after all; otherwise 50, 51 or 52.
        let needs = pixels > 8_912_896 || rate > 1_069_547_520 ? 0 : rate > 534_773_760 ? 52 : rate > 267_386_880 ? 51 : 50
        let atoms = CMFormatDescriptionGetExtension(f, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any]
        if let c = (atoms?["avcC"] as? Data).map([UInt8].init), c.count > 3 { return String(format: "avc1.%02X%02X%02X", c[1], c[2], c[3] > 52 && needs > 0 ? 52 : c[3]) }
        guard let c = (atoms?["hvcC"] as? Data).map([UInt8].init), c.count > 12 else { return nil }
        let flags = c[2...5].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        var mirrored: UInt32 = 0
        for i in 0..<32 where flags >> UInt32(i) & 1 == 1 { mirrored |= 1 << UInt32(31 - i) }
        var limits = Array(c[6...11])
        while limits.last == 0 { limits.removeLast() }
        return "hvc1." + ["", "A", "B", "C"][Int(c[1] >> 6)] + "\(c[1] & 0x1F)." + String(mirrored, radix: 16, uppercase: true)
            + (c[1] & 0x20 == 0 ? ".L" : ".H") + "\(c[12] > 156 && needs > 0 ? needs * 3 : Int(c[12]))" + limits.map { "." + String($0, radix: 16, uppercase: true) }.joined()
    }

    static func range(_ f: CMVideoFormatDescription) -> String {
        let t = CMFormatDescriptionGetExtension(f, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
        return t == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String ? "PQ" : t == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String ? "HLG" : "SDR"
    }

    /// Matroska's three-letter codes ("ger", "fre") as the tags HLS asks for ("de", "fr").
    static func language(_ code: String) -> String? {
        guard !code.isEmpty, code != "und", code.utf8.allSatisfy({ ($0 | 32) >= 97 && ($0 | 32) <= 122 || (48...57).contains($0) || $0 == 45 }) else { return nil }
        return Locale.canonicalLanguageIdentifier(from: code)
    }

    private static func quoted(_ s: String) -> String { String(s.map { $0 == "\"" ? "'" : $0.isNewline || $0.asciiValue.map { $0 < 32 } == true ? " " : $0 }) }
}

extension FragmentedMP4 {
    /// `entry`, naming the init segment's one data reference: CoreMedia leaves 0xFFFF there, and stricter readers call such a file damaged.
    static func numbered(_ f: CMFormatDescription) -> Data? {
        guard var e = entry(f), e.count > 16 else { return nil }
        e[14] = 0; e[15] = 1
        return e
    }
    /// A segment's bytes besides its samples (16 a sample more): the boxes around them.
    static let overhead = 140
}

/// One sound rendition of an `AirStream`: a track in the form a TV takes. Its frames (1024 samples of AAC, usually 1536 of AC-3) lie on
/// one grid from the start of the film to its end, counted, never timed one by one, so pieces join exactly whatever order they are asked for.
final class AirSound {
    /// What the renditions share. `first`: the first picture's time in the file's units; `lead`: seconds added to every time.
    struct Film { let mkv: MKVFile; let first: Int64; let lead: Int; let starts: [Double] }
    /// The same for a file with no table of its packets: they are read from it, piece by piece.
    struct Plain { let source: AirSource; let lead: Int; let starts: [Double] }

    /// Packets one after the other with nothing missing: packet `first + k` starts at `at + k * step`, in samples of film time.
    fileprivate struct Run { var first: Int, count: Int, at: Int64 }

    let id: String, index: Int                     // "a0"; which of the file's audio tracks
    let codec: String, channels: String            // as the master playlist names them
    let initSegment: Data
    private(set) var lengths: [Double] = []        // seconds of each piece
    private(set) var rate = AirStream.Rate()
    private let lead: Int
    private let film: Film?, packets: MKVFile.Packets?     // Matroska's table
    private let plain: (film: Plain, head: Head)?          // any other file
    private var readers: [AirPackets] = []         // `plain`: not in use now
    private let hz: Int, step: Int                 // samples a second; samples a frame
    private let origin: Int64                      // the grid's first frame, in samples of film time: 0, or up to a frame later
    private var bounds: [Int] = []                 // the first frame of each piece, then the end
    private let runs: [Run]                        // copied sound, `at` counted in frames of the grid
    private let silence: UnsafeRawBufferPointer    // a frame of it in the same codec, where the file has no sound
    private let decode: AirDecode?                 // nil: copied
    private let lock = NSLock()
    private var idle: [AirEncoder] = []            // each stays where it stopped, ready for the piece after
    private var recent: [(Int, Data)] = []         // the last encoded pieces: a player asks twice when a connection drops
    private var closed = false

    /// `surround`: AC-3 or E-AC-3 copied, nil for any other track. Otherwise AAC, copied where the track is plain AAC already; nil when nothing here decodes it.
    init?(_ film: Film, track t: MKVFile.Track, index: Int, id: String, surround: Bool) {
        guard let packets = film.mkv.packets[t.number], !packets.isEmpty else { return nil }
        let unit = Double(film.mkv.timecodeScale) / 1e9
        func bytes(_ i: Int) -> UnsafeRawBufferPointer { .init(start: film.mkv.base + Int(packets[i].offset), count: Int(packets[i].size)) }
        var entry: Data, quiet: [UInt8]?, runs: [Run] = [], origin: Int64 = 0
        /// The runs on a grid of whole frames: a run after a gap moves to the nearest one, at most half a frame.
        func grid(_ all: [Run], _ step: Int) {
            let n = Int64(step), at = all.first?.at ?? 0
            origin = ((at % n) + n) % n
            var end = Int64.min
            for var r in all {
                r.at = Int64((Double(r.at - origin) / Double(n)).rounded())
                if r.at < end { let d = Int(end - r.at); guard d < r.count else { continue }; r.first += d; r.count -= d; r.at = end }
                end = r.at + Int64(r.count)
                runs.append(r)
            }
        }
        if surround {
            guard !t.encoded, ["A_AC3", "A_EAC3"].contains(where: t.codecID.hasPrefix), let d = Dolby(bytes(0)) else { return nil }
            (hz, step, codec, entry) = (d.hz, d.samples, d.enhanced ? "ec-3" : "ac-3", d.entry)
            channels = d.objects > 0 ? "\(d.objects)/JOC" : "\(max(d.channels, t.channels))"
            // no delay to take off: the players' own AC-3 decoders line their sound up with the packets' times (AVAssetReader's does)
            grid(Self.runs(packets, film.first, unit: unit, hz: d.hz, step: d.samples, delay: 0), d.samples)
            quiet = d.silence()
            decode = nil
        } else if let c = Self.plainAAC(t), let f = MKVCodecs.audioFormat(t)?.0, let e = FragmentedMP4.numbered(f) {
            (hz, step, codec, entry, channels) = (c.hz, 1024, "mp4a.40.2", e, "\(c.channels)")
            grid(Self.runs(packets, film.first, unit: unit, hz: c.hz, step: 1024, delay: Int((Self.delay(t) * Double(c.hz)).rounded())), 1024)
            quiet = c.channels == 1 ? Self.quietMono : Self.quietStereo
            decode = nil
        } else {
            guard let d = AirDecode(film, track: t, index: index, packets: packets), let first = AirEncoder(d), let e = Self.encodedEntry else { return nil }
            (hz, step, codec, entry, channels) = (48000, 1024, "mp4a.40.2", e, "2")
            decode = d
            idle = [first]
        }
        self.film = film; self.packets = packets; plain = nil; lead = film.lead; self.index = index; self.id = id; self.origin = origin; self.runs = runs
        initSegment = FragmentedMP4.initSegment(entry: entry, video: nil, timescale: hz, language: t.language)
        silence = Self.kept(quiet)
        lay(film.starts)
        for n in lengths.indices {
            if decode != nil { rate.add(encoded(n), lengths[n]); continue }
            let f = frames(n)
            if surround, quiet == nil, f.contains(where: { $0 == nil }) { return nil }      // no silence to fill it with: this track goes as AAC
            rate.add(f.reduce(FragmentedMP4.overhead) { $0 + 16 + ($1.map { Int(packets[$0].size) } ?? silence.count) }, lengths[n])
        }
    }

    /// The same for a track of a file without a table. Nothing says beforehand where its sound stops and starts, or how much of it there
    /// is: the pieces are laid out as if it never did, with silence put in where there turns out to be none, and the rate is estimated.
    fileprivate init?(_ film: Plain, _ head: Head, id: String, surround: Bool) {
        let t = head.track, d = head.packets.first.flatMap { $0.bytes.withUnsafeBytes { Dolby($0) } }
        var entry: Data, quiet: [UInt8]?, bytes = 0.0
        /// Bytes a second of the copied track, at the most.
        func most(_ step: Int, _ hz: Int, _ share: Double) -> Double {
            max(Double(max(0, min(t.bitRate, 20_000_000))) / 8, Double(head.packets.reduce(0) { $0 + $1.bytes.count }) / Double(max(1, head.packets.count)) * Double(hz) / Double(step)) * share
        }
        if surround {
            // a frame of silence is a must here: that there are no holes can't be known
            guard [AV_CODEC_ID_AC3, AV_CODEC_ID_EAC3].contains(t.codec), let d, d.samples == 1536, let q = d.silence() else { return nil }
            (hz, step, codec, entry, quiet) = (d.hz, d.samples, d.enhanced ? "ec-3" : "ac-3", d.entry, q)
            channels = d.objects > 0 ? "\(d.objects)/JOC" : "\(d.channels)"
            bytes = most(d.samples, d.hz, 1.05)
            decode = nil
        } else if t.codec == AV_CODEC_ID_AAC, let m = head.aac, let c = Self.plainAAC(m), let f = MKVCodecs.audioFormat(m)?.0, let e = FragmentedMP4.numbered(f) {
            (hz, step, codec, entry, channels) = (c.hz, 1024, "mp4a.40.2", e, "\(c.channels)")
            quiet = c.channels == 1 ? Self.quietMono : Self.quietStereo
            bytes = min(most(1024, c.hz, 1.5), Double(768 * c.channels * c.hz) / 1024)      // no AAC frame is larger
            decode = nil
        } else {
            guard let e = Self.encodedEntry, let d = AirDecode(film, head), let first = AirEncoder(d) else { return nil }
            (hz, step, codec, entry, channels) = (48000, 1024, "mp4a.40.2", e, "2")
            decode = d
            idle = [first]
        }
        self.film = nil; packets = nil; plain = (film, head); lead = film.lead; index = head.index; self.id = id; runs = []
        // the grid the first packets lie on
        let hz = hz, step = step
        origin = decode != nil ? 0 : Self.runs(head.packets.map { ($0.at - Self.shift(t, hz, surround)) * Double(hz) }, hz: hz, step: step).first.map { let r = Int64($0.at.rounded()) % Int64(step); return r < 0 ? r + Int64(step) : r } ?? 0
        initSegment = FragmentedMP4.initSegment(entry: entry, video: nil, timescale: hz, language: t.language)
        silence = Self.kept(quiet)
        lay(film.starts)
        for n in lengths.indices { rate.add(decode != nil ? encoded(n) : FragmentedMP4.overhead + 1024 + Int(lengths[n] * bytes) + 16 * (bounds[n + 1] - bounds[n]), lengths[n]) }
    }

    deinit { UnsafeMutableRawBufferPointer(mutating: silence).deallocate() }

    private static let quietMono: [UInt8] = [0x00, 0xC8, 0x00, 0x80, 0x23, 0x80], quietStereo: [UInt8] = [0x21, 0x00, 0x49, 0x90, 0x02, 0x19, 0x00, 0x23, 0x80]

    private static func kept(_ b: [UInt8]?) -> UnsafeRawBufferPointer {
        let store = UnsafeMutableRawBufferPointer.allocate(byteCount: b?.count ?? 0, alignment: 1)
        store.copyBytes(from: b ?? [])
        return UnsafeRawBufferPointer(store)
    }

    /// The sample entry of what `AirEncoder` makes: its own output, described as if a file had it.
    private static var encodedEntry: Data? {
        var made = MKVFile.Track()
        made.codecID = "A_AAC"; made.codecPrivate = Data([0x11, 0x90]); made.sampleRate = 48000; made.channels = 2
        return MKVCodecs.audioFormat(made).flatMap { FragmentedMP4.numbered($0.0) }
    }

    private func lay(_ starts: [Double]) {
        let hz = Double(hz), step = Double(step)
        bounds = starts.enumerated().map { $0 == 0 ? 0 : max(0, Int((($1 * hz - Double(origin)) / step).rounded(.up))) }
        bounds[bounds.count - 1] = max(1, bounds[bounds.count - 1])
        lengths = zip(bounds.dropFirst(), bounds).map { Double($0 - $1) * step / hz }
    }

    /// Bytes of an encoded piece.
    private func encoded(_ n: Int) -> Int { FragmentedMP4.overhead + Int(lengths[n] * Double(AirEncoder.bits) / 8 * 1.03) + 1024 + 16 * (bounds[n + 1] - bounds[n]) }

    func close() { lock.withLock { closed = true; idle = []; recent = []; readers = [] } }

    /// `stop`: nobody waits for it any more.
    func piece(_ n: Int, stop: Locked<Bool>) -> Data? {
        guard lengths.indices.contains(n) else { return nil }
        let first = Int64(lead) * Int64(hz) + origin
        func segment(_ list: [UnsafeRawBufferPointer]) -> Data {
            FragmentedMP4.segment(list.enumerated().map { k, b in
                let t = first + Int64(bounds[n] + k) * Int64(step)
                return .init(dts: t, pts: t, dur: Int64(step), sync: true, bytes: b)
            }, number: n + 1)
        }
        guard let decode else {
            guard let film, let packets else { return read(n, stop: stop).map { b, at in b.withUnsafeBytes { b in segment(at.map { $0.map { UnsafeRawBufferPointer(rebasing: b[$0]) } ?? silence }) } } }
            return segment(frames(n).map { k in k.map { UnsafeRawBufferPointer(start: film.mkv.base + Int(packets[$0].offset), count: Int(packets[$0].size)) } ?? silence })
        }
        // The encoder that stopped where this piece starts carries on. After a jump the one unused longest starts over, with one
        // always left where it was; none waits for another, so a far seek isn't held up by pieces nobody wants any more.
        let from = Int64(bounds[n]), to = Int64(bounds[n + 1])
        lock.lock()
        if let r = recent.first(where: { $0.0 == n }) { lock.unlock(); return r.1 }
        guard !closed else { lock.unlock(); return nil }
        let i = idle.firstIndex { $0.next == from } ?? (idle.count > 1 ? 0 : nil)
        var e = i.map { idle.remove(at: $0) }
        lock.unlock()
        if e == nil { e = AirEncoder(decode) }
        guard let e, let out = e.frames(from, to, stop: { [self] in stop.value || lock.withLock { closed } }) else {
            if let e { lock.withLock { if !closed { idle.append(e); if idle.count > 3 { idle.removeFirst() } } } }      // stopped: good for another place
            return nil
        }
        // one block holding every packet, so the pointers stay good while the segment is written
        let joined = out.reduce(into: Data(capacity: out.reduce(0) { $0 + $1.count })) { $0.append($1) }
        let d: Data = joined.withUnsafeBytes { b in
            var o = 0
            return segment(out.map { p in defer { o += p.count }; return UnsafeRawBufferPointer(rebasing: b[o..<o + p.count]) })
        }
        lock.withLock {
            guard !closed else { return }
            idle.append(e); if idle.count > 3 { idle.removeFirst() }
            recent.append((n, d)); if recent.count > 3 { recent.removeFirst() }
        }
        return d
    }

    /// Copied sound: the packet on each frame of a piece, nil where the file has none.
    private func frames(_ n: Int) -> [Int?] {                        // (Matroska)
        guard bounds[n] < bounds[n + 1] else { return [] }
        var r = Self.run(runs, at: Int64(bounds[n]))
        return (bounds[n]..<bounds[n + 1]).map { g in
            while r + 1 < runs.count, runs[r + 1].at <= Int64(g) { r += 1 }
            guard r >= 0, runs.indices.contains(r) else { return nil }
            let k = Int64(g) - runs[r].at
            return k >= 0 && k < Int64(runs[r].count) ? runs[r].first + Int(k) : nil
        }
    }

    /// The track of a file without a table, and its first packets.
    fileprivate final class Head {
        let track: AirSoundTrack, index: Int, packets: [(at: Double, bytes: Data)]
        /// What an AAC track would be in Matroska, for the code that reads its header.
        let aac: MKVFile.Track?

        /// nil: a track nothing can be known about, or without sound wherever it was looked for.
        init?(_ film: Plain, _ t: AirSoundTrack, index: Int) {
            guard let r = film.source.packets(track: index), (1...64).contains(t.channels), t.hz >= 1000, t.hz < 1_000_000 else { return nil }
            var found: [(at: Double, bytes: Data)] = [], size = 0
            // mostly at the start; a track that begins later is looked for here and there, not by reading the whole film
            let end = film.starts[film.starts.count - 1]
            for from in [0] + (1..<8).map({ end * Double($0) / 8 }) where from == 0 || from > 60 || end > 60 {
                r.until = from + (from == 0 ? 60 : 15)
                r.seek(from)
                while found.count < 32, size < 4 << 20, r.next({ at, b in if at.isFinite, !b.isEmpty { found.append((at, Data(b))); size += b.count } }) {}
                if !found.isEmpty { break }
            }
            guard !found.isEmpty else { return nil }
            packets = found; track = t; self.index = index
            if t.codec == AV_CODEC_ID_AAC {
                var m = MKVFile.Track()
                m.type = 2; m.codecID = "A_AAC"; m.codecPrivate = t.extra; m.sampleRate = Double(t.hz); m.channels = t.channels; m.language = t.language
                aac = m
            } else { aac = nil }
        }
    }

    /// Seconds to take off a packet's time for its place in the stream. Players take the usual 256 samples of delay off copied AC-3
    /// themselves (see `delay`), so there it is only what the file's times differ from that.
    private static func shift(_ t: AirSoundTrack, _ hz: Int, _ surround: Bool) -> Double { (t.delay.isFinite && abs(t.delay) < 1 ? t.delay : 0) - (surround ? 256 / Double(hz) : 0) }

    /// Copied sound of a file without a table: a piece's packets and which lies on each frame of the grid. They are always read from a
    /// second before the piece, whatever was read last, and counted on from there as `runs` does, so a piece is the same each time.
    private func read(_ n: Int, stop: Locked<Bool>) -> (Data, [Range<Int>?])? {
        guard let (film, head) = plain else { return nil }
        lock.lock()
        guard !closed else { lock.unlock(); return nil }
        var r = readers.popLast()
        lock.unlock()
        if r == nil { r = film.source.packets(track: index) }
        guard let r else { return nil }
        r.stop = { [self] in stop.value || lock.withLock { closed } }
        defer { r.stop = nil; lock.withLock { if !closed, readers.count < 2 { readers.append(r) } } }
        let rate = Double(hz), shift = Self.shift(head.track, hz, channelsCopied), size = Double(step)
        let from = (Double(origin) + Double(bounds[n]) * size) / rate + shift - 1, to = (Double(origin) + Double(bounds[n + 1]) * size) / rate + shift + 0.2
        let most = Int((to - from) * rate / size) * 4 + 64          // a damaged file can put any number of packets on one moment
        var bytes = Data(), ranges: [Range<Int>] = [], times: [Double] = [], over = false
        r.until = to
        r.seek(from)
        while !over, times.count < most, bytes.count < AirLimit.bytes / 4 {
            guard !stop.value, !lock.withLock({ closed }) else { return nil }
            guard r.next({ [self] at, b in
                if at >= to { over = true; return }
                guard at >= from, fits(b) else { return }
                ranges.append(bytes.count..<bytes.count + b.count); bytes.append(contentsOf: b); times.append((at - shift) * rate)
            }) else { break }
        }
        guard !stop.value, !r.broken, !lock.withLock({ closed }) else { return nil }      // a read cut short looks like the end
        var out = [Range<Int>?](repeating: nil, count: bounds[n + 1] - bounds[n]), end = Int.min
        for r in Self.runs(times, hz: hz, step: step) {
            let at = Int(((r.at - Double(origin)) / size).rounded())
            for k in 0..<r.count where at + k >= end { let g = at + k - bounds[n]; if out.indices.contains(g) { out[g] = ranges[r.first + k] } }
            end = max(end, at + r.count)
        }
        return (bytes, out)
    }
    private var channelsCopied: Bool { codec != "mp4a.40.2" }      // AC-3 or E-AC-3

    /// Broadcasts switch between stereo, mono and surround, and one description stands for the whole stream: a packet that isn't what it
    /// says is left out, as silence. (AC-3's decoders read each packet's own header; the rate and length have to stay.)
    private func fits(_ b: UnsafeRawBufferPointer) -> Bool {
        guard b.count > 1, b.count < 1 << 16 else { return false }
        if channelsCopied { return Dolby(b).map { $0.hz == hz && $0.samples == step && $0.enhanced == (codec == "ec-3") } ?? false }
        let first = b[0] >> 5                                      // the first element: 0 a single channel, 1 a pair, others say nothing
        return !(first == 0 && channels == "2" || first == 1 && channels == "1")
    }

    /// `runs` from times alone, in samples. A run starts where its packets' times say on average, so that rounding in one doesn't move it.
    fileprivate static func runs(_ times: [Double], hz: Int, step: Int) -> [(first: Int, count: Int, at: Double)] {
        var out: [(first: Int, count: Int, at: Double)] = [], start = 0.0, off = 0.0
        for (k, t) in times.enumerated() where abs(t) < 1e15 {
            if let r = out.last, r.first + r.count == k, abs(t - start - Double(r.count * step)) <= 0.04 * Double(hz) {
                off += t - start - Double(r.count * step)
                out[out.count - 1].count += 1
                out[out.count - 1].at = start + off / Double(r.count + 1)
            } else { out.append((k, 1, t)); start = t; off = 0 }
        }
        return out
    }

    /// The last run starting at or before `at`, -1 if none.
    fileprivate static func run(_ runs: [Run], at: Int64) -> Int {
        var lo = 0, hi = runs.count
        while lo < hi { let m = (lo + hi) / 2; if runs[m].at <= at { lo = m + 1 } else { hi = m } }
        return lo - 1
    }

    /// Where every packet really starts. Matroska's times are rounded (to 1 ms, usually), so packets are counted on from the first
    /// one, and a new run starts only where the file's times leave the count by more than 40 ms: a real gap, or an overlap.
    fileprivate static func runs(_ p: MKVFile.Packets, _ first: Int64, unit: Double, hz: Int, step: Int, delay: Int) -> [Run] {
        var out: [Run] = [], last = Int64.min
        let scale = unit * Double(hz), slack = 0.04 * Double(hz)
        for k in p.indices {
            let pts = p[k].pts
            // frames laced into one block can all carry its time, when the track doesn't state their length: no news in those
            if pts == last { out[out.count - 1].count += 1; continue }
            last = pts
            let t = Double(pts &- first) * scale
            guard abs(t) < 1e15 else { if !out.isEmpty { out[out.count - 1].count += 1 } else { out.append(Run(first: k, count: 1, at: 0)) }; continue }      // damaged
            if let r = out.last, abs(t - Double(delay) - Double(r.at + Int64(k - r.first) * Int64(step))) <= slack { out[out.count - 1].count += 1; continue }
            out.append(Run(first: k, count: 1, at: Int64(t.rounded()) - Int64(delay)))
        }
        return out
    }

    /// How far a decoder's sound runs behind the packets' times, seconds: what the file states (ffmpeg's do), else what FFWD's players take
    /// off, or macOS's decoders do for them: 1024 samples of AAC, 256 of AC-3, 529 of MP3. HLS wants each packet at the time its own
    /// decoded sound plays, an encoder's run-up before the start: AVAssetWriter's HLS segments are timed so, with no edit list.
    fileprivate static func delay(_ t: MKVFile.Track) -> Double {
        if t.codecDelay > 0, t.codecDelay < 200_000_000 { return Double(t.codecDelay) / 1e9 }
        let n = t.codecID.hasPrefix("A_AAC") ? 1024.0 : t.codecID.hasPrefix("A_AC3") || t.codecID == "A_EAC3" ? 256 : t.codecID == "A_MPEG/L3" ? 529 : 0
        return n / max(1000, t.sampleRate)
    }

    /// A track a TV takes as it is: plain AAC-LC, mono or stereo, 1024 samples a frame, at an everyday rate. (At 24 kHz and under the
    /// high band is often coded on top without the header saying so.)
    private static func plainAAC(_ t: MKVFile.Track) -> (hz: Int, channels: Int)? {
        guard t.codecID.hasPrefix("A_AAC"), !t.encoded, let c = (t.codecPrivate).map([UInt8].init), c.count >= 2, c[0] >> 3 == 2,
              let hz = [3: 48000, 4: 44100, 5: 32000][Int(c[0] & 7) << 1 | Int(c[1] >> 7)] else { return nil }
        let ch = Int(c[1] >> 3) & 15
        guard (1...2).contains(ch), c[1] & 7 == 0 else { return nil }                                     // no short frames, core coder or extension
        if c.count >= 5, Int(c[2]) << 3 | Int(c[3] >> 5) == 0x2B7, c[3] & 0x1F == 5, c[4] & 0x80 != 0 { return nil }    // SBR said after the header
        return (hz, ch)
    }
}

/// How to decode one track with FFWD's FFmpeg source, on a timeline of exact samples.
private final class AirDecode {
    private let table: (film: AirSound.Film, packets: MKVFile.Packets)?      // Matroska's; nil: `plain`
    private let plain: (film: AirSound.Plain, head: AirSound.Head)?
    private let index: Int
    let hz: Int                                    // the decoded sound's
    /// Where each packet starts, in samples at `hz`, when every packet decodes to `step` of them; empty when they differ (Vorbis, some
    /// WMA): then the file's own times place the first sound after a jump, to about half a millisecond, and the count goes on from there.
    let runs: [AirSound.Run]
    let step: Int
    let mix: [(l: Float, r: Float)]                // each channel's share of left and right
    let codec: AVCodecID, extra: Data?, blockAlign: Int, bitRate: Int, bits: Int, rate: Int, channels: Int
    let delay: Double                              // seconds the decoded sound runs behind its packets' times
    private let stored: Bool                       // the packets are compressed again by the container: read through libavformat

    init?(_ film: AirSound.Film, track t: MKVFile.Track, index: Int, packets: MKVFile.Packets) {
        guard (1...64).contains(t.channels), t.sampleRate >= 1000, t.sampleRate < 1e6, (0...64).contains(t.bitDepth) else { return nil }
        table = (film, packets); plain = nil; self.index = index; stored = t.encoded; channels = t.channels; rate = Int(t.sampleRate)
        var extra = t.codecPrivate, align = 0, bitRate = 0, bits = 0
        switch t.codecID {
        case "A_MS/ACM":
            guard let a = MKVCodecs.acm(t) else { return nil }
            (codec, extra, align, bitRate, bits) = (a.id, a.extra, a.blockAlign, a.bitRate, a.bits)
        case let id where id.hasPrefix("A_PCM"):
            let big = id.hasSuffix("BIG"), n = t.bitDepth > 0 ? t.bitDepth : 16
            let c: AVCodecID? = id.contains("FLOAT") ? [32: AV_CODEC_ID_PCM_F32LE, 64: AV_CODEC_ID_PCM_F64LE][n]
                : [8: AV_CODEC_ID_PCM_U8, 16: big ? AV_CODEC_ID_PCM_S16BE : AV_CODEC_ID_PCM_S16LE, 24: big ? AV_CODEC_ID_PCM_S24BE : AV_CODEC_ID_PCM_S24LE, 32: big ? AV_CODEC_ID_PCM_S32BE : AV_CODEC_ID_PCM_S32LE][n]
            guard let c else { return nil }
            (codec, align) = (c, n / 8 * t.channels)
        case "A_AC3", "A_AC3/BSID9", "A_AC3/BSID10": codec = AV_CODEC_ID_AC3
        case "A_EAC3": codec = AV_CODEC_ID_EAC3
        case "A_MPEG/L3": codec = AV_CODEC_ID_MP3
        case "A_MPEG/L2": codec = AV_CODEC_ID_MP2
        case "A_MPEG/L1": codec = AV_CODEC_ID_MP1
        case "A_FLAC": codec = AV_CODEC_ID_FLAC
        default:
            guard let c = MKVCodecs.ffAudioCodec(t) else { return nil }
            codec = c
            if c == AV_CODEC_ID_ALAC, let e = extra, e.count == 24 { extra = Data([0, 0, 0, 36]) + Data("alac".utf8) + Data(count: 4) + e }      // as in MKVCodecs.audioChoice
        }
        (self.extra, blockAlign, self.bitRate, self.bits) = (extra, align, bitRate, bits)
        // Decode the first packets: the real rate and speakers, and whether packets are all as long
        let feed = AirFeed(film, packets, index: index, stored: stored)
        guard let feed, let a = FFAudio(codec: codec, extradata: extra, sampleRate: Int(t.sampleRate), channels: t.channels, blockAlign: align, bitRate: bitRate, bitsPerSample: bits, feed: feed),
              let d = CMAudioFormatDescriptionGetStreamBasicDescription(a.format)?.pointee, d.mSampleRate >= 1000 else { return nil }
        hz = Int(d.mSampleRate)
        mix = Self.mix(a.format, Int(d.mChannelsPerFrame))
        var sizes: [Int] = []
        feed.first = 0; a.reset(at: -1e6)
        while sizes.count < 24, let b = a.next() { sizes.append(CMSampleBufferGetNumSamples(b)) }
        // HE-AAC (2048 samples a packet): the high band's decoder adds 481 samples at the core rate, which macOS's, FFWD's usual one for
        // it, takes off itself. What a file states is no help here: ffmpeg counts it at the wrong rate.
        delay = codec == AV_CODEC_ID_AAC && sizes.first == 2048 ? Double(1024 + 481) / Double(hz / 2) : AirSound.delay(t)
        let unit = Double(film.mkv.timecodeScale) / 1e9
        var found: [AirSound.Run] = [], n = sizes.first ?? 0
        // the last packet can be short; PCM says each one's length in the table
        if n > 0, sizes.dropFirst().dropLast(sizes.count < 24 ? 1 : 0).allSatisfy({ $0 == n }),
           !t.codecID.hasPrefix("A_PCM") || packets.indices.dropLast().allSatisfy({ packets[$0].size == packets[0].size }) {
            found = AirSound.runs(packets, film.first, unit: unit, hz: hz, step: n, delay: Int((delay * Double(hz)).rounded()))
            if found.count > 20 + packets.count / 500 { found = [] }       // the count and the file's times don't agree: the times then
        }
        if found.isEmpty { n = 0 }
        runs = found; step = n
    }

    /// A track of a file without a table: every packet's own time places it, as for `runs` empty.
    init?(_ film: AirSound.Plain, _ head: AirSound.Head) {
        let t = head.track
        table = nil; plain = (film, head); index = head.index; stored = false; runs = []; step = 0
        (codec, extra, blockAlign, bitRate, bits, rate, channels) = (t.codec, t.extra, max(0, t.blockAlign), max(0, t.bitRate), max(0, t.bits), t.hz, t.channels)
        guard let r = film.source.packets(track: head.index) else { return nil }
        let feed = AirReadFeed(r, from: head.packets[0].at)
        guard let a = FFAudio(codec: codec, extradata: extra, sampleRate: rate, channels: channels, blockAlign: blockAlign, bitRate: bitRate, bitsPerSample: bits, feed: feed),
              let d = CMAudioFormatDescriptionGetStreamBasicDescription(a.format)?.pointee, d.mSampleRate >= 1000 else { return nil }
        hz = Int(d.mSampleRate)
        mix = Self.mix(a.format, Int(d.mChannelsPerFrame))
        let stated = t.delay.isFinite && abs(t.delay) < 1 ? t.delay : 0
        a.reset(at: -1e6)
        var sizes: [Int] = []
        while sizes.count < 24, let b = a.next() { sizes.append(CMSampleBufferGetNumSamples(b)) }
        let n = sizes.first ?? 0, long = n == 2048 && (codec == AV_CODEC_ID_AAC || codec == AV_CODEC_ID_AAC_LATM)
        // HE-AAC: its high band adds 481 samples at the core rate, which no file counts
        let delay = stated + (long ? 481 / Double(hz / 2) : 0), hz = Double(hz)
        self.delay = delay
        // packets all as long, and long enough that a rounded time can't belong to the one beside it
        if Double(n) > 0.004 * hz, sizes.count > 5, sizes.dropFirst().dropLast().allSatisfy({ $0 == n }),
           let r = AirSound.runs(head.packets.map { ($0.at - delay) * hz }, hz: self.hz, step: n).first, r.count > 3 { grid = (r.at.rounded(), Double(n)) }
    }
    /// Without a table: where the first packets lie, in samples, and how long each is. Files made from Matroska have times rounded to 1 ms;
    /// put back on the count from the start, sound comes out at the same sample wherever decoding began.
    private var grid: (at: Double, step: Double)?

    /// A packet's place in samples from its time: on the count when the time is no further from it than rounding explains.
    func place(_ t: Double) -> Int64 {
        let x = t * Double(hz)
        guard let g = grid else { return Int64(x.rounded()) }
        let on = g.at + ((x - g.at) / g.step).rounded() * g.step
        return Int64((abs(x - on) < 0.0015 * Double(hz) ? on : x).rounded())
    }

    func feed() -> AirFeeding? {
        if let (film, packets) = table { return AirFeed(film, packets, index: index, stored: stored) }
        return plain.flatMap { p in p.film.source.packets(track: index).map { AirReadFeed($0, from: p.head.packets[0].at) } }
    }

    /// Film time in samples at `hz` where packet `k` starts.
    func at(_ k: Int, _ r: inout Int) -> Int64? {
        guard step > 0 else { return nil }
        while r + 1 < runs.count, runs[r + 1].first <= k { r += 1 }
        while r > 0, runs[r].first > k { r -= 1 }
        return runs[r].at + Int64(k - runs[r].first) * Int64(step)
    }

    /// The packet to start decoding from for sound at `p`: half a second before (TrueHD can only start every tenth of a second, and
    /// Opus takes a few packets to settle).
    func packet(for p: Int64, delay: Double) -> Int {
        guard let (film, packets) = table else { return 0 }
        let want = p - Int64(hz / 2)
        if step > 0 {
            let r = max(0, AirSound.run(runs, at: want))
            return runs[r].first + Int(max(0, min(Int64(runs[r].count - 1), (want - runs[r].at) / Int64(step))))
        }
        let t = (Double(want) / Double(hz) + delay) * 1e9 / Double(film.mkv.timecodeScale)
        return max(0, packets.first(ptsAbove: film.first + Int64(max(-1e15, min(1e15, t)))) - 1)
    }

    /// Stereo as FFWD mixes it (Recording.stereo): the front pair as it is, the centre and the surrounds at 0.707, no bass channel; more
    /// than 5.1's worth comes down to keep the level.
    private static func mix(_ f: CMAudioFormatDescription, _ n: Int) -> [(l: Float, r: Float)] {
        if n == 1 { return [(1, 1)] }
        if n == 2 { return [(1, 0), (0, 1)] }
        var size = 0
        let layout = CMAudioFormatDescriptionGetChannelLayout(f, sizeOut: &size)?.pointee, k: Float = 0.7071
        var m: [(l: Float, r: Float)] = []
        if let layout, layout.mChannelLayoutTag == kAudioChannelLayoutTag_UseChannelBitmap {
            for bit in 0..<32 where layout.mChannelBitmap.rawValue >> UInt32(bit) & 1 == 1 {
                switch bit {
                case 0: m.append((1, 0))
                case 1: m.append((0, 1))
                case 2: m.append((k, k))
                case 3: m.append((0, 0))                                           // the bass channel
                case 4, 6, 9, 12, 15: m.append((k, 0))                             // back, front-of-centre, side and top, left
                case 5, 7, 10, 14, 17: m.append((0, k))
                default: m.append((0.5, 0.5))                                      // back or top centre
                }
            }
        }
        if m.count != n {                                                          // no names: L R C LFE, then pairs
            m = (0..<n).map { c in
                if c < 2 { return c == 0 ? (1, 0) : (0, 1) }
                if c == 2, n != 4 { return (k, k) }
                if c == 3, n > 5 { return (0, 0) }
                return (c - (n == 4 ? 2 : n == 5 ? 3 : 4)) % 2 == 0 ? (k, 0) : (0, k)
            }
        }
        let most = max(m.reduce(0) { $0 + $1.l }, m.reduce(0) { $0 + $1.r }), scale = 1 / max(1, most / 1.7071)
        return m.map { ($0.l * scale, $0.r * scale) }
    }
}

/// Packets for FFAudio in film time, in a unit every sample rate divides.
private protocol AirFeeding: PacketFeed {
    var delay: Double { get set }
    var plan: AirDecode? { get set }               // weak
    /// The next reset starts early enough for sound at sample `p`.
    func aim(at p: Int64)
    /// No sound at `end` seconds or later is wanted for now. True: the last time, reading stopped for such a limit (or `stop`), so
    /// decoding has to start again.
    func limit(_ end: Double) -> Bool
    var stop: (() -> Bool)? { get set }
    var broken: Bool { get }                       // reading failed or was stopped: what came out since isn't the film's
}
extension AirFeeding { static var unit: Int64 { 705_600_000 } }

/// From a file without a table, each packet at its own time.
private final class AirReadFeed: AirFeeding {
    let timeBase = AVRational(num: 1, den: Int32(AirReadFeed.unit))
    var delay = 0.0
    weak var plan: AirDecode?
    private let packets: AirPackets
    private var from: Double, dry = false, end = Double.infinity
    var stop: (() -> Bool)? { didSet { packets.stop = stop } }
    var broken: Bool { packets.broken }

    init(_ p: AirPackets, from: Double) { packets = p; self.from = from }

    /// Half a second early, as for Matroska (`AirDecode.packet`).
    func aim(at p: Int64) { if let plan { from = Double(p) / Double(plan.hz) + delay - 0.5 } }
    func limit(_ e: Double) -> Bool { defer { dry = false }; end = e; packets.until = e; return dry }
    func reset(at seconds: Double) { packets.seek(from) }

    func next(_ pkt: UnsafeMutablePointer<AVPacket>) -> Bool {
        var got = false, late = false
        while !got, !late {
            guard stop?() != true, packets.next({ at, b in
                guard at.isFinite, abs(at) < 1e9, !b.isEmpty, b.count <= 16 << 20 else { return }
                if at >= end { late = true; return }
                guard av_new_packet(pkt, Int32(b.count)) >= 0 else { return }
                memcpy(pkt.pointee.data, b.baseAddress!, b.count)
                // a quarter of a sample over, as in AirFeed; before 0 a quarter under, as cutting off goes towards 0
                pkt.pointee.pts = Int64((plan.map { let p = $0.place(at - delay); return (Double(p) + (p < 0 ? -0.25 : 0.25)) / Double($0.hz) } ?? at) * Double(Self.unit))
                pkt.pointee.dts = pkt.pointee.pts
                got = true
            }) else { late = true; break }
        }
        if late { dry = true }
        return got
    }
}

/// The packets of Matroska's table, their times replaced by the exact ones.
private final class AirFeed: AirFeeding {
    let timeBase = AVRational(num: 1, den: Int32(AirFeed.unit))
    var first = 0                                  // where the next reset starts
    var delay = 0.0
    weak var plan: AirDecode?
    private let film: AirSound.Film, packets: MKVFile.Packets
    private let demux: FFDemux?
    private var k = 0, run = 0

    init?(_ film: AirSound.Film, _ packets: MKVFile.Packets, index: Int, stored: Bool) {
        self.film = film; self.packets = packets
        demux = stored ? FFDemux(url: film.mkv.url, type: AVMEDIA_TYPE_AUDIO, nth: index) : nil
        if stored { guard let demux, demux.ordinal == index, demux.siblings.count == film.mkv.audioTracks.count else { return nil } }
    }

    func aim(at p: Int64) { if let plan { first = plan.packet(for: p, delay: delay) } }
    func limit(_ end: Double) -> Bool { false }    // nothing there takes long: the table is in memory
    var stop: (() -> Bool)?
    var broken: Bool { false }

    /// FFAudio asks for a time; the packet was already worked out.
    func reset(at seconds: Double) {
        k = first; run = 0
        guard let demux, let q = av_packet_alloc() else { return }
        var p: UnsafeMutablePointer<AVPacket>? = q
        defer { av_packet_free(&p) }
        // libavformat lands on or before it, at a picture: which packet that is, is told by its time (less the codec's delay there)
        let tick = Double(film.mkv.timecodeScale) / 1e9
        demux.reset(at: max(0, Double(packets[k].pts) * tick - 0.2))
        guard demux.next(q), let t = ffSeconds(q.pointee.pts, demux.timeBase) else { k = packets.count; return }
        k = max(0, packets.first(ptsAbove: Int64(((t + delay) / tick).rounded())) - 1)
        demux.reset(at: max(0, Double(packets[min(first, packets.count - 1)].pts) * tick - 0.2))
    }

    func next(_ pkt: UnsafeMutablePointer<AVPacket>) -> Bool {
        guard k < packets.count else { return false }
        let p = packets[k]
        if let demux { guard demux.next(pkt) else { return false } } else {
            guard av_new_packet(pkt, p.size) >= 0 else { return false }
            memcpy(pkt.pointee.data, film.mkv.base + Int(p.offset), Int(p.size))
        }
        if let plan, let at = plan.at(k, &run) {
            let hz = Int64(plan.hz), q = at.quotientAndRemainder(dividingBy: hz)
            // a quarter of a sample over: FFAudio's times are rounded down to whole samples, and one a hair short would lose one
            pkt.pointee.pts = q.quotient * Self.unit + q.remainder * Self.unit / hz + Self.unit / hz / 4
        } else {
            let t = Double(p.pts &- film.first) * Double(film.mkv.timecodeScale) / 1e9 - delay
            pkt.pointee.pts = Int64((max(-1e9, min(1e9, t)) * Double(Self.unit)).rounded())
        }
        pkt.pointee.dts = pkt.pointee.pts
        k += 1
        return true
    }
}

/// Decodes, mixes to stereo at 48 kHz and encodes AAC, from any frame of the grid on. Used by one thread at a time.
private final class AirEncoder {
    static let bits = 192_000
    private static let warm: Int64 = 16            // frames encoded and thrown away after a jump, until the encoder has settled
    private(set) var next: Int64 = .min            // the grid frame that comes out next
    private let plan: AirDecode, feed: AirFeeding, source: FFAudio
    private let encoder: AVAudioConverter, aac: AVAudioFormat, pcm: AVAudioFormat
    private var fed: Int64 = 0                     // the next sample to go in, at 48 kHz of film time
    // decoded stereo waiting to be used, from sample `base` at the source's rate
    private var left: [Float] = [], right: [Float] = [], base: Int64 = 0
    private var waiting: (at: Int64, l: [Float], r: [Float])?     // decoded, but its time hasn't come (a gap before it)
    private var follow: Int64?                     // where the next decoded sound starts if it goes on from the last
    private let ratio: Resample?

    init?(_ p: AirDecode) {
        guard let f = p.feed(),
              let s = FFAudio(codec: p.codec, extradata: p.extra, sampleRate: p.rate, channels: p.channels, blockAlign: p.blockAlign, bitRate: p.bitRate, bitsPerSample: p.bits, feed: f),
              let pcm = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2),
              let aac = AVAudioFormat(settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2]),
              let c = AVAudioConverter(from: pcm, to: aac) else { return nil }
        c.bitRate = Self.bits
        c.bitRateStrategy = AVAudioBitRateStrategy_Constant        // so the playlist can state the rate and be right
        f.plan = p; f.delay = p.delay
        plan = p; feed = f; source = s; encoder = c; self.aac = aac; self.pcm = pcm
        ratio = p.hz == 48000 ? nil : Resample(from: p.hz)
    }

    /// The AAC packets of grid frames [from, to), or nil when told to stop or the encoder fails.
    func frames(_ from: Int64, _ to: Int64, stop: @escaping () -> Bool) -> [Data]? {
        // what the encoder and the resampler hold back is well under the second added here
        let dry = feed.limit(Double(to) * 1024 / 48000 + plan.delay + 1)
        feed.stop = stop
        defer { feed.stop = nil }                // it holds whoever asked
        if next == from, dry { start(at: ratio.map { $0.span(fed, 1).lowerBound } ?? fed) }      // goes on where it was, by a new start
        if next != from {
            // The first packet out holds the encoder's own run-up (2112 samples, not a whole number of frames): the first sample is
            // chosen so that packets fall on the grid all the same.
            encoder.reset()
            let ahead = Int64(encoder.primeInfo.leadingFrames)
            fed = (from - Self.warm) * 1024 + ahead % 1024
            next = from - Self.warm - ahead / 1024
            start(at: ratio.map { $0.span(fed, 1).lowerBound } ?? fed)
        }
        var out: [Data] = []
        while next < to {
            guard !stop(), !feed.broken else { next = .min; return nil }
            let b = AVAudioCompressedBuffer(format: aac, packetCapacity: AVAudioPacketCount(min(32, to - next)), maximumPacketSize: max(1, encoder.maximumOutputPacketSize))
            var error: NSError?
            let r = encoder.convert(to: b, error: &error) { [self] _, status in
                guard let more = fill() else { status.pointee = .noDataNow; return nil }
                status.pointee = .haveData
                return more
            }
            guard r != .error, b.packetCount > 0, let d = b.packetDescriptions else { next = .min; return nil }
            for i in 0..<Int(b.packetCount) {
                if next >= from { out.append(Data(bytes: b.data + Int(d[i].mStartOffset), count: Int(d[i].mDataByteSize))) }
                next += 1
            }
        }
        guard !stop(), !feed.broken else { next = .min; return nil }        // a read cut short sounds like silence
        return out
    }

    /// The next 1024 samples at 48 kHz, in a buffer of their own: the converter can still be reading the last one when it asks for more.
    private func fill() -> AVAudioPCMBuffer? {
        let n = 1024
        guard let block = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(n)), let ch = block.floatChannelData else { return nil }
        block.frameLength = AVAudioFrameCount(n)
        let span = ratio?.span(fed, n) ?? fed..<fed + Int64(n)
        read(to: span.upperBound)
        let o = Int(span.lowerBound - base)
        left.withUnsafeBufferPointer { l in right.withUnsafeBufferPointer { r in
            if let ratio { ratio.run(fed, n, l.baseAddress! + o, r.baseAddress! + o, ch[0], ch[1]) }
            else { ch[0].update(from: l.baseAddress! + o, count: n); ch[1].update(from: r.baseAddress! + o, count: n) }
        } }
        fed += Int64(n)
        // what the next block no longer needs
        let used = Int((ratio?.span(fed, 1).lowerBound ?? fed) - base)
        if used > 0 { let k = min(used, left.count); left.removeFirst(k); right.removeFirst(k); base += Int64(k) }
        return block
    }

    private func start(at p: Int64) {
        left = []; right = []; base = p; waiting = nil; follow = nil
        feed.aim(at: p)
        source.reset(at: -1e6)                     // no trimming there: it is done here, by the sample
    }

    /// Decoded sound up to sample `p`; silence where the file has none.
    private func read(to p: Int64) {
        while base + Int64(left.count) < p {
            let end = base + Int64(left.count)
            if waiting == nil { waiting = decoded() }
            guard let w = waiting, w.at < p else { quiet(Int(p - end)); return }
            if w.at > end { quiet(Int(w.at - end)) }
            let skip = Int(min(Int64(w.l.count), max(0, end - w.at)))
            left += w.l[skip...]; right += w.r[skip...]
            waiting = nil
        }
    }

    private func quiet(_ n: Int) { left += repeatElement(0, count: n); right += repeatElement(0, count: n) }

    private func decoded() -> (at: Int64, l: [Float], r: [Float])? {
        guard let sb = source.next(), let b = CMSampleBufferGetDataBuffer(sb) else { return nil }
        let n = CMSampleBufferGetNumSamples(sb), c = plan.mix.count
        var raw: UnsafeMutablePointer<CChar>?, bytes = 0
        guard CMBlockBufferGetDataPointer(b, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &bytes, dataPointerOut: &raw) == noErr, let raw, bytes >= n * c * 4 else { return nil }
        let s = UnsafeRawPointer(raw).assumingMemoryBound(to: Float.self)
        var l = [Float](repeating: 0, count: n), r = l
        func add(_ i: Int, _ k: Float, _ out: inout [Float]) {
            guard k != 0 else { return }
            out.withUnsafeMutableBufferPointer { o in withUnsafePointer(to: k) { vDSP_vsma(s + i, c, $0, o.baseAddress!, 1, o.baseAddress!, 1, vDSP_Length(n)) } }
        }
        for (i, m) in plan.mix.enumerated() { add(i, m.l, &l); add(i, m.r, &r) }
        if c > 2 { Self.soften(&l); Self.soften(&r) }
        var at = Int64((CMSampleBufferGetPresentationTimeStamp(sb).seconds * Double(plan.hz)).rounded())
        // times rounded by the file: only a real gap counts
        if plan.step == 0, let f = follow, abs(at - f) <= Int64(plan.hz / 25) { at = f }
        follow = at + Int64(n)
        return (at, l, r)
    }

    /// Several loud channels can add up to more than full scale: peaks bend towards it instead of being cut off. Sample by sample, so it
    /// is the same wherever decoding started.
    private static func soften(_ x: inout [Float]) {
        var most: Float = 0
        vDSP_maxmgv(x, 1, &most, vDSP_Length(x.count))
        guard most > 0.8 else { return }
        for i in x.indices where abs(x[i]) > 0.8 { x[i] = (x[i] < 0 ? -1 : 1) * (0.8 + 0.18 * tanh((abs(x[i]) - 0.8) / 0.18)) }
    }
}

/// Any rate to 48 kHz by a windowed sinc. Every output sample is worked out from its own place alone, so it has no state to lose in a jump.
private final class Resample {
    private let from: Int64, common: Int64, half: Int64
    private var table: [Float] = []                // `2 * half` weights for each place an output sample can fall between two input ones

    init(from hz: Int) {
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
        let g = gcd(hz, 48000), phases = 48000 / g, down = min(1, 48000 / Double(hz)), h = Int((32 / down).rounded(.up))
        from = Int64(hz); common = Int64(g); half = Int64(h)
        func bessel(_ x: Double) -> Double { var s = 1.0, t = 1.0, k = 1.0; while t > 1e-12 * s { t *= (x / 2 / k) * (x / 2 / k); s += t; k += 1 }; return s }
        let cut = 0.94 * down, top = bessel(9)
        table.reserveCapacity(phases * 2 * h)
        for p in 0..<phases {
            let f = Double(p) / Double(phases)
            var w = (0..<2 * h).map { i -> Double in
                let x = Double(i - h + 1) - f, u = x / Double(h)
                return (abs(x) < 1e-12 ? cut : sin(.pi * cut * x) / (.pi * x)) * (abs(u) >= 1 ? 0 : bessel(9 * (1 - u * u).squareRoot()) / top)
            }
            let sum = w.reduce(0, +)
            for i in w.indices { w[i] /= sum }
            table += w.map(Float.init)
        }
    }

    private func place(_ m: Int64) -> (Int64, Int) {
        let x = m * from, whole = x >= 0 ? x / 48000 : -((-x + 47999) / 48000)
        return (whole, Int((x - whole * 48000) / common))
    }

    /// The input samples `n` output ones from `m` on are made of.
    func span(_ m: Int64, _ n: Int) -> Range<Int64> { place(m).0 - half + 1..<place(m + Int64(n) - 1).0 + half + 1 }

    /// `l` and `r` point at the span's first sample.
    func run(_ m: Int64, _ n: Int, _ l: UnsafePointer<Float>, _ r: UnsafePointer<Float>, _ outL: UnsafeMutablePointer<Float>, _ outR: UnsafeMutablePointer<Float>) {
        let first = place(m).0, taps = 2 * Int(half)
        table.withUnsafeBufferPointer { t in
            for i in 0..<n {
                let (w, p) = place(m + Int64(i)), o = Int(w - first), k = t.baseAddress! + p * taps
                vDSP_dotpr(l + o, 1, k, 1, outL + i, vDSP_Length(taps))
                vDSP_dotpr(r + o, 1, k, 1, outR + i, vDSP_Length(taps))
            }
        }
    }
}

/// What an AC-3 or E-AC-3 packet's header says: enough for its MP4 sample entry (ETSI TS 102 366, Annexes E and F) and a silent frame like it.
struct Dolby {
    private(set) var enhanced = false, hz = 0, samples = 0, channels = 0
    private(set) var objects = 0                   // E-AC-3 with Atmos: its complexity index, 0 when it has none
    private var mode = 0, bass = 0, rateCode = 0, box = Data(), size = 0, single = false

    /// Bits, first to last.
    private struct Reader {
        let b: UnsafeRawBufferPointer; var at = 0
        mutating func read(_ n: Int) -> Int { var v = 0; for _ in 0..<n { v = v << 1 | (at / 8 < b.count ? Int(b[at / 8] >> UInt8(7 - at % 8) & 1) : 0); at += 1 }; return v }
        mutating func flag() -> Bool { read(1) == 1 }
        mutating func skip(_ n: Int) { at += n }
    }
    private struct Writer {
        var b: [UInt8] = [], at = 0
        mutating func put(_ v: Int, _ n: Int) { for i in stride(from: n - 1, through: 0, by: -1) { if at % 8 == 0 { b.append(0) }; b[at / 8] |= UInt8(v >> i & 1) << UInt8(7 - at % 8); at += 1 } }
    }
    private static let fronts = [2, 1, 2, 3, 3, 4, 4, 5]      // full-range channels of each mode

    init?(_ packet: UnsafeRawBufferPointer) {
        guard packet.count > 8, packet[0] == 0x0B, packet[1] == 0x77 else { return nil }
        let id = Int(packet[5] >> 3)
        if id <= 8 {
            var r = Reader(b: packet, at: 32)
            let rate = r.read(2), code = r.read(6); r.skip(5)
            let kind = r.read(3); mode = r.read(3)
            if mode & 1 == 1, mode != 1 { r.skip(2) }
            if mode & 4 != 0 { r.skip(2) }
            if mode == 2 { r.skip(2) }
            bass = r.read(1)
            guard rate < 3, code < 38 else { return nil }
            (hz, samples, channels, rateCode) = ([48000, 44100, 32000][rate], 1536, Self.fronts[mode] + bass, code)
            let k = [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 448, 512, 576, 640][code / 2]
            size = [k * 4, (k * 1000 * 1536 / 44100 / 16 + code % 2) * 2, k * 6][rate]
            var w = Writer()
            w.put(rate, 2); w.put(id, 5); w.put(kind, 3); w.put(mode, 3); w.put(bass, 1); w.put(code / 2, 5); w.put(0, 5)
            box = Data(w.b)
            return
        }
        guard (11...16).contains(id) else { return nil }          // 9 and 10 are half-rate AC-3
        enhanced = true
        // A packet holds 1536 samples: one frame of the main stream or several short ones, each with the frames that add channels to it
        var o = 0, frames = 0, mains = 0, blocks = 0, bytes = 0, kind = 0, extra = 0, places = 0
        while o + 8 <= packet.count, packet[o] == 0x0B, packet[o + 1] == 0x77 {
            var r = Reader(b: UnsafeRawBufferPointer(rebasing: packet[o...]), at: 16)
            let type = r.read(2), sub = r.read(3), length = (r.read(11) + 1) * 2, rate = r.read(2)
            guard rate < 3, type < 2 else { return nil }          // reduced rates, and AC-3 turned into E-AC-3: as AAC
            let code = r.read(2), count = [1, 2, 3, 6][code], mode = r.read(3), bass = r.read(1)
            r.skip(5)
            o += length; bytes += length; frames += 1
            if type == 1 {
                if mains == 1 { extra += 1 }
                r.skip(5); if r.flag() { r.skip(8) }; if mode == 0 { r.skip(5); if r.flag() { r.skip(8) } }
                if r.flag() { let map = r.read(16); for i in 5...12 where map >> (15 - i) & 1 == 1 { places |= 1 << (i - 5) }; if map & 2 != 0 { places |= 256 } }
                continue
            }
            guard sub == 0 else { return nil }                    // several programmes
            blocks += count; mains += 1
            guard mains == 1 else { continue }
            hz = [48000, 44100, 32000][rate]; self.mode = mode; self.bass = bass; channels = Self.fronts[mode] + bass; rateCode = rate; size = length; single = count == 6
            (kind, objects) = Self.rest(&r, code, count, mode, bass, rate)
        }
        guard frames > 0, blocks > 0, blocks <= 6, hz > 0 else { return nil }
        samples = blocks * 256
        single = single && frames == 1
        var w = Writer()
        w.put(min(8191, Int((Double(bytes) * 8 * Double(hz) / Double(samples) / 1000).rounded())), 13); w.put(0, 3)
        w.put(rateCode, 2); w.put(16, 5); w.put(0, 2); w.put(kind, 3); w.put(mode, 3); w.put(bass, 1); w.put(0, 3); w.put(extra, 4)
        if extra > 0 { w.put(places, 9) } else { w.put(0, 1) }
        if objects > 0 { w.put(1, 8); w.put(objects, 8) }
        box = Data(w.b)
    }

    /// The rest of an E-AC-3 frame's header after its version: what kind of programme it is, and Atmos's complexity index from the added information.
    private static func rest(_ r: inout Reader, _ code: Int, _ blocks: Int, _ mode: Int, _ bass: Int, _ rate: Int) -> (Int, Int) {
        var kind = 0
        for _ in 0..<(mode == 0 ? 2 : 1) { r.skip(5); if r.flag() { r.skip(8) } }                            // level, compression
        if r.flag() {                                                                                       // mixing
            if mode > 2 { r.skip(2) }
            if mode & 1 == 1, mode > 2 { r.skip(6) }
            if mode & 4 != 0 { r.skip(6) }
            if bass == 1, r.flag() { r.skip(5) }
            for _ in 0..<(mode == 0 ? 3 : 2) where r.flag() { r.skip(6) }
            switch r.read(2) { case 1: r.skip(5); case 2: r.skip(12); case 3: let n = r.read(5); r.skip((n + 2) * 8); default: break }
            if mode < 2 { for _ in 0..<(mode == 0 ? 2 : 1) where r.flag() { r.skip(14) } }
            if r.flag() { if code == 0 { r.skip(5) } else { for _ in 0..<blocks where r.flag() { r.skip(5) } } }
        }
        if r.flag() {                                                                                       // information
            kind = r.read(3); r.skip(2)
            if mode == 2 { r.skip(4) }
            if mode >= 6 { r.skip(2) }
            for _ in 0..<(mode == 0 ? 2 : 1) where r.flag() { r.skip(8) }
            if rate < 3 { r.skip(1) }
        }
        if code != 3 { r.skip(1) }
        guard r.flag(), r.read(6) >= 1 else { return (kind, 0) }
        r.skip(7)
        return (kind, r.flag() ? r.read(8) : 0)
    }

    /// The 'ac-3' or 'ec-3' sample entry with its dac3 or dec3 box.
    var entry: Data {
        var o = FragmentedMP4.Out()
        o.box(enhanced ? "ec-3" : "ac-3") { o in
            o.zero(6); o.u16(1); o.zero(8); o.u16(2); o.u16(16); o.u32(0); o.u32(hz << 16)
            o.box(enhanced ? "dec3" : "dac3") { $0.d.append(box) }
        }
        return o.d
    }

    /// A frame of silence with the same rate, speakers and size, for stretches where the file has no sound: every level at its lowest and no
    /// bits given to any of them. nil where frames are put together in a way this doesn't write.
    func silence() -> [UInt8]? {
        guard !enhanced || single else { return nil }
        let full = Self.fronts[mode]
        var w = Writer()
        /// One channel's levels, all alike.
        func levels(_ w: inout Writer, _ groups: Int) { w.put(15, 4); for _ in 0..<groups { w.put(62, 7) } }
        w.put(0x0B77, 16)
        if enhanced {
            w.put(0, 5); w.put(size / 2 - 1, 11); w.put(rateCode, 2); w.put(3, 2); w.put(mode, 3); w.put(bass, 1); w.put(16, 5)
            for _ in 0..<(mode == 0 ? 2 : 1) { w.put(31, 5); w.put(0, 1) }
            w.put(0, 3)                                                            // no mixing, no information, nothing added
            w.put(1, 1); w.put(0, 1); w.put(0, 2); w.put(0, 2); w.put(1, 1); w.put(0, 5)      // levels per block; dither said per block
            if mode > 1 { w.put(0, 6) }                                            // no coupling
            for b in 0..<6 { for _ in 0..<full { w.put(b == 0 ? 1 : 0, 2) } }      // levels in the first block, kept after it
            if bass == 1 { w.put(0b100000, 6) }
            w.put(0, 5 * full); w.put(0, 10); w.put(0, 1)
        } else {
            w.put(0, 16); w.put([48000: 0, 44100: 1, 32000: 2][hz]!, 2); w.put(rateCode, 6); w.put(8, 5); w.put(0, 3); w.put(mode, 3)
            if mode & 1 == 1, mode != 1 { w.put(1, 2) }
            if mode & 4 != 0 { w.put(1, 2) }
            if mode == 2 { w.put(0, 2) }
            w.put(bass, 1)
            for _ in 0..<(mode == 0 ? 2 : 1) { w.put(31, 5); w.put(0, 3) }
            w.put(1, 2); w.put(0, 3)
        }
        for b in 0..<6 {
            if !enhanced { w.put(0, full) }                                        // long blocks
            w.put(0, full); w.put(0, mode == 0 ? 2 : 1)                            // no dither, no range control
            if enhanced { w.put(0, 1) } else if b == 0 { w.put(0b10, 2) } else { w.put(0, 1) }    // no coupling (E-AC-3: no spectral extension)
            if mode == 2 { if b == 0 { if !enhanced { w.put(1, 1) }; w.put(0, 4) } else { w.put(0, 1) } }
            if !enhanced { for _ in 0..<full { w.put(b == 0 ? 1 : 0, 2) }; if bass == 1 { w.put(b == 0 ? 1 : 0, 1) } }
            if b == 0 {
                w.put(0, 6 * full)
                for _ in 0..<full { levels(&w, 24); w.put(0, 2) }
                if bass == 1 { levels(&w, 2) }
            }
            if enhanced { w.put(0, 1); continue }
            if b == 0 { w.put(1, 1); w.put(0, 11); w.put(1, 1); w.put(0, 6 + 7 * (full + bass)) } else { w.put(0, 2) }
            w.put(0, 2)
        }
        guard w.b.count + 4 < (enhanced ? size : size * 5 / 8) else { return nil }
        var f = w.b + [UInt8](repeating: 0, count: size - w.b.count)
        func check(_ r: Range<Int>) -> Int { r.reduce(0) { c, i in (0..<8).reduce(c ^ Int(f[i]) << 8) { c, _ in (c << 1 ^ (c & 0x8000 != 0 ? 0x8005 : 0)) & 0xFFFF } } }
        if !enhanced {
            // the first sum stands before what it covers (5/8 of the frame): worked out backwards from the end
            let words = size / 2, end = ((words >> 1) + (words >> 3)) * 2
            var c = 0
            for i in stride(from: end * 8 - 1, through: 16, by: -1) {
                let bit = i >= 32 ? Int(f[i / 8] >> UInt8(7 - i % 8) & 1) : 0, low = c & 1
                c = (c ^ (low == 1 ? 0x8005 : 0)) >> 1 | (low ^ bit) << 15
            }
            f[2] = UInt8(c >> 8); f[3] = UInt8(c & 0xFF)
            guard check(2..<end) == 0 else { return nil }
        }
        let c = check(2..<size - 2)                                                // over everything: the first part adds nothing to it
        f[size - 2] = UInt8(c >> 8); f[size - 1] = UInt8(c & 0xFF)
        return f
    }
}

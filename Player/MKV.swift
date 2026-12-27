import Compression
import Foundation

/// A Matroska / WebM reader: parses the EBML tree straight out of a memory-mapped file and produces
/// a packet table per track. No demuxer library; ~1 µs per block on Apple silicon. On a big file the time
/// goes into reading the pages that hold the block headers, so the clusters are read in parallel parts
/// (`scan`), and `MKVLazy` plays a big file from the stretch around the playing point before the rest is read.
final class MKVFile {
    struct Track {
        var number = 0
        var type = 0                     // 1 video, 2 audio, 17 subtitle
        var codecID = ""
        var codecPrivate: Data?
        /// The frames are stored compressed (zlib, header stripping) or encrypted (ContentEncodings): FFWD's own player
        /// hands blocks to the decoder as stored, so such a track goes to FFmpeg, which undoes it (a user's artefacts, 2026-12-20).
        var encoded = false
        /// How they are stored when `encoded`: 0 zlib, 3 the first bytes left out (`stripped`); anything else can't be read.
        var packing = 0, stripped = Data()
        var storage: String { !encoded ? "as is" : packing == 0 ? "zlib" : packing == 3 ? "header stripping" : "unreadable (\(packing))" }
        var defaultDuration: Int64 = 0   // ns per frame, 0 if absent
        var width = 0, height = 0
        var displayWidth = 0, displayHeight = 0
        var sampleRate = 8000.0
        var channels = 1
        var bitDepth = 0
        var codecDelay: Int64 = 0        // ns
        var isDefault = true
        var language = "eng"
        var name = ""
        // colour (ISO/IEC 23091-4 code points)
        var matrix = 2, transfer = 2, primaries = 2, range = 0
        /// The Dolby Vision configuration record (BlockAdditionMapping of type dvcC, dvvC or dvwC) and that type's name.
        var dovi: (atom: String, record: Data)?
        /// Its profile (5: IPT colour, no HDR10 picture to fall back to; 7 and 8: an HDR10 or HLG picture underneath).
        var doviProfile: Int? { dovi.flatMap { $0.record.count > 2 ? Int($0.record[$0.record.startIndex + 2] >> 1) : nil } }
    }

    struct Packet {
        var pts: Int64          // in timecodeScale units (normally ms)
        var offset: Int64
        var size: Int32
        var keyframe: Bool
        var discardable: Bool
        var duration: Int32     // timecodeScale units, 0 if unknown
    }

    /// One read-only mapping of the file, shared by every table read from it (`MKVLazy`'s stretches and the whole table).
    final class Mapping {
        let raw: UnsafeMutableRawPointer
        let length: Int
        /// The file is on a share: a page that isn't in memory is a round trip, and whoever touches it can't be interrupted until it is there.
        let network: Bool
        /// The file is on a disk that does badly when read in several places at once (`DriveReport.slow`).
        let slow: Bool
        /// Reads ahead of the player on a share; nil on a volume of this Mac, where the system's own read-ahead does.
        let ahead: ReadAhead?
        init?(url: URL) {
            let fd = open(url.path, O_RDONLY)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            var st = stat()
            guard fstat(fd, &st) == 0, st.st_size > 64, let p = mmap(nil, Int(st.st_size), PROT_READ, MAP_PRIVATE, fd, 0), p != MAP_FAILED else { return nil }
            // The system's usual read-ahead: measured 2026-12-11 against MADV_SEQUENTIAL (what this used before) and
            // MADV_RANDOM on a cold 1.7 GB file of small frames and a 1 GB one of 220 KB frames, the default was
            // fastest or within noise of it with the parallel scan; MADV_RANDOM was the slowest (16 KB reads).
            raw = p
            length = Int(st.st_size)
            var fs = statfs()
            if let f = ProcessInfo.processInfo.environment["FFWD_MKV_NETWORK"] { network = f == "1" }
            else { network = fstatfs(fd, &fs) == 0 && fs.f_flags & UInt32(MNT_LOCAL) == 0 }
            slow = !network && DriveReport.slow(url)
            // A spinning disk gets a share's read-ahead too, one read at a time: without it the player's own reads queued behind the
            // background walk of the file (issue 27: 46 to 75 pictures late in 45 s of an 11 GB file, none since).
            ahead = network || slow ? ReadAhead(fd, raw: p, length: length, lanes: network ? 4 : 1) : nil
            // On a share the block headers are walked page by page: one page a fault, or the system reads 128 KB around each and the
            // walk pulls most of the film across. Bulk reads go through `ahead`.
            if network { madvise(p, length, MADV_RANDOM) }
        }
        /// The header walk is over: whoever reads frames from here now (AirPlay, picture subtitles) gets the usual read-ahead.
        func walked() { if network { madvise(raw, length, MADV_NORMAL) } }
        deinit {
            ahead?.rest()
            guard network else { munmap(raw, length); return }
            // letting go of a file on a share can wait for its server: never on the thread that closes the window
            let raw = raw, length = length
            DispatchQueue.global(qos: .utility).async { munmap(raw, length) }
        }
    }

    let url: URL
    private(set) var tracks: [Track] = []
    typealias Packets = PacketTable
    private(set) var packets: [Int: Packets] = [:]   // by track number
    /// Per-track totals that outlive the packet tables (the info panel's bitrate and frame rate).
    struct Totals { var count = 0; var bytes = 0; var first: Packet? }
    private(set) var totals: [Int: Totals] = [:]
    private(set) var chapters: [Chapter] = []
    private(set) var timecodeScale: Int64 = 1_000_000  // ns per timestamp unit
    private(set) var duration: Double = 0              // seconds
    /// The duration the Info element states (seconds), 0 when it states none.
    private(set) var statedDuration: Double = 0
    let base: UnsafePointer<UInt8>
    let length: Int
    let headerOnly: Bool
    let map: Mapping
    /// Where the Segment's data starts and ends, and the first Cluster (-1: none). Absolute offsets.
    private(set) var segStart = 0, segEnd = 0, firstCluster = -1
    /// The seek index (Cues) for the video track, sorted by time, positions never going back; empty until `loadCues()`.
    struct CuePoint { var time: Int64; var cluster: Int }
    private(set) var cues: [CuePoint] = []
    private var cuesAt: (Int, Int)?
    private var seekTo: [UInt32: Int] = [:]          // SeekHead: element ID → absolute offset
    /// Set from another thread to cut a scan short (MKVLazy's background read when the player goes away).
    private var stopped: (() -> Bool)?
    /// The whole table read behind a playing film: every read from a share waits while the player is short of data.
    private var polite = false

    /// `headerOnly`: stop at the first cluster, so only the tracks and info are read (a few KB instead of
    /// every block header, which on a network share means pulling most of the file across).
    init?(url: URL, headerOnly: Bool = false) {
        guard let m = Mapping(url: url) else { return nil }
        self.url = url
        self.headerOnly = headerOnly
        map = m
        base = UnsafePointer(m.raw.assumingMemoryBound(to: UInt8.self))
        length = m.length
        m.ahead?.load(0..<min(length, 256 << 10))
        guard parseHeader() else { return nil }
        if headerOnly {
            guard firstCluster >= 0, video != nil else { return nil }
            return
        }
        if firstCluster >= 0 { scan(firstCluster, segEnd) }
        finish()
        loadText { false }
        m.walked()
        guard let v = video, !(packets[v.number]?.isEmpty ?? true) else { return nil }
    }

    /// The text subtitles are read from the mapping by the main thread: from a share they are to be in memory by then.
    fileprivate func loadText(_ stopped: () -> Bool) {
        guard let a = map.ahead else { return }
        for t in tracks where t.type == 17 && t.codecID.hasPrefix("S_TEXT") {
            for p in packets[t.number] ?? .init() { if stopped() { return }; a.load(Int(p.offset)..<Int(p.offset) + Int(p.size)) }
        }
    }

    /// The clusters in [from, to) of `file` (header, mapping and cues shared): a stretch for `MKVLazy`, or the whole table.
    init(stretch file: MKVFile, from: Int, to: Int, polite: Bool = false, stopped: (() -> Bool)?) {
        url = file.url; map = file.map; base = file.base; length = file.length; headerOnly = false
        tracks = file.tracks; chapters = file.chapters; timecodeScale = file.timecodeScale
        statedDuration = file.statedDuration; segStart = file.segStart; segEnd = file.segEnd
        firstCluster = file.firstCluster; cues = file.cues
        self.stopped = stopped; self.polite = polite
        for t in tracks { packets[t.number] = Packets() }
        if from >= firstCluster, firstCluster >= 0, from < to { scan(from, min(to, segEnd)) }
        finish()
    }

    /// Once the players are built (they keep their own copies of what they play), the audio and video
    /// tables aren't needed here: two hours of three audio tracks is ~30 MB. Subtitle tables stay for captions.
    func dropPlaybackPackets() {
        let keep = Set(tracks.filter { $0.type == 17 }.map(\.number))
        packets = packets.filter { keep.contains($0.key) }
    }

    var video: Track? { tracks.first { $0.type == 1 } }
    var audioTracks: [Track] { tracks.filter { $0.type == 2 } }

    /// A block's frame as the codec wrote it, undoing zlib or header stripping (mkvmerge packs picture subtitles with zlib:
    /// a user's PGS tracks showed nothing). nil: out of the file, damaged, or packed some other way. 16 MB at most.
    func frame(_ p: Packet, of t: Track) -> Data? {
        guard p.size > 0, p.size < 1 << 24, p.offset >= 0, Int(p.offset) + Int(p.size) <= length else { return nil }
        let stored = base + Int(p.offset), n = Int(p.size)
        if !t.encoded { return Data(bytes: stored, count: n) }
        if t.packing == 3 { return t.stripped + Data(bytes: stored, count: n) }
        guard t.packing == 0, n > 2 else { return nil }
        // Apple's "zlib" is the bare deflate stream: the two-byte zlib header goes first
        var room = max(1 << 16, n * 8)
        while room <= 1 << 24 {
            var out = Data(count: room)
            let made = out.withUnsafeMutableBytes { compression_decode_buffer($0.bindMemory(to: UInt8.self).baseAddress!, room,
                stored + 2, n - 2, nil, COMPRESSION_ZLIB) }
            if made > 0, made < room { out.count = made; return out }
            if made == 0 { return nil }
            room *= 4
        }
        return nil
    }

    func seconds(_ ts: Int64) -> Double { Double(ts) * Double(timecodeScale) / 1e9 }
    /// The track's stated frame duration in timestamp units, 0 when it states none.
    func frameStep(_ t: Track) -> Int64 {
        t.defaultDuration > 0 ? Int64(min(1e15, (Double(t.defaultDuration) / Double(timecodeScale)).rounded())) : 0
    }

    // MARK: EBML primitives

    private static let unknownSize: Int64 = -1

    /// Element ID with its length-marker bits kept (as the spec writes IDs).
    private func readID(_ o: inout Int) -> UInt32? {
        guard o >= 0, o < length else { return nil }
        let b = base[o]
        var len = 1
        var mask: UInt8 = 0x80
        while len <= 4 && b & mask == 0 { len += 1; mask >>= 1 }
        guard len <= 4, o + len <= length else { return nil }
        var v: UInt32 = 0
        for i in 0..<len { v = v << 8 | UInt32(base[o + i]) }
        o += len
        return v
    }

    /// Data size (marker stripped). All-ones means "unknown" (live / streamed clusters).
    private func readSize(_ o: inout Int) -> Int64? {
        guard o >= 0, o < length else { return nil }
        let b = base[o]
        var len = 1
        var mask: UInt8 = 0x80
        while len <= 8 && b & mask == 0 { len += 1; mask >>= 1 }
        guard len <= 8, o + len <= length else { return nil }
        var v = Int64(b & (mask &- 1))
        var allOnes = v == Int64(mask &- 1)
        for i in 1..<len {
            let x = base[o + i]
            if x != 0xFF { allOnes = false }
            v = v << 8 | Int64(x)
        }
        o += len
        return allOnes ? MKVFile.unknownSize : v
    }

    private func uint(_ o: Int, _ n: Int) -> Int64 {
        var v: Int64 = 0
        for i in 0..<min(n, 8) { v = v << 8 | Int64(base[o + i]) }
        return v
    }

    private func float(_ o: Int, _ n: Int) -> Double {
        if n == 4 { return Double(Float(bitPattern: UInt32(truncatingIfNeeded: uint(o, 4)))) }
        if n == 8 { return Double(bitPattern: UInt64(bitPattern: uint(o, 8))) }
        return 0
    }

    private func string(_ o: Int, _ n: Int) -> String {
        let d = Data(bytes: base + o, count: n)
        return String(decoding: d.prefix { $0 != 0 }, as: UTF8.self)
    }

    /// Walk the children of [start, end), calling `f(id, dataOffset, dataSize)`.
    private func children(_ start: Int, _ end: Int, near sink: Sink? = nil, _ f: (UInt32, Int, Int) -> Void) {
        var o = start
        while o < end {
            if let sink, !near(o, sink) { return }
            guard let id = readID(&o), let sz = readSize(&o), o <= end else { return }      // a header running past its parent's end: damage
            let n = sz < 0 ? end - o : Int(min(sz, Int64(end - o)))
            f(id, o, n)
            o += n
        }
    }

    // MARK: structure

    private static let clusterLevelIDs: Set<UInt32> = [0x1F43B675, 0x1C53BB6B, 0x1254C367, 0x1941A469, 0x1043A770, 0x114D9B74, 0x1549A966, 0x1654AE6B]

    /// EBML header, then the Segment's top-level elements up to the first Cluster; Info, Tracks and Chapters
    /// stored after the clusters are found through the SeekHead.
    private func parseHeader() -> Bool {
        var o = 0
        guard readID(&o) == 0x1A45DFA3, let hs = readSize(&o), hs >= 0 else { return false }   // EBML header
        o += Int(hs)
        guard readID(&o) == 0x18538067, let segSize = readSize(&o) else { return false }       // Segment
        segStart = o
        segEnd = segSize < 0 ? length : min(length, o + Int(segSize))
        var seen = Set<UInt32>()
        while o < segEnd {
            let elemStart = o
            guard let id = readID(&o), let sz = readSize(&o) else { break }
            if id == 0x1F43B675 { firstCluster = elemStart; break }
            let end = sz < 0 ? segEnd : min(segEnd, o + Int(sz))
            if top(id, o, end) { seen.insert(id) }
            if sz < 0 { break }
            o = end
            if o <= elemStart { break }
        }
        for id: UInt32 in [0x1549A966, 0x1654AE6B, 0x1043A770] where !seen.contains(id) {
            if let r = element(id) { _ = top(id, r.0, r.1) }
        }
        return !tracks.isEmpty
    }

    /// The element with this ID at the offset the SeekHead gives, if that is really where it is: (data start, end).
    private func element(_ id: UInt32) -> (Int, Int)? {
        guard var o = seekTo[id], o >= segStart, o < segEnd, readID(&o) == id, let sz = readSize(&o) else { return nil }
        return (o, sz < 0 ? segEnd : min(segEnd, o + Int(sz)))
    }

    /// One top-level element other than a Cluster; true if it was one of these.
    private func top(_ id: UInt32, _ o: Int, _ end: Int) -> Bool {
        switch id {
        case 0x1549A966: // Info
            var dur = 0.0
            children(o, end) { cid, co, cn in
                if cid == 0x2AD7B1 { let s = self.uint(co, cn); if s > 0 && s <= 1_000_000_000 { self.timecodeScale = s } }   // 0 or absurd: keep 1 ms
                if cid == 0x4489 { dur = self.float(co, cn) }
            }
            duration = dur * Double(timecodeScale) / 1e9
            statedDuration = duration.isFinite && duration > 0 ? duration : 0
            duration = statedDuration   // NaN or inf from the file: 0, so finish() works one out
        case 0x1654AE6B: // Tracks
            children(o, end) { cid, co, cn in if cid == 0xAE { self.parseTrack(co, co + cn) } }
        case 0x1043A770: // Chapters
            parseChapters(o, end, depth: 0)
            chapters.sort { $0.start < $1.start }
        case 0x114D9B74: // SeekHead: Seek (0x4DBB) → SeekID (0x53AB), SeekPosition (0x53AC, from the Segment's data start)
            children(o, end) { sid, so, sn in
                guard sid == 0x4DBB else { return }
                var target: UInt32 = 0, pos: Int64 = -1
                self.children(so, so + sn) { cid, co, cn in
                    if cid == 0x53AB, cn <= 4 { target = UInt32(truncatingIfNeeded: self.uint(co, cn)) }
                    if cid == 0x53AC { pos = self.uint(co, cn) }
                }
                if target != 0, pos >= 0, pos < Int64(self.segEnd - self.segStart), self.seekTo[target] == nil { self.seekTo[target] = self.segStart + Int(pos) }
            }
        case 0x1C53BB6B: // Cues before the clusters (read on request)
            cuesAt = (o, end)
        default: return false
        }
        return true
    }

    /// Reads the Cues for the video track (directly, or through the SeekHead when they come after the clusters).
    /// Every position is checked to be a cluster offset inside the segment; false when there are none.
    func loadCues() -> Bool {
        guard let v = video, firstCluster >= 0 else { return false }
        guard let (s, e) = cuesAt ?? element(0x1C53BB6B) else { return false }
        map.ahead?.load(s..<min(e, s + (64 << 20)))
        var out: [CuePoint] = []
        children(s, e) { id, o, n in
            guard id == 0xBB, out.count < 4_000_000 else { return }   // CuePoint
            var t: Int64 = -1, pos = -1
            self.children(o, o + n) { cid, co, cn in
                if cid == 0xB3 { t = self.uint(co, cn) }                                   // CueTime
                if cid == 0xB7, pos < 0 {                                                  // CueTrackPositions
                    var track: Int64 = -1, cp: Int64 = -1
                    self.children(co, co + cn) { pid, po, pn in
                        if pid == 0xF7 { track = self.uint(po, pn) }
                        if pid == 0xF1 { cp = self.uint(po, pn) }
                    }
                    if track == Int64(v.number), cp >= 0, cp < Int64(self.segEnd - self.segStart) { pos = self.segStart + Int(cp) }
                }
            }
            if t >= 0, pos >= self.firstCluster, pos < self.segEnd { out.append(CuePoint(time: t, cluster: pos)) }
        }
        out.sort { $0.time < $1.time }
        var kept: [CuePoint] = []
        kept.reserveCapacity(out.count)
        for c in out where c.cluster >= (kept.last?.cluster ?? 0) { kept.append(c) }   // a position going back is damage
        cues = kept
        return !cues.isEmpty
    }

    /// Per-track totals, file order, and a duration from the video when Info states none.
    private func finish() {
        for (k, a) in packets {
            a.sortByOffset()                                 // file order normally is offset order
            totals[k] = Totals(count: a.count, bytes: a.reduce(0) { $0 + Int($1.size) }, first: a.first)
        }
        if duration <= 0, let v = video, let last = packets[v.number]?.max(by: { $0.pts < $1.pts }) {
            duration = seconds(last.pts &+ Int64(last.duration))
        }
    }

    /// EditionEntry (0x45B9) → ChapterAtom (0xB6): start in ns (0x91), hidden (0x98), disabled (0x4598), title in
    /// ChapterDisplay (0x80) → ChapString (0x85). Atoms can nest; they are listed flat. The count is capped.
    private func parseChapters(_ start: Int, _ end: Int, depth: Int) {
        guard depth < 4 else { return }
        children(start, end) { id, o, n in
            switch id {
            case 0x45B9: if depth == 0 && self.chapters.isEmpty { self.parseChapters(o, o + n, depth: depth + 1) }     // the first edition only
            case 0xB6:
                var t: Int64 = 0, hidden = false, off = false, title = ""
                self.children(o, o + n) { cid, co, cn in
                    switch cid {
                    case 0x91: t = self.uint(co, cn)
                    case 0x98: hidden = self.uint(co, cn) != 0
                    case 0x4598: off = self.uint(co, cn) == 0
                    case 0x80: if title.isEmpty { self.children(co, co + cn) { did, d0, dn in if did == 0x85 { title = self.string(d0, dn) } } }
                    default: break
                    }
                }
                if !hidden, !off, t >= 0, self.chapters.count < 10_000 { self.chapters.append(Chapter(start: Double(t) / 1e9, title: title)) }
                self.parseChapters(o, o + n, depth: depth + 1)
            default: break
            }
        }
    }

    private func parseTrack(_ start: Int, _ end: Int) {
        var t = Track()
        children(start, end) { id, o, n in
            switch id {
            case 0xD7: t.number = Int(self.uint(o, n))
            case 0x83: t.type = Int(self.uint(o, n))
            case 0x86: t.codecID = self.string(o, n)
            case 0x63A2: t.codecPrivate = Data(bytes: self.base + o, count: n)
            case 0x6D80:                                         // ContentEncodings › ContentEncoding › ContentCompression / ContentEncryption
                self.children(o, o + n) { _, eo, en in
                    self.children(eo, eo + en) { cid, co, cn in
                        if cid == 0x5035 { t.encoded = true; t.packing = -1 }          // encrypted
                        if cid == 0x5034 {
                            t.encoded = true
                            self.children(co, co + cn) { k, ko, kn in
                                if k == 0x4254, t.packing >= 0 { t.packing = Int(self.uint(ko, kn)) }
                                if k == 0x4255, (0...4096).contains(kn) { t.stripped = Data(bytes: self.base + ko, count: kn) }
                            }
                        }
                    }
                }
            case 0x23E383: t.defaultDuration = self.uint(o, n)
            case 0x56AA: t.codecDelay = self.uint(o, n)
            case 0x88: t.isDefault = self.uint(o, n) != 0
            case 0x22B59C: t.language = self.string(o, n)
            case 0x536E: t.name = self.string(o, n)
            case 0x41E4:                                         // BlockAdditionMapping: Dolby Vision's record lives here in Matroska
                var type: Int64 = 0, extra: Data?
                self.children(o, o + n) { bid, bo, bn in
                    switch bid {
                    case 0x41E7: type = self.uint(bo, bn)
                    case 0x41ED: if (4...64).contains(bn) { extra = Data(bytes: self.base + bo, count: bn) }   // the record is 24 bytes
                    default: break
                    }
                }
                let names: [Int64: String] = [0x64766343: "dvcC", 0x64767643: "dvvC", 0x64767743: "dvwC"]
                if let a = names[type], let extra, t.dovi == nil { t.dovi = (a, extra) }
            case 0xE0:
                self.children(o, o + n) { vid, vo, vn in
                    switch vid {
                    case 0xB0: t.width = Int(self.uint(vo, vn))
                    case 0xBA: t.height = Int(self.uint(vo, vn))
                    case 0x54B0: t.displayWidth = Int(self.uint(vo, vn))
                    case 0x54BA: t.displayHeight = Int(self.uint(vo, vn))
                    case 0x55B0:
                        self.children(vo, vo + vn) { cid, co, cn in
                            switch cid {
                            case 0x55B1: t.matrix = Int(self.uint(co, cn))
                            case 0x55BA: t.transfer = Int(self.uint(co, cn))
                            case 0x55BB: t.primaries = Int(self.uint(co, cn))
                            case 0x55B9: t.range = Int(self.uint(co, cn))
                            default: break
                            }
                        }
                    default: break
                    }
                }
            case 0xE1:
                self.children(o, o + n) { aid, ao, an in
                    switch aid {
                    case 0xB5: t.sampleRate = self.float(ao, an)
                    case 0x9F: t.channels = Int(self.uint(ao, an))
                    case 0x6264: t.bitDepth = Int(self.uint(ao, an))
                    default: break
                    }
                }
            default: break
            }
        }
        if t.number > 0 { tracks.append(t); packets[t.number] = Packets() }
    }

    // MARK: clusters

    /// The tables one part of a scan fills; parts are joined in file order.
    private final class Sink {
        var tables: [Int: Packets] = [:]
        var steps: [Int: Int64] = [:]
        var chaptersAt: (Int, Int)?
        var seen = 0..<0, run = 1                        // on a share (`near`): the pages last found in memory, and how many to read at once
    }

    /// Before the parser looks at the header at `o` on a share: false when the walk is to stop. Headers a frame apart cost a page each;
    /// small blocks lying page after page (TrueHD, 1,200 a second) are read in growing runs, or each page would be a round trip of its own.
    private func near(_ o: Int, _ s: Sink) -> Bool {
        guard let ahead = map.ahead, o >= 0, o < length else { return true }
        let page = 16384, to = min(length, o + 64)
        if o >= s.seen.lowerBound, to <= s.seen.upperBound { return true }
        if let stopped, stopped() { return false }
        if !map.network {                                  // a slow disk: front to back a megabyte at a time, waiting while the player is short
            let from = o / page * page, end = min(length, from + (1 << 20))
            while polite, ahead.hungry { if let stopped, stopped() { return false }; usleep(20_000) }
            ahead.load(from..<end)
            s.seen = from..<end
            return true
        }
        let from = o / page * page
        var end = min(length, (to + page - 1) / page * page)
        if !ahead.isHere(from..<end) {
            while polite, ahead.hungry { if let stopped, stopped() { return false }; usleep(20_000) }
            let t = polite ? DispatchTime.now().uptimeNanoseconds : 0
            // half the time at most, a fifth while the player's own reads aren't done: a two-hour film is walked in minutes either way,
            // and flat out it took a gigabit share for itself (80 MB/s, 2026-12-22)
            defer {
                if polite {
                    let took = min(500_000, (DispatchTime.now().uptimeNanoseconds - t) / 1000)
                    usleep(UInt32(took) * (ahead.stocked(15) ? 1 : 4))
                }
            }
            if from == s.seen.upperBound || from + page == s.seen.upperBound {
                s.run = min(16, s.run * 2)
                end = min(length, max(end, from + s.run * page))
            } else { s.run = 1 }
            if s.run < 8 { ahead.touch(from..<end) } else { ahead.load(from..<end) }
        }
        s.seen = from..<end
        return true
    }

    /// Reads every block in the clusters of [from, to). On a big file the time goes into the page faults of the
    /// block headers (one per frame of a remux), so the range is cut at cluster starts into parts read at once
    /// and joined in file order: the same table a read from the front gives.
    private func scan(_ from: Int, _ to: Int) {
        _ = nals                                             // made here, before the parts are read at once
        // on a network share (a user's NAS over SMB, 2026-12-20: MKV froze, MP4 fine) 48 reads at once thrash the share and
        // starve the player's own reads: one part, front to back, which SMB reads ahead well
        // Since 2026-12-22 four: they read a page at a time (`near`), so it is the round trips that add up; cut where the Cues say a
        // cluster starts, as looking for one in the data would read megabytes (no Cues: one part).
        var parts = map.network ? (polite ? 2 : 4) : min(48, max(1, (to - from) / (16 << 20)))
        if map.slow { parts = 1 }                            // a spinning disk: 48 places at once starved the player (issue 24)
        var cuts = [from]
        if map.network, parts > 1 {
            for k in 1..<parts {
                let at = from + (to - from) / parts * k
                if let c = cues.first(where: { $0.cluster >= at })?.cluster, c > cuts.last!, c < to, isCluster(c) { cuts.append(c) }
            }
        } else if parts > 1 {
            for k in 1..<parts {
                if let c = clusterStart(from + (to - from) / parts * k, before: to), c > cuts.last! { cuts.append(c) }
            }
        }
        cuts.append(to)
        let sinks = (0..<(cuts.count - 1)).map { _ -> Sink in
            let s = Sink()
            for t in tracks where s.tables[t.number] == nil { s.tables[t.number] = Packets(); s.steps[t.number] = frameStep(t) }
            return s
        }
        DispatchQueue.concurrentPerform(iterations: sinks.count) { i in scanPart(cuts[i], cuts[i + 1], sinks[i]) }
        for (n, dst) in packets {
            for s in sinks { if let src = s.tables.removeValue(forKey: n) { dst.append(contentsOf: src) } }   // each part freed once joined
        }
        // Chapters stored among the clusters with no SeekHead entry (the old read from the front found them too)
        if chapters.isEmpty, let r = sinks.lazy.compactMap(\.chaptersAt).first {
            parseChapters(r.0, r.1, depth: 0)
            chapters.sort { $0.start < $1.start }
        }
    }

    private func scanPart(_ start: Int, _ end: Int, _ sink: Sink) {
        var o = start
        while o < end {
            if let stopped, stopped() { return }
            guard near(o, sink) else { return }
            let elemStart = o
            guard let id = readID(&o), let sz = readSize(&o) else { return }
            if id == 0x1F43B675 {
                if sz < 0 {
                    o = parseCluster(o, end, unknownSize: true, sink)
                } else {
                    let e = min(end, o + Int(sz))
                    _ = parseCluster(o, e, unknownSize: false, sink)
                    o = e
                }
            } else {
                if sz < 0 { return }
                if id == 0x1043A770, sink.chaptersAt == nil { sink.chaptersAt = (o, min(end, o + Int(sz))) }
                o += Int(sz)
            }
            if o <= elemStart { return }
        }
    }

    /// The first cluster starting at or after `p` and before `end`, found by its ID and checked: a Timestamp (after
    /// an optional CRC-32) first inside, and a top-level element where it ends. A split point for `scan`.
    private func clusterStart(_ p: Int, before end: Int) -> Int? {
        let limit = min(end - 4, p + (64 << 20))
        var q = max(0, p)
        while q < limit {
            guard let hit = memchr(base + q, 0x1F, limit - q) else { return nil }
            q = UnsafeRawPointer(base).distance(to: UnsafeRawPointer(hit))
            if base[q + 1] == 0x43, base[q + 2] == 0xB6, base[q + 3] == 0x75, isCluster(q) { return q }
            q += 1
        }
        return nil
    }

    /// A Cluster really starts at `q` (see `clusterStart`).
    fileprivate func isCluster(_ q: Int) -> Bool {
        var o = q
        guard readID(&o) == 0x1F43B675, let sz = readSize(&o) else { return false }
        var c = o
        guard var cid = readID(&c), let csz = readSize(&c) else { return false }
        if cid == 0xBF {                                   // CRC-32 (FFmpeg writes one first)
            guard csz == 4 else { return false }
            c += 4
            guard let n = readID(&c) else { return false }
            cid = n
        }
        guard cid == 0xE7 else { return false }
        if sz < 0 { return true }
        let next = o + Int(sz)
        if next == segEnd || next == length { return true }
        var n = next
        guard next < length, let nid = readID(&n) else { return false }
        return MKVFile.clusterLevelIDs.contains(nid) || nid == 0xEC
    }

    /// Returns where parsing stopped (needed for unknown-size clusters).
    private func parseCluster(_ start: Int, _ end: Int, unknownSize: Bool, _ sink: Sink) -> Int {
        var o = start
        var clusterTime: Int64 = 0
        while o < end {
            guard near(o, sink) else { return end }
            let elemStart = o
            guard let id = readID(&o) else { return end }
            if unknownSize && MKVFile.clusterLevelIDs.contains(id) { return elemStart }   // next top-level element
            guard let sz = readSize(&o), sz >= 0, o <= end else { return end }
            let n = Int(min(sz, Int64(end - o)))
            switch id {
            case 0xE7: clusterTime = uint(o, n)
            case 0xA3: block(o, n, clusterTime: clusterTime, simple: true, refs: false, duration: 0, sink)
            case 0xA0:
                var bo = -1, bn = 0, hasRef = false, dur: Int64 = 0
                children(o, o + n, near: sink) { cid, co, cn in
                    if cid == 0xA1 { bo = co; bn = cn }
                    if cid == 0xFB { hasRef = true }
                    if cid == 0x9B { dur = self.uint(co, cn) }
                }
                if bo >= 0 { block(bo, bn, clusterTime: clusterTime, simple: false, refs: hasRef, duration: dur, sink) }
            default: break
            }
            o += n
        }
        return end
    }

    private func block(_ start: Int, _ n: Int, clusterTime: Int64, simple: Bool, refs: Bool, duration: Int64, _ sink: Sink) {
        var o = start
        // every number below comes from the file: nothing here may trap on a damaged or hostile one
        guard n <= Int(Int32.max), let tn = readSize(&o), o + 3 <= start + n, let table = sink.tables[Int(tn)] else { return }
        let rel = Int16(bitPattern: UInt16(base[o]) << 8 | UInt16(base[o + 1]))
        let flags = base[o + 2]
        o += 3
        let pts = clusterTime &+ Int64(rel)
        guard (-1_000_000_000_000_000...1_000_000_000_000_000).contains(pts) else { return }      // damaged: sums and differences of times must not overflow later
        let key = simple ? flags & 0x80 != 0 : !refs
        let disc = simple && flags & 0x01 != 0
        let end = start + n
        let lacing = (flags >> 1) & 3
        if lacing == 0 {
            // some muxers mark pictures that aren't whole ones (issue 21): decoding from there smears until the next real keyframe
            let key = key && !(Int(tn) == nals?.track && self.start(ofPicture: o, end) == .notWhole)
            table.append(Packet(pts: pts, offset: Int64(o), size: Int32(end - o), keyframe: key, discardable: disc, duration: Int32(clamping: max(0, duration))))
            return
        }
        // Laced frames (audio): split, and give each its own timestamp from the track's frame duration.
        guard o < end else { return }
        let count = Int(base[o]) + 1
        o += 1
        var sizes: [Int] = []
        switch lacing {
        case 1: // Xiph
            for _ in 0..<(count - 1) {
                var s = 0
                while o < end { let b = Int(base[o]); o += 1; s += b; if b != 255 { break } }
                sizes.append(s)
            }
        case 3: // EBML
            guard count > 1, let first = readSize(&o), first >= 0, first <= end - o else { return }
            sizes.append(Int(first))
            for _ in 1..<max(1, count - 1) {
                let p0 = o
                guard let raw = readSize(&o), raw >= 0 else { return }
                let len = o - p0
                let bias = (Int64(1) << (7 * len - 1)) - 1
                let s = sizes.last! + Int(raw - bias)
                guard s >= 0, s <= end - o else { return }
                sizes.append(s)
            }
        default: // fixed
            let each = (end - o) / count
            sizes = Array(repeating: each, count: count - 1)
        }
        let used = sizes.reduce(0, +)
        sizes.append(end - o - used)
        let step = sink.steps[Int(tn)] ?? 0
        for (i, s) in sizes.enumerated() where s > 0 && o + s <= end {
            table.append(Packet(pts: pts &+ Int64(i) &* step, offset: Int64(o), size: Int32(s), keyframe: key, discardable: disc, duration: Int32(clamping: step)))
            o += s
        }
    }

    /// What a video frame marked as a keyframe really is: one a decoder can start from, a whole picture that later ones may
    /// still reach behind, or no whole picture at all.
    enum Start { case clean, whole, notWhole }
    /// The H.264 or HEVC video track, and the bytes in its NAL unit lengths.
    private(set) lazy var nals: (track: Int, hevc: Bool, len: Int)? = {
        guard let v = video, !v.encoded, let p = v.codecPrivate.map([UInt8].init) else { return nil }
        if v.codecID == "V_MPEG4/ISO/AVC", p.count > 6, p[0] == 1 { return (v.number, false, Int(p[4] & 3) + 1) }
        if v.codecID == "V_MPEGH/ISO/HEVC", p.count > 22, p[0] == 1 { return (v.number, true, Int(p[21] & 3) + 1) }
        return nil
    }()
    /// Read from the frame's first bytes, on the page its block header was just read from. Anything unreadable counts as clean:
    /// the file's own mark stands.
    func start(ofPicture from: Int, _ to: Int) -> Start {
        guard let nals else { return .clean }
        var o = from
        while o + nals.len + 2 < to {
            var n = 0
            for k in 0..<nals.len { n = n << 8 | Int(base[o + k]) }
            o += nals.len
            guard n > 0, n <= to - o else { return .clean }
            let end = o + n
            if nals.hevc {
                let type = (base[o] >> 1) & 0x3f
                if (16...23).contains(type) { return .clean }
                if type < 16 { return .whole }                   // a marked picture of another kind: only trusted when nothing better is near
            } else {
                switch base[o] & 0x1f {
                case 5: return .clean
                case 6:                                          // supplemental information: a recovery point makes it a place to start
                    var p = o + 1
                    while p + 1 < end, base[p] != 0x80 {
                        var type = 0, size = 0
                        while p < end, base[p] == 0xff { type += 255; p += 1 }
                        guard p < end else { break }
                        type += Int(base[p]); p += 1
                        while p < end, base[p] == 0xff { size += 255; p += 1 }
                        guard p < end else { break }
                        size += Int(base[p]); p += 1
                        if type == 6 { return .clean }
                        p += size
                    }
                case 1, 2:
                    var bit = (o + 1) * 8
                    func ue() -> Int? {                          // Exp-Golomb
                        var zeros = 0
                        while bit < end * 8, base[bit / 8] >> UInt8(7 - bit % 8) & 1 == 0 { zeros += 1; bit += 1 }
                        guard zeros < 32, bit + zeros < end * 8 else { return nil }
                        var v = 0
                        for _ in 0...zeros { v = v << 1 | Int(base[bit / 8] >> UInt8(7 - bit % 8) & 1); bit += 1 }
                        return v - 1
                    }
                    guard ue() != nil, let slice = ue() else { return .clean }
                    return [2, 4].contains(slice % 5) ? .whole : .notWhole
                default: break
                }
            }
            o = end
        }
        return .clean
    }

    /// A stretch that starts mid-file: video before its first keyframe belongs to a picture group whose start isn't in it.
    fileprivate func dropVideoBeforeKeyframe() {
        guard let v = video, let pk = packets[v.number], let k = pk.firstIndex(where: \.keyframe), k > 0 else { return }
        let t = Packets()
        for i in k..<pk.count { t.append(pk[i]) }
        packets[v.number] = t
    }
}

/// Reads a file on a share ahead of its player, into the system's file cache (so the mapping finds it there and it is no memory of FFWD's).
/// Without it every page of a frame was a fault of its own: a round trip each, on the feed queue, the sound's queue or in the decoder,
/// which nothing can interrupt; whoever waited for that queue waited for the server (a user's report, 2026-12-22: beach ball on closing).
/// So nothing in the player touches a frame before it is here: the feed asks (`ready`), the sound waits in a way that can be called off (`wait`).
final class ReadAhead {
    private static let piece = 256 << 10
    private let lanes: Int
    private let fd: Int32, raw: UnsafeMutableRawPointer, length: Int
    private let c = NSCondition()
    private let work = DispatchQueue(label: "ffwd.ahead", qos: .userInitiated, attributes: .concurrent)
    // under the lock; pieces by number
    private var first = 0, last = -1, next = 0           // the window, and the next piece in it to read
    private var front = 0                                // the first piece from `first` on that isn't here yet
    private var got = Set<Int>(), busy = Set<Int>(), asked: [Int] = []
    private var loading: [Range<Int>] = []               // being read by others than the lanes
    private var working = 0, epoch = 0, resting = false
    private var hurried = false                          // a seek is on its way: everything else waits
    private var tableDue = false                         // the headers of the next stretch are being read: everything else waits
    private var perSecond = 0.0                          // bytes the player goes through in a second, 0 before it starts
    private var bell: (Range<Int>, () -> Void)?

    init?(_ file: Int32, raw: UnsafeMutableRawPointer, length: Int, lanes: Int = 4) {
        self.lanes = lanes
        fd = dup(file)
        guard fd >= 0, length > 0 else { return nil }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(fd, F_RDAHEAD, 0)                      // it reads what it means to read, no more
        self.raw = raw; self.length = length
    }
    deinit { let fd = fd; DispatchQueue.global(qos: .utility).async { close(fd) } }

    /// All of it is in the file cache, or on its way there: a page being read counts as in memory, and touching it waits for the read
    /// (measured on a stalled share, 2026-12-22). `isHere` is the one that means it can be touched.
    private static func resident(_ raw: UnsafeMutableRawPointer, _ r: Range<Int>) -> Bool {
        let page = 16384, a = r.lowerBound / page * page, n = (r.upperBound - a + page - 1) / page
        guard r.lowerBound >= 0, n > 0 else { return true }
        return withUnsafeTemporaryAllocation(of: CChar.self, capacity: 256) { v in
            var i = 0
            while i < n {
                let k = min(256, n - i)
                guard mincore(raw + a + i * page, k * page, v.baseAddress!) == 0 else { return false }
                for j in 0..<k where v[j] & CChar(MINCORE_INCORE) == 0 { return false }
                i += k
            }
            return true
        }
    }

    private func inside(_ r: Range<Int>) -> Range<Int> { let a = min(max(0, r.lowerBound), length); return a..<min(length, max(a, r.upperBound)) }
    private func pieces(_ r: Range<Int>) -> ClosedRange<Int> { r.lowerBound / Self.piece...max(r.lowerBound, r.upperBound - 1) / Self.piece }
    /// Under the lock.
    private func have(_ r: Range<Int>) -> Bool {
        if r.isEmpty || pieces(r).allSatisfy(got.contains) { return true }
        return !pieces(r).contains(where: busy.contains) && !loading.contains { $0.overlaps(r) } && Self.resident(raw, r)
    }
    func isHere(_ r: Range<Int>) -> Bool { c.lock(); defer { c.unlock() }; return have(inside(r)) }
    /// Another thread's read of `r`, listed while it lasts.
    private func listed<T>(_ r: Range<Int>, _ f: () -> T) -> T {
        let page = 16384, r = r.lowerBound / page * page..<(r.upperBound + page - 1) / page * page
        c.lock(); loading.append(r); c.unlock()
        defer {
            c.lock()
            if let i = loading.firstIndex(of: r) { loading.remove(at: i) }
            var ring: (() -> Void)?
            if let b = bell, have(b.0) { ring = b.1; bell = nil }
            c.broadcast(); c.unlock()
            ring?()
        }
        return f()
    }
    /// A few whole pages, through the mapping: a read() of one brings 128 KB across, this just the pages, in one round trip (both
    /// measured, 2026-12-22).
    func touch(_ r: Range<Int>) {
        let r = inside(r)
        guard !r.isEmpty else { return }
        listed(r) {
            madvise(raw + r.lowerBound, r.count, MADV_WILLNEED)
            for o in stride(from: r.lowerBound, to: r.upperBound, by: 16384) { _ = raw.load(fromByteOffset: o, as: UInt8.self) }
        }
    }
    private func ask(_ r: Range<Int>) { for k in pieces(r) where !got.contains(k) && !busy.contains(k) && !asked.contains(k) { asked.append(k) } }

    /// Read from `at` on, `bytes` of it. Moving on keeps what is on its way; a jump starts there at once.
    func aim(at: Int, bytes: Int, perSecond rate: Double = 0, tableDue: Bool = false) {
        c.lock(); defer { c.unlock() }
        self.tableDue = tableDue
        guard !resting, at < length else { return }
        let r = inside(at..<at + max(1, min(bytes, 1 << 30))), p = pieces(r)
        if p.lowerBound < first || p.lowerBound > last + 1 {
            next = p.lowerBound; front = next; asked = []
            got = []                                     // may have left the cache since: looked at again, which costs nothing if it hasn't
        }
        first = p.lowerBound; last = p.upperBound
        next = max(next, first); front = max(front, first)
        if rate > 0 { perSecond = rate }
        if got.count > 4096 { got = got.filter { $0 >= first - 64 && $0 <= last } }
        advance(); start()
    }
    private func advance() { while got.contains(front) { front += 1 } }
    private func start() {
        var due = asked.count + max(0, last - next + 1)
        while working < lanes, due > working { working += 1; due -= 1; work.async { [self] in run() } }
    }

    private func run() {
        let room = UnsafeMutableRawPointer.allocate(byteCount: Self.piece, alignment: 16384)
        defer { room.deallocate() }
        while true {
            c.lock()
            var k: Int?
            while k == nil, !asked.isEmpty { let a = asked.removeFirst(); if !got.contains(a), !busy.contains(a) { k = a } }
            while k == nil, next <= last { if !got.contains(next), !busy.contains(next) { k = next }; next += 1 }
            guard let k, !resting else { working -= 1; c.unlock(); return }
            let r = k * Self.piece..<min(length, (k + 1) * Self.piece), here = have(r)
            busy.insert(k)
            c.unlock()
            let ok = here || read(r, room)
            c.lock()
            busy.remove(k)
            if ok { got.insert(k); advance() } else if !resting, k >= first, k <= last { asked.append(k) }      // the share is away: again in a moment
            var ring: (() -> Void)?
            if let b = bell, have(b.0) { ring = b.1; bell = nil }
            c.broadcast(); c.unlock()
            ring?()
            if !ok { usleep(500_000) }
        }
    }

    private func read(_ r: Range<Int>, _ room: UnsafeMutableRawPointer) -> Bool {
        var o = r.lowerBound
        while o < r.upperBound {
            let n = pread(fd, room, min(Self.piece, r.upperBound - o), off_t(o))
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return false }
            o += n
        }
        return true
    }

    /// Whether these bytes are here; if not they are read next, and `then` is called once they are (only the latest one asked for).
    func ready(_ r: Range<Int>, _ then: @escaping () -> Void) -> Bool {
        c.lock(); defer { c.unlock() }
        let r = inside(r)
        if have(r) { return true }
        guard !resting else { return false }
        ask(r); bell = (r, then); start()
        return false
    }

    /// Waits until they are; false when called off (`interrupt`, `rest`).
    func wait(_ r: Range<Int>) -> Bool {
        c.lock(); defer { c.unlock() }
        let r = inside(r), e = epoch
        while !have(r) {
            guard epoch == e, !resting else { return false }
            ask(r); start()
            c.wait()
        }
        return true
    }
    /// Whoever waits now gives up: a pause, a seek.
    func interrupt() { c.lock(); epoch &+= 1; c.broadcast(); c.unlock() }
    var calls: Int { c.lock(); defer { c.unlock() }; return epoch }
    /// The player is gone: nothing more is read ahead, nobody waits.
    func rest() { c.lock(); resting = true; epoch &+= 1; asked = []; got = []; last = -1; next = 0; bell = nil; c.broadcast(); c.unlock() }

    /// Read here and now, on the caller's own thread (never the main thread): false when the share doesn't give it.
    @discardableResult func load(_ r: Range<Int>) -> Bool {
        let r = inside(r)
        if isHere(r) { return true }
        let room = UnsafeMutableRawPointer.allocate(byteCount: Self.piece, alignment: 16384)
        defer { room.deallocate() }
        return listed(r) { read(r, room) }
    }

    /// Seconds of film here from the playing point on; the player has all it asked for, or this much.
    func stocked(_ seconds: Double) -> Bool {
        c.lock(); defer { c.unlock() }
        return front > last || Double((front - first) * Self.piece) >= seconds * perSecond
    }
    /// The player is short of data: reads that can wait should.
    var hungry: Bool { c.lock(); let on = !resting && perSecond > 0, now = (hurried || tableDue) && !resting; c.unlock(); return now || on && !stocked(5) }
    func hurry(_ on: Bool) { c.lock(); hurried = on; c.unlock() }
}

/// Big Matroska files play from the stretch of clusters around the playing point, found through the Cues (the
/// file's seek index), while the whole table is read in the background. Before, every block header was read
/// before the first picture: most of the file, seconds for a two-hour film and far longer for a 70 GB remux.
/// The stretch's tables share the timeline's zero (`origin`) and length (the Info duration) with the whole table,
/// and decode order is file order, so a frame is the same frame in every table: found again by its offset.
final class MKVLazy {
    /// A stretch's file and video index, and whether it reaches the file's start or its end.
    struct Stretch { let mkv: MKVFile; let index: MediaIndex; let atStart: Bool; let atEnd: Bool }
    let head: MKVFile
    let origin: Int64
    let duration: Double
    let first: Stretch
    /// Set when the player goes: stops a read in progress.
    let stop: Locked<Bool>

    /// Files smaller than this are read whole (fast enough, and the simpler path); FFWD_MKV_LAZY=1 / 0 forces it on / off.
    static var threshold: Int {
        switch ProcessInfo.processInfo.environment["FFWD_MKV_LAZY"] {
        case "1": return 0
        case "0": return .max
        default: return 256 << 20
        }
    }

    /// nil when the file can't be read this way (small, no Cues, no stated duration, a timestamp unit MediaIndex can't
    /// take, or a first stretch that doesn't make a table): the caller reads it whole.
    init?(header h: MKVFile) {
        guard h.length >= (h.map.network && Self.threshold == 256 << 20 ? 0 : Self.threshold), let v = h.video, h.firstCluster >= 0, 1_000_000_000 % h.timecodeScale == 0,
              h.statedDuration > 0, h.statedDuration < 1e7, h.loadCues(), let last = h.cues.last,
              h.seconds(last.time) <= h.statedDuration + 60 else { return nil }
        head = h
        duration = h.statedDuration
        let st = Locked(false)
        stop = st
        // the first 40 s; its earliest picture is the timeline's zero, in every table after it too. From a share 12 s: each header is a
        // round trip, and the next stretches are read while it plays (less would measure the frame rate too coarsely, issue 10)
        let to = Self.end(h, after: h.firstCluster, at: Self.units(h, h.map.network ? 12 : 40))
        h.map.ahead?.aim(at: h.firstCluster, bytes: min((to - h.firstCluster) / 6, 16 << 20))   // the first pictures; more would hold up the headers
        let w = MKVFile(stretch: h, from: h.firstCluster, to: to, stopped: { st.value })
        guard let pk = w.packets[v.number], !pk.isEmpty else { return nil }
        let o = pk.reduce(Int64.max) { min($0, $1.pts) }
        origin = o
        guard let i = MediaIndex(mkv: w, origin: o, duration: h.statedDuration) else { return nil }
        first = Stretch(mkv: w, index: i, atStart: true, atEnd: to >= h.segEnd)
    }

    private static func units(_ h: MKVFile, _ seconds: Double) -> Int64 {
        Int64(min(9e15, max(0, seconds) * 1e9 / Double(h.timecodeScale)))
    }

    /// The first cue cluster after `from` whose time is `t` or later (the segment's end if none).
    private static func end(_ h: MKVFile, after from: Int, at t: Int64) -> Int {
        var lo = 0, hi = h.cues.count
        while lo < hi { let m = (lo + hi) / 2; if h.cues[m].time < t { lo = m + 1 } else { hi = m } }
        while lo < h.cues.count, h.cues[lo].cluster <= from { lo += 1 }
        return lo < h.cues.count ? h.cues[lo].cluster : h.segEnd
    }

    // Every stretch read is told to whoever wants its subtitles: they show at once, not when the whole file has been read.
    private let watching = NSLock()
    private var unheard: [MKVFile] = [], listener: ((MKVFile) -> Void)?, over = false
    /// `heard` gets each stretch's file (not the first's), those read before this call too.
    func watch(_ heard: @escaping (MKVFile) -> Void) {
        watching.lock(); defer { watching.unlock() }
        listener = heard; unheard.forEach(heard); unheard = []
    }
    /// The whole table is here: stretches no longer matter.
    func unwatch() { watching.lock(); over = true; listener = nil; unheard = []; watching.unlock() }
    private func tell(_ w: MKVFile) {
        watching.lock(); defer { watching.unlock() }
        if over { return }
        if let listener { listener(w) } else { unheard.append(w) }
    }

    /// The clusters from the keyframe before the one at or before `seconds` (an open picture group's leading
    /// pictures need the one before) to `span` seconds on. nil if the index points somewhere that isn't a cluster.
    /// `now`: the player is waiting for it: on a share its data is read at once too, beside the headers. `cancelled`: nobody wants it any more.
    func stretch(at seconds: Double, span: Double = 60, now: Bool = false, cancelled: (() -> Bool)? = nil) -> Stretch? {
        let h = head, stop = stop
        let stopped = { stop.value || cancelled?() == true }
        let s = seconds.isFinite ? min(max(0, seconds), duration) : 0
        let t = origin &+ Self.units(h, s)
        var lo = 0, hi = h.cues.count
        while lo < hi { let m = (lo + hi) / 2; if h.cues[m].time <= t { lo = m + 1 } else { hi = m } }
        var k = lo - 1                                       // last cue at or before t (-1: none)
        while true {
            let from = k >= 1 ? h.cues[k - 1].cluster : h.firstCluster
            let to = Self.end(h, after: from, at: t &+ Self.units(h, span))
            guard from >= h.firstCluster, from < to, !stopped() else { return nil }
            if now, let ahead = h.map.ahead {
                // what the first picture needs, and a second more: from its own cue on. More would hold up the headers behind it.
                let own = k >= 0 ? h.cues[k] : MKVFile.CuePoint(time: origin, cluster: h.firstCluster), one = Double(Self.units(h, 1))
                let all = Double(t &- (k >= 1 ? h.cues[k - 1].time : origin)) + one * span, part = Double(t &- own.time) + one
                ahead.aim(at: own.cluster, bytes: Int(min(16e6, max(1e6, Double(to - from) * min(1, max(0, part / max(one, all)))))))
            }
            guard h.isCluster(from) else { return nil }
            let w = MKVFile(stretch: h, from: from, to: to, stopped: stopped)
            guard !stopped() else { return nil }             // cut short: not the table it says it is
            let atStart = from == h.firstCluster
            if !atStart { w.dropVideoBeforeKeyframe() }
            guard let i = MediaIndex(mkv: w, origin: origin, duration: duration) else { return nil }
            // the seek index can point at pictures no decoder can start from (issue 21): begin earlier, up to `reach` before
            if !atStart, !i.startsClean(for: i.frame(at: s)), h.cues[k - 1].time > t &- Self.units(h, MediaIndex.reach) {
                let far = t &- Self.units(h, h.cues[k - 1].time > t &- Self.units(h, 4) ? 6 : MediaIndex.reach + 1)
                while k > 0, h.cues[k - 1].time > far { k -= 1; if k == 0 { break } }
                continue
            }
            tell(w)
            return Stretch(mkv: w, index: i, atStart: atStart, atEnd: to >= h.segEnd)
        }
    }

    /// The whole table, read in the background (utility priority, so playing reads go first); nil once stopped.
    /// FFWD_MKV_HOLD=seconds holds it back (tests of the stretch-only state).
    func full() async -> (MKVFile, MediaIndex)? {
        let h = head, stop = stop, origin = origin, duration = duration
        return await Task.detached(priority: .utility) { () -> (MKVFile, MediaIndex)? in
            if let hold = ProcessInfo.processInfo.environment["FFWD_MKV_HOLD"].flatMap(Double.init), hold > 0 {
                let until = Date().addingTimeInterval(min(hold, 3600))
                while Date() < until, !stop.value { usleep(50_000) }
            }
            guard !stop.value else { return nil }
            let m = MKVFile(stretch: h, from: h.firstCluster, to: h.segEnd, polite: true, stopped: { stop.value })
            guard !stop.value, let i = MediaIndex(mkv: m, origin: origin, duration: duration) else { return nil }
            m.loadText { stop.value }
            if stop.value { return nil }
            h.map.walked()
            return (m, i)
        }.value
    }
}

/// A table of plain values in memory mapped straight from the system rather than the allocator. Growing
/// copies it to a fresh mapping and unmaps the old one, so the pages go back to macOS at once (freed Swift
/// arrays this size stay cached by the allocator, still counted against the app: ~100 MB after indexing
/// a two-hour film). Pages past the end are never touched and cost nothing. Filled once, then read-only.
final class MappedTable<Element: BitwiseCopyable>: RandomAccessCollection {
    private var base: UnsafeMutablePointer<Element>?
    private var capacity = 0
    private(set) var count = 0

    init() {}
    deinit { if let base { munmap(base, capacity * MemoryLayout<Element>.stride) } }

    var startIndex: Int { 0 }
    var endIndex: Int { count }
    subscript(i: Int) -> Element { precondition(i >= 0 && i < count); return base![i] }

    func append(_ e: Element) {
        if count == capacity { grow(count + 1) }
        base![count] = e
        count += 1
    }

    func append(contentsOf t: MappedTable<Element>) {
        guard t.count > 0, let src = t.base else { return }
        if count + t.count > capacity { grow(count + t.count) }
        (base! + count).update(from: src, count: t.count)
        count += t.count
    }

    func removeAll() {
        if let base { munmap(base, capacity * MemoryLayout<Element>.stride) }
        base = nil; capacity = 0; count = 0
    }

    /// Room for `n` in all, made once (joining parts would otherwise double it on the way).
    func reserve(_ n: Int) { if n > capacity { grow(n) } }

    /// Bytes this table holds in memory (its whole mapping).
    var bytes: Int { capacity * MemoryLayout<Element>.stride }

    private func grow(_ need: Int) {
        let stride = MemoryLayout<Element>.stride
        let n = Swift.max(16384 / stride, need > capacity + 1 ? need : capacity * 2)          // whole pages
        let len = (n * stride + 16383) & ~16383
        guard let p = mmap(nil, len, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0), p != MAP_FAILED
        else { fatalError("out of memory") }
        let fresh = p.bindMemory(to: Element.self, capacity: len / stride)
        if let base { fresh.update(from: base, count: count); munmap(base, capacity * stride) }
        base = fresh
        capacity = len / stride
    }
}

/// A track's packets, in file order, at about 8.6 bytes each instead of 32. A TrueHD track has 1,200 packets a second: 7.7 million
/// in a two-hour film, 240 MB as plain values (a user's report, 2026-12-22: "2-3x more memory than Movist Pro"). Packets are kept
/// 64 to a group: the group holds the first one's time and offset, the others only their distance from it. A group whose packets
/// don't fit that (large video frames, times far apart, uneven durations) is kept whole in `wide`. Filled once, then read-only.
final class PacketTable: RandomAccessCollection {
    private struct Group {
        var pts: Int64, offset: Int64
        var keys: UInt64, discards: UInt64          // one bit a packet
        var duration: Int32
        var at: Int32                               // its place, in groups, in `small` (or in `wide`: -1 - place)
    }
    private struct Small { var offset: UInt32; var pts: Int16; var size: UInt16 }
    private static let n = 64
    private let groups = MappedTable<Group>()
    private let small = MappedTable<Small>()
    private let wide = MappedTable<MKVFile.Packet>()
    private var tail: [MKVFile.Packet] = []         // the last, unfinished group
    var count: Int { groups.count * Self.n + tail.count }
    var startIndex: Int { 0 }
    var endIndex: Int { count }

    init() {}

    subscript(i: Int) -> MKVFile.Packet {
        precondition(i >= 0 && i < count)
        let k = i / Self.n, r = i % Self.n
        guard k < groups.count else { return tail[r] }
        let g = groups[k]
        guard g.at >= 0 else { return wide[Int(-1 - g.at) * Self.n + r] }
        let e = small[Int(g.at) * Self.n + r]
        return MKVFile.Packet(pts: g.pts + Int64(e.pts), offset: g.offset + Int64(e.offset), size: Int32(e.size),
                              keyframe: g.keys >> UInt64(r) & 1 == 1, discardable: g.discards >> UInt64(r) & 1 == 1, duration: g.duration)
    }

    func append(_ p: MKVFile.Packet) {
        if tail.isEmpty { tail.reserveCapacity(Self.n) }
        tail.append(p)
        if tail.count == Self.n { close() }
    }

    func append(contentsOf t: PacketTable) { for p in t { append(p) } }

    /// Bytes this table holds in memory.
    var bytes: Int { groups.bytes + small.bytes + wide.bytes + tail.capacity * MemoryLayout<MKVFile.Packet>.stride }

    func sortByOffset() {
        var last = Int64.min, sorted = true
        for p in self { if p.offset < last { sorted = false; break }; last = p.offset }
        guard !sorted else { return }
        let all = Array(self).sorted { $0.offset < $1.offset }
        groups.removeAll(); small.removeAll(); wide.removeAll(); tail = []
        for p in all { append(p) }
    }

    private func close() {
        let f = tail[0]
        var g = Group(pts: f.pts, offset: f.offset, keys: 0, discards: 0, duration: f.duration, at: 0)
        // the numbers come from the file: a damaged one may hold any time, so the subtractions wrap or report overflow
        let fits = tail.allSatisfy { p in
            let d = p.pts.subtractingReportingOverflow(f.pts), o = p.offset - f.offset
            return !d.overflow && Int16(exactly: d.partialValue) != nil && UInt32(exactly: o) != nil && UInt16(exactly: p.size) != nil && p.duration == f.duration
        }
        if fits {
            g.at = Int32(small.count / Self.n)
            for (r, p) in tail.enumerated() {
                small.append(Small(offset: UInt32(p.offset - f.offset), pts: Int16(p.pts - f.pts), size: UInt16(p.size)))
                if p.keyframe { g.keys |= 1 << UInt64(r) }
                if p.discardable { g.discards |= 1 << UInt64(r) }
            }
        } else {
            g.at = Int32(-1 - wide.count / Self.n)
            for p in tail { wide.append(p) }
        }
        groups.append(g)
        tail.removeAll(keepingCapacity: true)
    }
}

extension PacketTable {
    /// The first packet whose time is after `pts` (an audio track's packets are in time order): a binary search, where a
    /// scan from the start took 341 ms to seek near the end of a 1 h 48 min TrueHD track, 7.7 million packets (2026-12-21).
    func first(ptsAbove pts: Int64) -> Int {
        var lo = 0, hi = count
        while lo < hi { let m = (lo + hi) / 2; if self[m].pts <= pts { lo = m + 1 } else { hi = m } }
        return lo
    }

    /// The first packet stored at `offset` or after it (tables are in file order).
    func first(atOrAfter offset: Int64) -> Int {
        var lo = 0, hi = count
        while lo < hi { let m = (lo + hi) / 2; if self[m].offset < offset { lo = m + 1 } else { hi = m } }
        return lo
    }
}

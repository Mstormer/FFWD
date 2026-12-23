import CoreMedia
import Foundation

// H.264 and HEVC as they lie in transport streams, AVI and Matroska, read for AirPlay's copy: where a decoder can start, parameter sets,
// decode times, and cutting a transport stream by a few reads. Pure code over untrusted bytes: every length is checked before it is used.

enum AirNAL {
    /// The NAL units in `b`: after start codes (`lengthSize` 0, Annex B), or after big-endian lengths. Stops at the first impossible one.
    static func units(_ b: UnsafeRawBufferPointer, lengthSize: Int) -> [Range<Int>] {
        var out: [Range<Int>] = []
        let n = b.count
        if lengthSize > 0 {
            guard lengthSize <= 4 else { return [] }
            var i = 0
            while n - i > lengthSize {
                var l = 0
                for k in 0..<lengthSize { l = l << 8 | Int(b[i + k]) }
                i += lengthSize
                guard l <= n - i else { break }
                if l > 0 { out.append(i..<i + l) }
                i += l
            }
            return out
        }
        guard let base = b.baseAddress else { return [] }
        var i = 0, start = -1
        func close(_ end: Int) {
            guard start >= 0 else { return }
            var e = end
            while e > start, b[e - 1] == 0 { e -= 1 }              // zeros before a start code belong to it, not to the unit
            if e > start { out.append(start..<e) }
        }
        while i + 2 < n, let q = memchr(base + i + 2, 1, n - i - 2) {
            let j = base.distance(to: UnsafeRawPointer(q))
            if b[j - 1] == 0, b[j - 2] == 0 { close(j - 2); start = j + 1; i = j + 1 } else { i = j - 1 }
        }
        if start >= 0, start < n { close(n) }
        return out
    }

    static func type(_ first: UInt8, hevc: Bool) -> Int { hevc ? Int(first >> 1) & 63 : Int(first) & 31 }
    /// VPS, SPS or PPS.
    static func isSet(_ type: Int, hevc: Bool) -> Bool { hevc ? (32...34).contains(type) : type == 7 || type == 8 }
    static func isPPS(_ type: Int, hevc: Bool) -> Bool { type == (hevc ? 34 : 8) }
    /// Part of a picture (an H.264 slice or its first partition).
    static func isSlice(_ type: Int, hevc: Bool) -> Bool { hevc ? type < 32 : (1...5).contains(type) }

    /// Whether decoding can start at this picture and every one shown after it come out right: HEVC's random access pictures, H.264's IDR,
    /// or a recovery point that needs no other pictures first (an intra refresh states how many, and is no place to start).
    static func isClean(_ b: UnsafeRawBufferPointer, lengthSize: Int, hevc: Bool) -> Bool { verdict(b, lengthSize: lengthSize, hevc: hevc) ?? false }

    /// `isClean` of a picture's first bytes; nil: its first slice hasn't come yet. (The last unit may be cut short, and only its type counts.)
    static func verdict(_ b: UnsafeRawBufferPointer, lengthSize: Int, hevc: Bool) -> Bool? {
        var recovers = false
        for u in units(b, lengthSize: lengthSize) {
            let t = type(b[u.lowerBound], hevc: hevc)
            if isSlice(t, hevc: hevc) { return hevc ? (16...23).contains(t) : t == 5 || recovers }
            if !hevc, t == 6, recovery(UnsafeRawBufferPointer(rebasing: b[u])) == 0 { recovers = true }
        }
        return nil
    }

    /// The kind of the first slice's unit, nil without one.
    static func picture(_ b: UnsafeRawBufferPointer, lengthSize: Int, hevc: Bool) -> Int? {
        for u in units(b, lengthSize: lengthSize) { let t = type(b[u.lowerBound], hevc: hevc); if isSlice(t, hevc: hevc) { return t } }
        return nil
    }

    /// recovery_frame_cnt of an H.264 SEI unit, looked for in every message it holds; nil: no recovery point.
    private static func recovery(_ u: UnsafeRawBufferPointer) -> Int? {
        let d = plain(u.dropFirst(), most: 1 << 16)
        var p = 0
        func number() -> Int? {
            var v = 0
            while p < d.count, d[p] == 0xFF { v += 255; p += 1 }
            guard p < d.count else { return nil }
            v += Int(d[p]); p += 1
            return v
        }
        while p < d.count, !(d[p] == 0x80 && p == d.count - 1) {
            guard let kind = number(), let size = number(), size <= d.count - p else { return nil }
            if kind == 6 { var bits = Bits(d[p..<p + size]); return bits.golomb() }
            p += size
        }
        return nil
    }

    /// Bytes with the 00 00 03 escapes taken out, `most` at most.
    private static func plain(_ s: Slice<UnsafeRawBufferPointer>, most: Int) -> [UInt8] {
        var out: [UInt8] = [], zeros = 0
        out.reserveCapacity(min(s.count, most))
        for b in s.prefix(most) {
            if zeros >= 2, b == 3 { zeros = 0; continue }
            zeros = b == 0 ? zeros + 1 : 0
            out.append(b)
        }
        return out
    }

    private struct Bits {
        private let d: ArraySlice<UInt8>
        private var at = 0
        init(_ d: ArraySlice<UInt8>) { self.d = d }
        mutating func bit() -> Int? {
            guard at < d.count * 8 else { return nil }
            defer { at += 1 }
            return Int(d[d.startIndex + at / 8] >> (7 - at % 8) & 1)
        }
        /// An unsigned Exp-Golomb number.
        mutating func golomb() -> Int? {
            var zeros = 0
            while true { guard let b = bit() else { return nil }; if b == 1 { break }; zeros += 1; if zeros > 31 { return nil } }
            var v = 1
            for _ in 0..<zeros { guard let b = bit() else { return nil }; v = v << 1 | b }
            return v - 1
        }
    }

    /// Which PPS a unit is: a later one with the same number replaces it.
    static func ppsNumber(_ u: UnsafeRawBufferPointer, hevc: Bool) -> Int? {
        var bits = Bits(ArraySlice(plain(u.dropFirst(hevc ? 2 : 1), most: 16)))
        return bits.golomb()
    }

    /// The parameter sets a picture brings along, each once.
    static func parameterSets(_ b: UnsafeRawBufferPointer, lengthSize: Int, hevc: Bool) -> [Data] {
        var out: [Data] = []
        for u in units(b, lengthSize: lengthSize) where isSet(type(b[u.lowerBound], hevc: hevc), hevc: hevc) && u.count <= 0xFFFF && out.count < 64 {
            let d = Data(b[u])
            if !out.contains(d) { out.append(d) }
        }
        return out
    }

    /// The sets of a container's own record: avcC, hvcC, or the bare units with start codes. `lengthSize`: how the pictures are written (0: start codes).
    static func record(_ d: Data, hevc: Bool) -> (sets: [Data], lengthSize: Int)? {
        let c = [UInt8](d)
        guard c.count > (hevc ? 22 : 6) else { return nil }
        if c[0] == 0, c[1] == 0, c[2] <= 1 { return c.withUnsafeBytes { (parameterSets($0, lengthSize: 0, hevc: hevc), 0) } }
        guard c[0] <= 1 else { return nil }
        var o = hevc ? 23 : 6, sets: [Data] = []
        func take(_ n: Int) -> Bool {
            for _ in 0..<n {
                guard o + 2 <= c.count, sets.count < 64 else { return false }
                let l = Int(c[o]) << 8 | Int(c[o + 1]); o += 2
                guard l <= c.count - o else { return false }
                if l > 0 { sets.append(Data(c[o..<o + l])) }
                o += l
            }
            return true
        }
        if hevc {
            for _ in 0..<Int(c[22]) {
                guard o + 3 <= c.count else { break }
                let n = Int(c[o + 1]) << 8 | Int(c[o + 2]); o += 3
                guard take(n) else { break }
            }
            sets.removeAll { !isSet(type($0[$0.startIndex], hevc: true), hevc: true) }
        } else if take(Int(c[5] & 31)), o < c.count { let n = Int(c[o]); o += 1; _ = take(n) }
        return (sets, Int(c[hevc ? 21 : 4] & 3) + 1)
    }

    /// The picture as MP4 has it, a 4-byte length before each unit; delimiters and filler left out, parameter sets where `keep` says so.
    static func lengthPrefixed(_ b: UnsafeRawBufferPointer, lengthSize: Int, hevc: Bool, keep: (_ type: Int, _ unit: UnsafeRawBufferPointer) -> Bool) -> Data {
        var out = Data(capacity: b.count + 64)
        for u in units(b, lengthSize: lengthSize) {
            let t = type(b[u.lowerBound], hevc: hevc), unit = UnsafeRawBufferPointer(rebasing: b[u])
            if hevc ? t == 35 || t == 38 : t == 9 || t == 12 { continue }
            if isSet(t, hevc: hevc), !keep(t, unit) { continue }
            withUnsafeBytes(of: UInt32(truncatingIfNeeded: u.count).bigEndian) { out.append(contentsOf: $0) }
            out.append(contentsOf: unit)
        }
        return out
    }

    /// A format from the sets, with `extensions` over what CoreMedia reads in them (their size, shape and colours).
    static func format(_ sets: [Data], hevc: Bool, extensions: [CFString: Any]) -> CMVideoFormatDescription? {
        // in the order the records have them; a decoder takes one VPS or SPS after the other, so none may be missing
        let kinds = hevc ? [32, 33, 34] : [7, 8]
        let list = kinds.flatMap { k in sets.filter { $0.count > 2 && type($0[$0.startIndex], hevc: hevc) == k } }.map { $0 as NSData }
        guard list.count <= 64, kinds.allSatisfy({ k in list.contains { type($0[0], hevc: hevc) == k } }) else { return nil }
        let at = list.map { $0.bytes.assumingMemoryBound(to: UInt8.self) }, sizes = list.map(\.length)
        var f: CMVideoFormatDescription?
        let r = withExtendedLifetime(list) {
            hevc ? CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: at.count, parameterSetPointers: at, parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &f)
                : CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: at.count, parameterSetPointers: at, parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &f)
        }
        guard r == noErr, let f else { return nil }
        let d = CMVideoFormatDescriptionGetDimensions(f)
        guard d.width > 0, d.height > 0 else { return nil }
        if extensions.isEmpty { return f }
        let all = ((CMFormatDescriptionGetExtensions(f) as? [CFString: Any]) ?? [:]).merging(extensions) { $1 }
        var g: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreate(allocator: nil, codecType: CMFormatDescriptionGetMediaSubType(f), width: d.width, height: d.height,
                                             extensions: all as CFDictionary, formatDescriptionOut: &g) == noErr else { return nil }
        return g
    }
}

extension NSData { fileprivate subscript(_ i: Int) -> UInt8 { bytes.load(fromByteOffset: i, as: UInt8.self) } }

enum AirTiming {
    /// Decode times for pictures in decode order: their show times in rising order, `delay` earlier, each later than the one before.
    static func decodeTimes(pts: [Int64], delay: Int64) -> [Int64] {
        var last = Int64.min
        return pts.sorted().map { t in last = max(t - delay, last == .min ? .min : last + 1); return last }
    }

    /// Show times where the container has decode times only (AVI): the pictures take each other's by the stream's own order numbers, which
    /// start again at an IDR. nil: a number repeats, so the order isn't known.
    static func presentation(dts: [Int64], order: [Int], idr: [Bool]) -> [Int64]? {
        guard dts.count == order.count, dts.count == idr.count else { return nil }
        var period = 0
        let keys = order.indices.map { i -> (Int, Int, Int) in if idr[i], i > 0 { period += 1 }; return (period, order[i], i) }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }
        guard !zip(keys, keys.dropFirst()).contains(where: { $0.0 == $1.0 && $0.1 == $1.1 }) else { return nil }
        let slots = dts.sorted()
        var out = dts
        for (rank, k) in keys.enumerated() { out[k.2] = slots[rank] }
        return out
    }

    /// The first show time of a piece whose pictures are given in decode order: those shown before its key picture directly follow it, so
    /// the first one shown after it ends the search. The piece before ends here.
    static func begin(_ pts: [Int64]) -> Int64? {
        guard let key = pts.first else { return nil }
        var least = key
        for t in pts.dropFirst() { if t > key { break }; least = min(least, t) }
        return least
    }

    /// A 33-bit time (MPEG, 90 kHz: it starts over every 26.5 hours) or one FFmpeg has unwrapped in its own way, as a count from `start` on;
    /// up to a minute before it still counts as before.
    static func unwrap(_ t: Int64, start: Int64) -> Int64 {
        let turn = Int64(1) << 33, early = Int64(60 * 90000)
        let d = (t &- start &+ early) % turn
        return start &+ (d < 0 ? d + turn : d) &- early
    }
}

/// Where a transport stream can be cut, found by reading a little at evenly spaced places: there is no table in the file, and reading a
/// long recording whole takes minutes. 188-byte packets, or longer ones around them (192 on Blu-ray and from camcorders, 204).
struct TSCuts {
    struct Hit { var pos: Int64; var pts: Int64; var sets: [Data] }            // the picture's first packet (its sync byte); pts: unwrapped
    enum Trouble: Error {
        case sparse                                                            // 20 s or more without a place to start
        case jumps                                                             // times that go back, or on by over 10 s, between neighbours
        case cancelled
    }
    let size: Int64, packet: Int
    private let file: File, pid: Int, hevc: Bool, start: Int64
    private static let second: Int64 = 90000

    private final class File {
        let fd: Int32
        init(_ fd: Int32) { self.fd = fd }
        deinit { close(fd) }
    }

    /// `start`: the stream's first time, which the others are counted from.
    init?(url: URL, pid: Int, hevc: Bool, start: Int64) {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        file = File(fd)
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_size > 188 * 5, abs(start) < 1 << 40 else { return nil }
        size = Int64(s.st_size); self.pid = pid; self.hevc = hevc; self.start = start
        var head = [UInt8](repeating: 0, count: 1 << 16)
        let n = pread(fd, &head, head.count, 0)
        guard let p = [188, 192, 204].first(where: { p in
            let run = min(20, (n - 1) / p - 1)
            return run >= 4 && (0..<min(p * 8, n - run * p)).contains { o in (0..<run).allSatisfy { head[o + $0 * p] == 0x47 } }
        }) else { return nil }
        packet = p
    }

    /// What was met reading on from `from`: the first show time, the first place to start.
    private struct Look { var pos: Int64 = -1, pts: Int64 = 0; var hit: Hit?; var trouble: Trouble? }

    /// Reads on from byte `from` (anywhere) to the first picture a decoder can start at; `times`: only to the first picture with a time.
    private func look(_ from: Int64, times: Bool = false, stop: () -> Bool) -> Look {
        var out = Look(), at = from, pictures = 0, last: Int64?, odd: Int64?
        let block = packet * (times ? 512 : 2048)
        var buf = [UInt8](repeating: 0, count: block)
        var unit: [UInt8] = [], open: (pos: Int64, pts: Int64)?                // the picture being put together, till its first slice
        while at < size {
            if stop() { out.trouble = .cancelled; return out }
            let n = pread(file.fd, &buf, block, off_t(at))
            guard n >= 188 else { break }
            var o = 0
            while o + 188 <= n {
                guard buf[o] == 0x47, o + packet >= n || buf[o + packet] == 0x47 else { o += 1; continue }      // in step, or looking for the step
                let t = o
                o += packet
                guard Int(buf[t + 1] & 31) << 8 | Int(buf[t + 2]) == pid, buf[t + 1] & 0x80 == 0, buf[t + 3] & 0xC0 == 0 else { continue }      // (neither damaged nor scrambled)
                let starts = buf[t + 1] & 0x40 != 0
                guard starts || open != nil, buf[t + 3] & 0x10 != 0 else { continue }
                var i = t + 4
                if buf[t + 3] & 0x20 != 0 { i += 1 + Int(buf[t + 4]) }
                let end = t + 188
                if starts {
                    open = nil; unit.removeAll(keepingCapacity: true)
                    guard i + 14 <= end, buf[i] == 0, buf[i + 1] == 0, buf[i + 2] == 1, buf[i + 7] & 0x80 != 0 else { continue }
                    let h = i + 9
                    let raw = Int64(buf[h] >> 1 & 7) << 30 | Int64(buf[h + 1]) << 22 | Int64(buf[h + 2] >> 1) << 15 | Int64(buf[h + 3]) << 7 | Int64(buf[h + 4] >> 1)
                    let pts = AirTiming.unwrap(raw, start: start)
                    if out.pos < 0 { out.pos = at + Int64(t); out.pts = pts; if times { return out } }
                    if let l = last, abs(pts - l) > 10 * Self.second {
                        // one wrong time is damage; two that agree are a jump
                        if let o = odd, abs(pts - o) < 10 * Self.second { out.trouble = .jumps; return out }
                        odd = pts; open = nil
                        continue
                    }
                    last = pts; odd = nil; pictures += 1
                    if pts - out.pts > 20 * Self.second || pictures > 3000 { out.trouble = .sparse; return out }
                    open = (at + Int64(t), pts)
                    i = h + Int(buf[i + 8])
                }
                guard i < end, let p = open else { continue }
                unit.append(contentsOf: buf[i..<end])
                switch unit.withUnsafeBytes({ AirNAL.verdict($0, lengthSize: 0, hevc: hevc) }) {
                case true?:
                    out.hit = Hit(pos: p.pos, pts: p.pts, sets: unit.withUnsafeBytes { AirNAL.parameterSets($0, lengthSize: 0, hevc: hevc) })
                    return out
                case false?: open = nil
                case nil: if unit.count > 1 << 18 { open = nil }
                }
            }
            guard o > 0 else { break }
            at += Int64(o)
        }
        return out
    }

    /// Several reads at once; a disk far away is asked while it answers.
    private func each(_ at: [Int64], times: Bool = false, stop: () -> Bool) -> [Look] {
        var out = [Look](repeating: Look(), count: at.count)
        let gate = NSLock()
        var next = 0, over = false
        DispatchQueue.concurrentPerform(iterations: min(4, at.count)) { _ in
            while true {
                let k = gate.withLock { () -> Int in defer { next += 1 }; return over ? .max : next }
                guard k < at.count else { return }
                let r = look(at[k], times: times, stop: stop)
                gate.withLock { out[k] = r; if r.trouble != nil { over = true } }
            }
        }
        return out
    }

    /// About one cut every `every` seconds, none farther apart than 20 s, stretches over `longest` looked at again. On a slow disk they are
    /// 10 s apart. The first is the file's first place to start.
    func cuts(duration: Double, every: Double, longest: Double, stop: () -> Bool) -> Result<[Hit], Trouble> {
        var every = max(3, every), longest = longest, seen: [Look] = []
        // the file's start on its own: a stream with nowhere to start (intra refresh) is known here, not after reading all of it
        let t0 = DispatchTime.now().uptimeNanoseconds
        let head = look(0, stop: stop)
        if let t = head.trouble { return .failure(t) }
        guard head.hit != nil else { return .failure(.sparse) }
        seen.append(head)
        let length = duration.isFinite ? min(max(duration, 1), AirLimit.film) : 1
        func places(_ e: Double) -> [Int64] {
            let n = Int64(max(1, min(length / e, Double(size / 4096 + 1))))
            return n < 2 ? [] : (1..<n).map { size / n * $0 }
        }
        var at = places(every)
        let trial = Array(at.enumerated().filter { $0.offset % max(1, at.count / 20) == 0 }.map(\.element).prefix(20))
        let first = each(trial, stop: stop); seen += first
        if let t = first.lazy.compactMap(\.trouble).first { return .failure(t) }
        if Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9 / Double(trial.count + 1) > 0.015, trial.count > 4 { every = max(every, 10); longest = max(longest, 15); at = places(every) }
        let done = Set(trial), rest = each(at.filter { !done.contains($0) }, stop: stop)
        seen += rest
        if let t = rest.lazy.compactMap(\.trouble).first { return .failure(t) }
        /// In file order, each place once.
        func hits() -> [Hit] {
            var out: [Hit] = []
            for h in seen.compactMap(\.hit).sorted(by: { $0.pos < $1.pos }) where h.pos != out.last?.pos { out.append(h) }
            return out
        }
        // the file's very last time, for the jump that may lie behind the last cut
        for back in [Int64(1) << 20, 8 << 20] {
            let r = look(max(0, size - back), times: true, stop: stop)
            if r.pos >= 0 { seen.append(Look(pos: r.pos, pts: r.pts)); break }
        }
        if let t = steady(seen, stop: stop) { return .failure(t) }
        var list = hits()
        for _ in 0..<6 {
            let long = list.indices.dropLast().filter { Double(list[$0 + 1].pts - list[$0].pts) > longest * 90000 }.map { (list[$0].pos + list[$0 + 1].pos) / 2 }
            if long.isEmpty { break }
            let more = each(long, stop: stop)
            if let t = more.lazy.compactMap(\.trouble).first { return .failure(t) }
            seen += more
            let now = hits()
            if now.count == list.count { break }
            list = now
        }
        var out: [Hit] = []
        for h in list {
            if let l = out.last, h.pts - l.pts < 3 * Self.second { if h.pts <= l.pts { return .failure(.jumps) }; continue }
            if let l = out.last, h.pts - l.pts > 20 * Self.second { return .failure(.sparse) }
            out.append(h)
        }
        if let t = seen.map(\.pts).max(), let l = out.last, t - l.pts > 20 * Self.second { return .failure(.sparse) }
        return .success(out)
    }

    /// Whether the times start over somewhere: a converter leaves out every picture from there on. On by a while is only a hole. A look at
    /// times here and there, also in a file whose length is only its last part's.
    func startsOver(duration: Double, stop: () -> Bool) -> Bool {
        let n = Int64(max(2, min(max(40, min(duration.isFinite ? duration : 0, AirLimit.film) / 30), Double(size) / 65536)))
        let seen = each((0..<n).map { size / n * $0 } + [max(0, size - 1 << 20)], times: true, stop: stop).filter { $0.pos >= 0 }.sorted { $0.pos < $1.pos }
        // (a time far enough back counts as one after the clock's turn, a day later)
        return zip(seen, seen.dropFirst()).contains { $1.pts < $0.pts - Self.second || $1.pts - $0.pts > 12 * 3600 * Self.second }
    }

    /// Whether times rise with the bytes. Two places over 10 s apart are looked between until they are neighbours: a jump, or only a quiet stretch.
    private func steady(_ seen: [Look], stop: () -> Bool) -> Trouble? {
        let list = seen.filter { $0.pos >= 0 }.sorted { $0.pos < $1.pos }
        for (a, b) in zip(list, list.dropFirst()) {
            var (a, b) = (a, b), low = a.pos + 1, high = b.pos                 // where the pictures between them can begin
            if b.pts < a.pts - Self.second { return .jumps }                    // (a second: pictures are stored out of order)
            while b.pts - a.pts > 10 * Self.second {
                if stop() { return .cancelled }
                guard low < high else { return .jumps }                         // nothing in between
                let middle = low + (high - low) / 2, m = look(middle, times: true, stop: stop)
                if m.trouble != nil { return .cancelled }
                guard m.pos >= 0, m.pos < b.pos else { high = middle; continue }
                if m.pts < a.pts - Self.second || m.pts > b.pts + Self.second { return .jumps }
                // on in the half that holds more of the time
                if m.pts - a.pts > b.pts - m.pts { b = m; high = middle } else { a = m; low = m.pos + 1 }
            }
        }
        return nil
    }
}

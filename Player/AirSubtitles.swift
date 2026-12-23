import Foundation
import QuartzCore

// Text subtitles for a TV, as WebVTT beside the picture: one rendition per text track in the master, cut into 60 s windows that are written
// when they are asked for. AVPlayer is only told which one is on (`AVPlayerPlayback.showStreamText`); delay and the second track change
// the text itself, so a reselect fetches it again. With no texts the playlists stay as they are without this file.

struct AirText { let title: String; let language: String?; let cues: [Cue] }   // FFWD film time, in order, no picture cues

struct AirLook: Equatable {
    enum Second: Equatable { case above(Int), below(Int), top(Int) }       // a slot of `AirSubtitles`
    var delay = 0.0; var second: Second?
    var height: Double?; var width: Double?                                // percent; nil: the TV's own
}

/// Thread-safe: the server's queues ask while the app changes the look. A text keeps its place (its slot) for as long as the stream lives,
/// so an address a player already has never means another track.
final class AirSubtitles {
    private struct Track {
        let name: String, language: String
        let source: (title: String, count: Int, first: Double, last: Double, words: Int)      // what it was made from, to know it again
        let cues: [Cue], reach: [Double]                                                      // reach[i]: the latest end of cues[0...i]
    }
    private struct State { var tracks: [Track] = [], look = AirLook(), version = 0, fetched = -Double.infinity }
    private let state = Locked(State())
    private let duration: Double, offset: Double, lead: Int, windows: Int
    static let window = 60.0
    /// A subtitle file is anybody's: no more than this many tracks, cues, cues in a window, characters in one, lines up at once and bytes in an answer.
    enum Most { static let tracks = 100, cues = 200_000, inWindow = 4000, scalars = 1000, lines = 8, bytes = 2 << 20 }
    /// Harnesses have no TV: requests from this Mac count as one's.
    static var countHere = false

    init(_ texts: [AirText], duration: Double, offset: Double, lead: Int) {
        let d = duration.isFinite ? max(0, min(AirLimit.film, duration)) : 0
        self.duration = d; self.offset = offset.isFinite ? offset : 0; self.lead = max(0, min(3600, lead))
        windows = max(1, Int((d / Self.window - 1e-6).rounded(.up)))
        _ = update(texts)
    }

    // MARK: the master's words

    var masterLines: String {                                              // "" with no texts
        state.value.tracks.enumerated().map { i, t in
            // chosen by the user only: the TV's own language must not turn one on, or another one
            "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"subs\",NAME=\"\(t.name)\",LANGUAGE=\"\(t.language)\",DEFAULT=NO,AUTOSELECT=NO,FORCED=NO,URI=\"t\(i).m3u8\"\n"
        }.joined()
    }
    var variantAttribute: String { count == 0 ? "" : ",SUBTITLES=\"subs\"" }
    var count: Int { state.value.tracks.count }
    /// The NAME a player lists it under.
    func name(_ slot: Int) -> String? { let t = state.value.tracks; return t.indices.contains(slot) ? t[slot].name : nil }
    func slot(of t: AirText) -> Int? { let id = Self.identity(t); return state.value.tracks.firstIndex { $0.source == id } }

    // MARK: answers

    /// "t0.m3u8", "t0-12.vtt"; also "t0-12-3.vtt", the 3 only making the address new after a change. The text is always today's.
    func respond(_ path: String, fromHere: Bool) -> (type: String, data: Data)? {
        guard path.utf8.count < 40, path.first == "t", let dot = path.lastIndex(of: ".") else { return nil }
        let part = path[path.index(after: path.startIndex)..<dot].split(separator: "-", omittingEmptySubsequences: false).map(Self.number)
        let s = state.value
        guard let t = part[0], s.tracks.indices.contains(t) else { return nil }
        switch (path[path.index(after: dot)...], part.count) {
        case ("m3u8", 1): return ("application/vnd.apple.mpegurl", playlist(t, s.version))
        case ("vtt", 2), ("vtt", 3):
            guard let n = part[1], n < windows, part.count == 2 || part[2] != nil else { return nil }
            if !fromHere || Self.countHere { let now = CACurrentMediaTime(); state.mutate { $0.fetched = now } }
            return ("text/plain", vtt(s, t, n))
        default: return nil
        }
    }

    /// true: reselect.
    func set(_ look: AirLook) -> Bool {
        var l = look
        func sane(_ v: Double?, _ r: ClosedRange<Double>) -> Double? { v.flatMap { $0.isFinite ? min(r.upperBound, max(r.lowerBound, $0)) : nil } }
        l.delay = sane(l.delay, -3600...3600) ?? 0; l.height = sane(l.height, 0...90); l.width = sane(l.width, 10...100)
        return state.mutate { s in
            guard s.look != l else { return false }
            s.look = l; s.version += 1
            return !s.tracks.isEmpty
        }
    }
    /// Texts not here yet are added; none goes. true: the master changed, and only a fresh item knows them.
    func update(_ texts: [AirText]) -> Bool {
        let have = state.value.tracks.map(\.source)
        let new = texts.prefix(Most.tracks).filter { t in let id = Self.identity(t); return !have.contains { $0 == id } }.map { (Self.identity($0), $0, Self.tidy($0.cues)) }
        return state.mutate { s in
            var added = false
            for (id, t, cues) in new where !cues.isEmpty && s.tracks.count < Most.tracks && !s.tracks.contains(where: { $0.source == id }) {
                // a NAME must be the only one of its kind in the group
                let plain = Self.quoted(t.title)
                var name = plain, k = 2
                while s.tracks.contains(where: { $0.name == name }) { name = "\(plain) (\(k))"; k += 1 }
                var most = -Double.infinity
                s.tracks.append(Track(name: name, language: t.language.flatMap(AirStream.language) ?? "und", source: id, cues: cues, reach: cues.map { most = max(most, $0.end); return most }))
                added = true
            }
            return added
        }
    }
    /// Another machine asked for text after that moment (`CACurrentMediaTime`).
    func fetchedElsewhere(since: Double) -> Bool { state.value.fetched > since }

    // MARK: making them

    private static func identity(_ t: AirText) -> (title: String, count: Int, first: Double, last: Double, words: Int) {
        // a time that isn't a number equals nothing, not even itself
        func n(_ d: Double?) -> Double { d.map { $0.isNaN ? -1 : $0 } ?? -1 }
        return (t.title, t.cues.count, n(t.cues.first?.start), n(t.cues.last?.end), t.cues.prefix(2000).reduce(into: Hasher()) { $0.combine($1.text) }.finalize())
    }
    private static func tidy(_ cues: [Cue]) -> [Cue] {
        let most = 2 * AirLimit.film
        let ok = cues.prefix(Most.cues).filter { $0.pic == nil && $0.start.isFinite && $0.end.isFinite && abs($0.start) < most && abs($0.end) < most && $0.end > $0.start && !$0.text.isEmpty }
        // in order already as a rule; ties keep the file's order
        return zip(ok.dropFirst(), ok).allSatisfy { $0.start >= $1.start } ? ok : ok.enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
    }

    private func playlist(_ t: Int, _ version: Int) -> Data {
        var s = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:\(max(1, Int(min(Self.window, duration).rounded(.up))))\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n"
        for n in 0..<windows {
            s += String(format: "#EXTINF:%.6f,\n", locale: Locale(identifier: "en_US_POSIX"), n == windows - 1 ? duration - Double(n) * Self.window : Self.window)
                + "t\(t)-\(n)\(version > 0 ? "-\(version)" : "").vtt\n"
        }
        return Data((s + "#EXT-X-ENDLIST\n").utf8)
    }

    private typealias Up = (start: Double, end: Double, texts: [String])          // as they are in the file, top line first
    /// Cues of a track up in item time a..<b, whole, in order.
    private func cues(_ t: Track, _ a: Double, _ b: Double, _ shift: Double) -> [(start: Double, end: Double, text: String)] {
        var lo = 0, hi = t.cues.count
        while lo < hi { let m = (lo + hi) / 2; if t.cues[m].start + shift < b { lo = m + 1 } else { hi = m } }
        var out: [(Double, Double, String)] = [], i = lo - 1
        while i >= 0, t.reach[i] + shift > a, out.count < Most.inWindow {
            let s = max(0, t.cues[i].start + shift), e = min(duration, t.cues[i].end + shift)
            if e > a, e > s { out.append((s, e, t.cues[i].text)) }
            i -= 1
        }
        return out.reversed()
    }

    /// A cue that crosses the edge of a window is in both, with its own times, as HLS asks. Cues up together become one cue with their lines in
    /// order: a player would stack them its own way, the later one on top.
    private func vtt(_ s: State, _ t: Int, _ n: Int) -> Data {
        let a = Double(n) * Self.window, b = n == windows - 1 ? duration : a + Self.window, shift = s.look.delay - offset
        // LOCAL 0 is item time 0, which the pieces call `lead`
        var out = "WEBVTT\nX-TIMESTAMP-MAP=MPEGTS:\(lead * 90000),LOCAL:00:00:00.000\n\n"
        var settings = ""
        if let h = s.look.height { settings += " line:\(Int(100 - h))%" }
        if let w = s.look.width { settings += " size:\(Int(w))%" }
        var main = [t], top: [Int] = []
        switch s.look.second {
        case .above(let i) where i != t && s.tracks.indices.contains(i): main = [i, t]
        case .below(let i) where i != t && s.tracks.indices.contains(i): main = [t, i]
        case .top(let i) where i != t && s.tracks.indices.contains(i): top = [i]
        default: break
        }
        /// What is up over the edge is cut by cues outside this window too, and both windows must cut it alike: a cue's whole length is looked at.
        func lay(_ tracks: [Int]) -> [Up] {
            let near = tracks.map { cues(s.tracks[$0], a, b, shift) }, all = near.flatMap { $0 }
            guard let x = all.map(\.start).min(), let y = all.map(\.end).max() else { return [] }
            guard x < a || y > b else { return Self.flat(near) }
            let far = tracks.map { cues(s.tracks[$0], min(a, x), max(b, y), shift) }
            // too many of them: the edge is where they are cut, then
            guard far.allSatisfy({ $0.count < Most.inWindow }) else { return Self.flat(near).map { (max(a, $0.start), min(b, $0.end), $0.texts) } }
            return Self.flat(far)
        }
        var all = lay(main).map { ($0.start, $0.end, settings, $0.texts) } + lay(top).map { ($0.start, $0.end, " line:5%", $0.texts) }
        if !top.isEmpty { all.sort { $0.0 < $1.0 } }
        var bytes = 0
        for (x, y, set, texts) in all where y > a && x < b {
            let p = Self.stamp(x), q = Self.stamp(y)
            guard q != p else { continue }
            let text = texts.map(Self.text).filter { !$0.isEmpty }.joined(separator: "\n")
            guard !text.isEmpty else { continue }
            let c = "\(p) --> \(q)\(set)\n\(text)\n\n"
            bytes += c.utf8.count
            guard bytes < Most.bytes else { break }
            out += c
        }
        return Data(out.utf8)
    }

    /// One line of cues from several, none overlapping: a new cue wherever what is up changes. The first list's lines come first.
    private static func flat(_ lists: [[(start: Double, end: Double, text: String)]]) -> [Up] {
        let all = lists.flatMap { $0 }
        guard !all.isEmpty else { return [] }
        // events in time; at the same moment what ends goes before what starts
        var events: [(at: Double, starts: Bool, i: Int)] = []
        events.reserveCapacity(all.count * 2)
        for (i, c) in all.enumerated() { events.append((c.start, true, i)); events.append((c.end, false, i)) }
        events.sort { ($0.at, $0.starts ? 1 : 0, $0.i) < ($1.at, $1.starts ? 1 : 0, $1.i) }
        var up: [Int] = [], out: [(start: Double, end: Double, lines: [Int])] = [], k = 0
        while k < events.count {
            let at = events[k].at
            while k < events.count, events[k].at == at {
                let i = events[k].i
                let p = up.firstIndex { $0 >= i } ?? up.count
                if events[k].starts { up.insert(i, at: p) } else if p < up.count, up[p] == i { up.remove(at: p) }
                k += 1
            }
            guard k < events.count, !up.isEmpty else { continue }
            let lines = Array(up.prefix(Most.lines))
            if let l = out.last, l.end == at, l.lines == lines { out[out.count - 1].end = events[k].at } else { out.append((at, events[k].at, lines)) }
        }
        return out.map { ($0.start, $0.end, $0.lines.map { all[$0].text }) }
    }

    /// Plain text as WebVTT carries it: `&`, `<` and `>` named (so nothing in it is a tag or an arrow), no control characters, and no empty
    /// line, which would end the cue.
    static func text(_ s: String) -> String {
        var line = "", lines: [String] = []
        func close() { if line.contains(where: { !$0.isWhitespace }) { lines.append(line) }; line = "" }
        for u in s.unicodeScalars.prefix(Most.scalars) {
            switch u.value {
            case 10, 13, 0x85, 0x2028, 0x2029: close()
            case 9: line += " "
            case 0..<32, 0x7F..<0xA0, 0xFEFF: break
            case 0x26: line += "&amp;"
            case 0x3C: line += "&lt;"
            case 0x3E: line += "&gt;"
            default: line.unicodeScalars.append(u)
            }
        }
        close()
        return lines.joined(separator: "\n")
    }
    private static func stamp(_ t: Double) -> String {
        let m = Int((max(0, min(2 * AirLimit.film, t)) * 1000).rounded())
        return String(format: "%02d:%02d:%02d.%03d", m / 3_600_000, m / 60_000 % 60, m / 1000 % 60, m % 1000)
    }
    /// Digits only, few enough to be a number.
    private static func number(_ s: Substring) -> Int? { (1...9).contains(s.utf8.count) && s.utf8.allSatisfy { (48...57).contains($0) } ? Int(s) : nil }
    private static func quoted(_ s: String) -> String {
        let t = String(String.UnicodeScalarView(s.unicodeScalars.prefix(120).map { $0 == "\"" ? "'" : $0.properties.generalCategory == .control || $0.value == 0x2028 || $0.value == 0x2029 ? " " : $0 }))
            .trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "?" : t
    }
}

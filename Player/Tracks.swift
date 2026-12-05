import Foundation

/// A chapter: where it starts (seconds) and its title (may be empty).
struct Chapter: Equatable {
    var start: Double
    var title: String
}

enum TrackName {
    /// "2. English · AC-3 · 5.1" (the title first when the file has one).
    static func make(_ n: Int, title: String?, language: String?, codec: String, channels: Int) -> String {
        var parts: [String] = []
        if let t = title, !t.isEmpty { parts.append(t) }
        if let l = language, !l.isEmpty, l != title { parts.append(l) }
        parts.append(codec)
        if channels > 0 { parts.append(channels == 1 ? L("Mono") : channels == 2 ? L("Stereo") : channels == 6 ? "5.1" : channels == 8 ? "7.1" : String(format: L("%d ch"), channels)) }
        return "\(n). " + parts.joined(separator: " · ")
    }
}

/// What FFPlayback.open learns besides the picture and the sound.
struct FFExtras {
    var audioNames: [String] = []
    var audioIndex = 0
    var chapters: [Chapter] = []
}

/// Chapter lookups the menu, the keys and the seek bar share. `chapters` are sorted by start.
enum Chapters {
    /// Index of the chapter playing at `t`, or nil before the first.
    static func index(_ c: [Chapter], at t: Double) -> Int? { c.lastIndex { $0.start <= t + 0.001 } }
    /// Start of the next chapter after `t`, nil at the last.
    static func next(_ c: [Chapter], after t: Double) -> Double? { c.first { $0.start > t + 0.001 }?.start }
    /// Previous chapter: the start of the current one, or of the one before it when less than 3 s into it.
    static func previous(_ c: [Chapter], before t: Double) -> Double? {
        guard let i = index(c, at: t) else { return t > 0.001 ? 0 : nil }          // before the first chapter: the very start
        if t - c[i].start > 3 || i == 0 { return c[i].start }
        return c[i - 1].start
    }
    /// "Chapter 3" for a chapter with no title.
    static func title(_ c: [Chapter], _ i: Int) -> String { c[i].title.isEmpty ? String(format: L("Chapter %d"), i + 1) : c[i].title }
}

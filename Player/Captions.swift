import AppKit
import AVFoundation
import MediaAccessibility

/// One timed caption.
struct Cue {
    var start: Double
    var end: Double
    var text: String
    var pic: (PicSubDecoder, Int)? = nil         // a picture subtitle: its decoder and packet number (text is empty)
}

/// Something the Subtitles menu can switch to.
enum CaptionSource {
    case embedded(AVMediaSelectionOption)        // rendered by AVPlayer (MP4/MOV text tracks, CEA-608)
    case cues(title: String, cues: [Cue])        // rendered by CaptionOverlay (sidecar files, MKV text tracks)
    case unsupported(title: String)              // e.g. image-based PGS in MKV: listed but not selectable

    var title: String {
        switch self {
        case .embedded(let o): return o.displayName
        case .cues(let t, _), .unsupported(let t): return t
        }
    }
}

// MARK: - Parsing

enum CaptionParser {
    static let sidecarExtensions = ["srt", "vtt", "ass", "ssa"]

    /// Subtitle files for a video: next to it ("Movie.srt", "Movie.en.srt", "Movie.English.vtt"…) and in a Subs or
    /// Subtitles folder beside it ("Subs/Movie.en.srt", "Subs/Movie/2_English.srt"), where releases often keep them.
    static func sidecars(for video: URL) -> [URL] {
        let fm = FileManager.default
        let dir = video.deletingLastPathComponent()
        let stem = video.deletingPathExtension().lastPathComponent.lowercased()
        func list(_ d: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [])
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
        func isDir(_ u: URL) -> Bool { (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
        func subtitle(_ f: URL) -> Bool { sidecarExtensions.contains(f.pathExtension.lowercased()) }
        func named(_ f: URL) -> Bool {
            let n = f.deletingPathExtension().lastPathComponent.lowercased()
            return n == stem || n.hasPrefix(stem + ".")
        }
        // the files beside the video first (the first one is what C turns on), then the Subs folder's
        let entries = list(dir)
        var out = entries.filter { subtitle($0) && named($0) }
        for sub in entries where ["subs", "subtitles", "sub", "subtitle"].contains(sub.lastPathComponent.lowercased()) && isDir(sub) {
            let inner = list(sub)
            out += inner.filter { subtitle($0) && named($0) }
            for folder in inner where isDir(folder) && folder.lastPathComponent.lowercased() == stem { out += list(folder).filter(subtitle) }
        }
        return out
    }

    static func load(_ url: URL) -> CaptionSource? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let text = decode(data)
        let cues: [Cue]
        switch url.pathExtension.lowercased() {
        case "vtt": cues = vtt(text)
        case "ass", "ssa": cues = ass(text)
        default: cues = srt(text)
        }
        guard !cues.isEmpty else { return nil }
        // "Movie.en.srt" → "English — Movie.en.srt"; "Show.S01E01.1080p.srt" → just the file name
        let parts = url.deletingPathExtension().lastPathComponent.split(separator: ".")
        let lang = parts.count > 1 ? languageName(String(parts.last!)) : nil
        let title = lang.map { "\($0) — \(url.lastPathComponent)" } ?? url.lastPathComponent
        return .cues(title: title, cues: cues)
    }

    /// Text from a subtitle file: a BOM says UTF-32 or UTF-16 (Notepad's "Unicode"), else UTF-8, else Windows-1252.
    /// UTF-32 is checked first because its little-endian BOM starts with UTF-16's.
    static func decode(_ data: Data) -> String {
        let b = [UInt8](data.prefix(4))
        let boms: [([UInt8], String.Encoding)] = [([0xFF, 0xFE, 0, 0], .utf32LittleEndian), ([0, 0, 0xFE, 0xFF], .utf32BigEndian),
                                                  ([0xFF, 0xFE], .utf16LittleEndian), ([0xFE, 0xFF], .utf16BigEndian)]
        if let (bom, enc) = boms.first(where: { b.starts(with: $0.0) }), let s = String(data: data.dropFirst(bom.count), encoding: enc) { return s }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? ""
    }

    /// The last dot part of a sidecar's name as a language, when it is one ("en", "pt-BR", "zh-Hans", "English");
    /// release tags like "1080p" or "x264" are not.
    static func languageName(_ tag: String) -> String? {
        let p = tag.split(separator: "-", maxSplits: 1).map(String.init)
        guard let code = p.first, (2...3).contains(code.count), code.allSatisfy(\.isLetter) else {
            // a language written out: "English", "Français"
            guard tag.count > 3, tag.allSatisfy(\.isLetter) else { return nil }
            let named = Locale.LanguageCode.isoLanguageCodes.contains { Locale.current.localizedString(forLanguageCode: $0.identifier)?.caseInsensitiveCompare(tag) == .orderedSame }
            return named ? tag : nil
        }
        guard let name = Locale.current.localizedString(forIdentifier: tag) ?? Locale.current.localizedString(forLanguageCode: code),
              name.lowercased() != tag.lowercased() else { return nil }
        return name
    }

    /// "00:01:02,345", "01:02.345", "0:01:02.34" → seconds
    static func time(_ s: Substring) -> Double? {
        let parts = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard (2...3).contains(parts.count) else { return nil }
        var t = 0.0
        for p in parts { guard let v = Double(p) else { return nil }; t = t * 60 + v }
        return t
    }

    /// Remove markup we don't style: HTML-ish tags, ASS override blocks; turn ASS line breaks into newlines.
    static func clean(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\h", with: " ")
        t = t.replacingOccurrences(of: "\\{[^}]*\\}", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (e, c) in ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&nbsp;": " "] { t = t.replacingOccurrences(of: e, with: c) }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func srt(_ text: String) -> [Cue] {
        var cues: [Cue] = []
        for block in blocks(text) {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false)
            guard let i = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let ends = lines[i].components(separatedBy: "-->")
            guard ends.count == 2, let a = time(Substring(ends[0])),
                  let b = time(Substring(ends[1].split(separator: " ").first ?? "")) else { continue }
            let body = clean(lines[(i + 1)...].joined(separator: "\n"))
            if !body.isEmpty { cues.append(Cue(start: a, end: b, text: body)) }
        }
        return cues.sorted { $0.start < $1.start }
    }

    /// Cue blocks: separated by lines that are empty or only spaces (many SRTs leave a space or tab there,
    /// which would otherwise glue the next cue, numbers and timing included, onto this one's text).
    static func blocks(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n[ \t\u{00A0}]*\n", with: "\n\n", options: .regularExpression)
            .components(separatedBy: "\n\n")
    }

    static func vtt(_ text: String) -> [Cue] {
        // Same cue layout as SRT once headers, NOTE/STYLE/REGION blocks and cue settings are ignored.
        srt(blocks(text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text)
            .filter { b in !["WEBVTT", "NOTE", "STYLE", "REGION"].contains { b.hasPrefix($0) } }
            .joined(separator: "\n\n"))
    }

    static func ass(_ text: String) -> [Cue] {
        var fields: [String] = ["Layer", "Start", "End", "Style", "Name", "MarginL", "MarginR", "MarginV", "Effect", "Text"]
        let standard = fields
        var cues: [Cue] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.lowercased() == "[events]" && cues.isEmpty {
                fields = standard                          // drop the [V4+ Styles] Format list: Events may have no Format line of its own
            } else if line.hasPrefix("Format:") && cues.isEmpty {
                let f = line.dropFirst(7).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                if !f.isEmpty { fields = f }               // an empty Format line keeps the standard fields
            } else if line.hasPrefix("Dialogue:") {
                let v = line.dropFirst(9).split(separator: ",", maxSplits: fields.count - 1, omittingEmptySubsequences: false)
                guard v.count == fields.count, let si = fields.firstIndex(of: "Start"), let ei = fields.firstIndex(of: "End"),
                      let ti = fields.firstIndex(of: "Text"), let a = time(v[si]), let b = time(v[ei]) else { continue }
                let body = clean(String(v[ti]))
                if !body.isEmpty { cues.append(Cue(start: a, end: b, text: body)) }
            }
        }
        return cues.sorted { $0.start < $1.start }
    }

    static func mkvTitle(_ t: MKVFile.Track) -> String {
        [t.name, Locale.current.localizedString(forLanguageCode: t.language) ?? t.language].filter { !$0.isEmpty }.first ?? String(format: L("Track %d"), t.number)
    }

    // MARK: for a TV (`AirSubtitles`)

    /// The language of a listed track, as a tag ("en", "pt-BR"): a Matroska track's own, or the one in a file's name.
    static func language(title: String, mkv: MKVFile?) -> String? {
        if let t = mkv?.tracks.first(where: { $0.type == 17 && mkvTitle($0) == title }) { return t.language }
        let parts = title.split(separator: ".")
        guard parts.count > 2, sidecarExtensions.contains(parts[parts.count - 1].lowercased()) else { return nil }
        let tag = String(parts[parts.count - 2])
        guard languageName(tag) != nil else { return nil }
        guard tag.split(separator: "-")[0].count > 3 else { return tag }
        return Locale.LanguageCode.isoLanguageCodes.first { Locale.current.localizedString(forLanguageCode: $0.identifier)?.caseInsensitiveCompare(tag) == .orderedSame }?.identifier
    }
    /// A track as text for a TV; nil for a picture subtitle and for one AVPlayer draws itself.
    static func airText(_ s: CaptionSource, mkv: MKVFile?) -> AirText? {
        guard case .cues(let title, let cues) = s, let first = cues.first, first.pic == nil else { return nil }
        return AirText(title: title, language: language(title: title, mkv: mkv), cues: cues)
    }
    /// The text tracks inside an MP4 or MOV (3GPP timed text), under the names AVPlayer gives them: at home it draws them itself.
    static func ownTexts(_ url: URL) async -> [CaptionSource] {
        guard url.isFileURL, MediaIndex.readsSamplesDirectly(url) else { return [] }
        let a = AVURLAsset(url: url), names = (try? await a.loadMediaSelectionGroup(for: .legible))?.embeddedCaptions.map(\.displayName) ?? []
        let tracks = ((try? await a.loadTracks(withMediaType: .subtitle)) ?? []) + ((try? await a.loadTracks(withMediaType: .text)) ?? [])
        guard !names.isEmpty, tracks.count == names.count else { return [] }
        return await Task.detached {
            zip(names, tracks).compactMap { name, t -> CaptionSource? in
                guard let r = try? AVAssetReader(asset: a) else { return nil }
                let o = AVAssetReaderTrackOutput(track: t, outputSettings: nil)
                guard r.canAdd(o) else { return nil }
                r.add(o)
                guard r.startReading() else { return nil }
                var cues: [Cue] = []
                while cues.count < AirSubtitles.Most.cues, let s = o.copyNextSampleBuffer() {
                    // two bytes of length, the text, then boxes of style
                    guard let d = CMSampleBufferGetDataBuffer(s).flatMap({ try? $0.dataBytes() }), d.count > 2 else { continue }
                    let at = CMSampleBufferGetPresentationTimeStamp(s).seconds, n = min(d.count - 2, Int(d[0]) << 8 | Int(d[1])), long = CMSampleBufferGetDuration(s).seconds
                    let body = clean(String(decoding: d[2..<2 + n], as: UTF8.self))
                    if !body.isEmpty, at.isFinite, long.isFinite, long > 0 { cues.append(Cue(start: at, end: at + long, text: body)) }
                }
                return cues.isEmpty ? nil : .cues(title: name, cues: cues)
            }
        }.value
    }
    /// The texts a video opens with: its own tracks and the files beside it. Not on the main thread.
    static func airTexts(mkv: MKVFile?, video: URL) -> [AirText] {
        let own = mkv.map { m in m.tracks.filter { $0.type == 17 && $0.codecID.hasPrefix("S_TEXT") }.map { mkvTrack(m, $0) } } ?? []
        return (own + (video.isFileURL ? sidecars(for: video).compactMap(load) : [])).compactMap { airText($0, mkv: mkv) }
    }

    /// Cues of two parts of one track, each cue once (stretches of a big file overlap). Of two starting together the one
    /// that ends sooner knows better: a part's last cue doesn't know what follows it.
    static func merge(_ a: [Cue], _ b: [Cue]) -> [Cue] {
        var out: [Cue] = []; out.reserveCapacity(a.count + b.count)
        var here: Set<String> = [], start = -Double.infinity     // the texts already taken at this start (two lines can share their times)
        for c in (a + b).sorted(by: { ($0.start, $0.end) < ($1.start, $1.end) }) {
            if c.start != start { start = c.start; here = [] }
            if here.insert(c.text).inserted { out.append(c) }
        }
        return out
    }

    /// Matroska text tracks: each block is one cue (S_TEXT/UTF8 = SRT text, S_TEXT/ASS = a Dialogue line without the timing).
    static func mkvTrack(_ mkv: MKVFile, _ t: MKVFile.Track) -> CaptionSource {
        let name = mkvTitle(t)
        let kind = t.codecID.hasPrefix("S_TEXT") ? nil : t.codecID
        if kind != nil {
            let v = mkv.tracks.first { $0.type == 1 }
            guard PicSubDecoder.codec(for: t.codecID) != nil, let pk = mkv.packets[t.number],
                  let dec = PicSubDecoder(mkv: mkv, track: t, width: v?.width ?? 1920, height: v?.height ?? 1080)
            else { return .unsupported(title: "\(name) (\(t.codecID))") }
            // one cue per display set, up to the next (PGS clears with an empty set; a stated duration wins)
            var cues: [Cue] = []; cues.reserveCapacity(pk.count)
            for i in 0..<pk.count {
                let p = pk[i], start = mkv.seconds(p.pts)
                let next = i + 1 < pk.count ? mkv.seconds(pk[i + 1].pts) : start + 5
                let end = p.duration > 0 ? min(next, mkv.seconds(p.pts &+ Int64(p.duration))) : next
                if end > start { cues.append(Cue(start: start, end: min(end, start + 30), text: "", pic: (dec, i))) }
            }
            return .cues(title: name, cues: cues.sorted { $0.start < $1.start })
        }
        let ass = t.codecID.contains("ASS") || t.codecID.contains("SSA")
        var cues: [Cue] = []
        let pk = mkv.packets[t.number] ?? .init()
        for (i, p) in pk.enumerated() {
            guard let bytes = mkv.frame(p, of: t) else { continue }
            let s = String(decoding: bytes, as: UTF8.self)
            var body = s
            if ass {
                // ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text
                let v = s.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false)
                body = v.count == 9 ? String(v[8]) : s
            }
            body = clean(body)
            let start = mkv.seconds(p.pts)
            let end = p.duration > 0 ? mkv.seconds(p.pts &+ Int64(p.duration))
                                     : (i + 1 < pk.count ? mkv.seconds(pk[i + 1].pts) : start + 4)
            if !body.isEmpty { cues.append(Cue(start: start, end: end, text: body)) }
        }
        return .cues(title: name, cues: cues.sorted { $0.start < $1.start })
    }
}

// MARK: - Rendering

/// FFWD's own subtitle size, on top of the system's caption size (Accessibility › Captions): 50–300 %, kept across launches.
enum SubtitleSize {
    static let key = "subtitleScale", changed = Notification.Name("FFWDSubtitleSizeChanged")
    static let steps: [CGFloat] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3]
    static var scale: CGFloat {
        get { let v = UserDefaults.standard.double(forKey: key); return v > 0 ? CGFloat(v) : 1 }
        set { UserDefaults.standard.set(Double(newValue), forKey: key); NotificationCenter.default.post(name: changed, object: nil) }
    }
    /// One step bigger (+1) or smaller (−1); false at either end.
    @discardableResult static func step(_ by: Int) -> Bool {
        let i = steps.lastIndex { $0 <= scale + 0.001 } ?? 2
        let j = max(0, min(steps.count - 1, i + by))
        guard j != i else { return false }
        scale = steps[j]; return true
    }
}

/// How high subtitles sit (owner, 2026-12-13: adjustable, and less far from the edge in a large window). `percent` (0…30,
/// default 8, key `subtitleHeight`) is a share of the player's height, but height past 480 pt counts for a third only: a
/// small window keeps the old place clear of the control bar, a large one no longer lifts them 130 pt.
enum SubtitlePosition {
    static let key = "subtitleHeight", standard: CGFloat = 8
    static var percent: CGFloat {
        get { UserDefaults.standard.object(forKey: key) == nil ? standard : min(30, max(0, CGFloat(UserDefaults.standard.double(forKey: key)))) }
        set { guard abs(newValue - percent) > 0.001 else { return }   // same value: nothing to store or restyle
              UserDefaults.standard.set(Double(newValue), forKey: key); NotificationCenter.default.post(name: SubtitleSize.changed, object: nil) }
    }
    /// Points from the bottom edge to the text, in a player this tall.
    static func lift(in height: CGFloat) -> CGFloat {
        let h = height <= 480 ? height : 480 + (height - 480) * 0.35
        return (18 + h * percent / 100).rounded()
    }
}

/// A second subtitle track at once (owner, 2026-12-19: for language learners, as IINA has). Where it sits: `place` 0 above
/// the first (a `gap` in points from the first's top; with no first line up it keeps the place a one-line first would
/// leave, so it doesn't jump), 1 at the top of the picture (mirroring the first's distance from the bottom, so the
/// position drag moves both). `size` is a share of the first's size, 50…100 %. Changes post `SubtitleSize.changed`.
enum SecondSubtitle {
    static let placeKey = "secondSubtitlePlace", gapKey = "secondSubtitleGap", sizeKey = "secondSubtitleSize"
    static let standardGap: CGFloat = 6, standardSize: CGFloat = 85
    private static let ud = UserDefaults.standard
    private static func post() { NotificationCenter.default.post(name: SubtitleSize.changed, object: nil) }
    /// 0 stacked at the bottom, second above the first; 1 second at the top of the picture; 2 stacked, second below the first.
    enum Place: Int { case above = 0, top = 1, below = 2 }
    static var place: Place { get { Place(rawValue: ud.integer(forKey: placeKey)) ?? .above } set { ud.set(newValue.rawValue, forKey: placeKey); post() } }
    static var onTop: Bool { place == .top }
    static var gap: CGFloat {
        get { ud.object(forKey: gapKey) == nil ? standardGap : min(60, max(0, CGFloat(ud.double(forKey: gapKey)))) }
        set { guard abs(newValue - gap) > 0.001 else { return }; ud.set(Double(newValue), forKey: gapKey); post() }
    }
    static var size: CGFloat {
        get { ud.object(forKey: sizeKey) == nil ? standardSize : min(100, max(50, CGFloat(ud.double(forKey: sizeKey)))) }
        set { guard abs(newValue - size) > 0.001 else { return }; ud.set(Double(newValue), forKey: sizeKey); post() }
    }
    /// How much of the picture's width subtitles may take, both tracks (40…100 %, default 84; key `subtitleWidth`).
    static let widthKey = "subtitleWidth", standardWidth: CGFloat = 84
    static var width: CGFloat {
        get { ud.object(forKey: widthKey) == nil ? standardWidth : min(100, max(40, CGFloat(ud.double(forKey: widthKey)))) }
        set { guard abs(newValue - width) > 0.001 else { return }; ud.set(Double(newValue), forKey: widthKey); post() }
    }
    static var isDefault: Bool { place == .above && gap == standardGap && size == standardSize && width == standardWidth }
    static func reset() { for k in [placeKey, gapKey, sizeKey, widthKey] { ud.removeObject(forKey: k) } }
}

/// Draws cue text over the video using the user's system caption style
/// (System Settings › Accessibility › Captions).
final class CaptionOverlay: NSView {
    private let label = NSTextField(wrappingLabelWithString: "")
    private let outlineLabel = NSTextField(wrappingLabelWithString: "")   // FFWD's outline, drawn behind the text
    private let backdrop = NSView()
    private let picLayer = CALayer()
    private var picShown: (ObjectIdentifier, Int)?
    private var picInfo: PicSubDecoder.Shown?
    /// Where the picture is drawn (picture subtitles are placed on it, as on the disc); the whole view when unknown.
    var videoRect: (() -> CGRect)?
    private var cues: [Cue] = []
    private var reach: [Double] = []                 // reach[i]: the latest end of cues[0...i], so the scan back knows when to stop
    private var shown = ""
    /// What is on screen now (harnesses).
    var shownText: String { shown == "\u{0}" ? "" : shown }
    private var textBackground: NSColor?
    /// The second track's overlay: drawn smaller and placed against `first` (see `SecondSubtitle`).
    var secondary = false
    weak var first: CaptionOverlay?
    weak var follower: CaptionOverlay?
    /// The first's text top in this view's space, or where a one-line first would end when none is up.
    /// Its text's height at this width, or 0 with nothing up (the first stacks above it in `.below`).
    fileprivate var stackHeight: CGFloat {
        guard !shownText.isEmpty, !label.isHidden, !isHidden else { return 0 }
        let maxW = bounds.width * SecondSubtitle.width / 100
        label.preferredMaxLayoutWidth = maxW
        return label.sizeThatFits(NSSize(width: maxW, height: .greatestFiniteMagnitude)).height
    }
    fileprivate var anchorTop: CGFloat {
        let base = SubtitlePosition.lift(in: bounds.height)
        return shownText.isEmpty || label.isHidden ? base + ceil(fontSize * 1.25) : label.frame.maxY
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        backdrop.wantsLayer = true
        label.alignment = .center
        label.maximumNumberOfLines = 4
        label.isSelectable = false
        label.setAccessibilityRole(.staticText)
        label.setAccessibilityLabel(L("Caption"))
        addSubview(backdrop)
        outlineLabel.alignment = .center; outlineLabel.maximumNumberOfLines = 4; outlineLabel.isSelectable = false
        outlineLabel.setAccessibilityElement(false); outlineLabel.isHidden = true
        addSubview(outlineLabel)
        addSubview(label)
        layer?.addSublayer(picLayer); picLayer.contentsGravity = .resize; picLayer.isHidden = true
        picLayer.actions = ["contents": NSNull(), "position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
        isHidden = true
        applyStyle()
        NotificationCenter.default.addObserver(self, selector: #selector(styleChanged),
                                               name: kMACaptionAppearanceSettingsChangedNotification as NSNotification.Name, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(styleChanged), name: SubtitleSize.changed, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }   // never steals clicks from the player

    func set(_ c: [Cue]) {
        cues = c
        var m = -Double.infinity
        reach = c.map { m = max(m, $0.end); return m }
        shown = "\u{0}"; isHidden = c.isEmpty; if c.isEmpty { label.stringValue = ""; label.isHidden = true; outlineLabel.isHidden = true; backdrop.isHidden = true }
        follower?.needsLayout = true
        picShown = nil; picInfo = nil; picLayer.contents = nil; picLayer.isHidden = true
    }

    /// More of the same track (a big file read further): what is up stays up, with no reset.
    func grow(_ c: [Cue]) {
        cues = c
        var m = -Double.infinity
        reach = c.map { m = max(m, $0.end); return m }
        isHidden = c.isEmpty
        if let t = lastTime { update(time: t) }
    }

    @objc private func styleChanged() { applyStyle(); shown = "\u{0}"; if let t = lastTime { update(time: t) }; needsLayout = true }
    private var lastTime: Double?

    var fontSizeForTest: CGFloat { fontSize }
    /// Never under 10 pt, macOS's smallest text size, whatever the size steps make of it (50 % in a small window gave 6.5 pt).
    private var fontSize: CGFloat { max(10, max(13, bounds.height * 0.029) * MACaptionAppearanceGetRelativeCharacterSize(.user, nil) * SubtitleSize.scale * (secondary ? SecondSubtitle.size / 100 : 1)) }

    private func applyStyle() {
        let fg = MACaptionAppearanceCopyForegroundColor(.user, nil).takeRetainedValue()
        let fgA = MACaptionAppearanceGetForegroundOpacity(.user, nil)
        let bg = MACaptionAppearanceCopyBackgroundColor(.user, nil).takeRetainedValue()
        let bgA = MACaptionAppearanceGetBackgroundOpacity(.user, nil)
        let fd = MACaptionAppearanceCopyFontDescriptorForStyle(.user, nil, .default).takeRetainedValue()
        let font = CTFontCreateWithFontDescriptor(fd, fontSize, nil) as NSFont
        label.font = font
        label.textColor = SubtitleStyle.textColor ?? NSColor(cgColor: fg)?.withAlphaComponent(fgA) ?? .white
        let edge = MACaptionAppearanceGetTextEdgeStyle(.user, nil)
        if edge == .dropShadow || edge == .raised || edge == .uniform || edge == .undefined {
            let sh = NSShadow(); sh.shadowColor = NSColor(white: 0, alpha: 0.9); sh.shadowBlurRadius = 3; sh.shadowOffset = NSSize(width: 0, height: -1)
            label.shadow = sh
        } else { label.shadow = nil }
        // The system style has two backings: a box ("window") behind the whole caption, and a per-line
        // text background. Defaults are a 50% black box with no text background.
        let win = MACaptionAppearanceCopyWindowColor(.user, nil).takeRetainedValue()
        let winA = MACaptionAppearanceGetWindowOpacity(.user, nil)
        backdrop.layer?.backgroundColor = (NSColor(cgColor: win) ?? .black).withAlphaComponent(winA).cgColor
        backdrop.layer?.cornerRadius = MACaptionAppearanceGetWindowRoundedCornerRadius(.user, nil)
        textBackground = bgA > 0 ? (NSColor(cgColor: bg) ?? .black).withAlphaComponent(bgA) : nil
        needsLayout = true
    }

    /// Subtitle delay in seconds (positive: later), per file.
    var delay = 0.0 { didSet { shown = "\u{0}" } }

    /// Show the cue for `t` (seconds on the video's timeline).
    func update(time raw: Double) {
        guard !cues.isEmpty else { return }
        lastTime = raw
        let t = raw - delay
        var lo = 0, hi = cues.count
        while lo < hi { let m = (lo + hi) / 2; if cues[m].start <= t { lo = m + 1 } else { hi = m } }
        var active: [String] = []
        // Overlapping cues (common in ASS) show together. Walk back only while some earlier cue still lasts
        // past t: a long sign under many short lines stays up, and a normal tick looks at one or two cues.
        // The 512-cue bound only matters for a cue lasting most of the film (a watermark) and keeps a tick cheap.
        var i = lo - 1
        var pic: (PicSubDecoder, Int)?
        while i >= 0 && i >= lo - 512 && reach[i] > t {
            if cues[i].end > t { if let p = cues[i].pic { if pic == nil { pic = p } } else { active.insert(cues[i].text, at: 0) } }
            i -= 1
        }
        showPicture(pic)
        let text = active.joined(separator: "\n")
        guard text != shown else { return }
        shown = text
        render(text)
        label.isHidden = text.isEmpty
        if text.isEmpty { outlineLabel.isHidden = true }
        backdrop.isHidden = text.isEmpty
        if !text.isEmpty { NSAccessibility.post(element: label, notification: .valueChanged) }
        needsLayout = true
        follower?.needsLayout = true; first?.needsLayout = true
    }

    private func showPicture(_ p: (PicSubDecoder, Int)?) {
        let key = p.map { (ObjectIdentifier($0.0), $0.1) }
        guard key?.0 != picShown?.0 || key?.1 != picShown?.1 else { return }
        picShown = key
        picInfo = p.flatMap { $0.0.picture($0.1) }
        picLayer.contents = picInfo?.image
        picLayer.isHidden = picInfo == nil
        if picInfo != nil { placePicture() }
    }
    private func placePicture() {
        guard let s = picInfo else { return }
        let v = videoRect?() ?? bounds
        // the canvas fitted into the picture area, the subtitle where the disc puts it (top-left origin in the canvas)
        let k = min(v.width / s.canvas.width, v.height / s.canvas.height)
        let cw = s.canvas.width * k, ch = s.canvas.height * k
        let ox = v.midX - cw / 2, oy = v.midY - ch / 2
        let z = SubtitleSize.scale, w = s.rect.width * k * z, h = s.rect.height * k * z
        let cx = ox + s.rect.midX * k, bottom = oy + ch - s.rect.maxY * k     // keep its bottom edge when enlarged
        picLayer.frame = CGRect(x: cx - w / 2, y: bottom, width: w, height: h)
    }
    /// Whether a picture subtitle is up (harnesses).
    var showsPicture: Bool { !picLayer.isHidden }

    /// Plain text, or attributed when there is a per-line background or FFWD's outline.
    private func render(_ text: String) {
        let outline = SubtitleStyle.outline(fontSize: fontSize)
        let para = { let p = NSMutableParagraphStyle(); p.alignment = .center; return p }()
        if let tb = textBackground {
            label.attributedStringValue = NSAttributedString(string: text, attributes: [.backgroundColor: tb, .font: label.font as Any, .foregroundColor: label.textColor as Any, .paragraphStyle: para])
        } else {
            label.stringValue = text
        }
        outlineLabel.isHidden = outline.isEmpty || text.isEmpty
        if !outline.isEmpty {
            var a: [NSAttributedString.Key: Any] = [.font: label.font as Any, .paragraphStyle: para]
            a.merge(outline) { $1 }
            outlineLabel.attributedStringValue = NSAttributedString(string: text, attributes: a)
        }
        label.shadow = outline.isEmpty ? label.shadow : nil
    }
    var textFrameForTest: CGRect? { label.isHidden || shownText.isEmpty ? nil : label.frame }
    var attributedForTest: NSAttributedString { outlineLabel.isHidden ? label.attributedStringValue : outlineLabel.attributedStringValue }

    /// The box behind the first's text reaches 6 pt above it; the gap counts from the box when one is drawn.
    fileprivate var backdropPad: CGFloat { (backdrop.layer?.backgroundColor?.alpha ?? 0) > 0 ? 12 : 0 }

    override func layout() {
        super.layout()
        let old = label.font?.pointSize
        label.font = label.font.map { NSFont(descriptor: $0.fontDescriptor, size: fontSize) ?? $0 }
        if old != label.font?.pointSize, !shownText.isEmpty { render(shownText) }    // the outline is a share of the font size
        let maxW = bounds.width * SecondSubtitle.width / 100
        label.preferredMaxLayoutWidth = maxW
        let size = label.sizeThatFits(NSSize(width: maxW, height: .greatestFiniteMagnitude))
        let w = min(maxW, size.width), h = size.height
        // Sit above the control bar; captions stay readable whether controls are up or not.
        var y = SubtitlePosition.lift(in: bounds.height)
        if !secondary, SecondSubtitle.place == .below, let f = follower, f.stackHeight > 0 {
            y += f.stackHeight + SecondSubtitle.gap + backdropPad              // the second sits where the first would; the first above it
        }
        if secondary && SecondSubtitle.place == .below {
        } else if secondary {
            if SecondSubtitle.onTop { y = bounds.height - y - h }     // the HUD badge moves to the top edge meanwhile (PlayerView.layout)
            else { first?.layoutSubtreeIfNeeded(); y = (first?.anchorTop ?? y) + SecondSubtitle.gap + (first?.backdropPad ?? 0) }
        }
        label.frame = NSRect(x: bounds.midX - w / 2, y: y, width: w, height: h)
        backdrop.frame = label.frame.insetBy(dx: -12, dy: -6)
        outlineLabel.preferredMaxLayoutWidth = label.preferredMaxLayoutWidth; outlineLabel.frame = label.frame
        placePicture()
    }
}

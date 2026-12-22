import AppKit

// MARK: - Shortcut model

enum ShortcutAction: String, CaseIterable, Codable {
    /// The commands offered in Settings: all, but Search Online Subtitles only in a build with FFWD's OpenSubtitles key.
    static var listed: [ShortcutAction] { allCases.filter { $0 != .searchSubtitles || OpenSubtitles.enabled } }
    case toggleController, slower, faster, rewind, advance, resetSpeed, preferredSpeed, playPause, mute, toggleSubtitles
    case openFile, openMostRecent, addSubtitleFile, closeWindow, toggleFullScreen, togglePlaylist, toggleInfo
    case nextFrame, previousFrame, stepFaster, stepSlower, setSpeed, previousVideo, nextVideo, volumeUp, volumeDown, showHelp
    case newRecording, trimRecording, splitRecording
    case cycleAudioTrack, audioDelayEarlier, audioDelayLater, resetAudioDelay, subtitleDelayEarlier, subtitleDelayLater, resetSubtitleDelay
    case nextChapter, previousChapter, screenshot, openURL
    case searchSubtitles                        // removed 2026-12-10, back 2026-12-15 with FFWD's own key (table version 18 adds it again)
    case toggleLoop, toggleABLoop, pictureInPicture, airPlay
    case pinInfo, pinControlBar
    case videoFit
    case checkForUpdates
    case subtitlesLarger, subtitlesSmaller, resetSubtitleSize, cycleSubtitles
    case cycleAspect, setAspect, customAspect, resetAspect
    case toggleHDRMode
    case zoomIn, zoomOut, zoomReset
    case saveWebVideo
    case editAudio, exportAudio
    case toggleSeekWave
    case showLibrary
    case rotateRight, rotateLeft
    case windowScale                            // value: the window as that many points per video pixel (owner 2026-12-17: ⌘1 ⌘2 ⌘3)
    case toggleAmbient                          // ` : the screen around the window glows with the picture's edge colours (owner 2026-12-17)
    case toggleAmbientAll                       // ⇧` (typed as ~): the same over every screen (owner 2026-12-17)
    case togglePictureControls                  // ⌥H: the picture sliders over the video (a user, 2026-12-20)
    case toggleSecondSubtitles                  // ⇧C: the second subtitle track on and off, as C the first (owner 2026-12-19)
    case flipHorizontal, flipVertical
    case lockAspect                             // View › Lock Window Aspect Ratio (issue 23, owner 2026-12-21): off lets the window take any shape, black bars filling the rest
    case jumpToPercent                          // value: ⌥1…⌥9 to 10–90 %, ⌥0 to the start (a user, 2026-12-22)
    case openInNewWindow                        // File › Open in New Window… (a user, 2026-12-22)
    case toggleShuffle                          // Playback › Shuffle: the playlist in a shuffled order (owner 2026-12-20)
    case togglePlaylistSide                     // View › Move Playlist to the Right/Left (owner 2026-12-20)
    case pinPlaylist                            // ⇧L: the playlist stays up while playing, as ⇧I the info (owner 2026-12-20; Loop gave up ⇧L)           // Video › Flip: the picture mirrored (owner 2026-12-20)

    var title: String {
        switch self {
        case .toggleController: return L("Show/hide controller")
        case .slower: return L("Decrease speed")
        case .faster: return L("Increase speed")
        case .rewind: return L("Skip back")
        case .advance: return L("Skip forward")
        case .resetSpeed: return L("Reset speed")
        case .preferredSpeed: return L("Preferred speed")
        case .playPause: return L("Play/pause")
        case .mute: return L("Mute")
        case .toggleSubtitles: return L("Show/hide subtitles")
        case .openFile: return L("Open…")
        case .openInNewWindow: return L("Open in new window…")
        case .jumpToPercent: return L("Jump to a percentage")
        case .openMostRecent: return L("Open most recent")
        case .addSubtitleFile: return L("Add subtitle file…")
        case .closeWindow: return L("Close window")
        case .toggleFullScreen: return L("Full screen")
        case .togglePlaylist: return L("Show/hide playlist")
        case .toggleInfo: return L("Show/hide info")
        case .nextFrame: return L("Next frame")
        case .previousFrame: return L("Previous frame")
        case .stepFaster: return L("Next speed step up")
        case .stepSlower: return L("Next speed step down")
        case .setSpeed: return L("Set speed")
        case .previousVideo: return L("Previous video")
        case .nextVideo: return L("Next video")
        case .volumeUp: return L("Volume up")
        case .volumeDown: return L("Volume down")
        case .showHelp: return L("Help")
        case .newRecording: return L("New audio recording")
        case .trimRecording: return L("Trim recording")
        case .splitRecording: return L("Split recording")
        case .checkForUpdates: return L("Check for updates")
        case .showLibrary: return L("Library")
        case .flipHorizontal: return L("Flip horizontally")
        case .flipVertical: return L("Flip vertically")
        case .rotateRight: return L("Rotate clockwise")
        case .rotateLeft: return L("Rotate counterclockwise")
        case .windowScale: return L("Window size (× the video)")
        case .toggleAmbient: return L("Ambient mode")
        case .toggleAmbientAll: return L("Ambient mode on all screens")
        case .cycleAudioTrack: return L("Next audio track")
        case .audioDelayEarlier: return L("Audio earlier")
        case .audioDelayLater: return L("Audio later")
        case .resetAudioDelay: return L("Reset audio delay")
        case .subtitleDelayEarlier: return L("Subtitles earlier")
        case .subtitleDelayLater: return L("Subtitles later")
        case .resetSubtitleDelay: return L("Reset subtitle delay")
        case .cycleSubtitles: return L("Next subtitles")
        case .toggleSecondSubtitles: return L("Second subtitles on/off")
        case .togglePictureControls: return L("Picture controls")
        case .subtitlesLarger: return L("Larger subtitles")
        case .subtitlesSmaller: return L("Smaller subtitles")
        case .resetSubtitleSize: return L("Default subtitle size")
        case .nextChapter: return L("Next chapter")
        case .previousChapter: return L("Previous chapter")
        case .screenshot: return L("Screenshot")
        case .saveWebVideo: return L("Save video as…")
        case .editAudio: return L("Edit audio")
        case .toggleSeekWave: return L("Waveform seek bar (audio files)")
        case .exportAudio: return L("Export audio as…")
        case .openURL: return L("Open URL…")
        case .searchSubtitles: return L("Search online subtitles…")
        case .toggleLoop: return L("Loop")
        case .lockAspect: return L("Lock window aspect ratio")
        case .toggleShuffle: return L("Shuffle")
        case .togglePlaylistSide: return L("Move playlist to the other side")
        case .pinPlaylist: return L("Pin playlist")
        case .toggleABLoop: return L("A-B loop")
        case .pictureInPicture: return L("Pin window")
        case .airPlay: return L("AirPlay")
        case .pinInfo: return L("Pin info")
        case .pinControlBar: return L("Pin controls")
        case .videoFit: return L("Fit, fill or stretch the picture")
        case .cycleAspect: return L("Next aspect ratio")
        case .setAspect: return L("Set aspect ratio")
        case .customAspect: return L("Custom aspect ratio…")
        case .resetAspect: return L("Default aspect ratio")
        case .toggleHDRMode: return L("Next picture mode")
        case .zoomIn: return L("Bigger (window, then zoom)")
        case .zoomOut: return L("Smaller (zoom, then window)")
        case .zoomReset: return L("Maximize")
        }
    }

    /// Whether the value column means something for this action (greyed out otherwise).
    var takesValue: Bool { [.slower, .faster, .rewind, .advance, .jumpToPercent, .preferredSpeed, .setSpeed, .audioDelayEarlier, .audioDelayLater, .subtitleDelayEarlier, .subtitleDelayLater, .setAspect, .windowScale].contains(self) }

    /// Value shown for actions that don't take one, and the starting value for those that do.
    var defaultValue: Double {
        switch self {
        case .slower: return 0.1
        case .faster: return 0.2
        case .rewind, .advance: return 10
        case .resetSpeed, .setSpeed, .windowScale: return 1
        case .setAspect: return 16.0 / 9
        case .preferredSpeed: return 2
        case .jumpToPercent: return 50
        case .audioDelayEarlier, .audioDelayLater, .subtitleDelayEarlier, .subtitleDelayLater: return 0.1
        default: return 0
        }
    }

    var unit: String {
        switch self {
        case .rewind, .advance, .audioDelayEarlier, .audioDelayLater, .subtitleDelayEarlier, .subtitleDelayLater: return "s"
        case .slower, .faster, .preferredSpeed, .resetSpeed, .setSpeed, .windowScale: return "×"
        case .setAspect: return ":1"
        case .jumpToPercent: return "%"
        default: return ""
        }
    }

    /// The commands that act on the app, not on a player window: they work with no video open.
    var isAppLevel: Bool { [.openFile, .openInNewWindow, .openMostRecent, .showHelp, .newRecording, .openURL, .checkForUpdates, .showLibrary].contains(self) }

    /// The commands that came with 0.4.0 (the saved-table migration to version 4 adds exactly these).
    var addedIn040: Bool { [.cycleAudioTrack, .audioDelayEarlier, .audioDelayLater, .resetAudioDelay, .subtitleDelayEarlier, .subtitleDelayLater, .resetSubtitleDelay, .nextChapter, .previousChapter, .screenshot, .openURL, .searchSubtitles, .toggleLoop, .toggleABLoop, .pictureInPicture, .airPlay, .pinInfo, .pinControlBar].contains(self) }

    /// The commands that came with 0.4.1 (the saved-table migration to version 6 adds these).
    var addedIn041: Bool { self == .videoFit }

    /// Subtitle size (a blind user's report, 2026-12-11; the saved-table migration to version 7 adds these).
    var addedIn0410: Bool { [.subtitlesLarger, .subtitlesSmaller, .resetSubtitleSize, .cycleSubtitles].contains(self) }

    /// Aspect ratio overrides (owner asked 2026-12-11; the saved-table migration to version 8 adds these).
    var addedIn0411: Bool { [.cycleAspect, .setAspect, .customAspect, .resetAspect].contains(self) }

    /// Vivid HDR (owner asked 2026-12-11; the saved-table migration to version 9 adds it).
    var addedInVivid: Bool { self == .toggleHDRMode }

    /// Keyboard window size and picture zoom, as pinch does (owner 2026-12-12; the migration to version 11 adds them).
    var addedInZoom: Bool { [.zoomIn, .zoomOut, .zoomReset].contains(self) }
    /// Save Video As… (owner 2026-12-13): a web video's saved copy, kept wherever the user chooses.
    var addedInSaveVideo: Bool { self == .saveWebVideo }
    /// Edit Audio and Export Audio As… for a sound-only file (owner 2026-12-13).
    var addedInAudioEdit: Bool { self == .editAudio || self == .exportAudio }
    /// The seek bar as a waveform for audio files (owner 2026-12-13): no key, also ⌥-click on the bar.
    var addedInSeekWave: Bool { self == .toggleSeekWave }

    /// View › Library (the migration to version 16 adds it).
    var addedInLibrary: Bool { self == .showLibrary }
    /// Video › Rotate Clockwise / Counterclockwise (the migration to version 17 adds them).
    var addedInRotate: Bool { self == .rotateRight || self == .rotateLeft }
    var addedInPinPlaylist: Bool { self == .pinPlaylist }
    var addedInShuffle: Bool { self == .toggleShuffle || self == .togglePlaylistSide }
    var addedInPercent: Bool { self == .jumpToPercent || self == .openInNewWindow }
    var addedInLockAspect: Bool { self == .lockAspect }
    var addedInFlip: Bool { self == .flipHorizontal || self == .flipVertical }
    /// Subtitles › Search Online Subtitles… again (the migration to version 18 adds it; 0.4.10 to 0.5.5 dropped its rows).
    var addedInOnlineSubs: Bool { self == .searchSubtitles }
    /// View › Actual, Double and Half Size (the migration to version 19 adds them).
    var addedInWindowScale: Bool { self == .windowScale }
    /// View › Ambient Mode (the migration to version 20 adds it).
    var addedInAmbient: Bool { self == .toggleAmbient || self == .toggleAmbientAll }
    /// Subtitles › Second Subtitles on ⇧C (the migration to version 21 takes ⇧C from Next Subtitles, which keeps its menu item).
    var addedInDualSubs: Bool { self == .toggleSecondSubtitles }
    var addedInPictureControls: Bool { self == .togglePictureControls }

    /// The Shortcuts page's headings and the commands under each, in order (owner 2026-12-17: every command listed once, by category,
    /// no adding or removing). A command missing here would show under File.
    static let groups: [(String, [ShortcutAction])] = [
        ("Playback", [.playPause, .rewind, .advance, .jumpToPercent, .nextFrame, .previousFrame, .previousChapter, .nextChapter, .previousVideo, .nextVideo, .toggleShuffle, .toggleLoop, .toggleABLoop]),
        ("Speed", [.faster, .slower, .stepFaster, .stepSlower, .resetSpeed, .preferredSpeed, .setSpeed]),
        ("Sound", [.volumeUp, .volumeDown, .mute, .cycleAudioTrack, .audioDelayEarlier, .audioDelayLater, .resetAudioDelay]),
        ("Subtitles", [.toggleSubtitles, .toggleSecondSubtitles, .cycleSubtitles, .addSubtitleFile, .searchSubtitles, .subtitlesLarger, .subtitlesSmaller, .resetSubtitleSize,
                       .subtitleDelayEarlier, .subtitleDelayLater, .resetSubtitleDelay]),
        ("Picture and window", [.toggleFullScreen, .toggleAmbient, .toggleAmbientAll, .windowScale, .zoomIn, .zoomOut, .zoomReset, .lockAspect, .videoFit, .cycleAspect, .setAspect, .customAspect, .resetAspect,
                                .rotateRight, .rotateLeft, .flipHorizontal, .flipVertical, .toggleHDRMode, .togglePictureControls, .pictureInPicture, .airPlay]),
        ("Panels", [.toggleController, .pinControlBar, .toggleInfo, .pinInfo, .togglePlaylist, .pinPlaylist, .togglePlaylistSide, .showLibrary, .toggleSeekWave]),
        ("File", [.openFile, .openInNewWindow, .openMostRecent, .openURL, .closeWindow, .screenshot, .saveWebVideo, .editAudio, .exportAudio, .newRecording, .checkForUpdates, .showHelp]),
        ("Audio recorder", [.trimRecording, .splitRecording]),
    ]
    static var categories: [String] { groups.map(\.0) }
    /// A heading as shown (literal keys so Tools/extract-strings.py finds them).
    static func heading(_ c: String) -> String {
        switch c {
        case "Playback": return L("Playback")
        case "Speed": return L("Speed")
        case "Sound": return L("Sound")
        case "Subtitles": return L("Subtitles")
        case "Picture and window": return L("Picture and window")
        case "Panels": return L("Panels")
        case "File": return L("File")
        default: return L("Audio recorder")
        }
    }
    var category: String { Self.groups.first { $0.1.contains(self) }?.0 ?? "File" }
    /// Its place under its heading.
    var placeInCategory: Int { Self.groups.first { $0.1.contains(self) }?.1.firstIndex(of: self) ?? 99 }

    /// The commands of the audio recorder window.
    var isRecorder: Bool { self == .trimRecording || self == .splitRecording }
}

/// What a menu item built from the shortcut table does (read back by `PlayerView.validateMenuItem`).
final class Command: NSObject {
    let action: ShortcutAction
    let value: Double
    init(_ action: ShortcutAction, _ value: Double) { self.action = action; self.value = value }
}

struct Shortcut: Codable, Equatable {
    var action: ShortcutAction
    var key: String          // charactersIgnoringModifiers, lowercased; "" = unassigned
    var modifiers: UInt      // device-independent flags (⌘ ⌥ ⌃ ⇧)
    var value: Double

    static let relevantFlags: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    /// The same thing to do, whatever key it is on ("skip forward 5 s" and "skip forward 10 s" are different commands).
    func sameCommand(as o: Shortcut) -> Bool { action == o.action && (!action.takesValue || value == o.value) }

    var label: String {
        guard !key.isEmpty else { return "" }
        let names = [" ": "Space", "\r": "↩", "\t": "⇥", "\u{7f}": "⌫",
                     "\u{f700}": "↑", "\u{f701}": "↓", "\u{f702}": "←", "\u{f703}": "→", "\u{f72c}": "Page Up", "\u{f72d}": "Page Down"]
        return NSEvent.ModifierFlags(rawValue: modifiers).glyphs + (names[key] ?? key.uppercased())
    }
}

extension NSEvent.ModifierFlags {
    /// "⌃⌥⇧⌘", in the order the HIG lists modifiers (Settings key boxes and FFWD Help).
    var glyphs: String {
        (contains(.control) ? "⌃" : "") + (contains(.option) ? "⌥" : "") + (contains(.shift) ? "⇧" : "") + (contains(.command) ? "⌘" : "")
    }
}

/// The picture shapes offered by Video › Aspect Ratio (as VLC and IINA do), and reading a typed one ("16:9", "1.85", "2.39:1").
enum AspectRatio {
    static let presets: [(name: String, ratio: Double)] = [("4:3", 4.0 / 3), ("16:9", 16.0 / 9), ("16:10", 16.0 / 10), ("1.85:1", 1.85), ("2.35:1", 2.35),
                                                          ("2.39:1", 2.39), ("1:1", 1), ("5:4", 5.0 / 4), ("21:9", 21.0 / 9)]
    static func name(_ r: Double) -> String { presets.first { abs($0.ratio - r) < 0.001 }?.name ?? String(format: "%.2f:1", r) }
    static func isPreset(_ r: Double) -> Bool { presets.contains { abs($0.ratio - r) < 0.001 } }
    /// W:H, W/H, WxH or one number (width for a height of 1); nil unless it is a sensible shape.
    static func parse(_ text: String) -> Double? {
        let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let parts = t.split(whereSeparator: { ":/xX÷".contains($0) }).map { Double($0.trimmingCharacters(in: .whitespaces)) }
        var r: Double?
        if parts.count == 1, let w = parts[0] { r = w }
        else if parts.count == 2, let w = parts[0], let h = parts[1], h > 0 { r = w / h }
        guard let r, r.isFinite, r >= 0.2, r <= 10 else { return nil }
        return r
    }
}

/// The user's shortcut table, saved in UserDefaults. Defaults follow the Video Speed Controller layout.
final class Shortcuts {
    static let shared = Shortcuts()
    static let changed = Notification.Name("FFWDShortcutsChanged")

    static let defaults: [Shortcut] = {
        let L = NSEvent.ModifierFlags.self
        let cmd = L.command.rawValue, opt = L.option.rawValue, shift = L.shift.rawValue, ctrl = L.control.rawValue
        func f(_ n: Int) -> String { MainMenu.key(n) }
        func row(_ a: ShortcutAction, _ k: String, _ m: UInt = 0, _ v: Double? = nil) -> Shortcut {
            Shortcut(action: a, key: k, modifiers: m, value: v ?? a.defaultValue)
        }
        return [
            row(.toggleController, "v"), row(.slower, "a"), row(.faster, "s"), row(.rewind, "z"), row(.advance, "x"),
            row(.resetSpeed, "d"), row(.preferredSpeed, "r"), row(.toggleSubtitles, "c"),
            row(.openFile, "o", cmd), row(.openInNewWindow, "o", cmd | opt), row(.openMostRecent, "r", opt), row(.addSubtitleFile, "o", cmd | shift), row(.closeWindow, "w", cmd),
            row(.toggleFullScreen, "f", cmd), row(.toggleFullScreen, "f"),   // owner 2026-12-12: F or ⌘F, not ⌃⌘F
            row(.togglePlaylist, "\\"), row(.togglePlaylist, "l"), row(.toggleInfo, "i"),
            row(.playPause, " "),
            row(.advance, f(NSRightArrowFunctionKey), 0, 5), row(.rewind, f(NSLeftArrowFunctionKey), 0, 5),
            row(.advance, f(NSRightArrowFunctionKey), shift, 1), row(.rewind, f(NSLeftArrowFunctionKey), shift, 1),
            row(.advance, f(NSRightArrowFunctionKey), opt, 30), row(.rewind, f(NSLeftArrowFunctionKey), opt, 30),
            row(.advance, f(NSPageUpFunctionKey), shift, 600), row(.rewind, f(NSPageDownFunctionKey), shift, 600),
            row(.nextFrame, "."), row(.previousFrame, ","),
            row(.stepFaster, "]"), row(.stepSlower, "["), row(.setSpeed, "\u{7f}", 0, 1),
            row(.setSpeed, "1", 0, 1), row(.setSpeed, "2", 0, 2), row(.setSpeed, "3", 0, 3), row(.setSpeed, "4", 0, 4),
            row(.previousVideo, f(NSUpArrowFunctionKey), opt), row(.nextVideo, f(NSDownArrowFunctionKey), opt),
            row(.previousVideo, "q"), row(.nextVideo, "w"),     // owner 2026-12-12
            row(.volumeUp, f(NSUpArrowFunctionKey)), row(.volumeDown, f(NSDownArrowFunctionKey)), row(.mute, "m"),
            row(.showHelp, "?"),
            row(.newRecording, "n", cmd | shift), row(.trimRecording, "t", cmd), row(.splitRecording, "y", cmd),
            row(.cycleAudioTrack, "b"), row(.audioDelayEarlier, "j"), row(.audioDelayLater, "k"), row(.resetAudioDelay, "j", shift),
            row(.subtitleDelayEarlier, "g"), row(.subtitleDelayLater, "h"), row(.resetSubtitleDelay, "g", shift),
            row(.nextChapter, f(NSRightArrowFunctionKey), cmd), row(.previousChapter, f(NSLeftArrowFunctionKey), cmd),
            row(.screenshot, "p"), row(.openURL, "u", cmd), row(.searchSubtitles, "d", cmd | shift),
            row(.toggleLoop, "l", opt), row(.pinPlaylist, "l", shift), row(.toggleABLoop, "a", shift), row(.pictureInPicture, "p", opt), row(.airPlay, "a", opt), row(.pinInfo, "i", shift), row(.pinControlBar, "v", shift),
            row(.videoFit, "f", shift),
            row(.cycleAspect, "e"), row(.resetAspect, ""), row(.customAspect, "")] + AspectRatio.presets.map { row(.setAspect, "", 0, $0.ratio) } + [
            row(.toggleHDRMode, "h", shift), row(.togglePictureControls, "h", opt),
            row(.zoomIn, "=", cmd), row(.zoomOut, "-", cmd), row(.zoomReset, "0", cmd), row(.saveWebVideo, "s", cmd | shift), row(.editAudio, "e", cmd), row(.exportAudio, "e", cmd | shift), row(.toggleSeekWave, ""),
            row(.toggleSecondSubtitles, "c", shift), row(.cycleSubtitles, ""), row(.subtitlesLarger, "="), row(.subtitlesSmaller, "-"), row(.resetSubtitleSize, "0"),
            row(.checkForUpdates, ""),                 // no default key: the row only puts the command in the table, where a key can be added
            row(.showLibrary, "l", cmd),
            row(.rotateRight, "r", cmd | shift), row(.rotateLeft, "l", cmd | shift), row(.flipHorizontal, ""), row(.flipVertical, ""), row(.toggleShuffle, ""), row(.lockAspect, ""), row(.togglePlaylistSide, ""),       // QuickTime Player's keys
            row(.jumpToPercent, "0", opt, 0)] + (1...9).map { row(.jumpToPercent, String($0), opt, Double($0) * 10) } + [      // a user, 2026-12-22
            row(.windowScale, "1", cmd, 1), row(.windowScale, "2", cmd, 2), row(.windowScale, "3", cmd, 0.5),    // owner 2026-12-17
            row(.toggleAmbient, "`"), row(.toggleAmbientAll, "~"),                                                                         // owner 2026-12-17, as in the browser extension
        ]
    }()

    /// Combinations the fixed system items own; the key recorder refuses them.
    static let reserved: Set<String> = {
        let c = NSEvent.ModifierFlags.command.rawValue, o = NSEvent.ModifierFlags.option.rawValue, s = NSEvent.ModifierFlags.shift.rawValue
        return ["\(c)|q", "\(c)|,", "\(c)|h", "\(c | o)|h", "\(c | o)|q", "\(c | o)|w", "\(c)|m", "\(c)|?", "\(c | s)|?",
                "\(c)|s", "\(c)|z", "\(c | s)|z",
                "\(c)|x", "\(c)|c", "\(c)|v", "\(c)|a"]          // Edit › Cut, Copy, Paste, Select All; a saved row that has one stays (the menu wins), the recorder refuses new ones
    }()
    static func isReserved(_ key: String, _ mods: UInt) -> Bool { reserved.contains("\(mods)|\(key)") }

    var items: [Shortcut] {
        didSet {
            if let d = try? JSONEncoder().encode(items) { UserDefaults.standard.set(d, forKey: "shortcuts") }
            NotificationCenter.default.post(name: Shortcuts.changed, object: nil)
        }
    }

    /// The keys the table had of its own before 0.2.10 (plus C and ?, new then). Every other default key was built
    /// into the player until the table took them over.
    /// The table version the last migration step brings a saved table to; a fresh table starts there.
    private static let currentVersion = 27

    private static let tableOnlyKeys: Set<String> = ["v", "a", "s", "z", "x", "d", "r", "c", "?"]

    private init() {
        let ud = UserDefaults.standard
        // read row by row: one row this build can't read is left out, never the whole table reset to defaults (owner 2026-12-21);
        // the file as it was is kept once under shortcutsUnread
        let read = ud.data(forKey: "shortcuts").flatMap { d -> [Shortcut]? in
            guard let r = SafeDecode.each(Shortcut.self, from: d) else { return nil }
            if r.dropped > 0, ud.data(forKey: "shortcutsUnread") == nil { ud.set(d, forKey: "shortcutsUnread") }
            return r.items
        }
        if let saved = read {
            items = saved
            /// One migration: runs once on a table saved below version `v`, then saves it and records `v`.
            func step(_ v: Int, _ f: (inout [Shortcut]) -> Void) {
                guard ud.integer(forKey: "shortcutsVersion") < v else { return }
                var merged = items; f(&merged); items = merged
                if let e = try? JSONEncoder().encode(merged) { ud.set(e, forKey: "shortcuts") }
                ud.set(v, forKey: "shortcutsVersion")
            }
            // 0.2.10 (version 2): every menu command became a row, added once to a table saved before that. A key that
            // used to be built in arrives whenever the key itself is free (0.2.10 itself skipped it if the table had the
            // same command on another key, so Play on P lost Space); one of the table's own older defaults arrives only
            // if its command is missing. A table already at version 2 is left alone: there a free key may be a row the
            // user moved or removed on purpose.
            if ud.integer(forKey: "shortcutsVersion") < 2 {
                var merged = saved
                for def in Shortcuts.defaults where !merged.contains(where: { $0.key == def.key && $0.modifiers == def.modifiers }) {
                    let tableOnly = def.modifiers == 0 && Shortcuts.tableOnlyKeys.contains(def.key)
                    if !tableOnly || !merged.contains(where: { $0.sameCommand(as: def) }) { merged.append(def) }
                }
                items = merged
                if let e = try? JSONEncoder().encode(merged) { ud.set(e, forKey: "shortcuts") }
                ud.set(2, forKey: "shortcutsVersion")
            }
            // 0.3.0 (version 3): the audio recorder's commands, each added once where its key is free
            step(3) { merged in
                for def in Shortcuts.defaults where (def.action == .newRecording || def.action.isRecorder)
                    && !merged.contains(where: { $0.action == def.action || ($0.key == def.key && $0.modifiers == def.modifiers) }) { merged.append(def) }
            }
            // 0.4.0 (version 4): audio track, delays, chapters, screenshot, Open URL: each added once where its key is free
            step(4) { merged in Shortcuts.addNewCommands(to: &merged) }
            // 0.4.0 (version 5, owner: new defaults for everyone): New Audio Recording moves from ⌃⌥⌘N to ⇧⌘N where it still has the old default and ⇧⌘N is free; the 0.4.0
            // commands are added again where missing and their key is free (a table saved by a test build of 0.4.0 stopped at version 4 before the later ones existed).
            // A key the user set themselves stays theirs, and a clash is won by the user's own row.
            step(5) { merged in
                let ctrlOptCmd = NSEvent.ModifierFlags([.control, .option, .command]).rawValue, shiftCmd = NSEvent.ModifierFlags([.shift, .command]).rawValue
                if let i = merged.firstIndex(where: { $0.action == .newRecording && $0.key == "n" && $0.modifiers == ctrlOptCmd }),
                   !merged.contains(where: { $0.key == "n" && $0.modifiers == shiftCmd }) { merged[i].modifiers = shiftCmd }
                Shortcuts.addNewCommands(to: &merged)
            }
            // 0.4.1 (version 6): Fit, Fill or Stretch, added once: on ⇧F where that is free, else with no key
            step(6) { merged in Shortcuts.addNewCommands(to: &merged) { $0.addedIn041 } }
            // 0.4.10 (version 7): subtitle size on = - 0, added once where the keys are free
            step(7) { merged in Shortcuts.addNewCommands(to: &merged) { $0.addedIn0410 } }
            // 0.4.11 (version 8): aspect ratio overrides, added once: E cycles them where that key is free, the rest have no key
            step(8) { merged in Shortcuts.addNewCommands(to: &merged) { $0.addedIn0411 } }
            // Vivid HDR (version 9): its on/off, added once: on ⇧H where that is free, else with no key
            step(9) { merged in Shortcuts.addNewCommands(to: &merged) { $0.addedInVivid } }
            // Version 10 (owner 2026-12-12): full screen moves from ⌃⌘F to ⌘F where it still has the old default and ⌘F is free
            step(10) { merged in
                let ctrlCmd = NSEvent.ModifierFlags([.control, .command]).rawValue, cmdOnly = NSEvent.ModifierFlags.command.rawValue
                if let i = merged.firstIndex(where: { $0.action == .toggleFullScreen && $0.key == "f" && $0.modifiers == ctrlCmd }),
                   !merged.contains(where: { $0.key == "f" && $0.modifiers == cmdOnly }) { merged[i].modifiers = cmdOnly }
            }
            // Version 11 (owner 2026-12-12): ⌘= ⌘- ⌘0 for window size and picture zoom, added once where the keys are free
            step(11) { merged in Shortcuts.addNewCommands(to: &merged) { $0.addedInZoom } }
            // Version 12 (owner 2026-12-12): Q and W for Previous and Next Video, added beside the user's own rows where the keys are free
            step(12) { merged in
                for def in Shortcuts.defaults where (def.key == "q" || def.key == "w") && def.modifiers == 0
                    && !merged.contains(where: { $0.key == def.key && $0.modifiers == 0 }) { merged.append(def) }
            }
            // Version 13 (owner 2026-12-13): Save Video As…, added once: on ⇧⌘S where that is free, else with no key
            step(13) { merged in Shortcuts.addNewCommands(to: &merged) { $0.addedInSaveVideo } }
            // Version 14 (owner 2026-12-13): Edit Audio on ⌘E and Export Audio As… on ⇧⌘E, added once where the keys are free
            step(14) { merged in Shortcuts.addNewCommands(to: &merged) { $0.addedInAudioEdit } }
            // Version 15 (owner 2026-12-13): Waveform Seek Bar, added once with no key
            step(15) { merged in Shortcuts.addNewCommands(to: &merged) { $0.addedInSeekWave } }
            // Version 16: View › Library, added once: on ⌘L where that is free, else with no key
            step(16) { merged in Shortcuts.addNewCommands(to: &merged) { $0.addedInLibrary } }
            // Version 17 (owner 2026-12-13): Rotate Clockwise and Counterclockwise, on ⇧⌘R and ⇧⌘L where those are free
            step(17) { merged in Shortcuts.addNewCommands(to: &merged) { $0.addedInRotate } }
            // Version 18 (owner 2026-12-15): Search Online Subtitles… back, on ⇧⌘D where that is free, else with no key
            step(18) { merged in Shortcuts.addNewCommands(to: &merged) { $0.addedInOnlineSubs } }
            // Version 19 (owner 2026-12-17): Actual, Double and Half Size on ⌘1 ⌘2 ⌘3, added once where the keys are free
            step(19) { merged in Shortcuts.addNewCommands(to: &merged) { $0.addedInWindowScale } }
            // Version 20 (owner 2026-12-17): Ambient Mode on ` where that is free
            step(20) { merged in Shortcuts.addNewCommands(to: &merged) { $0.addedInAmbient } }
            // Version 21 (owner 2026-12-19): ⇧C turns the second subtitle track on and off; Next Subtitles keeps its item, keyless
            step(21) { merged in
                let shift = NSEvent.ModifierFlags.shift.rawValue
                let optL = merged.contains { $0.key == "l" && $0.modifiers == NSEvent.ModifierFlags.option.rawValue }
                for i in merged.indices where merged[i].action == .cycleSubtitles && merged[i].key == "c" && merged[i].modifiers == shift && !optL { merged[i].key = "l"; merged[i].modifiers = NSEvent.ModifierFlags.option.rawValue }
                Shortcuts.addNewCommands(to: &merged) { $0.addedInDualSubs }   // ⇧C still taken: the new command comes keyless
            }
            step(22) { merged in       // a separate step: test builds already at 21 never got it
                merged.removeAll { $0.action == .togglePictureControls && $0.key.isEmpty }
                Shortcuts.addNewCommands(to: &merged) { $0.addedInPictureControls }
            }
            // Version 23 (owner 2026-12-20): Flip Horizontally and Vertically, added once with no key
            step(23) { merged in Shortcuts.addNewCommands(to: &merged) { $0.addedInFlip } }
            // Version 24 (owner 2026-12-20): Shuffle, added once with no key
            step(24) { merged in Shortcuts.addNewCommands(to: &merged) { $0.addedInShuffle } }
            // Version 25 (owner 2026-12-20): ⇧L pins the playlist; Loop keeps its item, keyless, where it still had ⇧L
            step(25) { merged in
                let shift = NSEvent.ModifierFlags.shift.rawValue
                let optL = merged.contains { $0.key == "l" && $0.modifiers == NSEvent.ModifierFlags.option.rawValue }
                for i in merged.indices where merged[i].action == .toggleLoop && merged[i].key == "l" && merged[i].modifiers == shift && !optL { merged[i].key = "l"; merged[i].modifiers = NSEvent.ModifierFlags.option.rawValue }
                Shortcuts.addNewCommands(to: &merged) { $0.addedInPinPlaylist }
            }
            // Version 26 (issue 23, owner 2026-12-21): Lock Window Aspect Ratio, added once with no key
            step(26) { merged in Shortcuts.addNewCommands(to: &merged) { $0.addedInLockAspect } }
            // Version 27 (a user, 2026-12-22): ⌥0 to ⌥9 jump to a percentage, ⌥⌘O opens in a new window, each where its key is free
            step(27) { merged in Shortcuts.addNewCommands(to: &merged) { $0.addedInPercent } }
        } else {
            items = Shortcuts.defaults
            ud.set(Self.currentVersion, forKey: "shortcutsVersion")
        }
        // the Shortcuts page lists every command and has no Add button (owner 2026-12-17): one the user removed before comes back keyless
        let full = Shortcuts.complete(items)
        if full != items { items = full }
    }

    /// The table with a keyless row for each command it lacks, at that command's default value.
    static func complete(_ t: [Shortcut]) -> [Shortcut] {
        var t = t
        for a in ShortcutAction.allCases where !t.contains(where: { $0.action == a }) {
            t.append(Shortcut(action: a, key: "", modifiers: 0, value: Shortcuts.defaults.first { $0.action == a }?.value ?? a.defaultValue))
        }
        return t
    }

    /// The 0.4.0 commands the table lacks: with their default key where it is free, else as a row with no key (the user's own key
    /// wins the clash, and the command still shows in Settings and the menu, ready to be given a key).
    static func addNewCommands(to table: inout [Shortcut], which: (ShortcutAction) -> Bool = { $0.addedIn040 }) {
        for def in Shortcuts.defaults where which(def.action) && !table.contains(where: { $0.sameCommand(as: def) }) {
            if table.contains(where: { $0.key == def.key && $0.modifiers == def.modifiers }) { var d = def; d.key = ""; d.modifiers = 0; table.append(d) }
            else { table.append(def) }
        }
    }

    /// Which command a row means right now. With a playlist showing, the keys for volume switch videos and
    /// the keys for previous/next video set the volume; with a single video the video keys are volume too.
    /// Only the arrow rows swap; letter keys such as Q and W always mean what they say.
    static func effective(_ row: Shortcut, playlist: Bool, visible: Bool) -> ShortcutAction {
        let a = row.action
        guard row.key == MainMenu.key(NSUpArrowFunctionKey) || row.key == MainMenu.key(NSDownArrowFunctionKey) else { return a }
        if !playlist {
            switch a {
            case .previousVideo: return .volumeUp
            case .nextVideo: return .volumeDown
            default: return a
            }
        }
        guard visible else { return a }
        switch a {
        case .volumeUp: return .previousVideo
        case .previousVideo: return .volumeUp
        case .volumeDown: return .nextVideo
        case .nextVideo: return .volumeDown
        default: return a
        }
    }

    /// Menu and Help wording for a command.
    static func title(_ a: ShortcutAction, _ v: Double, key: String = "") -> String {
        func secs(_ n: Double) -> String {
            n >= 60 && n.truncatingRemainder(dividingBy: 60) == 0 ? String(format: L("%g Minute%@"), n / 60, n == 60 ? "" : "s")
                                                                  : String(format: L("%g Second%@"), n, n == 1 ? "" : "s")
        }
        switch a {
        case .slower: return String(format: L("Decrease Speed by %g×"), v)
        case .faster: return String(format: L("Increase Speed by %g×"), v)
        case .rewind: return String(format: L("Skip Back %@"), secs(v))
        case .advance: return String(format: L("Skip Forward %@"), secs(v))
        case .preferredSpeed: return String(format: L("Preferred Speed (%g×)"), v)
        case .resetSpeed: return L("Reset Speed")
        case .setSpeed: return v == 1 && key == "\u{7f}" ? L("Normal Speed") : String(format: L("%g×"), v)
        case .toggleController: return L("Hide Controls")
        case .toggleSubtitles: return L("Show/Hide Subtitles")
        case .playPause: return L("Play")
        case .mute: return L("Mute")
        case .openFile: return L("Open…")
        case .openInNewWindow: return L("Open in New Window…")
        case .jumpToPercent: return v == 0 ? L("Jump to the Start") : String(format: L("Jump to %g%%"), v)
        case .openMostRecent: return L("Open Most Recent")
        case .addSubtitleFile: return L("Add Subtitle File…")
        case .closeWindow: return L("Close")
        case .toggleFullScreen: return L("Enter Full Screen")
        case .togglePlaylist: return L("Show Playlist")
        case .toggleInfo: return L("Show Info")
        case .nextFrame: return L("Next Frame")
        case .previousFrame: return L("Previous Frame")
        case .stepFaster: return L("Faster")
        case .stepSlower: return L("Slower")
        case .previousVideo: return L("Previous Video")
        case .nextVideo: return L("Next Video")
        case .volumeUp: return L("Volume Up")
        case .volumeDown: return L("Volume Down")
        case .showHelp: return L("FFWD Help")
        case .newRecording: return L("New Audio Recording")
        case .trimRecording: return L("Trim to Selection")
        case .splitRecording: return L("Split at Playhead")
        case .cycleAudioTrack: return L("Next Audio Track")
        case .audioDelayEarlier: return String(format: L("Audio Earlier by %g Seconds"), v)
        case .audioDelayLater: return String(format: L("Audio Later by %g Seconds"), v)
        case .resetAudioDelay: return L("Reset Audio Delay")
        case .subtitleDelayEarlier: return String(format: L("Subtitles Earlier by %g Seconds"), v)
        case .subtitleDelayLater: return String(format: L("Subtitles Later by %g Seconds"), v)
        case .resetSubtitleDelay: return L("Reset Subtitle Delay")
        case .cycleSubtitles: return L("Next Subtitles")
        case .toggleSecondSubtitles: return L("Second Subtitles")
        case .togglePictureControls: return L("Picture Controls")
        case .subtitlesLarger: return L("Larger Subtitles")
        case .subtitlesSmaller: return L("Smaller Subtitles")
        case .resetSubtitleSize: return L("Default Subtitle Size")
        case .nextChapter: return L("Next Chapter")
        case .previousChapter: return L("Previous Chapter")
        case .screenshot: return L("Save Screenshot")
        case .saveWebVideo: return L("Save Video As…")
        case .editAudio: return L("Edit Audio…")
        case .toggleSeekWave: return L("Waveform Seek Bar")
        case .exportAudio: return L("Export Audio As…")
        case .openURL: return L("Open URL…")
        case .searchSubtitles: return L("Search Online Subtitles…")
        case .toggleLoop: return L("Loop")
        case .lockAspect: return L("Lock Window Aspect Ratio")
        case .toggleShuffle: return L("Shuffle")
        case .pinPlaylist: return L("Pin Playlist")
        case .togglePlaylistSide: return PlaylistSide.right ? L("Move Playlist to the Left") : L("Move Playlist to the Right")
        case .toggleABLoop: return L("Set Loop Start (A)")
        case .pictureInPicture: return L("Pin Window")
        case .airPlay: return L("AirPlay…")
        case .pinInfo: return L("Pin Info")
        case .pinControlBar: return L("Pin Controls")
        case .videoFit: return L("Picture: Fit")
        case .toggleHDRMode: return L("Next Picture Mode")
        case .zoomIn: return L("Bigger")
        case .zoomOut: return L("Smaller")
        case .zoomReset: return L("Maximize")
        case .cycleAspect: return L("Next Aspect Ratio")
        case .setAspect: return AspectRatio.name(v)
        case .windowScale: return v == 1 ? L("Actual Size") : v == 2 ? L("Double Size") : v == 0.5 ? L("Half Size") : String(format: L("Size %@×"), String(format: "%g", v))
        case .customAspect: return L("Custom Aspect Ratio…")
        case .resetAspect: return L("Default Aspect Ratio")
        case .checkForUpdates: return L("Check for Updates…")
        case .showLibrary: return L("Library")
        case .flipHorizontal: return L("Flip Horizontally")
        case .flipVertical: return L("Flip Vertically")
        case .rotateRight: return L("Rotate Clockwise")
        case .rotateLeft: return L("Rotate Counterclockwise")
        case .toggleAmbient: return L("Ambient Mode")
        case .toggleAmbientAll: return L("Ambient Mode on All Screens")
        }
    }

    func match(_ e: NSEvent) -> Shortcut? {
        guard let k = e.charactersIgnoringModifiers?.lowercased(), !k.isEmpty else { return nil }
        let m = Shortcuts.normalized(k, e.modifierFlags.intersection(Shortcut.relevantFlags).rawValue)
        // A shifted letter arrives as its uppercase form; compare lowercased with shift kept in the flags.
        // a command this build leaves out (Search Online Subtitles without FFWD's key) never takes a key
        let on = OpenSubtitles.enabled
        return items.first { $0.key == k && $0.modifiers == m && (on || $0.action != .searchSubtitles) }
    }

    /// Shift is part of a symbol typed with it (? needs ⇧ on a US keyboard), so it isn't kept as a modifier.
    static func normalized(_ key: String, _ mods: UInt) -> UInt {
        guard key.count == 1, let u = key.unicodeScalars.first, u.value > 32, u.value < 127,
              !CharacterSet.alphanumerics.contains(u) else { return mods }
        return mods & ~NSEvent.ModifierFlags.shift.rawValue
    }
}

// MARK: - Settings window

/// A toolbar-style tab controller that tells Settings when the page changed, so the window can resize.
private final class SettingsTabs: NSTabViewController {
    var onSelect: (() -> Void)?
    /// A short cross-fade between pages (with the window growing or shrinking to fit, see `fitSelectedTab`), only while the window is
    /// on screen and Reduce Motion is off.
    static var animates: Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    override func tabView(_ tabView: NSTabView, willSelect tabViewItem: NSTabViewItem?) {
        transitionOptions = []                   // owner: page switches must be instant (the cross-fade ran ~0.4 s and felt slow)
        super.tabView(tabView, willSelect: tabViewItem)
    }
    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        onSelect?()
    }
}

final class FlippedClip: NSClipView { override var isFlipped: Bool { true } }

final class SettingsWindowController: NSWindowController, NSToolbarDelegate {
    static let shared = SettingsWindowController()
    private let list = NSStackView()
    private let scroll = NSScrollView()
    private let search = NSSearchField()
    private let noMatch = NSTextField(labelWithString: "")
    private var scrollHeight: NSLayoutConstraint!
    private var shortcutsOverhead: CGFloat?
    private let tabs = SettingsTabs()
    private let generalVC = NSViewController(), shortcutsVC = NSViewController(), subtitlesVC = NSViewController(), addOnsVC = NSViewController(), appearanceVC = NSViewController()
    private let addOns = AddOnsPane()
    private let appearance = AppearancePane()
    private let general = GeneralPane()
    private let subtitles = SubtitlesPane()
    private static let width: CGFloat = 570
    private var rows: [ShortcutRow] = []
    private var shownItems: [Shortcut] = []                   // the table the rows show once all are made (see pageChanged)
    private var shortcutsShown = false                       // the Shortcuts page builds its rows the first time it is looked at

    private init() {
        let win = SettingsWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 420), styleMask: [.titled, .closable],
                           backing: .buffered, defer: false)
        super.init(window: win)
        generalVC.view = Self.scrolled(general.view)
        subtitlesVC.view = Self.scrolled(subtitles.view)
        addOnsVC.view = Self.scrolled(addOns.view)
        appearanceVC.view = Self.scrolled(appearance.view)
        for vc in [generalVC, subtitlesVC, addOnsVC, appearanceVC] { vc.preferredContentSize = NSSize(width: Self.width, height: Self.pageHeight(nil)) }
        shortcutsVC.view = buildContent()
        tabs.tabStyle = .unspecified              // the page buttons sit in the title bar instead (owner: the tall toolbar looked bad)
        for (vc, label, symbol) in [(generalVC, L("General"), "gearshape"), (shortcutsVC, L("Shortcuts"), "keyboard"), (subtitlesVC, L("Subtitles"), "captions.bubble"), (addOnsVC, L("Add-ons"), "puzzlepiece.extension"), (appearanceVC, L("Audio/Visual"), "slider.horizontal.3")] {
            let item = NSTabViewItem(viewController: vc)
            item.label = label
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            tabs.addTabViewItem(item)
        }
        win.contentViewController = tabs
        // one compact row: the traffic lights, then three wide buttons, each a small symbol beside its name, in the title bar's middle
        pages.segmentCount = 5; pages.trackingMode = .selectOne; pages.target = self; pages.action = #selector(pagePicked)
        // small size, names only (349 pt): a centred toolbar item needs room on both sides of the traffic lights in the 570-pt window
        pages.controlSize = .small; pages.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        let sym = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
        for (i, (label, symbol)) in [(L("General"), "gearshape"), (L("Shortcuts"), "keyboard"), (L("Subtitles"), "captions.bubble"), (L("Add-ons"), "puzzlepiece.extension"), (L("Audio/Visual"), "slider.horizontal.3")].enumerated() {
            pages.setLabel(label, forSegment: i)
            _ = (symbol, sym); pages.setWidth(0, forSegment: i)                        // names only: with symbols the centred row needs 434 pt
                                                                                   // and went into the toolbar's » menu at 570 pt (owner 2026-12-18)      // each sized to its name (five no longer fit at 110 pt)
        }
        pages.selectedSegment = 0
        let bar = NSToolbar(identifier: "SettingsPages"); bar.delegate = self; bar.displayMode = .iconOnly; bar.allowsUserCustomization = false
        bar.centeredItemIdentifier = Self.pagesItem
        win.toolbar = bar; win.toolbarStyle = .unifiedCompact; win.titleVisibility = .hidden
        win.center()
        win.initialFirstResponder = nil
        tabs.onSelect = { [weak self] in self?.pageChanged() }
        pageChanged()
    }

    /// The General page's per-type button titles (harnesses: they are filled in off the main thread after the window shows).
    var generalButtonTitles: [String] { general.buttonTitles }
    var generalPaneForTest: GeneralPane { general }
    var subtitlesPaneForTest: SubtitlesPane { subtitles }

    private func pageChanged() {
        let page = tabs.selectedTabViewItemIndex
        if page == 1 {
            shortcutsShown = true
            if rows.count == shownItems.count, shownItems == Shortcuts.shared.items { fitSelectedTab(); return }   // nothing changed since it was last shown: no relabelling or layout (about 60 ms for 100 rows)
            reload()
        } else if page == 0 { general.refresh() } else if page == 2 { subtitles.sync() } else if page == 3 { addOns.refresh() } else if page == 4 { appearance.sync() }
        fitSelectedTab()
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        if !fitting { lastFitted = 0; fitSelectedTab() }            // a close mid-animation may have left the frame between two heights
        if tabs.selectedTabViewItemIndex == 0 { general.refresh() }       // another app may have changed a default meanwhile
        if !shortcutsShown { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in guard let self, !self.shortcutsShown else { return }; self.shortcutsShown = true; self.reload() } }   // rows built a few at a time before they are needed
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 0 = General, 1 = Shortcuts, 2 = Subtitles, 3 = Add-ons, 4 = Audio/Visual.
    /// ← and → (owner 2026-12-13): the page before or after, stopping at the ends. Reached only when nothing in the page used the
    /// key: a text field, a slider, a menu or a key box being recorded keeps its arrows.
    func step(page by: Int) {
        let n = tabs.selectedTabViewItemIndex + by
        if n >= 0, n < tabs.tabViewItems.count { select(tab: n) }
    }
    /// ↑ ↓, Page Up and Down, Home and End scroll the page shown (owner, 2026-12-22), as ← → switch pages.
    enum Move: UInt16 { case up = 126, down = 125, pageUp = 116, pageDown = 121, home = 115, end = 119 }
    private var scrollGoal: (view: NSScrollView, y: CGFloat, until: CFTimeInterval)?
    private var pageScroll: NSScrollView? {
        let page = tabs.selectedTabViewItemIndex
        if page == 1 { return scroll }
        guard tabs.tabViewItems.indices.contains(page) else { return nil }
        return tabs.tabViewItems[page].viewController?.view.subviews.lazy.compactMap { $0 as? NSScrollView }.first
    }
    func scroll(_ m: Move) {
        guard let sv = pageScroll, let doc = sv.documentView else { return }
        let clip = sv.contentView, now = CACurrentMediaTime(), page = clip.bounds.height
        // a held key goes on from where the last step is heading, not from where the picture is
        let from = scrollGoal.flatMap { $0.view === sv && now < $0.until ? $0.y : nil } ?? clip.bounds.minY
        var to = clip.bounds
        switch m {
        case .up: to.origin.y = from - 48
        case .down: to.origin.y = from + 48
        case .pageUp: to.origin.y = from - (page - 48)
        case .pageDown: to.origin.y = from + (page - 48)
        case .home: to.origin.y = -10_000
        case .end: to.origin.y = doc.frame.height
        }
        let y = clip.constrainBoundsRect(to).minY, t = 0.12
        guard y != clip.bounds.minY || y != from else { return }
        scrollGoal = (sv, y, now + t)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y)); sv.reflectScrolledClipView(clip); return
        }
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = t; c.timingFunction = CAMediaTimingFunction(name: .easeOut)
            clip.animator().setBoundsOrigin(NSPoint(x: clip.bounds.minX, y: y)); sv.reflectScrolledClipView(clip)
        })
    }
    var scrollYForTest: CGFloat { pageScroll?.contentView.bounds.minY ?? -1 }
    var pageForTest: Int { tabs.selectedTabViewItemIndex }
    var showsAppearance: Bool { let i = tabs.selectedTabViewItemIndex; return tabs.tabViewItems.indices.contains(i) && tabs.tabViewItems[i].viewController === appearanceVC }
    func select(tab: Int) { tabs.selectedTabViewItemIndex = tab; pages.selectedSegment = tab; pageChanged() }
    @objc private func pagePicked() { tabs.selectedTabViewItemIndex = pages.selectedSegment }   // the tab controller then calls pageChanged
    private let pages = NSSegmentedControl()
    private static let pagesItem = NSToolbarItem.Identifier("pages")

    private var lastFitted: CGFloat = 0
    private var fitting = false
    /// The window is as tall as the selected page needs, with its top edge staying put.
    private func fitSelectedTab() {
        guard let w = window else { return }
        let h = Self.pageHeight(w.screen)                         // one height for every page: switching never resizes the window
        guard h > 0, lastFitted != h else { return }
        var f = w.frame
        let newH = w.frameRect(forContentRect: NSRect(x: 0, y: 0, width: Self.width, height: h)).height
        f.origin.y += f.height - newH
        f.size = NSSize(width: f.width, height: newH)
        if w.isVisible, SettingsTabs.animates {
            fitting = true                          // recorded as done only when the animation has run out (or was cut short)
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.22; $0.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut); w.animator().setFrame(f, display: true) },
                                                 completionHandler: { [weak self] in self?.fitting = false; self?.lastFitted = h })
        } else { lastFitted = h; w.setFrame(f, display: true) }
    }

    /// Every page is this tall: up to 680 pt (Add-ons with its six rows fits without scrolling), less on a short screen; a longer page scrolls inside it.
    static func pageHeight(_ s: NSScreen?) -> CGFloat { max(360, min(680, ((s ?? NSScreen.main)?.visibleFrame.height ?? 800) - 140)) }

    /// A page in a scroll view as wide as the window and `pageHeight` tall.
    private static func scrolled(_ page: NSView) -> NSView {
        // measured at the window's width: unconstrained, wrapping labels fit as tall narrow columns and the page came out far
        // taller than its content (owner 2026-12-12: an enormous scroll to nowhere on Add-ons)
        page.translatesAutoresizingMaskIntoConstraints = false
        let wc = page.widthAnchor.constraint(equalToConstant: width); wc.isActive = true
        page.layoutSubtreeIfNeeded()
        let fs = page.fittingSize
        wc.isActive = false
        let doc = FlippedView(frame: NSRect(x: 0, y: 0, width: width, height: fs.height))
        page.translatesAutoresizingMaskIntoConstraints = true
        page.frame = doc.bounds; page.autoresizingMask = [.width]
        doc.addSubview(page)
        let sv = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: pageHeight(nil)))
        sv.drawsBackground = false; sv.hasVerticalScroller = true; sv.autohidesScrollers = true
        sv.documentView = doc
        sv.autoresizingMask = [.width, .height]
        let box = NSView(frame: sv.frame); box.addSubview(sv)
        return box
    }

    private func buildContent() -> NSView {
        let root = NSView()
        typealias S = SettingsStyle
        let hint = S.inset(S.hint(L("Every command, by kind. Click a key box, then press the key (with modifiers if you like). Esc cancels. ⌫ clears the box; press it again to use ⌫ itself."), width: S.width - 8))

        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 0                                        // rows of one card touch; the gaps between cards are set in `shapeList`
        list.translatesAutoresizingMaskIntoConstraints = false
        // flipped (owner 2026-12-17: the list scrolled out of sight): unflipped, the list grew down into negative y and
        // every "scroll to y" below (the kept place, the top) pointed past it until the next wheel turn
        scroll.contentView = FlippedClip()
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = list
        noMatch.textColor = .secondaryLabelColor; noMatch.alignment = .center; noMatch.isHidden = true
        noMatch.translatesAutoresizingMaskIntoConstraints = false; scroll.addSubview(noMatch)
        NSLayoutConstraint.activate([noMatch.centerXAnchor.constraint(equalTo: scroll.centerXAnchor), noMatch.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 40)])
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scrollHeight = scroll.heightAnchor.constraint(equalToConstant: 400)
        NSLayoutConstraint.activate([
            list.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            list.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            scroll.widthAnchor.constraint(equalToConstant: 530), scrollHeight,
        ])

        let restore = NSButton(title: L("Restore Defaults"), target: self, action: #selector(restoreDefaults))
        let buttons = NSStackView(views: [restore])
        buttons.spacing = 8

        search.placeholderString = L("Search shortcuts"); search.target = self; search.action = #selector(filterChanged)
        search.sendsSearchStringImmediately = true; search.widthAnchor.constraint(equalToConstant: 530).isActive = true
        search.delegate = self
        let stack = NSStackView(views: [hint, search, scroll, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.setCustomSpacing(16, after: search)
        stack.setHuggingPriority(.required, for: .vertical); stack.distribution = .fill
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor),
        ])
        return root
    }

    /// Makes the rows match the table. Existing rows are re-labelled; missing ones are made, the first screenful at
    /// once and the rest a few per turn of the run loop, so the page shows without a pause.
    func reload() {
        guard shortcutsShown else { return }
        let items = Shortcuts.shared.items
        let rowsRemoved = rows.count > items.count
        while rows.count > items.count { rows.removeLast().removeFromSuperview() }
        for (i, r) in rows.enumerated() { r.show(index: i, items[i]) }
        var budget = 3                                          // a row's first layout costs ~35 ms on macOS 27: a few per turn of the run loop, never a hang
        while rows.count < items.count, budget > 0 {
            let r = ShortcutRow(index: rows.count, shortcut: items[rows.count]) { [weak self] in self?.reload() }
            rows.append(r); budget -= 1
        }
        arrange(items)
        let keep = scroll.contentView.bounds.origin.y          // editing a row must not jump the list
        // the list scrolls; the window grows with it up to 520 pt or what the screen can hold
        // the list fills what the fixed page height leaves under the heading and buttons
        if shortcutsOverhead == nil { shortcutsVC.view.layoutSubtreeIfNeeded(); shortcutsOverhead = shortcutsVC.view.fittingSize.height - scrollHeight.constant }
        let cap = max(120, Self.pageHeight(window?.screen) - (shortcutsOverhead ?? 140))
        if rowsRemoved || abs(scrollHeight.constant - cap) > 0.5 {          // not full height yet: measure
            list.layoutSubtreeIfNeeded()
            scrollHeight.constant = cap
            shortcutsVC.view.layoutSubtreeIfNeeded()
            shortcutsVC.preferredContentSize = NSSize(width: Self.width, height: Self.pageHeight(window?.screen))   // the same as the other pages, or the tab controller animates a resize
            fitSelectedTab()
        } else { list.layoutSubtreeIfNeeded() }                  // already at full height: more rows change nothing, so no sizing pass
        applyFilter()
        list.layoutSubtreeIfNeeded()                            // the gaps between cards are part of the height
        let maxY = max(0, list.frame.height - scrollHeight.constant)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(keep, maxY)))
        scroll.reflectScrolledClipView(scroll.contentView)
        if rows.count < items.count { DispatchQueue.main.async { [weak self] in self?.reload() } } else { shownItems = items }
    }

    /// The rows under their category headings, each category in the order of the commands' cases, then the table's order. Rows are
    /// only moved, never made again; nothing moves when the order is already right (every key edit comes through here).
    private var headings: [String: NSTextField] = [:]
    private func arrange(_ items: [Shortcut]) {
        var views: [NSView] = []
        for cat in ShortcutAction.categories {
            let mine = rows.indices.filter { items.indices.contains($0) && items[$0].action.category == cat }
                .sorted { (items[$0].action.placeInCategory, $0) < (items[$1].action.placeInCategory, $1) }
            guard !mine.isEmpty else { continue }
            let h = headings[cat] ?? {
                let t = SettingsStyle.headingLabel(ShortcutAction.heading(cat))
                headings[cat] = t; return t
            }()
            views.append(h); views += mine.map { rows[$0] }
        }
        guard views != list.arrangedSubviews else { return }
        for v in list.arrangedSubviews where !views.contains(v) { list.removeArrangedSubview(v); v.removeFromSuperview() }
        for (i, v) in views.enumerated() where list.arrangedSubviews.firstIndex(of: v) != i {
            if v.superview === list { list.removeArrangedSubview(v) }
            list.insertArrangedSubview(v, at: i)
        }
    }

    /// Each category's rows as one card: rounded at its first and last shown row, 24 pt to the next heading, 8 under a heading.
    private func shapeList() {
        var group: [ShortcutRow] = []
        func close() {
            let shown = group.filter { !$0.isHidden }
            for r in group {
                r.place = (r === shown.first, r === shown.last)
                list.setCustomSpacing(r === shown.last ? 24 : 0, after: r)
            }
            group = []
        }
        for v in list.arrangedSubviews {
            if let r = v as? ShortcutRow { group.append(r) } else { close(); list.setCustomSpacing(8, after: v) }
        }
        close()
    }

    /// Hides the rows whose command, value or key doesn't contain every word typed (case and accents ignored); empty shows all.
    @objc private func filterChanged() { applyFilter(); list.layoutSubtreeIfNeeded(); scroll.contentView.scroll(to: .zero); scroll.reflectScrolledClipView(scroll.contentView) }
    private func applyFilter() {
        let words = search.stringValue.split(separator: " ").map(String.init)
        let items = Shortcuts.shared.items, on = OpenSubtitles.enabled
        for (i, r) in rows.enumerated() where items.indices.contains(i) {
            let s = items[i], text = Shortcuts.title(s.action, s.value) + " " + s.label
            // a command this build leaves out (Search Online Subtitles without FFWD's key) keeps its row in the table, unshown
            let hide = (!on && s.action == .searchSubtitles) || !words.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            if r.isHidden != hide { r.isHidden = hide }
        }
        for (cat, h) in headings {
            let none = !rows.indices.contains { items.indices.contains($0) && items[$0].action.category == cat && !rows[$0].isHidden }
            if h.isHidden != none { h.isHidden = none }
        }
        // a search that matches nothing says so instead of leaving an empty page (HIG audit 2026-12-17)
        let empty = !words.isEmpty && headings.values.allSatisfy(\.isHidden)
        if empty { noMatch.stringValue = String(format: L("No shortcuts match “%@”"), search.stringValue) }
        if noMatch.isHidden == empty { noMatch.isHidden = !empty }
        shapeList()
    }

    /// Asks first: it puts back every key and number at once, with no undo (HIG audit 2026-12-17).
    @objc private func restoreDefaults() {
        guard let w = window else { return }
        let a = NSAlert()
        a.messageText = L("Restore all shortcuts to their defaults?")
        a.informativeText = L("Every key and number you changed goes back to how FFWD came.")
        a.addButton(withTitle: L("Restore Defaults")); a.addButton(withTitle: L("Cancel"))
        a.beginSheetModal(for: w) { [weak self] r in
            guard let self, r == .alertFirstButtonReturn else { return }
            w.makeFirstResponder(nil)
            Shortcuts.shared.items = Shortcuts.complete(Shortcuts.defaults)
            self.search.stringValue = ""
            self.reload()
            self.applyFilter()
        }
    }
}

/// One row of the table. Rows are made once and re-labelled (`show`) when the table changes: the first layout of
/// a new control costs a couple of milliseconds and a row has four, so rebuilding 40 rows per edit froze Settings.
private final class ShortcutRow: NSStackView {
    private var index: Int
    private let onChange: () -> Void
    private let name = NSTextField(labelWithString: "")
    private let keyField: KeyRecorder
    private let valueField = NSTextField()
    private let unit = NSTextField(labelWithString: "")
    /// Where the row sits in its category's card: its top, its bottom, or between.
    var place = (first: false, last: false) { didSet { if place != oldValue { needsDisplay = true } } }
    override func draw(_ dirty: NSRect) { SettingsStyle.drawSlice(bounds, first: place.first, last: place.last) }

    /// Shows another table row in these controls.
    func show(index i: Int, _ s: Shortcut) {
        index = i
        name.stringValue = s.action.title
        keyField.set(s)
        if valueField.currentEditor() == nil { setValueField(s) }      // not under the user's cursor
        speak(s)
    }
    /// VoiceOver and Voice Control names that tell the rows apart ("Skip Back 10 s shortcut"), not one "Shortcut key" × 150.
    private func speak(_ s: Shortcut) {
        keyField.setAccessibilityLabel(String(format: L("%@ shortcut"), Shortcuts.title(s.action, s.value)))
        valueField.setAccessibilityLabel(String(format: L("%@ amount"), s.action.title))
    }

    init(index: Int, shortcut: Shortcut, onChange: @escaping () -> Void) {
        self.index = index
        self.onChange = onChange
        keyField = KeyRecorder(shortcut: shortcut)
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 8
        detachesHiddenViews = false                          // a command without a number keeps the key boxes in one column
        edgeInsets = NSEdgeInsets(top: 0, left: SettingsStyle.side, bottom: 0, right: SettingsStyle.side)

        name.stringValue = shortcut.action.title
        name.lineBreakMode = .byTruncatingTail; name.toolTip = shortcut.action.title

        keyField.onRecord = { [weak self] key, mods in
            guard let self, Shortcuts.shared.items.indices.contains(self.index) else { return }
            let mods = Shortcuts.normalized(key, mods)
            if Shortcuts.isReserved(key, mods) { NSSound.beep(); self.onChange(); return }       // ⌘Q, ⌘, ⌘H… stay the system's
            var items = Shortcuts.shared.items
            // one key, one action: taking a key moves it off any other row
            for i in items.indices where i != self.index && items[i].key == key && items[i].modifiers == mods && !key.isEmpty {
                items[i].key = ""
            }
            items[self.index].key = key
            items[self.index].modifiers = mods
            Shortcuts.shared.items = items
            self.onChange()
        }

        valueField.alignment = .right
        valueField.formatter = {
            let f = NumberFormatter()
            f.minimum = 0; f.maximum = 3600; f.maximumFractionDigits = 2; f.numberStyle = .decimal
            return f
        }()
        valueField.target = self; valueField.action = #selector(valueChanged)
        valueField.delegate = self
        setValueField(shortcut)
        speak(shortcut)

        unit.textColor = .secondaryLabelColor
        for v in [name, keyField, valueField, unit] { addArrangedSubview(v) }
        setCustomSpacing(4, after: valueField)
        // fixed columns: name, key box, number, unit
        name.widthAnchor.constraint(equalToConstant: 300).isActive = true
        keyField.widthAnchor.constraint(equalToConstant: 120).isActive = true
        valueField.widthAnchor.constraint(equalToConstant: 52).isActive = true
        unit.widthAnchor.constraint(equalToConstant: 14).isActive = true
        widthAnchor.constraint(equalToConstant: SettingsStyle.width).isActive = true
        heightAnchor.constraint(equalToConstant: 36).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The number field and its unit only on a command that takes a number (speed, seconds, a ratio, a window size).
    private func setValueField(_ s: Shortcut) {
        let on = s.action.takesValue
        if valueField.isHidden == on { valueField.isHidden = !on; unit.isHidden = !on }
        guard on else { return }
        valueField.doubleValue = s.value
        unit.stringValue = s.action.unit
        valueField.toolTip = s.action.unit == "s" ? L("Seconds") : s.action == .windowScale ? L("Times the video's size") : s.action.unit == "×" ? L("Playback speed") : nil
    }

    @objc private func valueChanged() {
        // also called when the field stops editing, which can come after its row was removed
        guard Shortcuts.shared.items.indices.contains(index), Shortcuts.shared.items[index].action.takesValue else { return }
        let jump = Shortcuts.shared.items[index].action == .jumpToPercent
        let v = jump ? min(100, max(0, valueField.doubleValue)) : max(0.01, valueField.doubleValue)
        if Shortcuts.shared.items[index].value != v { Shortcuts.shared.items[index].value = v }
    }

}

extension ShortcutRow: NSTextFieldDelegate {
    func controlTextDidEndEditing(_ obj: Notification) { valueChanged() }
}

/// ↑ and ↓ in the Shortcuts search field scroll the list under it (they have nothing to do in a one-line field).
extension SettingsWindowController: NSSearchFieldDelegate {
    func control(_ c: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.moveUp(_:)): scroll(.up)
        case #selector(NSResponder.moveDown(_:)): scroll(.down)
        default: return false
        }
        return true
    }
}

/// The Settings window: an arrow key nothing else took switches pages (← →) or scrolls the page (↑ ↓).
private final class SettingsWindow: NSWindow {
    /// Esc closes Settings (owner 2026-12-22), as ⌘, does. A key box being recorded takes Esc before this; a search with something in it is
    /// cleared first, and another field being typed in is left first.
    override func sendEvent(_ e: NSEvent) {
        if e.type == .keyDown, e.keyCode == 53, attachedSheet == nil, e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            guard let ed = firstResponder as? NSTextView, ed.isFieldEditor else { close(); return }
            if ed.hasMarkedText() { super.sendEvent(e); return }
            if let f = ed.delegate as? NSSearchField { if ed.string.isEmpty { close() } else { f.stringValue = ""; ed.string = ""; f.sendAction(f.action, to: f.target) }; return }
            if let f = ed.delegate as? NSControl { f.abortEditing() }
            makeFirstResponder(nil); return
        }
        super.sendEvent(e)
    }
    override func keyDown(with e: NSEvent) {
        let plain = e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        if plain, e.keyCode == 123 || e.keyCode == 124 { (windowController as? SettingsWindowController)?.step(page: e.keyCode == 123 ? -1 : 1) }
        else if plain, let m = SettingsWindowController.Move(rawValue: e.keyCode) { (windowController as? SettingsWindowController)?.scroll(m) }
        // Next Picture Mode's key (⇧H unless changed) also works on the Appearance page, where its menu and sliders follow (owner, 2026-12-13)
        else if (windowController as? SettingsWindowController)?.showsAppearance == true, Shortcuts.shared.match(e)?.action == .toggleHDRMode { Picture.next() }
        else { super.keyDown(with: e) }
    }
}

/// A key box: click, then press the key combination to assign it.
private final class KeyRecorder: NSButton {
    var onRecord: ((String, UInt) -> Void)?
    private var monitor: Any?
    private var resign: NSObjectProtocol?
    private var shortcut: Shortcut

    init(shortcut: Shortcut) {
        self.shortcut = shortcut
        super.init(frame: .zero)
        bezelStyle = .rounded
        setButtonType(.momentaryPushIn)
        cancel()
        target = self; action = #selector(startRecording)
        setAccessibilityLabel(L("Shortcut key"))
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The row now shows another shortcut (rows are reused): any recording under way is dropped.
    func set(_ s: Shortcut) { stop(); shortcut = s; cancel() }

    @objc private func startRecording() {
        stop()                                     // a second click must not leave the first monitor behind
        title = L("Press a key…")
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return e }
            self.stop()
            if e.keyCode == 53 { self.cancel(); return nil }                                                          // Esc
            // ⌫ clears a box that holds a key; in an empty box it is recorded like any other key (Normal Speed uses it)
            if e.keyCode == 51, !self.shortcut.key.isEmpty, e.modifierFlags.intersection(Shortcut.relevantFlags).isEmpty { self.onRecord?("", 0); return nil }
            let key = e.charactersIgnoringModifiers?.lowercased() ?? ""
            let mods = e.modifierFlags.intersection(Shortcut.relevantFlags).rawValue
            self.onRecord?(key, mods)
            return nil
        }
        // Closing Settings (or switching to a player) cancels: otherwise the next key pressed anywhere in FFWD
        // would be taken as this shortcut and swallowed.
        resign = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            self?.stop(); self?.cancel()
        }
    }

    private func cancel() { title = shortcut.label.isEmpty ? "—" : shortcut.label }

    private func stop() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        if let r = resign { NotificationCenter.default.removeObserver(r) }
        resign = nil
    }

    override func viewWillMove(toWindow w: NSWindow?) {
        if w == nil { stop() }
        super.viewWillMove(toWindow: w)
    }

    deinit { stop() }
}

/// Top-down coordinates, for a scroll view's document that starts at the top.
final class FlippedView: NSView { override var isFlipped: Bool { true } }

extension SettingsWindowController {
    func toolbar(_ t: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id); item.view = pages; item.label = L("Settings"); return item
    }
    func toolbarDefaultItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { [Self.pagesItem] }
    func toolbarAllowedItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { [Self.pagesItem] }
}

/// Playback › Shuffle (owner 2026-12-20): remembered for every playlist.
/// Which side of the player the playlist sits on (owner 2026-12-20); the info panel takes the other side.
enum PlaylistSide { static var right: Bool { get { UserDefaults.standard.bool(forKey: "playlistRight") } set { UserDefaults.standard.set(newValue, forKey: "playlistRight") } } }
/// The playlist's Repeat button at "All": the list starts again after its last video (owner 2026-12-20).
enum RepeatAll { static var on: Bool { get { UserDefaults.standard.bool(forKey: "repeatAll") } set { UserDefaults.standard.set(newValue, forKey: "repeatAll") } } }
/// View › Lock Window Aspect Ratio (issue 23, owner 2026-12-21; key `lockWindowAspect`, default on). Off, the window takes any shape
/// (tiled, maximized to the screen) and the picture keeps its own shape inside it, black bars (or Ambient Mode's glow) filling the rest.
enum WindowAspect {
    static let changed = Notification.Name("FFWDWindowAspectChanged")
    static var locked: Bool {
        get { UserDefaults.standard.object(forKey: "lockWindowAspect") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "lockWindowAspect"); NotificationCenter.default.post(name: changed, object: nil) }
    }
}
enum Shuffle { static var on: Bool { get { UserDefaults.standard.bool(forKey: "shuffle") } set { UserDefaults.standard.set(newValue, forKey: "shuffle") } } }

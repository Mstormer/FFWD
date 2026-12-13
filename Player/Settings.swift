import AppKit

// MARK: - Shortcut model

enum ShortcutAction: String, CaseIterable, Codable {
    /// The commands offered in Settings (every case but the retired ones).
    static var listed: [ShortcutAction] { allCases.filter { $0 != .searchSubtitles } }
    case toggleController, slower, faster, rewind, advance, resetSpeed, preferredSpeed, playPause, mute, toggleSubtitles
    case openFile, openMostRecent, addSubtitleFile, closeWindow, toggleFullScreen, togglePlaylist, toggleInfo
    case nextFrame, previousFrame, stepFaster, stepSlower, setSpeed, previousVideo, nextVideo, volumeUp, volumeDown, showHelp
    case newRecording, trimRecording, splitRecording
    case cycleAudioTrack, audioDelayEarlier, audioDelayLater, resetAudioDelay, subtitleDelayEarlier, subtitleDelayLater, resetSubtitleDelay
    case nextChapter, previousChapter, screenshot, openURL
    case searchSubtitles                        // retired with online subtitles (owner, 2026-12-10): kept so a saved table still decodes; never listed or run
    case toggleLoop, toggleABLoop, pictureInPicture, airPlay
    case pinInfo, pinControlBar
    case videoFit
    case checkForUpdates
    case subtitlesLarger, subtitlesSmaller, resetSubtitleSize, cycleSubtitles
    case cycleAspect, setAspect, customAspect, resetAspect
    case toggleHDRMode
    case zoomIn, zoomOut, zoomReset
    case showLibrary

    var title: String {
        switch self {
        case .toggleController: return "Show/hide controller"
        case .slower: return "Decrease speed"
        case .faster: return "Increase speed"
        case .rewind: return "Skip back"
        case .advance: return "Skip forward"
        case .resetSpeed: return "Reset speed"
        case .preferredSpeed: return "Preferred speed"
        case .playPause: return "Play/pause"
        case .mute: return "Mute"
        case .toggleSubtitles: return "Show/hide subtitles"
        case .openFile: return "Open…"
        case .openMostRecent: return "Open most recent"
        case .addSubtitleFile: return "Add subtitle file…"
        case .closeWindow: return "Close window"
        case .toggleFullScreen: return "Full screen"
        case .togglePlaylist: return "Show/hide playlist"
        case .toggleInfo: return "Show/hide info"
        case .nextFrame: return "Next frame"
        case .previousFrame: return "Previous frame"
        case .stepFaster: return "Next speed step up"
        case .stepSlower: return "Next speed step down"
        case .setSpeed: return "Set speed"
        case .previousVideo: return "Previous video"
        case .nextVideo: return "Next video"
        case .volumeUp: return "Volume up"
        case .volumeDown: return "Volume down"
        case .showHelp: return "Help"
        case .newRecording: return "New audio recording"
        case .trimRecording: return "Trim recording"
        case .splitRecording: return "Split recording"
        case .checkForUpdates: return "Check for updates"
        case .showLibrary: return "Library"
        case .cycleAudioTrack: return "Next audio track"
        case .audioDelayEarlier: return "Audio earlier"
        case .audioDelayLater: return "Audio later"
        case .resetAudioDelay: return "Reset audio delay"
        case .subtitleDelayEarlier: return "Subtitles earlier"
        case .subtitleDelayLater: return "Subtitles later"
        case .resetSubtitleDelay: return "Reset subtitle delay"
        case .cycleSubtitles: return "Next subtitles"
        case .subtitlesLarger: return "Larger subtitles"
        case .subtitlesSmaller: return "Smaller subtitles"
        case .resetSubtitleSize: return "Default subtitle size"
        case .nextChapter: return "Next chapter"
        case .previousChapter: return "Previous chapter"
        case .screenshot: return "Screenshot"
        case .openURL: return "Open URL…"
        case .searchSubtitles: return "Search online subtitles…"
        case .toggleLoop: return "Loop"
        case .toggleABLoop: return "A-B loop"
        case .pictureInPicture: return "Picture in Picture"
        case .airPlay: return "AirPlay"
        case .pinInfo: return "Pin info"
        case .pinControlBar: return "Pin controls"
        case .videoFit: return "Fit, fill or stretch the picture"
        case .cycleAspect: return "Next aspect ratio"
        case .setAspect: return "Set aspect ratio"
        case .customAspect: return "Custom aspect ratio…"
        case .resetAspect: return "Default aspect ratio"
        case .toggleHDRMode: return "Vivid on/off"
        case .zoomIn: return "Bigger (window, then zoom)"
        case .zoomOut: return "Smaller (zoom, then window)"
        case .zoomReset: return "Whole picture"
        }
    }

    /// Whether the value column means something for this action (greyed out otherwise).
    var takesValue: Bool { [.slower, .faster, .rewind, .advance, .preferredSpeed, .setSpeed, .audioDelayEarlier, .audioDelayLater, .subtitleDelayEarlier, .subtitleDelayLater, .setAspect].contains(self) }

    /// Value shown for actions that don't take one, and the starting value for those that do.
    var defaultValue: Double {
        switch self {
        case .slower: return 0.1
        case .faster: return 0.2
        case .rewind, .advance: return 10
        case .resetSpeed, .setSpeed: return 1
        case .setAspect: return 16.0 / 9
        case .preferredSpeed: return 2
        case .audioDelayEarlier, .audioDelayLater, .subtitleDelayEarlier, .subtitleDelayLater: return 0.1
        default: return 0
        }
    }

    var unit: String {
        switch self {
        case .rewind, .advance, .audioDelayEarlier, .audioDelayLater, .subtitleDelayEarlier, .subtitleDelayLater: return "s"
        case .slower, .faster, .preferredSpeed, .resetSpeed, .setSpeed: return "×"
        case .setAspect: return ":1"
        default: return ""
        }
    }

    /// The commands that act on the app, not on a player window: they work with no video open.
    var isAppLevel: Bool { [.openFile, .openMostRecent, .showHelp, .newRecording, .openURL, .checkForUpdates, .showLibrary].contains(self) }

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

    /// Window › Library (the migration to version 13 adds it).
    var addedInLibrary: Bool { self == .showLibrary }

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

/// The picture shapes offered by View › Aspect Ratio (as VLC and IINA do), and reading a typed one ("16:9", "1.85", "2.39:1").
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
            row(.openFile, "o", cmd), row(.openMostRecent, "r", opt), row(.addSubtitleFile, "o", cmd | shift), row(.closeWindow, "w", cmd),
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
            row(.screenshot, "p"), row(.openURL, "u", cmd),
            row(.toggleLoop, "l", shift), row(.toggleABLoop, "a", shift), row(.pictureInPicture, "p", opt), row(.airPlay, "a", opt), row(.pinInfo, "i", shift), row(.pinControlBar, "v", shift),
            row(.videoFit, "f", shift),
            row(.cycleAspect, "e"), row(.resetAspect, ""), row(.customAspect, "")] + AspectRatio.presets.map { row(.setAspect, "", 0, $0.ratio) } + [
            row(.toggleHDRMode, "h", shift),
            row(.zoomIn, "=", cmd), row(.zoomOut, "-", cmd), row(.zoomReset, "0", cmd),
            row(.cycleSubtitles, "c", shift), row(.subtitlesLarger, "="), row(.subtitlesSmaller, "-"), row(.resetSubtitleSize, "0"),
            row(.checkForUpdates, ""),                 // no default key: the row only puts the command in the table, where a key can be added
            row(.showLibrary, "l", cmd),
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
    private static let currentVersion = 13

    private static let tableOnlyKeys: Set<String> = ["v", "a", "s", "z", "x", "d", "r", "c", "?"]

    private init() {
        let ud = UserDefaults.standard
        if let d = ud.data(forKey: "shortcuts"), let saved = try? JSONDecoder().decode([Shortcut].self, from: d) {
            items = saved.filter { $0.action != .searchSubtitles }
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
            // Version 13: Window › Library, added once: on ⌘L where that is free, else with no key
            step(13) { merged in Shortcuts.addNewCommands(to: &merged) { $0.addedInLibrary } }
        } else {
            items = Shortcuts.defaults
            ud.set(Self.currentVersion, forKey: "shortcutsVersion")
        }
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
        case .subtitlesLarger: return L("Larger Subtitles")
        case .subtitlesSmaller: return L("Smaller Subtitles")
        case .resetSubtitleSize: return L("Default Subtitle Size")
        case .nextChapter: return L("Next Chapter")
        case .previousChapter: return L("Previous Chapter")
        case .screenshot: return L("Save Screenshot")
        case .openURL: return L("Open URL…")
        case .searchSubtitles: return L("Search Online Subtitles…")
        case .toggleLoop: return L("Loop")
        case .toggleABLoop: return L("Set Loop Start (A)")
        case .pictureInPicture: return L("Enter Picture in Picture")
        case .airPlay: return L("AirPlay…")
        case .pinInfo: return L("Pin Info")
        case .pinControlBar: return L("Pin Controls")
        case .videoFit: return L("Picture: Fit")
        case .toggleHDRMode: return L("Turn Vivid On")
        case .zoomIn: return L("Bigger")
        case .zoomOut: return L("Smaller")
        case .zoomReset: return L("Whole Picture")
        case .cycleAspect: return L("Next Aspect Ratio")
        case .setAspect: return AspectRatio.name(v)
        case .customAspect: return L("Custom Aspect Ratio…")
        case .resetAspect: return L("Default Aspect Ratio")
        case .checkForUpdates: return L("Check for Updates…")
        case .showLibrary: return L("Library")
        }
    }

    func match(_ e: NSEvent) -> Shortcut? {
        guard let k = e.charactersIgnoringModifiers?.lowercased(), !k.isEmpty else { return nil }
        let m = Shortcuts.normalized(k, e.modifierFlags.intersection(Shortcut.relevantFlags).rawValue)
        // A shifted letter arrives as its uppercase form; compare lowercased with shift kept in the flags.
        return items.first { $0.key == k && $0.modifiers == m }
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

final class SettingsWindowController: NSWindowController, NSToolbarDelegate {
    static let shared = SettingsWindowController()
    private let list = NSStackView()
    private let scroll = NSScrollView()
    private let search = NSSearchField()
    private var scrollHeight: NSLayoutConstraint!
    private var shortcutsOverhead: CGFloat?
    private let tabs = SettingsTabs()
    private let generalVC = NSViewController(), shortcutsVC = NSViewController(), subtitlesVC = NSViewController(), addOnsVC = NSViewController(), appearanceVC = NSViewController()
    private let addOns = AddOnsPane()
    private let appearance = AppearancePane()
    private let general = GeneralPane()
    private let subtitles = SubtitlesPane()
    private static let width: CGFloat = 620
    private var rows: [ShortcutRow] = []
    private var shownItems: [Shortcut] = []                   // the table the rows show once all are made (see pageChanged)
    private var shortcutsShown = false                       // the Shortcuts page builds its rows the first time it is looked at

    private init() {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 420), styleMask: [.titled, .closable],
                           backing: .buffered, defer: false)
        super.init(window: win)
        generalVC.view = Self.scrolled(general.view)
        subtitlesVC.view = Self.scrolled(subtitles.view)
        addOnsVC.view = Self.scrolled(addOns.view)
        appearanceVC.view = Self.scrolled(appearance.view)
        for vc in [generalVC, subtitlesVC, addOnsVC, appearanceVC] { vc.preferredContentSize = NSSize(width: Self.width, height: Self.pageHeight(nil)) }
        shortcutsVC.view = buildContent()
        tabs.tabStyle = .unspecified              // the page buttons sit in the title bar instead (owner: the tall toolbar looked bad)
        for (vc, label, symbol) in [(generalVC, L("General"), "gearshape"), (shortcutsVC, L("Shortcuts"), "keyboard"), (subtitlesVC, L("Subtitles"), "captions.bubble"), (addOnsVC, L("Add-ons"), "puzzlepiece.extension"), (appearanceVC, L("Appearance"), "paintpalette")] {
            let item = NSTabViewItem(viewController: vc)
            item.label = label
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            tabs.addTabViewItem(item)
        }
        win.contentViewController = tabs
        // one compact row: the traffic lights, then three wide buttons, each a small symbol beside its name, in the title bar's middle
        pages.segmentCount = 5; pages.trackingMode = .selectOne; pages.target = self; pages.action = #selector(pagePicked)
        let sym = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
        for (i, (label, symbol)) in [(L("General"), "gearshape"), (L("Shortcuts"), "keyboard"), (L("Subtitles"), "captions.bubble"), (L("Add-ons"), "puzzlepiece.extension"), (L("Appearance"), "paintpalette")].enumerated() {
            pages.setLabel(label, forSegment: i)
            pages.setImage(NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(sym), forSegment: i)
            pages.setImageScaling(.scaleNone, forSegment: i); pages.setWidth(0, forSegment: i)      // each sized to its name (five no longer fit at 110 pt)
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

    /// 0 = General, 1 = Shortcuts, 2 = Subtitles, 3 = Add-ons, 4 = Appearance.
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

    /// Every page is this tall: up to 600 pt, less on a short screen; a longer page scrolls inside it.
    static func pageHeight(_ s: NSScreen?) -> CGFloat { max(360, min(600, ((s ?? NSScreen.main)?.visibleFrame.height ?? 800) - 140)) }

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
        let heading = NSTextField(labelWithString: L("Shortcuts"))
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        let hint = NSTextField(wrappingLabelWithString: "Click a key box, then press the key (with modifiers if you like). Esc cancels. ⌫ clears the box; press it again to use ⌫ itself.")
        hint.font = .systemFont(ofSize: 11); hint.preferredMaxLayoutWidth = 520         // without it the label is measured too tall (an empty band)
        hint.setContentHuggingPriority(.required, for: .vertical); heading.setContentHuggingPriority(.required, for: .vertical)
        hint.textColor = .secondaryLabelColor

        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 8
        list.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = list
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scrollHeight = scroll.heightAnchor.constraint(equalToConstant: 400)
        NSLayoutConstraint.activate([
            list.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            list.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            scroll.widthAnchor.constraint(equalToConstant: 520), scrollHeight,
        ])

        let add = NSButton(title: L("Add Shortcut"), target: self, action: #selector(addRow))
        let restore = NSButton(title: L("Restore Defaults"), target: self, action: #selector(restoreDefaults))
        let buttons = NSStackView(views: [add, restore])
        buttons.spacing = 8

        search.placeholderString = L("Search shortcuts"); search.target = self; search.action = #selector(filterChanged)
        search.sendsSearchStringImmediately = true; search.widthAnchor.constraint(equalToConstant: 520).isActive = true
        let stack = NSStackView(views: [heading, hint, search, scroll, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.setCustomSpacing(8, after: heading)
        stack.setHuggingPriority(.required, for: .vertical); stack.distribution = .fill
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor),
            hint.widthAnchor.constraint(equalToConstant: 520),
        ])
        return root
    }

    /// Makes the rows match the table. Existing rows are re-labelled; missing ones are made, the first screenful at
    /// once and the rest a few per turn of the run loop, so the page shows without a pause.
    func reload(scrollToEnd: Bool = false) {
        guard shortcutsShown else { return }
        let items = Shortcuts.shared.items
        let rowsRemoved = rows.count > items.count
        while rows.count > items.count { rows.removeLast().removeFromSuperview() }
        for (i, r) in rows.enumerated() { r.show(index: i, items[i]) }
        var budget = 3                                          // a row's first layout costs ~35 ms on macOS 27: a few per turn of the run loop, never a hang
        while rows.count < items.count, budget > 0 {
            let r = ShortcutRow(index: rows.count, shortcut: items[rows.count]) { [weak self] in self?.reload() }
            rows.append(r); list.addArrangedSubview(r); budget -= 1
        }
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
        let maxY = max(0, list.frame.height - scrollHeight.constant)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: scrollToEnd ? maxY : min(keep, maxY)))
        scroll.reflectScrolledClipView(scroll.contentView)
        if rows.count < items.count { DispatchQueue.main.async { [weak self] in self?.reload(scrollToEnd: scrollToEnd) } } else { shownItems = items }
    }

    /// Hides the rows whose command, value or key doesn't contain every word typed (case and accents ignored); empty shows all.
    @objc private func filterChanged() { applyFilter(); list.layoutSubtreeIfNeeded(); scroll.contentView.scroll(to: .zero); scroll.reflectScrolledClipView(scroll.contentView) }
    private func applyFilter() {
        let words = search.stringValue.split(separator: " ").map(String.init)
        let items = Shortcuts.shared.items
        for (i, r) in rows.enumerated() where items.indices.contains(i) {
            let s = items[i], text = Shortcuts.title(s.action, s.value) + " " + s.label
            let hide = !words.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            if r.isHidden != hide { r.isHidden = hide }
        }
    }

    @objc private func addRow() {
        search.stringValue = ""                    // a new row must be visible
        window?.makeFirstResponder(nil)            // commit a value being typed while its row index still holds
        Shortcuts.shared.items.append(Shortcut(action: .advance, key: "", modifiers: 0, value: ShortcutAction.advance.defaultValue))
        reload(scrollToEnd: true)
    }

    @objc private func restoreDefaults() {
        window?.makeFirstResponder(nil)
        Shortcuts.shared.items = Shortcuts.defaults
        reload()
    }
}

/// One row of the table. Rows are made once and re-labelled (`show`) when the table changes: the first layout of
/// a new control costs a couple of milliseconds and a row has four, so rebuilding 40 rows per edit froze Settings.
private final class ShortcutRow: NSStackView {
    private var index: Int
    private let onChange: () -> Void
    private let actionPopup = NSPopUpButton()
    private let keyField: KeyRecorder
    private let valueField = NSTextField()
    private let remove = NSButton()

    /// Shows another table row in these controls.
    func show(index i: Int, _ s: Shortcut) {
        index = i
        actionPopup.selectItem(at: ShortcutAction.listed.firstIndex(of: s.action) ?? 0)
        keyField.set(s)
        if valueField.currentEditor() == nil { setValueField(s) }      // not under the user's cursor
    }

    init(index: Int, shortcut: Shortcut, onChange: @escaping () -> Void) {
        self.index = index
        self.onChange = onChange
        keyField = KeyRecorder(shortcut: shortcut)
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 8

        actionPopup.addItems(withTitles: ShortcutAction.listed.map(\.title))
        actionPopup.selectItem(at: ShortcutAction.listed.firstIndex(of: shortcut.action) ?? 0)
        actionPopup.target = self; actionPopup.action = #selector(actionChanged)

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

        valueField.alignment = .center
        valueField.formatter = {
            let f = NumberFormatter()
            f.minimum = 0; f.maximum = 3600; f.maximumFractionDigits = 2; f.numberStyle = .decimal
            return f
        }()
        valueField.target = self; valueField.action = #selector(valueChanged)
        valueField.delegate = self
        setValueField(shortcut)

        remove.isBordered = false
        remove.image = NSImage(systemSymbolName: "minus.circle.fill", accessibilityDescription: "Remove shortcut")?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        remove.contentTintColor = .tertiaryLabelColor
        remove.toolTip = L("Remove this shortcut")
        remove.target = self; remove.action = #selector(removeRow)

        for v in [actionPopup, keyField, valueField, remove] { addArrangedSubview(v) }
        actionPopup.widthAnchor.constraint(equalToConstant: 200).isActive = true
        keyField.widthAnchor.constraint(equalToConstant: 130).isActive = true
        valueField.widthAnchor.constraint(equalToConstant: 100).isActive = true
        remove.widthAnchor.constraint(equalToConstant: 28).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setValueField(_ s: Shortcut) {
        valueField.doubleValue = s.action.takesValue ? s.value : s.action.defaultValue
        valueField.isEnabled = s.action.takesValue
        valueField.toolTip = s.action.unit == "s" ? L("Seconds") : s.action.unit == "×" ? L("Playback speed") : nil
    }

    @objc private func actionChanged() {
        guard Shortcuts.shared.items.indices.contains(index) else { return }
        let a = ShortcutAction.listed[actionPopup.indexOfSelectedItem]
        var row = Shortcuts.shared.items[index]
        row.action = a; row.value = a.defaultValue
        Shortcuts.shared.items[index] = row                      // one write: one save, one menu rebuild
        setValueField(row)
    }

    @objc private func valueChanged() {
        // also called when the field stops editing, which can come after its row was removed
        guard Shortcuts.shared.items.indices.contains(index), Shortcuts.shared.items[index].action.takesValue else { return }
        let v = max(0.01, valueField.doubleValue)
        if Shortcuts.shared.items[index].value != v { Shortcuts.shared.items[index].value = v }
    }

    @objc private func removeRow() {
        // finish any typing first: ending it later (when reload drops the field) would write into a shifted row
        window?.makeFirstResponder(nil)
        guard Shortcuts.shared.items.indices.contains(index) else { return }
        Shortcuts.shared.items.remove(at: index)
        onChange()
    }
}

extension ShortcutRow: NSTextFieldDelegate {
    func controlTextDidEndEditing(_ obj: Notification) { valueChanged() }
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

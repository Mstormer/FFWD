import AppKit

// MARK: - Shortcut model

enum ShortcutAction: String, CaseIterable, Codable {
    case toggleController, slower, faster, rewind, advance, resetSpeed, preferredSpeed, playPause, mute, toggleSubtitles
    case openFile, openMostRecent, addSubtitleFile, closeWindow, toggleFullScreen, togglePlaylist, toggleInfo
    case nextFrame, previousFrame, stepFaster, stepSlower, setSpeed, previousVideo, nextVideo, volumeUp, volumeDown, showHelp
    case newRecording, trimRecording, splitRecording, checkForUpdates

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
        }
    }

    /// Whether the value column means something for this action (greyed out otherwise).
    var takesValue: Bool { [.slower, .faster, .rewind, .advance, .preferredSpeed, .setSpeed].contains(self) }

    /// Value shown for actions that don't take one, and the starting value for those that do.
    var defaultValue: Double {
        switch self {
        case .slower: return 0.1
        case .faster: return 0.2
        case .rewind, .advance: return 10
        case .resetSpeed, .setSpeed: return 1
        case .preferredSpeed: return 2
        default: return 0
        }
    }

    var unit: String {
        switch self {
        case .rewind, .advance: return "s"
        case .slower, .faster, .preferredSpeed, .resetSpeed, .setSpeed: return "×"
        default: return ""
        }
    }

    /// The commands that act on the app, not on a player window: they work with no video open.
    var isAppLevel: Bool { [.openFile, .openMostRecent, .showHelp, .newRecording, .checkForUpdates].contains(self) }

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
    /// "⌃⌥⇧⌘", in the order the HIG lists modifiers (Settings key boxes and Flick Help).
    var glyphs: String {
        (contains(.control) ? "⌃" : "") + (contains(.option) ? "⌥" : "") + (contains(.shift) ? "⇧" : "") + (contains(.command) ? "⌘" : "")
    }
}

/// The user's shortcut table, saved in UserDefaults. Defaults follow the Video Speed Controller layout.
final class Shortcuts {
    static let shared = Shortcuts()
    static let changed = Notification.Name("FlickShortcutsChanged")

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
            row(.toggleFullScreen, "f", cmd | ctrl), row(.toggleFullScreen, "f"),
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
            row(.volumeUp, f(NSUpArrowFunctionKey)), row(.volumeDown, f(NSDownArrowFunctionKey)), row(.mute, "m"),
            row(.showHelp, "?"),
            row(.newRecording, "n", cmd | opt | ctrl), row(.trimRecording, "t", cmd), row(.splitRecording, "y", cmd),
            row(.checkForUpdates, ""),                 // no default key: the row only puts the command in the table, where a key can be added
        ]
    }()

    /// Combinations the fixed system items own; the key recorder refuses them.
    static let reserved: Set<String> = {
        let c = NSEvent.ModifierFlags.command.rawValue, o = NSEvent.ModifierFlags.option.rawValue, s = NSEvent.ModifierFlags.shift.rawValue
        return ["\(c)|q", "\(c)|,", "\(c)|h", "\(c | o)|h", "\(c | o)|q", "\(c | o)|w", "\(c)|m", "\(c)|?", "\(c | s)|?",
                "\(c)|s", "\(c)|z", "\(c | s)|z"]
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
    private static let tableOnlyKeys: Set<String> = ["v", "a", "s", "z", "x", "d", "r", "c", "?"]

    private init() {
        let ud = UserDefaults.standard
        if let d = ud.data(forKey: "shortcuts"), let saved = try? JSONDecoder().decode([Shortcut].self, from: d) {
            items = saved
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
            if ud.integer(forKey: "shortcutsVersion") < 3 {
                var merged = items
                for def in Shortcuts.defaults where (def.action == .newRecording || def.action.isRecorder)
                    && !merged.contains(where: { $0.action == def.action || ($0.key == def.key && $0.modifiers == def.modifiers) }) { merged.append(def) }
                items = merged
                if let e = try? JSONEncoder().encode(merged) { ud.set(e, forKey: "shortcuts") }
                ud.set(3, forKey: "shortcutsVersion")
            }
        } else {
            items = Shortcuts.defaults
            ud.set(3, forKey: "shortcutsVersion")
        }
    }

    /// Which command a row means right now. With a playlist showing, the keys for volume switch videos and
    /// the keys for previous/next video set the volume; with a single video the video keys are volume too.
    static func effective(_ a: ShortcutAction, playlist: Bool, visible: Bool) -> ShortcutAction {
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
            n >= 60 && n.truncatingRemainder(dividingBy: 60) == 0 ? String(format: "%g Minute%@", n / 60, n == 60 ? "" : "s")
                                                                  : String(format: "%g Second%@", n, n == 1 ? "" : "s")
        }
        switch a {
        case .slower: return String(format: "Decrease Speed by %g×", v)
        case .faster: return String(format: "Increase Speed by %g×", v)
        case .rewind: return "Skip Back " + secs(v)
        case .advance: return "Skip Forward " + secs(v)
        case .preferredSpeed: return String(format: "Preferred Speed (%g×)", v)
        case .resetSpeed: return "Reset Speed"
        case .setSpeed: return v == 1 && key == "\u{7f}" ? "Normal Speed" : String(format: "%g×", v)
        case .toggleController: return "Hide Controls"
        case .toggleSubtitles: return "Show/Hide Subtitles"
        case .playPause: return "Play"
        case .mute: return "Mute"
        case .openFile: return "Open…"
        case .openMostRecent: return "Open Most Recent"
        case .addSubtitleFile: return "Add Subtitle File…"
        case .closeWindow: return "Close"
        case .toggleFullScreen: return "Enter Full Screen"
        case .togglePlaylist: return "Show Playlist"
        case .toggleInfo: return "Show Info"
        case .nextFrame: return "Next Frame"
        case .previousFrame: return "Previous Frame"
        case .stepFaster: return "Faster"
        case .stepSlower: return "Slower"
        case .previousVideo: return "Previous Video"
        case .nextVideo: return "Next Video"
        case .volumeUp: return "Volume Up"
        case .volumeDown: return "Volume Down"
        case .showHelp: return "Flick Help"
        case .newRecording: return "New Audio Recording"
        case .trimRecording: return "Trim to Selection"
        case .splitRecording: return "Split at Playhead"
        case .checkForUpdates: return "Check for Updates…"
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
    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        onSelect?()
    }
}

final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()
    private let list = NSStackView()
    private let scroll = NSScrollView()
    private var scrollHeight: NSLayoutConstraint!
    private let tabs = SettingsTabs()
    private let generalVC = NSViewController(), shortcutsVC = NSViewController()
    private let general = GeneralPane()
    private static let width: CGFloat = 560
    private var rows: [ShortcutRow] = []
    private var shortcutsShown = false                       // the Shortcuts page builds its rows the first time it is looked at

    private init() {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 420), styleMask: [.titled, .closable],
                           backing: .buffered, defer: false)
        super.init(window: win)
        generalVC.view = general.view
        shortcutsVC.view = buildContent()
        tabs.tabStyle = .toolbar
        for (vc, label, symbol) in [(generalVC, "General", "gearshape"), (shortcutsVC, "Shortcuts", "keyboard")] {
            let item = NSTabViewItem(viewController: vc)
            item.label = label
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            tabs.addTabViewItem(item)
        }
        win.contentViewController = tabs
        win.center()
        win.initialFirstResponder = nil
        tabs.onSelect = { [weak self] in self?.pageChanged() }
        pageChanged()
    }

    private func pageChanged() {
        if tabs.selectedTabViewItemIndex == 1 { shortcutsShown = true; reload() } else { general.refresh() }
        fitSelectedTab()
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        if tabs.selectedTabViewItemIndex == 0 { general.refresh() }       // another app may have changed a default meanwhile
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 0 = General, 1 = Shortcuts.
    func select(tab: Int) { tabs.selectedTabViewItemIndex = tab; pageChanged() }

    private var lastFitted: (Int, CGFloat) = (-1, 0)
    /// The window is as tall as the selected page needs, with its top edge staying put.
    private func fitSelectedTab() {
        guard let w = window else { return }
        let i = tabs.selectedTabViewItemIndex
        let h = i == 1 ? shortcutsVC.preferredContentSize.height : general.fittingHeight        // (measured once: that page never changes size)
        guard h > 0, lastFitted != (i, h) else { return }
        lastFitted = (i, h)
        var f = w.frame
        let newH = w.frameRect(forContentRect: NSRect(x: 0, y: 0, width: Self.width, height: h)).height
        f.origin.y += f.height - newH
        f.size = NSSize(width: f.width, height: newH)
        w.setFrame(f, display: true)
    }

    private func buildContent() -> NSView {
        let root = NSView()
        let heading = NSTextField(labelWithString: "Shortcuts")
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        let hint = NSTextField(wrappingLabelWithString: "Click a key box, then press the key (with modifiers if you like). Esc cancels. ⌫ clears the box; press it again to use ⌫ itself.")
        hint.font = .systemFont(ofSize: 11)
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

        let add = NSButton(title: "Add Shortcut", target: self, action: #selector(addRow))
        let restore = NSButton(title: "Restore Defaults", target: self, action: #selector(restoreDefaults))
        let buttons = NSStackView(views: [add, restore])
        buttons.spacing = 8

        let stack = NSStackView(views: [heading, hint, scroll, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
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
        while rows.count > items.count { rows.removeLast().removeFromSuperview() }
        for (i, r) in rows.enumerated() { r.show(index: i, items[i]) }
        var budget = rows.isEmpty ? 16 : 6
        while rows.count < items.count, budget > 0 {
            let r = ShortcutRow(index: rows.count, shortcut: items[rows.count]) { [weak self] in self?.reload() }
            rows.append(r); list.addArrangedSubview(r); budget -= 1
        }
        let keep = scroll.contentView.bounds.origin.y          // editing a row must not jump the list
        list.layoutSubtreeIfNeeded()
        // the list scrolls; the window grows with it up to 520 pt or what the screen can hold
        let room = (window?.screen ?? NSScreen.main)?.visibleFrame.height ?? 800
        scrollHeight.constant = min(list.fittingSize.height, max(200, min(520, room - 260)))
        shortcutsVC.view.layoutSubtreeIfNeeded()
        shortcutsVC.preferredContentSize = NSSize(width: Self.width, height: max(200, shortcutsVC.view.fittingSize.height))
        fitSelectedTab()
        let maxY = max(0, list.frame.height - scrollHeight.constant)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: scrollToEnd ? maxY : min(keep, maxY)))
        scroll.reflectScrolledClipView(scroll.contentView)
        if rows.count < items.count { DispatchQueue.main.async { [weak self] in self?.reload(scrollToEnd: scrollToEnd) } }
    }

    @objc private func addRow() {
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
        actionPopup.selectItem(at: ShortcutAction.allCases.firstIndex(of: s.action) ?? 0)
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

        actionPopup.addItems(withTitles: ShortcutAction.allCases.map(\.title))
        actionPopup.selectItem(at: ShortcutAction.allCases.firstIndex(of: shortcut.action) ?? 0)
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
        remove.toolTip = "Remove this shortcut"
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
        valueField.toolTip = s.action.unit == "s" ? "Seconds" : s.action.unit == "×" ? "Playback speed" : nil
    }

    @objc private func actionChanged() {
        guard Shortcuts.shared.items.indices.contains(index) else { return }
        let a = ShortcutAction.allCases[actionPopup.indexOfSelectedItem]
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
        title = shortcut.label.isEmpty ? "—" : shortcut.label
        target = self; action = #selector(startRecording)
        setAccessibilityLabel("Shortcut key")
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The row now shows another shortcut (rows are reused): any recording under way is dropped.
    func set(_ s: Shortcut) { stop(); shortcut = s; cancel() }

    @objc private func startRecording() {
        stop()                                     // a second click must not leave the first monitor behind
        title = "Press a key…"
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
        // Closing Settings (or switching to a player) cancels: otherwise the next key pressed anywhere in Flick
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

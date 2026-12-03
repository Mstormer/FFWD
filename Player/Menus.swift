import AppKit

/// Menu bar, following the HIG order: Flick, File, Edit (the audio recorder's edits), View, Playback, Window, Help.
/// Every player command lives here, so each one has a visible shortcut and works with Full Keyboard Access.
/// The Flick and Window menus are the system's and keep their keys. Every other command is a row of the
/// Settings shortcut table (`Shortcuts`): its key, its wording and its place in the menu come from there, and
/// the menu is rebuilt when the table or the playlist state changes. Player commands go to the first responder
/// (the key PlayerView); items without ⌘ disable themselves when no player window is key, so single-key
/// shortcuts never fire while typing in Settings.
enum MainMenu {
    static weak var app: AppDelegate?
    private static var playlist = false, playlistVisible = false
    private static var rebuildPending = false
    static func key(_ scalar: Int) -> String { String(Character(UnicodeScalar(scalar)!)) }

    /// A table row as the command it means now (the playlist swaps the volume and video keys).
    private struct Entry { let row: Shortcut; let action: ShortcutAction }
    private static var entries: [Entry] {
        var rows = Shortcuts.shared.items
        // a command whose row was removed keeps its menu item, without a key: everything stays reachable from the menu bar
        for d in Shortcuts.defaults where !rows.contains(where: { $0.sameCommand(as: d) }) {
            rows.append(Shortcut(action: d.action, key: "", modifiers: 0, value: d.value))
        }
        return rows.map { Entry(row: $0, action: Shortcuts.effective($0.action, playlist: playlist, visible: playlistVisible)) }
    }

    /// The menu follows the table: any change to it rebuilds the menu.
    private static let followsTable: NSObjectProtocol = NotificationCenter.default.addObserver(forName: Shortcuts.changed, object: nil, queue: .main) { _ in scheduleRebuild() }

    static func build(_ app: AppDelegate) -> NSMenu {
        self.app = app
        _ = followsTable
        let all = entries
        let main = NSMenu()
        /// The rows for these commands, in the order given (ties keep table order).
        func rows(_ actions: ShortcutAction..., sorted: ((Entry, Entry) -> Bool)? = nil) -> [Entry] {
            let r = all.filter { actions.contains($0.action) && !($0.row.action.isPlaylistOnly && !playlist) }
            return sorted.map { r.sorted(by: $0) } ?? r
        }
        func add(_ m: NSMenu, _ list: [Entry]) {
            for e in list { m.addItem(commandItem(e, app)) }
        }
        /// A separator between groups, only when both sides have items.
        func group(_ m: NSMenu, _ groups: [() -> Void]) {
            for g in groups {
                var sep: NSMenuItem?
                if let last = m.items.last, !last.isSeparatorItem { sep = .separator(); m.addItem(sep!) }
                let before = m.items.count
                g()
                if m.items.count == before, let sep { m.removeItem(sep) }
            }
        }

        // Flick
        let appMenu = submenu(main, "Flick")
        appMenu.addItem(withTitle: "About Flick", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        add(appMenu, rows(.checkForUpdates))
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(AppDelegate.showSettings), keyEquivalent: ",").target = app
        appMenu.addItem(.separator())
        let services = appMenu.addItem(withTitle: "Services", action: nil, keyEquivalent: "")
        services.submenu = NSMenu(title: "Services"); NSApp.servicesMenu = services.submenu
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Flick", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        item(appMenu, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.option, .command])
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Flick", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        // File
        let file = submenu(main, "File")
        group(file, [
            { add(file, rows(.newRecording)) },
            { add(file, rows(.openFile))
              let recentItem = file.addItem(withTitle: "Open Recent", action: nil, keyEquivalent: "")
              let recent = NSMenu(title: "Open Recent")
              recent.delegate = app
              recentItem.submenu = recent
              add(file, rows(.openMostRecent)) },
            { add(file, rows(.addSubtitleFile)) },
            { add(file, rows(.closeWindow))
              item(file, "Save…", #selector(RecorderWindowController.saveDocument(_:)), "s", [.command]) },
        ])

        // Edit: the audio recorder's commands (they go to the key recorder window; greyed out elsewhere)
        let edit = submenu(main, "Edit")
        item(edit, "Undo", #selector(RecorderWindowController.undoEdit(_:)), "z", [.command])
        item(edit, "Redo", #selector(RecorderWindowController.redoEdit(_:)), "z", [.command, .shift])
        edit.addItem(.separator())
        add(edit, rows(.trimRecording, .splitRecording))
        edit.addItem(withTitle: "Delete", action: #selector(RecorderWindowController.deleteSelection(_:)), keyEquivalent: "")

        // View
        let view = submenu(main, "View")
        group(view, [
            { add(view, rows(.toggleFullScreen)) },
            { add(view, rows(.toggleController, .togglePlaylist, .toggleInfo))
              let subsItem = view.addItem(withTitle: "Subtitles", action: nil, keyEquivalent: "")
              let subs = NSMenu(title: "Subtitles")
              subs.delegate = app
              subsItem.submenu = subs
              add(view, rows(.toggleSubtitles)) },
        ])

        // Playback (app-specific: between View and Window)
        let pb = submenu(main, "Playback")
        let speedItem = NSMenuItem(title: "Speed", action: nil, keyEquivalent: "")
        let speed = NSMenu(title: "Speed")
        speedItem.submenu = speed
        group(speed, [
            { add(speed, rows(.stepFaster, .stepSlower)) },
            { add(speed, rows(.setSpeed) { $0.row.value < $1.row.value }) },
            { add(speed, rows(.slower, .faster, .resetSpeed, .preferredSpeed)) },
        ])
        group(pb, [
            { add(pb, rows(.playPause)) },
            { add(pb, rows(.advance, .rewind) { ($0.row.value, $0.action == .rewind ? 1 : 0) < ($1.row.value, $1.action == .rewind ? 1 : 0) }) },
            { add(pb, rows(.nextFrame, .previousFrame)) },
            { if !speed.items.isEmpty { pb.addItem(speedItem) } },
            { add(pb, rows(.previousVideo, .nextVideo)) },
            { add(pb, rows(.volumeUp, .volumeDown, .mute)) },
            { pb.addItem(withTitle: "Clear Playback Cache", action: #selector(AppDelegate.clearPlaybackCache(_:)), keyEquivalent: "").target = app },
        ])

        // Window
        let win = submenu(main, "Window")
        win.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        win.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        win.addItem(.separator())
        win.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = win

        // Help
        let help = submenu(main, "Help")
        add(help, rows(.showHelp))
        // ⌘? is the system's key for Help, kept on a hidden item beside the table's own key (? by default). Not verified
        // with real keys: in an off-screen test the item answers ⌘? until a plain ? has gone through the menu bar, after
        // which AppKit has cleared its key. If ⌘? matters more than ?, give the Help row ⌘? in Settings instead.
        let std = item(help, "Flick Help", #selector(AppDelegate.showHelp(_:)), "?", [.command])
        std.target = app; std.isHidden = true; std.allowsKeyEquivalentWhenHidden = true
        help.addItem(withTitle: "Onboarding", action: #selector(AppDelegate.showOnboarding(_:)), keyEquivalent: "").target = app
        help.addItem(.separator())
        help.addItem(withTitle: "Open-Source Licenses", action: #selector(AppDelegate.showLicenses(_:)), keyEquivalent: "").target = app
        NSApp.helpMenu = help
        return main
    }

    /// One menu item for a table row: key, wording and target all come from the row.
    private static func commandItem(_ e: Entry, _ app: AppDelegate) -> NSMenuItem {
        let a = e.action
        let title = Shortcuts.title(a, e.row.value, key: e.row.key)
        let mods = NSEvent.ModifierFlags(rawValue: e.row.modifiers)
        // Close and Full Screen are the window's own commands (they work in Settings and Help too), but only from the
        // menu or a ⌘ key: a plain key such as F goes through the player, which ignores it unless its window is key
        let windowOwn = e.row.key.isEmpty || mods.contains(.command)
        let sel: Selector
        var target: AnyObject?
        switch a {
        case .closeWindow where windowOwn: sel = #selector(NSWindow.performClose(_:))
        case .toggleFullScreen where windowOwn: sel = #selector(NSWindow.toggleFullScreen(_:))
        case .addSubtitleFile: sel = #selector(PlayerView.addSubtitleFile(_:))
        case .openFile, .openMostRecent, .showHelp, .newRecording, .checkForUpdates: sel = #selector(AppDelegate.performCommand(_:)); target = app
        case .trimRecording: sel = #selector(RecorderWindowController.trim(_:))
        case .splitRecording: sel = #selector(RecorderWindowController.split(_:))
        default: sel = #selector(PlayerView.performShortcutItem(_:))
        }
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: e.row.key)
        i.keyEquivalentModifierMask = mods
        i.representedObject = Command(a, e.row.value)
        i.target = target
        return i
    }

    /// Set whenever the playlist or its visibility changes or a player window becomes key; the menu is
    /// rebuilt only if that changes which keys mean what.
    static func setPlaylistMode(_ playlist: Bool, visible: Bool) {
        guard playlist != self.playlist || visible != playlistVisible else { return }
        self.playlist = playlist; playlistVisible = visible
        scheduleRebuild()
    }

    /// After the current event, so a menu action never replaces the menu it was started from.
    static func scheduleRebuild() {
        guard !rebuildPending else { return }
        rebuildPending = true
        DispatchQueue.main.async {
            rebuildPending = false
            if let app { NSApp.mainMenu = build(app) }
        }
    }

    @discardableResult
    private static func item(_ m: NSMenu, _ title: String, _ sel: Selector, _ key: String, _ mods: NSEvent.ModifierFlags) -> NSMenuItem {
        let i = m.addItem(withTitle: title, action: sel, keyEquivalent: key)
        i.keyEquivalentModifierMask = mods
        return i
    }

    private static func submenu(_ main: NSMenu, _ title: String) -> NSMenu {
        let host = NSMenuItem(); main.addItem(host)
        let m = NSMenu(title: title)
        host.submenu = m
        return m
    }
}

extension ShortcutAction {
    /// Previous/Next Video mean nothing without a playlist (the menu leaves them out).
    var isPlaylistOnly: Bool { self == .previousVideo || self == .nextVideo }
}

// MARK: - Open Recent, Subtitles (dynamic menus), Help

extension AppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu.title == "Open Recent" {
            let urls = NSDocumentController.shared.recentDocumentURLs
            if urls.isEmpty {
                let none = menu.addItem(withTitle: "No Recent Videos", action: nil, keyEquivalent: "")
                none.isEnabled = false
                return
            }
            for u in urls {
                let i = menu.addItem(withTitle: u.lastPathComponent, action: #selector(openRecentItem(_:)), keyEquivalent: "")
                i.target = self
                i.representedObject = u
                let icon = NSWorkspace.shared.icon(forFile: u.path)
                icon.size = NSSize(width: 16, height: 16)
                i.image = icon
                i.toolTip = u.path
            }
            menu.addItem(.separator())
            menu.addItem(withTitle: "Clear Menu", action: #selector(clearRecents(_:)), keyEquivalent: "").target = self
        } else if menu.title == "Subtitles" {
            guard let view = (NSApp.mainWindow?.contentView as? PlayerView) else {
                menu.addItem(withTitle: "No Video Open", action: nil, keyEquivalent: "").isEnabled = false
                return
            }
            view.fillSubtitlesMenu(menu)
        }
    }

    @objc func openRecentItem(_ s: NSMenuItem) {
        if let u = s.representedObject as? URL { open(u) }
    }

    @objc func clearRecents(_ s: Any?) { NSDocumentController.shared.clearRecentDocuments(s) }

    /// The most recently opened video that isn't already on screen (or the newest one, if all are).
    @objc func openMostRecent(_ s: Any?) {
        let urls = NSDocumentController.shared.recentDocumentURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
        let openPaths = Set(windows.map { $0.url.standardizedFileURL.path })
        guard let u = urls.first(where: { !openPaths.contains($0.standardizedFileURL.path) }) ?? urls.first else { NSSound.beep(); return }
        open(u)
    }

    /// Table rows for the app-level commands (they work with no video open).
    @objc func performCommand(_ s: NSMenuItem) {
        guard let c = s.representedObject as? Command else { return }
        performApp(c.action)
    }

    func performApp(_ a: ShortcutAction) {
        switch a {
        case .openFile: openDocument(nil)
        case .openMostRecent: openMostRecent(nil)
        case .showHelp: showHelp(nil)
        case .newRecording: newRecording(start: false)
        case .checkForUpdates: MainActor.assumeIsolated { Updater.shared.checkNow() }
        default: break
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        // keys without ⌘ only count in a player window (or with no window at all), never while typing in Settings
        if !item.keyEquivalent.isEmpty, !item.keyEquivalentModifierMask.contains(.command),
           let w = NSApp.keyWindow, !(w.windowController is PlayerWindowController) { return false }
        if item.action == #selector(showOnboarding(_:)) { return !windows.isEmpty }
        if let c = item.representedObject as? Command, c.action == .openMostRecent { return !NSDocumentController.shared.recentDocumentURLs.isEmpty }
        return true
    }

    @objc func showHelp(_ s: Any?) { HelpWindow.shared.show() }
    @objc func showLicenses(_ s: Any?) {
        if let u = HelpWindow.licenses { NSWorkspace.shared.open(u) }
    }
}

/// A list of every shortcut, one ruled row each, generated from the menu bar so it can't drift out of date.
final class HelpWindow: NSWindowController {
    static let shared = HelpWindow()

    private init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 560), styleMask: [.titled, .closable, .resizable],
                         backing: .buffered, defer: false)
        w.title = "Flick Help"
        w.minSize = NSSize(width: 380, height: 300)
        super.init(window: w)
        w.center()
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The LGPL notice and full license text, in the app's Resources.
    static var licenses: URL? { Bundle.main.url(forResource: "Licenses", withExtension: "txt") }

    private static let inset: CGFloat = 24

    func show() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: 8, left: Self.inset, bottom: 20, right: Self.inset)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let h = [NSAttributedString.Key.font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.labelColor]
        let b = [NSAttributedString.Key.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]
        let k = [NSAttributedString.Key.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.labelColor]
        let note = [NSAttributedString.Key.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]

        /// Every arranged view spans the stack's width inside its insets.
        func full(_ v: NSView) {
            stack.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -2 * Self.inset).isActive = true
        }
        func heading(_ t: String) {
            let l = NSTextField(labelWithAttributedString: NSAttributedString(string: t, attributes: h))
            if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(22, after: last) }
            full(l)
            stack.setCustomSpacing(6, after: l)
        }
        func rule() {
            let r = NSBox(); r.boxType = .separator
            full(r)
        }
        /// A title on the left, its keys (or a note) on the right, a rule under the row.
        func row(_ title: String, _ right: NSAttributedString) {
            let t = NSTextField(labelWithAttributedString: NSAttributedString(string: title, attributes: b))
            let r = NSTextField(labelWithAttributedString: right)
            t.setContentHuggingPriority(.defaultLow, for: .horizontal)
            t.lineBreakMode = .byTruncatingTail
            r.setContentHuggingPriority(.required, for: .horizontal)
            r.setContentCompressionResistancePriority(.required, for: .horizontal)
            let pair = NSStackView(views: [t, r])
            pair.orientation = .horizontal
            pair.distribution = .fill
            pair.edgeInsets = NSEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
            full(pair)
            rule()
        }
        func paragraph(_ a: NSAttributedString) {
            let l = NSTextField(wrappingLabelWithString: "")
            l.attributedStringValue = a
            l.isSelectable = true
            l.allowsEditingTextAttributes = true      // lets the license link be clicked
            full(l)
        }

        /// One row per command: a command with two keys shows both, side by side.
        func walk(_ m: NSMenu) {
            var rowsHere: [(title: String, keys: [String])] = []
            func collect(_ m: NSMenu) {
                for i in m.items {
                    if let sub = i.submenu, !["Services", "Open Recent", "Subtitles"].contains(sub.title) { collect(sub); continue }
                    guard !i.keyEquivalent.isEmpty, i.action != nil, !i.isHidden else { continue }
                    if let n = rowsHere.firstIndex(where: { $0.title == i.title }) { rowsHere[n].keys.append(label(i)) }
                    else { rowsHere.append((i.title, [label(i)])) }
                }
            }
            collect(m)
            for r in rowsHere {
                let caps = NSMutableAttributedString()
                for (n, key) in r.keys.enumerated() {
                    if n > 0 { caps.append(NSAttributedString(string: "  or  ", attributes: note)) }
                    caps.append(keycaps(key, k))
                }
                row(r.title, caps)
            }
        }
        for top in NSApp.mainMenu?.items ?? [] where top.submenu != nil {
            let before = stack.arrangedSubviews.count
            heading(top.submenu!.title)
            let headerCount = stack.arrangedSubviews.count
            walk(top.submenu!)
            if stack.arrangedSubviews.count == headerCount {                    // nothing with a key in this menu
                stack.arrangedSubviews[before...].forEach { stack.removeArrangedSubview($0); $0.removeFromSuperview() }
            }
        }
        heading("Gestures")
        for (g, d) in [("Swipe left or right with two fingers", "Seek (right goes forward)"),
                       ("Swipe up or down with two fingers", "Volume (up is louder)"),
                       ("Double-click the video", "Full screen"),
                       ("Pinch in or spread out", "Window size"),
                       ("Drop files or a folder on the window", "Playlist")] {
            row(g, NSAttributedString(string: d, attributes: note))
        }

        heading("Playlists")
        let up = shortcutLabel(.volumeUp), down = shortcutLabel(.volumeDown), prev = shortcutLabel(.previousVideo), next = shortcutLabel(.nextVideo)
        paragraph(NSAttributedString(string: "Open or drop several videos, or a folder (searched with its subfolders), to play them in one window. "
            + "While the list shows, \(up) \(down) move through it and \(prev) \(next) set the volume; while it's hidden, \(up) \(down) are volume and "
            + "\(prev) \(next) switch videos. While playing, the list fades with the controls. The next video starts when one ends. While paused, "
            + "switching shows only the name until you press Play. Every key here can be changed in Settings.", attributes: b))

        heading("Open-Source Software")
        let text = NSMutableAttributedString(string: "Flick is free software under the GNU General Public License version 3; its source is at "
            + "github.com/Mstormer/Flick. "
            + "AVI, VOB, MPEG and transport streams, FLV, RealMedia, Ogg, WMV and other formats macOS can't play (DivX, "
            + "MPEG-1/2, VC-1, DV, Opus, DTS, TrueHD, Vorbis, WMA…), sound-only files, and damaged MP4/MKV files are read and decoded with "
            + "libavformat, libavcodec, libavutil, libswscale and libswresample from the FFmpeg project (version 9.0.2, unmodified), licensed under the GNU Lesser "
            + "General Public License version 2.1 or later. They are separate libraries inside Flick.app/Contents/Frameworks "
            + "and can be replaced with your own build. ", attributes: b)
        var link: [NSAttributedString.Key: Any] = b
        if let u = Self.licenses { link[.link] = u }
        text.append(NSAttributedString(string: "License text and source", attributes: link))
        paragraph(text)

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = stack
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
        ])
        window?.contentView = scroll
        showWindow(nil)
    }

    /// The key of the first table row for a command, as plain text ("↑", "⌥↑").
    private func shortcutLabel(_ a: ShortcutAction) -> String {
        Shortcuts.shared.items.first { $0.action == a && !$0.key.isEmpty }?.label ?? "(no key)"
    }

    /// A shortcut as keycaps: every modifier and the key on a faint plate of its own.
    private func keycaps(_ label: String, _ attrs: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        var parts: [String] = []
        var rest = Substring(label)
        while let c = rest.first, "⌃⌥⇧⌘".contains(c) { parts.append(String(c)); rest = rest.dropFirst() }
        if !rest.isEmpty { parts.append(String(rest)) }
        var cap = attrs
        cap[.backgroundColor] = NSColor.quaternaryLabelColor
        for (n, p) in parts.enumerated() {
            if n > 0 { out.append(NSAttributedString(string: "\u{2009}", attributes: attrs)) }
            out.append(NSAttributedString(string: "\u{00A0}" + p + "\u{00A0}", attributes: cap))
        }
        return out
    }

    /// "⌃⌥⇧⌘" order, as the HIG lists modifiers.
    private func label(_ i: NSMenuItem) -> String {
        let s = i.keyEquivalentModifierMask.glyphs
        let names: [String: String] = [" ": "Space", "\u{7f}": "⌫", MainMenu.key(NSLeftArrowFunctionKey): "←", MainMenu.key(NSRightArrowFunctionKey): "→",
                                       MainMenu.key(NSUpArrowFunctionKey): "↑", MainMenu.key(NSDownArrowFunctionKey): "↓",
                                       MainMenu.key(NSPageUpFunctionKey): "Page Up", MainMenu.key(NSPageDownFunctionKey): "Page Down"]
        let key = i.keyEquivalent
        return s + (names[key] ?? (key == key.uppercased() && key != key.lowercased() ? "⇧" + key : key.uppercased()))
    }
}

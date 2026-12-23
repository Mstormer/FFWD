import AppKit

/// The menu bar. Cocoa takes ` with ⌥ or ⌃ held for a plain ` item (only that key), so ⌥`, which window switchers use, turned
/// Ambient Mode on (owner, 2026-12-22). A key someone puts on ⌥` or ⌃` themself still reaches the player's own key handling.
final class MenuBar: NSMenu {
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if e.type == .keyDown, !e.modifierFlags.intersection([.option, .control]).isEmpty, ["`", "~"].contains(e.charactersIgnoringModifiers),
           !e.modifierFlags.contains(.command) || Shortcuts.shared.match(e) == nil { return false }
        return super.performKeyEquivalent(with: e)
    }
}

/// Menu bar, following the HIG order: FFWD, File, Edit (the audio recorder's edits), View, Playback, Window, Help.
/// Every player command lives here, so each one has a visible shortcut and works with Full Keyboard Access.
/// The FFWD and Window menus are the system's and keep their keys. Every other command is a row of the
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
        return rows.map { Entry(row: $0, action: Shortcuts.effective($0, playlist: playlist, visible: playlistVisible)) }
    }

    /// The menu follows the table: any change to it rebuilds the menu.
    private static let followsTable: NSObjectProtocol = NotificationCenter.default.addObserver(forName: Shortcuts.changed, object: nil, queue: .main) { _ in scheduleRebuild() }

    /// View › Turn Vivid On/Off; renamed on every change too, not only when the menu is checked on opening.
    private static let followsHDR: NSObjectProtocol = NotificationCenter.default.addObserver(forName: HDRMode.changed, object: nil, queue: .main) { _ in titleHDRItems() }
    static func titleHDRItems() {
        func walk(_ m: NSMenu?) {
            for i in m?.items ?? [] {
                if (i.representedObject as? Command)?.action == .toggleHDRMode { i.title = L("Next Picture Mode"); i.state = .off }
                walk(i.submenu)
            }
        }
        walk(NSApp.mainMenu)
    }

    static func build(_ app: AppDelegate) -> NSMenu {
        self.app = app
        _ = followsTable
        _ = followsHDR
        let all = entries
        let main = MenuBar()
        /// The rows for these commands, in the order given (ties keep table order).
        func rows(_ actions: ShortcutAction..., sorted: ((Entry, Entry) -> Bool)? = nil) -> [Entry] {
            let r = all.filter { actions.contains($0.action) && !($0.row.action.isPlaylistOnly && !playlist) }
            return sorted.map { r.sorted(by: $0) } ?? r
        }
        func add(_ m: NSMenu, _ list: [Entry]) {
            // a command with two keys (Full Screen on ⌘F and F) is listed once, under its first key; the other key's item is
            // there but hidden, so the key still works
            var shown: [Shortcut] = []
            for e in list {
                let item = commandItem(e, app)
                if shown.contains(where: { $0.sameCommand(as: e.row) }) { item.isHidden = true; item.allowsKeyEquivalentWhenHidden = true }
                else { shown.append(e.row) }
                m.addItem(item)
            }
        }
        /// A submenu filled when it opens (menuNeedsUpdate dispatches on the unlocalized title).
        func dynamic(_ m: NSMenu, _ title: String) {
            let i = m.addItem(withTitle: L(title), action: nil, keyEquivalent: "")
            let s = NSMenu(title: title); s.delegate = app; i.submenu = s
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

        // FFWD: About alone in its group; app-wide items after Settings, in its group (HIG: the menu bar, App menu)
        let appMenu = submenu(main, "FFWD")
        appMenu.addItem(withTitle: L("About FFWD"), action: #selector(AppDelegate.showAbout(_:)), keyEquivalent: "").target = app
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("Settings…"), action: #selector(AppDelegate.showSettings), keyEquivalent: ",").target = app
        add(appMenu, rows(.checkForUpdates))
        appMenu.addItem(withTitle: L("Clear Playback Cache"), action: #selector(AppDelegate.clearPlaybackCache(_:)), keyEquivalent: "").target = app
        appMenu.addItem(.separator())
        let services = appMenu.addItem(withTitle: L("Services"), action: nil, keyEquivalent: "")
        services.submenu = NSMenu(title: "Services"); NSApp.servicesMenu = services.submenu
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("Hide FFWD"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        item(appMenu, L("Hide Others"), #selector(NSApplication.hideOtherApplications(_:)), "h", [.option, .command])
        appMenu.addItem(withTitle: L("Show All"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("Quit FFWD"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        // File: HIG order New, Open, Open Recent, Close, Save, Export (menu audit 2026-12-20)
        let file = submenu(main, L("File"))
        group(file, [
            { add(file, rows(.newRecording)) },
            { add(file, rows(.openFile, .openInNewWindow, .openURL))
              dynamic(file, "Open Recent")
              add(file, rows(.openMostRecent)) },
            { add(file, rows(.closeWindow)) },
            { item(file, L("Save…"), #selector(RecorderWindowController.saveDocument(_:)), "s", [.command])
              add(file, rows(.saveWebVideo, .exportAudio)) },
            { add(file, rows(.editAudio)) },
        ])

        // Edit: the standard groups first (Undo/Redo, then the Clipboard with Delete), then the audio recorder's commands
        // (they go to the key recorder window; greyed out elsewhere). The text commands go to whatever has focus (the Open URL
        // field, the subtitle search), so ⌘V pastes there; a text field's own ⌘Z still works through its field editor.
        let edit = submenu(main, L("Edit"))
        item(edit, L("Undo"), #selector(RecorderWindowController.undoEdit(_:)), "z", [.command])
        item(edit, L("Redo"), #selector(RecorderWindowController.redoEdit(_:)), "z", [.command, .shift])
        edit.addItem(.separator())
        item(edit, L("Cut"), #selector(NSText.cut(_:)), "x", [.command])
        item(edit, L("Copy"), #selector(NSText.copy(_:)), "c", [.command])
        item(edit, L("Paste"), #selector(NSText.paste(_:)), "v", [.command])
        edit.addItem(withTitle: L("Delete"), action: #selector(RecorderWindowController.deleteSelection(_:)), keyEquivalent: "")
        item(edit, L("Select All"), #selector(NSText.selectAll(_:)), "a", [.command])
        edit.addItem(.separator())
        add(edit, rows(.trimRecording, .splitRecording))
        edit.addItem(withTitle: L("Start Over"), action: #selector(RecorderWindowController.startOver(_:)), keyEquivalent: "")
        edit.addItem(withTitle: L("Reduce System Audio Bleed from Mic Track"), action: #selector(RecorderWindowController.toggleCleanMicrophone(_:)), keyEquivalent: "")

        // View: the window and what is shown in and around it. The picture, sound and subtitles have menus of their own
        // after Playback (menu audit 2026-12-20: View had grown past 50 items), as IINA has them.
        let view = submenu(main, L("View"))
        group(view, [
            { add(view, rows(.toggleFullScreen, .pictureInPicture, .airPlay)) },
            { add(view, rows(.windowScale) + rows(.zoomIn) + rows(.zoomOut) + rows(.zoomReset) + rows(.lockAspect)) },
            { add(view, rows(.toggleController) + rows(.pinControlBar) + rows(.toggleInfo) + rows(.pinInfo) + rows(.togglePlaylist) + rows(.pinPlaylist) + rows(.togglePlaylistSide) + rows(.toggleSeekWave)) },
            { add(view, rows(.toggleAmbient, .toggleAmbientAll)) },
            { add(view, rows(.showLibrary))
              dynamic(view, "Library Options") },
        ])

        // Playback (app-specific menus between View and Window, most general first)
        let pb = submenu(main, L("Playback"))
        let speedItem = NSMenuItem(title: L("Speed"), action: nil, keyEquivalent: "")
        let speed = NSMenu(title: "Speed")
        speedItem.submenu = speed
        group(speed, [
            { add(speed, rows(.stepFaster, .stepSlower)) },
            { add(speed, rows(.setSpeed) { $0.row.value < $1.row.value }) },
            { add(speed, rows(.slower, .faster, .resetSpeed, .preferredSpeed)) },
        ])
        group(pb, [
            { add(pb, rows(.playPause)) },
            { add(pb, rows(.previousVideo, .nextVideo)) },
            // only the 10-second skips at the top level (owner 2026-12-12: ten skip items were too many); the others in a Skip
            // submenu, keys and all (HIG: disable, don't hide; a submenu when one term starts many items). With no 10-second
            // row, the shortest skips stay at the top.
            { let skips = rows(.advance, .rewind) { ($0.row.value, $0.action == .rewind ? 1 : 0) < ($1.row.value, $1.action == .rewind ? 1 : 0) }
              let keep = skips.contains { $0.row.value == 10 } ? 10 : skips.first?.row.value
              add(pb, skips.filter { $0.row.value == keep })
              let more = skips.filter { $0.row.value != keep }
              if !more.isEmpty {
                  let item = NSMenuItem(title: L("Skip"), action: nil, keyEquivalent: ""), sub = NSMenu(title: "Skip")
                  item.submenu = sub; add(sub, more); pb.addItem(item)
              }
              let jumps = rows(.jumpToPercent) { $0.row.value < $1.row.value }
              if !jumps.isEmpty {
                  let item = NSMenuItem(title: L("Jump To"), action: nil, keyEquivalent: ""), sub = NSMenu(title: "Jump To")
                  item.submenu = sub; add(sub, jumps); pb.addItem(item)
              } },
            { add(pb, rows(.nextFrame, .previousFrame)) },
            { if !speed.items.isEmpty { pb.addItem(speedItem) } },
            { add(pb, rows(.toggleShuffle, .toggleLoop, .toggleABLoop)) },
            { dynamic(pb, "Chapters")
              add(pb, rows(.nextChapter, .previousChapter)) },
        ])

        // Video: how the picture is shaped, turned and coloured
        let video = submenu(main, L("Video"))
        group(video, [
            { add(video, rows(.videoFit))
              let aspectItem = NSMenuItem(title: L("Aspect Ratio"), action: nil, keyEquivalent: "")
              let aspect = NSMenu(title: "Aspect Ratio")
              aspectItem.submenu = aspect
              video.addItem(aspectItem)
              group(aspect, [
                  { add(aspect, rows(.resetAspect)) },
                  { add(aspect, rows(.setAspect)) },                  // table order: the presets as offered, then any the user added
                  { add(aspect, rows(.customAspect)) },
                  { add(aspect, rows(.cycleAspect)) },
              ]) },
            { add(video, rows(.rotateRight, .rotateLeft))
              // Flip › Horizontally / Vertically (owner 2026-12-20); the items keep their full titles for the shortcut table
              let flipItem = NSMenuItem(title: L("Flip"), action: nil, keyEquivalent: ""), flip = NSMenu(title: "Flip")
              flipItem.submenu = flip; add(flip, rows(.flipHorizontal, .flipVertical)); video.addItem(flipItem) },
            { dynamic(video, "Picture")                             // Default, Vivid and the presets, ticked; Next Picture Mode is the table's row
              add(video, rows(.toggleHDRMode, .togglePictureControls)) },
            { dynamic(video, "Stream Quality") },
            { add(video, rows(.screenshot)) },
        ])

        // Audio
        let audio = submenu(main, L("Audio"))
        group(audio, [
            { dynamic(audio, "Audio Track")
              add(audio, rows(.cycleAudioTrack)) },
            { add(audio, rows(.audioDelayEarlier, .audioDelayLater, .resetAudioDelay)) },
            { add(audio, rows(.volumeUp, .volumeDown, .mute))
              dynamic(audio, "Sound Output") },
        ])

        // Subtitles: the track list is the "Subtitles" submenu the delegate fills (dispatch by that title), shown as Subtitle Track
        let subs = submenu(main, L("Subtitles"))
        group(subs, [
            { dynamic(subs, "Subtitles"); subs.items.last?.title = L("Subtitle Track")
              add(subs, rows(.toggleSubtitles, .toggleSecondSubtitles, .cycleSubtitles)) },
            { add(subs, rows(.addSubtitleFile) + (OpenSubtitles.enabled ? rows(.searchSubtitles) : [])) },
            { add(subs, rows(.subtitleDelayEarlier, .subtitleDelayLater, .resetSubtitleDelay)) },
            { add(subs, rows(.subtitlesLarger, .subtitlesSmaller, .resetSubtitleSize)) },
        ])

        // Window
        let win = submenu(main, L("Window"))
        win.addItem(withTitle: L("Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        win.addItem(withTitle: L("Zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        win.addItem(.separator())
        win.addItem(withTitle: L("Bring All to Front"), action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = win

        // Help
        let help = submenu(main, L("Help"))
        add(help, rows(.showHelp))
        // ⌘? is the system's key for Help, kept on a hidden item beside the table's own key (? by default). Not verified
        // with real keys: in an off-screen test the item answers ⌘? until a plain ? has gone through the menu bar, after
        // which AppKit has cleared its key. If ⌘? matters more than ?, give the Help row ⌘? in Settings instead.
        let std = item(help, L("FFWD Help"), #selector(AppDelegate.showHelp(_:)), "?", [.command])
        std.target = app; std.isHidden = true; std.allowsKeyEquivalentWhenHidden = true
        help.addItem(.separator())                  // HIG: additional items apart from the primary help
        help.addItem(withTitle: L("Onboarding"), action: #selector(AppDelegate.showOnboarding(_:)), keyEquivalent: "").target = app
        help.addItem(withTitle: L("Submit Bug Report…"), action: #selector(AppDelegate.submitBugReport(_:)), keyEquivalent: "").target = app
        help.addItem(.separator())
        help.addItem(withTitle: L("Open-Source Licenses"), action: #selector(AppDelegate.showLicenses(_:)), keyEquivalent: "").target = app
        help.addItem(withTitle: L("Other Projects"), action: #selector(AppDelegate.showOtherProjects(_:)), keyEquivalent: "").target = app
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
        case .closeWindow where windowOwn: sel = #selector(NSWindow.closeEvenFaded(_:))
        case .toggleFullScreen where windowOwn: sel = #selector(NSWindow.toggleFullScreen(_:))
        case .addSubtitleFile: sel = #selector(PlayerView.addSubtitleFile(_:))
        case .openFile, .openInNewWindow, .openMostRecent, .showHelp, .newRecording, .openURL, .checkForUpdates, .showLibrary, .lockAspect: sel = #selector(AppDelegate.performCommand(_:)); target = app
        case .trimRecording: sel = #selector(RecorderWindowController.trim(_:))
        case .splitRecording: sel = #selector(RecorderWindowController.split(_:))
        case .exportAudio: sel = #selector(RecorderWindowController.exportAudio(_:))     // the player's for an audio file, the edit window's own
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
            if let app { NSApp.mainMenu = build(app); titleHDRItems() }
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

extension AppDelegate {
    @objc func choosePictureMode(_ sender: NSMenuItem) { Picture.index = sender.tag }
    @objc func editPicturePresets(_ sender: Any?) { SettingsWindowController.shared.showWindow(nil); SettingsWindowController.shared.select(tab: 4) }
}
extension AppDelegate: NSMenuDelegate {
    /// Every menu this delegate fills (Open Recent, Picture, Sound Output, Subtitles ...) holds no key equivalents, so a key press need not rebuild them.
    func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>?, action: UnsafeMutablePointer<Selector?>?) -> Bool { false }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu.title == "Library Options" { Library.shared.fill(menu); return }
        if menu.title == "Open Recent" {
            let urls = NSDocumentController.shared.recentDocumentURLs
            if urls.isEmpty {
                let none = menu.addItem(withTitle: L("No Recent Videos"), action: nil, keyEquivalent: "")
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
            menu.addItem(withTitle: L("Clear Menu"), action: #selector(clearRecents(_:)), keyEquivalent: "").target = self
        } else if menu.title == "Picture" {
            for (n, t) in Picture.titles.enumerated() {
                if n == 2 { menu.addItem(.separator()) }
                let i = menu.addItem(withTitle: t, action: #selector(choosePictureMode(_:)), keyEquivalent: "")
                i.target = self; i.tag = n; i.state = n == Picture.index ? .on : .off
            }
            menu.addItem(.separator())
            menu.addItem(withTitle: L("Edit Presets…"), action: #selector(editPicturePresets(_:)), keyEquivalent: "").target = self
        } else if menu.title == "Sound Output" {
            fillSoundOutputMenu(menu)
        } else if ["Subtitles", "Audio Track", "Chapters", "Stream Quality"].contains(menu.title) {
            guard let view = (NSApp.mainWindow?.windowController as? PlayerWindowController)?.view else {
                menu.addItem(withTitle: L("No Video Open"), action: nil, keyEquivalent: "").isEnabled = false
                return
            }
            switch menu.title {
            case "Subtitles": view.fillSubtitlesMenu(menu, extras: false)
            case "Chapters": view.fillChaptersMenu(menu)
            case "Stream Quality": view.fillQualityMenu(menu)
            default: view.fillAudioMenu(menu)
            }
        }
    }

    /// Audio › Sound Output: the Mac's own output, or any outputs ticked (two or more play together, e.g. two headphones).
    func fillSoundOutputMenu(_ menu: NSMenu) {
        let chosen = SoundOutput.chosen, all = SoundOutput.outputs(), live = chosen.filter { u in all.contains { $0.uid == u } }
        let mac = menu.addItem(withTitle: L("This Mac’s Output"), action: #selector(chooseSoundOutput(_:)), keyEquivalent: "")
        mac.target = self; mac.state = live.isEmpty ? .on : .off
        menu.addItem(.separator())
        let note = menu.addItem(withTitle: L("Tick two or more to play on all of them"), action: nil, keyEquivalent: ""); note.isEnabled = false
        for d in all.sorted(by: { ($0.bluetooth ? 0 : 1, $0.name) < ($1.bluetooth ? 0 : 1, $1.name) }) {
            let i = menu.addItem(withTitle: d.name, action: #selector(chooseSoundOutput(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = d.uid; i.state = chosen.contains(d.uid) ? .on : .off
        }
    }
    @objc func chooseSoundOutput(_ s: NSMenuItem) {
        if let uid = s.representedObject as? String { SoundOutput.toggle(uid) } else { SoundOutput.chosen = [] }
        let names = SoundOutput.outputs().filter { SoundOutput.chosen.contains($0.uid) }.map(\.name)
        let text = names.isEmpty ? L("Sound: This Mac’s Output") : String(format: L("Sound: %@"), names.joined(separator: " + "))
        (NSApp.mainWindow?.windowController as? PlayerWindowController)?.view.flashMessage(text)
    }

    @objc func openRecentItem(_ s: NSMenuItem) {
        if let u = s.representedObject as? URL { open(u) }
    }

    @objc func clearRecents(_ s: Any?) { NSDocumentController.shared.clearRecentDocuments(s); RecentOpens.clear(); Self.recentWalk = nil }   // ⌥R forgets them too, also the list it was part-way through (owner, 2026-12-22)

    /// Open Most Recent (⌥R). With a video in front (or the Library's player, the Library in front) it replaces that
    /// video with the one opened before it, and each press goes one further back through Open Recent, in that same
    /// window (owner, 2026-12-14: a second player came up instead, whenever the walk's window had lost the keys or moved
    /// on). Files on show in other windows are skipped; a beep past the oldest. With no video in front (none open, or a
    /// blank window) it opens the most recent one not on show. The list is the one from the first press of a walk,
    /// since each open reorders it.
    private static var recentWalk: (list: [URL], i: Int, wc: PlayerWindowController)?
    @objc func openMostRecent(_ s: Any?) {
        func path(_ u: URL) -> String { RecentOpens.key(u) }
        let key = NSApp.keyWindow
        let front = windows.first { $0.window === key } ?? (Library.made && key != nil && Library.shared.owns(key!) ? Library.shared.keyTarget() : nil)
        if let wc = front, !wc.isEmpty, let cur = wc.url {
            let list: [URL], i: Int
            if let w = Self.recentWalk, w.wc === wc, w.list.indices.contains(w.i), path(w.list[w.i]) == path(cur) { list = w.list; i = w.i }
            else {
                list = RecentOpens.list()
                i = list.firstIndex { path($0) == path(cur) } ?? -1
            }
            let others = Set(windows.filter { $0 !== wc }.compactMap { $0.url.map(path) })
            guard let n = list.indices.first(where: { $0 > i && path(list[$0]) != path(cur) && !others.contains(path(list[$0])) && RecentOpens.there(list[$0]) })
            else { NSSound.beep(); return }
            Self.recentWalk = (list, n, wc)
            RecentOpens.note(list[n])
            wc.show([list[n]])
            return
        }
        let urls = RecentOpens.list().filter(RecentOpens.there)
        let openPaths = Set(windows.compactMap { $0.url.map(path) })
        guard let i = urls.firstIndex(where: { !openPaths.contains(path($0)) }) ?? urls.indices.first else { NSSound.beep(); return }
        open(urls[i])
        Self.recentWalk = windows.first(where: { $0.url.map(path) == path(urls[i]) }).map { (urls, i, $0) }
    }

    /// Table rows for the app-level commands (they work with no video open).
    @objc func performCommand(_ s: NSMenuItem) {
        guard let c = s.representedObject as? Command else { return }
        performApp(c.action)
    }

    /// Help › Submit Bug Report… (owner 2026-12-12): a new GitHub issue with the FFWD and macOS versions filled in, plus a report
    /// file (`Diagnostics.makeReport`: the open videos, the sound devices, FFWD's hang and quit records, macOS's crash reports for FFWD) shown in Finder for the user
    /// to read and drag into the issue. Nothing leaves the Mac until they attach it and submit in the browser.
    @objc func submitBugReport(_ s: Any?) {
        // paused, so the picture that was showing is the one compared
        ((NSApp.mainWindow ?? NSApp.keyWindow)?.windowController as? PlayerWindowController)?.view.pauseForAnother()
        Task { @MainActor in self.submitBugReport(video: await VideoReport.text()) }
    }
    private func submitBugReport(video: String) {
        let v = Diagnostics.versions(), report = Diagnostics.makeReport(video: video)
        let attach = report == nil ? "" : "\n**Report file** (FFWD put it in Finder; drag \(report!.lastPathComponent) here)\n\n"
        let body = "**What happened**\n\n\n**What you expected**\n\n\n**Steps to reproduce**\n1. \n\n**File type** (e.g. MKV, MP4; please don't attach private videos)\n\n\(attach)\n---\n\(v.app), \(v.os), \(v.model)"
        var c = URLComponents(string: "https://github.com/Mstormer/FFWD/issues/new")!
        c.queryItems = [URLQueryItem(name: "labels", value: "bug"), URLQueryItem(name: "body", value: body)]
        if let r = report { NSWorkspace.shared.activateFileViewerSelecting([r]) }
        if let u = c.url { NSWorkspace.shared.open(u) }
    }

    func performApp(_ a: ShortcutAction) {
        switch a {
        case .openFile: openDocument(nil)
        case .openInNewWindow: openInNewWindow()
        case .openMostRecent: openMostRecent(nil)
        case .showHelp: showHelp(nil)
        case .newRecording: newRecording(start: false)
        case .checkForUpdates: MainActor.assumeIsolated { Updater.shared.checkNow() }
        case .openURL: openURLPrompt()
        case .lockAspect: WindowAspect.locked.toggle()
        case .showLibrary: Library.shared.toggle(); DispatchQueue.main.async { _ = Library.tabIn() }   // opened: the caret is in its search field
        default: break
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        // keys without ⌘ only count in a player window (or with no window at all), never while typing in Settings
        if !item.keyEquivalent.isEmpty, !item.keyEquivalentModifierMask.contains(.command),
           let w = NSApp.keyWindow, Library.typingNow || !(w.windowController is PlayerWindowController || Library.holdsNow(w)) { return false }
        if let c = item.representedObject as? Command, c.action == .openMostRecent { return !RecentOpens.list().isEmpty }
        if let c = item.representedObject as? Command, c.action == .lockAspect { item.state = WindowAspect.locked ? .on : .off; return true }   // ticked while locked (HIG: a checkmark shows an attribute in effect)
        if item.action == #selector(undoEdit(_:)) || item.action == #selector(redoEdit(_:)) {
            let undo = item.action == #selector(undoEdit(_:))
            if let t = NSApp.keyWindow?.firstResponder as? NSTextView, let u = t.undoManager, undo ? u.canUndo : u.canRedo { item.title = undo ? L("Undo") : L("Redo"); return true }
            let name = undo ? VideoHistory.shared.undoName : VideoHistory.shared.redoName
            item.title = name.map { String(format: undo ? L("Undo %@") : L("Redo %@"), $0) } ?? (undo ? L("Undo") : L("Redo"))
            return name != nil
        }
        return true
    }

    @objc func showHelp(_ s: Any?) { HelpWindow.shared.show() }
    /// The standard About panel with FFWD's credits laid out as Docuria's are: links first, then one line per library.
    @objc func showAbout(_ s: Any?) {
        NSApp.orderFrontStandardAboutPanel(options: [.credits: About.credits()])
        About.linkCopyright()
    }
    @objc func showLicenses(_ s: Any?) {
        if let u = HelpWindow.licenses { NSWorkspace.shared.open(u) }
    }
    @objc func showOtherProjects(_ s: Any?) { NSWorkspace.shared.open(URL(string: "https://amplifyinteractions.com")!) }
}

extension NSWindow {
    /// Close (⌘W). A player first drops just its video where it can (`PlayerWindowController.closeVideo`).
    /// `performClose` does nothing while the close button is faded out, which the player does while a
    /// video plays (owner, 2026-12-14: ⌘W only worked when paused). Asks the delegate as performClose would.
    @objc func closeEvenFaded(_ s: Any?) {
        if Library.made, Library.shared.owns(self) { Library.shared.close(); return }   // its drawer has no close button (owner, 2026-12-14)
        if let pc = windowController as? PlayerWindowController, pc.closeVideo() { return }   // a playlist, or the last video
        guard let b = standardWindowButton(.closeButton), b.alphaValue < 0.01, styleMask.contains(.closable) else { performClose(s); return }
        if let d = delegate, d.responds(to: #selector(NSWindowDelegate.windowShouldClose(_:))), d.windowShouldClose?(self) == false { return }
        close()
    }
}

/// The About panel's credits (the version and © AmplifyInteractions.com come from the Info.plist).
enum About {
    static func credits() -> NSAttributedString {
        let small = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let plain: [NSAttributedString.Key: Any] = [.font: small, .foregroundColor: NSColor.secondaryLabelColor]
        let out = NSMutableAttributedString()
        func add(_ t: String) { out.append(NSAttributedString(string: t, attributes: plain)) }
        func link(_ t: String, _ u: String) {   // a link never breaks across lines (no-break spaces and hyphens)
            let kept = t.replacingOccurrences(of: " ", with: "\u{00A0}").replacingOccurrences(of: "-", with: "\u{2011}")
            out.append(NSAttributedString(string: kept, attributes: plain.merging([.link: URL(string: u)!]) { $1 }))
        }
        add(L("Website:") + " "); link("amplifyinteractions.com/ffwd", "https://amplifyinteractions.com/ffwd/")
        add("\n" + L("Source code:") + " "); link("github.com/Mstormer/FFWD", "https://github.com/Mstormer/FFWD")
        add("\n" + L("License:") + " "); link("GNU GPL v3", "https://www.gnu.org/licenses/gpl-3.0.html")
        add("\n\n")
        let spaced = NSMutableParagraphStyle(); spaced.paragraphSpacing = 4
        out.append(NSAttributedString(string: [
            "FFmpeg 9.0.2 — GNU LGPL v2.1, © the FFmpeg developers.",
            "LAME 4.0 (MP3 saving) — GNU LGPL, © The LAME Project.",
            "dav1d 1.5.5 (AV1 video) — BSD 2-Clause License, © VideoLAN and dav1d authors.",
            "Sparkle 2.10.1 (updates) — MIT License, © Andy Matuschak, the Sparkle Project and contributors.",
        ].joined(separator: "\n"), attributes: plain.merging([.paragraphStyle: spaced]) { $1 }))
        add("\n\n" + L("Source for FFmpeg, LAME and dav1d:") + " ")
        link(L("Third-party source"), "https://github.com/Mstormer/FFWD/releases/tag/third-party-source")
        add("\n" + String(format: L("Full license texts: Help › %@"), L("Open-Source Licenses")))
        return out
    }

    /// The panel's © line (NSHumanReadableCopyright) opens amplifyinteractions.com when clicked (owner, 2026-12-14).
    /// The standard panel has no option for that, so its label is found by its text and given a link.
    @discardableResult static func linkCopyright(_ text: String? = nil) -> NSTextField? {
        guard let c = text ?? Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String, !c.isEmpty,
              let url = URL(string: "https://amplifyinteractions.com") else { return nil }
        func find(_ v: NSView) -> NSTextField? {
            if let f = v as? NSTextField, f.stringValue == c { return f }
            for s in v.subviews { if let f = find(s) { return f } }
            return nil
        }
        for w in NSApp.windows where w.isVisible {
            guard let root = w.contentView, let f = find(root) else { continue }
            let a = NSMutableAttributedString(attributedString: f.attributedStringValue)
            a.addAttribute(.link, value: url, range: NSRange(location: 0, length: a.length))
            f.allowsEditingTextAttributes = true; f.isSelectable = true   // a label shows and follows a link only when selectable
            f.attributedStringValue = a
            f.toolTip = "amplifyinteractions.com"
            // the panel leaves 8 pt above the line and 20 below it: even them out so it sits in the middle of its strip (owner, 2026-12-14)
            if let row = f.enclosingScrollView, let stack = row.superview as? NSStackView, let i = stack.arrangedSubviews.firstIndex(of: row), i > 0 {
                let above = stack.customSpacing(after: stack.arrangedSubviews[i - 1]), gapAbove = above == NSStackView.useDefaultSpacing ? stack.spacing : above
                let even = ((gapAbove + stack.edgeInsets.bottom) / 2).rounded()
                stack.setCustomSpacing(even, after: stack.arrangedSubviews[i - 1])
                stack.edgeInsets.bottom = even
            }
            return f
        }
        return nil
    }
}

/// A list of every shortcut, one ruled row each, generated from the menu bar so it can't drift out of date.
final class HelpWindow: NSWindowController {
    static let shared = HelpWindow()

    private init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 560), styleMask: [.titled, .closable, .resizable],
                         backing: .buffered, defer: false)
        w.title = L("FFWD Help")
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
                    guard !i.keyEquivalent.isEmpty, i.action != nil else { continue }
                    // a hidden item is a command's second key (see add): listed beside its first; the hidden system ⌘? Help item is left out
                    if i.isHidden && (!i.allowsKeyEquivalentWhenHidden || i.action == #selector(AppDelegate.showHelp(_:)) || !rowsHere.contains(where: { $0.title == i.title })) { continue }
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
        heading(L("Gestures"))
        for (g, d) in [(L("Swipe left or right with two fingers"), L("Seek (right goes forward)")),
                       (L("Swipe up or down with two fingers"), L("Volume (up is louder)")),
                       (L("Double-click the video"), DoubleClick.choice.title),
                       (L("Double-click the top of the window"), L("Maximize")),
                       (L("Pinch in or spread out"), L("Window size")),
                       (L("Drop files or a folder on the window"), L("Playlist"))] {
            row(g, NSAttributedString(string: d, attributes: note))
        }
        paragraph(NSAttributedString(string: L("Double-clicking the strip beside the window buttons does what title bars do on this Mac (System Settings › Desktop & Dock)."), attributes: b))

        heading(L("Playlists"))
        let up = shortcutLabel(.volumeUp), down = shortcutLabel(.volumeDown), prev = shortcutLabel(.previousVideo), next = shortcutLabel(.nextVideo)
        paragraph(NSAttributedString(string: String(format: L("Open or drop several videos, or a folder (searched with its subfolders), to play them in one window. While the list shows, %1$@ %2$@ move through it and %3$@ %4$@ set the volume; while it's hidden, %5$@ %6$@ are volume and %7$@ %8$@ switch videos. While playing, the list fades with the controls. The next video starts when one ends. While paused, switching shows only the name until you press Play. Every key here can be changed in Settings."), up, down, prev, next, up, down, prev, next), attributes: b))

        heading(L("Audio, Chapters and Delays"))
        let au = shortcutLabel(.cycleAudioTrack), ae = shortcutLabel(.audioDelayEarlier), al = shortcutLabel(.audioDelayLater)
        let se = shortcutLabel(.subtitleDelayEarlier), sl = shortcutLabel(.subtitleDelayLater), shot = shortcutLabel(.screenshot)
        paragraph(NSAttributedString(string: String(format: L("A file with several audio tracks lists them in Audio › Audio Track; %1$@ goes to the next. Chapters (MP4, MOV, MKV and anything FFmpeg reads) are in Playback › Chapters and marked on the seek bar. %2$@ and %3$@ move the sound earlier or later against the picture, and %4$@ and %5$@ do the same for subtitles; each is kept for that file. Audio delay isn't available for the few files AVPlayer plays (HDR, rotated, embedded captions in MP4/MOV), and built-in captions can't be delayed. %6$@ saves the frame on screen at the video's own size as a PNG in Pictures/FFWD."), au, ae, al, se, sl, shot), attributes: b))

        heading(L("Fit, Fill or Stretch"))
        paragraph(NSAttributedString(string: L("In full screen the picture is shown whole, with black bars where the screen is a different shape. Video › Picture (⇧F) changes that: Fill enlarges it until the bars are gone and cuts the edges off; Stretch pulls it to the corners and distorts it; Fit puts it back. The choice is kept for every video. It shapes FFWD's own window and full screen, and so what Screen Mirroring shows; an AirPlay screen always shows the picture whole (macOS has no setting for it)."), attributes: b))

        heading(L("HDR Video"))
        paragraph(NSAttributedString(string: String(format: L("Settings › Audio/Visual › Picture sets how video looks, HDR10, HLG and HDR10+ included; Video › Next Picture Mode (%1$@) steps through Default, Vivid and the presets made in Settings › Audio/Visual (sliders for brightness, contrast, saturation, gamma and hue), and Video › Picture lists them. Video › Picture Controls (%2$@) slides the same sliders in over the video. Either changes the picture while a video plays. Default: macOS shows it with your screen's extra brightness. Vivid: FFWD maps it itself. On a normal screen mid-tones come out brighter and colours fuller; on an HDR screen bright highlights are fitted to what the screen can show. Vivid also shows standard video with the 2.4 curve films are graded for: deeper shadows and richer colour. Rotated files and files with built-in captions get the 2.4 curve too; web addresses and AirPlay look the same either way."), shortcutLabel(.toggleHDRMode), shortcutLabel(.togglePictureControls)), attributes: b))

        heading(L("Audio Files"))
        paragraph(NSAttributedString(string: String(format: L("An audio file shows its cover when it has one. Pointing at the seek bar shows the waveform around that moment in place of a picture, and ⌥-click on the seek bar (or View › Waveform Seek Bar) draws the bar itself as the file's waveform, filled as it plays; a video with sound gets the same bar. Holding ⌥ while pointing at a video's seek bar shows the waveform there in place of the picture.  Dragging sideways on the speed figure changes the speed; dragging on the subtitles button moves subtitles lower or higher (sideways) or changes their size (up and down).File › Edit Audio… (%1$@) opens the file in the recorder's editor: trim, split, delete, and a Volume slider for the selection, the clip under the playhead or the whole file (up to +12 dB, down to Off). File › Export Audio As… (%2$@) saves it as M4A, MP3, Ogg or WAV. Both work on a copy: the file itself is never changed, and a save over it is refused. Sound with more than two channels is mixed to stereo there, and rates above 48 kHz are brought down to it."), shortcutLabel(.editAudio), shortcutLabel(.exportAudio)), attributes: b))

        heading(L("Loop, Pinned and AirPlay"))
        paragraph(NSAttributedString(string: L("Loop repeats the video; A-B Loop sets a start, then an end, then clears; both show as red lines on the seek bar."), attributes: b))
        paragraph(NSAttributedString(string: L("Pin Window (⌥P) keeps the player above every app, where it is and as big as it is, with all its gestures and controls. Any number of windows can be pinned at once, and each can still be moved and resized. The touch button beside the window buttons switches gestures and controls off, so nothing is set off by accident. Settings › General can move a pinned window to its last place instead."), attributes: b))
        paragraph(NSAttributedString(string: L("AirPlay: the AirPlay button on the bar reopens the video on an AirPlay screen at the same second. MP4, MOV and M4V files with H.264 or HEVC video go as they are. MKV, TS, M2TS and AVI files with H.264 or HEVC video are sent from this Mac as they play, picture quality unchanged: keep the Mac awake and on the same network as the screen. Playlists stay on that screen, where the TV's volume applies, and speeds go up to 2×."), attributes: b))
        paragraph(NSAttributedString(string: AirPlayPlan.canConvert ? L("Other video formats are converted by this Mac while they play on the TV, which uses more power.") : L("Other video formats can't be sent yet (use the Mac's Screen Mirroring)."), attributes: b))
        paragraph(NSAttributedString(string: L("Text subtitles of the files this Mac sends go to the TV too, with the second track and the delay; the TV sets their size. If a TV doesn't take them, FFWD says so and they show on the Mac. Picture subtitles, and subtitle files beside an MP4 or MOV, show on the Mac only."), attributes: b))
        paragraph(NSAttributedString(string: L("The first time, the AirPlay button opens the macOS list to choose a TV. From then on, until you quit FFWD, clicking the button shows a menu with the TV's name: one click plays the video there. While it is there the button shows that name, and This Mac in the menu brings the video back at the same second. ⌥-click the button for the macOS list with every AirPlay device."), attributes: b))

        heading(L("Web Videos"))
        paragraph(NSAttributedString(string: L("File › Open URL… plays an http or https address, including HLS streams, through macOS's own player (so no frame stepping or previews). A web page such as a YouTube link plays if yt-dlp is installed (brew install yt-dlp); the first time, FFWD tells you the address goes to your own yt-dlp and from there to the site. ⌘V pastes into the Open URL box."), attributes: b))

        heading(L("Subtitles"))
        paragraph(NSAttributedString(string: L("embedded tracks, Matroska text tracks, and .srt/.vtt/.ass files beside the video or in Subs. Drop one on the video, or use Subtitles › Add Subtitle File… (⇧⌘O). Subtitles › Search Online Subtitles… (⇧⌘D), also in the subtitles button's menu, turns the Library panel to its Subtitles page and looks on OpenSubtitles.com, with the words from the file name: ↓ and Return (or a double-click) save the one you pick beside the video and turn it on, ★ marks those made for this exact file, and the page follows the next video. No account needed: 5 downloads a day. Nothing is sent until you open the page; then the words, the language and the video's OpenSubtitles fingerprint (its size and a sum over its first and last 64 KB), never the video. = and − make subtitles larger or smaller (50–300 %, kept), 0 resets. The subtitles button also lists the audio tracks. a video with subtitles (its own text tracks, or a .srt/.vtt/.ass beside it or in Subs) opens with them on, in your language when one matches; files beside the video come first unless Settings › General says otherwise. Settings › Subtitles has a Lower…Higher slider for how far subtitles sit from the bottom edge; the preview there shows the place. In a large window they sit nearer the edge than before. Dragging on the subtitles button does the same from the player: sideways for lower or higher, up or down for size. Dragging sideways on the speed figure steps the speed. Two subtitles at once, for learning a language: pick a second track under Second Subtitles in the subtitles button's menu, or press ⇧C (C turns both off and on; Subtitles › Next Subtitles steps through the tracks). Settings › Subtitles › Second subtitles places it stacked at the bottom above or below the first, or at the top of the picture (the badges then move to the top edge), and sets its distance from the first, its size as a share of the first's, and how much of the picture's width both may take. Dragging on the subtitles button moves and resizes both."), attributes: b))

        heading(L("Seeking and Speed"))
        paragraph(NSAttributedString(string: L("exact frames, frame stepping, and a preview picture on the seek bar. The info panel (I) shows the frame number, \"Frame 53 of 247\", and follows each step; files played through FFmpeg show an estimate marked ≈. change it while playing with no pause or mute and pitch kept. The right-hand time can show the time left at the current speed."), attributes: b))

        paragraph(NSAttributedString(string: L("⌥1 to ⌥9 jump to 10 to 90 percent of the video, and ⌥0 to the start. Settings › Shortcuts can put them on other keys."), attributes: b))

        heading(L("Web Video Copies"))
        paragraph(NSAttributedString(string: L("File › Open URL… (⌘U) plays an http or https address, HLS included. With yt-dlp installed, pages such as YouTube links play too, as an HLS stream; the quality button beside the subtitles button caps the resolution. Above 2× FFWD saves a copy in the background and switches to it; Settings › General › Web videos sets how long copies are kept and how much space they may take (a preset, or Other… for any size from 1 to 1000 GB), lists them, shows them in Finder and clears them. A video file on a server that can't stream (it ignores byte ranges, as some static hosts do) is downloaded first, with its progress shown, and plays from that copy; yt-dlp isn't needed for it."), attributes: b))

        heading(L("Save Video As"))
        paragraph(NSAttributedString(string: L("File › Save Video As… saves the open video where you choose. Same as original moves a web video's saved copy out of the cache (a file of your own is copied), with no conversion. H.265 MP4, fast converts with the Mac's own hardware encoder. H.265 MP4, smallest uses HandBrake's command-line tool when it is installed (Settings › Add-ons installs it with Homebrew; FFWD never bundles it): x265 at quality 22, no cropping, the first sound track copied. More Options sets the quality, HandBrake's speed and a largest size (2160p, 1080p, 720p, 480p). A small window shows progress, the time left and Cancel. Both conversions keep one sound track and no subtitles."), attributes: b))
        paragraph(NSAttributedString(string: L("H.264 MP4 is for older TVs, browsers and apps that don't play H.265; HDR video becomes standard colour in it. Sound only, M4A or MP3, saves the sound track you are listening to, in stereo, without the picture; AAC sound goes into an M4A unchanged when macOS can read the file."), attributes: b))
        paragraph(NSAttributedString(string: L("For sound only, More Options sets the bitrate, from 32 to 320 kbps. M4A starts at Original AAC, which copies AAC sound with no loss and makes any other sound 192 kbps."), attributes: b))

        heading(L("The Library"))
        paragraph(NSAttributedString(string: L("View › Library (⌘L) slides a saved list of files out of the player's left, right or bottom edge, or shows it in a small window of its own (the ⋯ button or View › Library Options chooses; one more button moves it out and back). It stays between launches. Add files with +, by dropping them, or with Add the Current Video; search by name; remove one (Delete) or Clear All. Right-click a column title to choose what shows: Name, Path, Kind, Duration, Last Position, Date Added. Double-click or Return plays the file in place of the video in the front player window (or the pinned one), on its own rather than as a playlist; with Play All in Order the files after it, as listed, follow one by one. A file left partway through asks whether to resume or start from the beginning (tick \"Always do this\", or choose in the options, to stop asking). A moved or renamed file is found again; a missing one is dimmed. Keep on Top holds the separate window above FFWD's windows, and above every app while a video is pinned. The Library comes back at launch if it was open when FFWD quit."), attributes: b))

        heading(L("Opening, Closing and Undo"))
        paragraph(NSAttributedString(string: L("a blank player to drop a video or folder on, or click to choose one. A checkbox brings back the Open dialog at launch. every video reopens where you left it and starts playing. Settings › General turns either off: Play videos when they open, Resume where you left off. FFWD › Clear Playback Cache forgets every place. while a video is open, opening another (from Finder, File › Open or the browser extension) opens it in a new window and pauses the one playing. Settings › General › Opening another video can instead replace the open video, add the new one to its playlist, or open side by side with all playing: choosing several files at once then opens a window each, tiled across the screen, to compare them. Any number of windows can play at once; pressing play is never blocked. drag a video from the playlist out of the window and it opens in a window of its own where you let go. The video that was playing carries on from the same moment, and the window it left shows the next one, paused. Library rows drag out the same way (several at once open as one window's playlist); hold ⌥ as you start the drag to hand the file to Finder or another app instead. Right-click a row in either list for Open in New Window. File › Close (⌘W) in a playlist takes the video out of the list and plays the next one. On the last video it closes the window; an open Library stays open in its own window, right where it was. Closing the last window doesn't quit FFWD (⌘Q does): it waits in the Dock holding no video, and a click on its Dock icon brings up an empty player. Edit › Undo (⌘Z) and Redo (⇧⌘Z) take back opening, switching and closing videos: a closed window comes back where it was, with the same video at the same moment. ⌘W with only the Library open closes it. ⌥R (Open Most Recent) replaces the video in front with the one opened before it, web videos included (played again from the page, where you left off); File › Open Recent › Clear Menu clears that list too. a new video opens at the width you last sized the player to, in its own shape (never taller than the screen)."), attributes: b))

        paragraph(NSAttributedString(string: L("File › Open in New Window… (⌥⌘O) always opens a new window, with several files as its playlist. Settings › General › Opening another video can do the same for everything you open, with the other videos still playing."), attributes: b))

        heading(L("File Info"))
        paragraph(NSAttributedString(string: L("container, codecs, resolution, frame rate, HDR and Dolby Vision profile, channels, bitrate, language and which decoder is playing. Click a line to show only that line, compact (the file name alone, other lines with their label); click a heading to show only that section; click again, or hide the info, to show everything. A pinned frame number keeps counting as you step."), attributes: b))

        heading(L("Ambient Mode"))
        paragraph(NSAttributedString(string: L("(View › Ambient Mode) darkens the screen around the player window and lights it with the colours at the edges of the picture, each spreading outward from the middle of the picture, soft and out to the edges of the screen. It follows the video while it plays (Settings › Audio/Visual › Ambient, 1 to 60 times a second, 10 by default) and holds still while paused. ⇧   spreads it over every screen. While it shows and FFWD is in front, the menu bar and the Dock hide until the pointer reaches them. In full screen it lights the bars around the picture instead. Pinning the window hides it, and a click on the dark area brings the player forward."), attributes: b))

        heading(L("Equalizer and Spatial Audio"))
        paragraph(NSAttributedString(string: L("Settings › Audio/Visual › Sound has a 10-band equalizer (31 Hz to 16 kHz, 12 dB up or down) with presets (Flat, Bass Boost, Bass Reducer, Treble Boost, Treble Reducer, Voice, Loudness, Small Speakers) and your own saved ones. It works on every file and web video except live streams (HLS). Settings › Audio/Visual › Sound › Spatial audio with head tracking puts stereo and surround sound around you on AirPods and other headphones, through Apple's spatial audio renderer; with head tracking (macOS 15 and later) the sound stays put as you turn your head. Files macOS plays itself (web videos, AirPlay, files with built-in captions) follow the Spatial Audio choice in Control Center."), attributes: b))

        heading(L("Picture Presets"))
        paragraph(NSAttributedString(string: L("Settings › Audio/Visual › Picture has sliders for brightness, contrast, saturation, gamma and hue that change the playing video as you move them. Moving a slider in Default or Vivid makes a preset; one made from Vivid starts with the sliders where Vivid puts standard video (Gamma −8, Saturation +3). Video › Picture lists Default, Vivid and your presets, and Video › Next Picture Mode (⇧H) steps through them. Web videos, AirPlay, rotated files, files with built-in captions and screenshots stay unadjusted. SDR video matches IINA and mpv instead of macOS's lighter default, also in files macOS plays itself (rotated phone videos, built-in captions); web videos and AirPlay keep macOS's look."), attributes: b))

        heading(L("Dolby Vision"))
        paragraph(NSAttributedString(string: L("Settings › Audio/Visual › Picture, Video › Picture, or Video › Next Picture Mode (⇧H). Default lets macOS show HDR10, HLG and HDR10+ with the screen's extra brightness. Dolby Vision: profile 5 in MP4 and MKV plays through macOS's Dolby Vision decoder; in TS and other files FFmpeg plays, and for hover pictures and screenshots, FFWD applies the Dolby Vision colour data itself (as IINA and mpv do), so the picture is no longer green and purple, and then shows it like any HDR10 video: macOS's look in Default, FFWD's own mapping in Vivid. Profiles 7 and 8 show their HDR10 (or HLG) picture. Vivid tone-maps them in FFWD the way IINA and mpv do (BT.2390 curve): on a normal screen mid-tones come out brighter and colours fuller; on an HDR screen highlights are fitted to the screen's peak. Vivid also shows standard video with the 2.4 curve (BT.1886): deeper shadows and richer colour. Rotated files and files with built-in captions get Vivid's 2.4 curve too (their HDR stays macOS's); web addresses and AirPlay keep the Default look, and so does Dolby Vision profile 5 that macOS decodes. Screenshots in Vivid save the Vivid look."), attributes: b))

        heading(L("Now Playing and Sleep"))
        paragraph(NSAttributedString(string: L("play/pause, skip and the Now Playing widget control the video once one is playing. Now Playing shows the file's own cover (MP4/M4V cover art, a Matroska cover attachment, album art), else a frame a tenth of the way in; nothing is looked up online. while a video plays in a window you can see, the display doesn't sleep; playing in a minimised or hidden window keeps only the Mac awake, so the sound goes on. Paused, the usual sleep settings apply."), attributes: b))

        heading(L("Recording"))
        paragraph(NSAttributedString(string: L("File › New Audio Recording (⇧⌘N) or ffwd://record (Alfred workflow) records the microphone, the Mac's sound, or both. Trim, split or delete, save M4A, MP3, Ogg or WAV."), attributes: b))

        heading(L("More"))
        paragraph(NSAttributedString(string: L("Zoomed in, drag or swipe with two fingers to move around the picture. Audio › Sound Output sends FFWD's sound to any output, or to two or more at once (tick each: two sets of Bluetooth headphones, say) without setting up a Multi-Output Device; the Mac's own output setting is left alone. Q and W go to the previous and next video in a playlist; with Settings › General › Autoplay next video in folder on (off by default), a single video that ends opens the next video in its folder. If FFWD hangs or won't quit, it keeps a record in ~/Library/Logs/FFWD, and Help › Submit Bug Report… gathers it into a file you can attach, with a list of sound devices and which apps are using the microphone at that moment (nothing is sent on its own). Web videos (YouTube and other pages, through yt-dlp) play at up to 2× while FFWD saves a copy in the background, then switch to the copy at the same spot for faster speeds; Settings › General › Web videos sets how long copies are kept and how much room they take, lists them and clears them. Settings › Audio/Visual switches the controls between Standard and FFWD (the speed and the played part of the seek bar in coral)."), attributes: b))

        heading(L("Open-Source Software"))
        let text = NSMutableAttributedString(string: L("FFWD is free software under the GNU General Public License version 3; its source is at github.com/Mstormer/FFWD. AVI, VOB, MPEG and transport streams, FLV, RealMedia, Ogg, WMV and other formats macOS can't play (DivX, MPEG-1/2, VC-1, DV, Opus, DTS, TrueHD, Vorbis, WMA…), sound-only files, and damaged MP4/MKV files, and AV1 on Macs without an AV1 chip (with the dav1d decoder, BSD 2-Clause), are read and decoded with libavformat, libavcodec, libavutil, libswscale and libswresample from the FFmpeg project (version 9.0.2, unmodified), licensed under the GNU Lesser General Public License version 2.1 or later. They are separate libraries inside FFWD.app/Contents/Frameworks and can be replaced with your own build. "), attributes: b)
        var link: [NSAttributedString.Key: Any] = b
        if let u = Self.licenses { link[.link] = u }
        text.append(NSAttributedString(string: L("License text and source"), attributes: link))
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

/// What ⌥R (Open Most Recent) walks back through: files and web videos in the order they were opened (owner 2026-12-18: web
/// videos played through yt-dlp were never in it). File › Open Recent stays files only (NSDocumentController takes file URLs);
/// web addresses are kept here, 50 at most, key `recentOpens`. Files opened before this list existed follow it from Open Recent.
enum RecentOpens {
    private static let k = "recentOpens"
    static func key(_ u: URL) -> String { u.isFileURL ? u.standardizedFileURL.path : u.absoluteString }
    static func note(_ u: URL) {
        if u.isFileURL { NSDocumentController.shared.noteNewRecentDocumentURL(u) }
        else if u.scheme?.lowercased().hasPrefix("http") != true { return }
        var l = UserDefaults.standard.stringArray(forKey: k) ?? []
        let s = u.absoluteString, me = key(u)
        l.removeAll { URL(string: $0).map(key) == me }
        l.insert(s, at: 0); UserDefaults.standard.set(Array(l.prefix(50)), forKey: k)
    }
    static func list() -> [URL] {
        // macOS's own list only fills in files opened before FFWD kept one; once cleared, never again
        let system = UserDefaults.standard.bool(forKey: cleared) ? [] : NSDocumentController.shared.recentDocumentURLs
        var seen = Set<String>(), out: [URL] = []
        for u in (UserDefaults.standard.stringArray(forKey: k) ?? []).compactMap(URL.init(string:)) + system where seen.insert(key(u)).inserted { out.append(u) }
        return out
    }
    private static let cleared = "recentOpensCleared"
    static func clear() { UserDefaults.standard.removeObject(forKey: k); UserDefaults.standard.set(true, forKey: cleared) }
    static func there(_ u: URL) -> Bool { !u.isFileURL || FileManager.default.fileExists(atPath: u.path) }
}

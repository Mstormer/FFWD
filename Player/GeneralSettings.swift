import AppKit
import UniformTypeIdentifiers

/// Which app opens each kind of file. FFWD never changes this by itself: only a button in Settings › General does,
/// and the app that held each type before is remembered so the change can be undone.
enum DefaultApps {
    struct Group {
        let title: String
        let extensions: [String]
        /// The types macOS knows for these extensions, video and audio only (so "ts" never means TypeScript).
        /// Resolved once: every lookup asks LaunchServices.
        let types: [UTType]

        init(title: String, extensions: [String]) {
            self.title = title; self.extensions = extensions
            var seen = Set<String>(), out: [UTType] = []
            for e in extensions {
                guard let t = UTType(filenameExtension: e, conformingTo: .audiovisualContent), !t.isDynamic, t.conforms(to: .audiovisualContent) else { continue }
                if seen.insert(t.identifier).inserted { out.append(t) }
            }
            types = out
        }
    }

    static let groups: [Group] = [
        Group(title: L("MP4 and M4V"), extensions: ["mp4", "m4v"]),
        Group(title: L("QuickTime movie"), extensions: ["mov"]),
        Group(title: "3GP", extensions: ["3gp", "3g2"]),
        Group(title: L("Matroska and WebM"), extensions: ["mkv", "mk3d", "webm"]),
        Group(title: L("AVI and DivX"), extensions: ["avi", "divx", "xvid"]),
        Group(title: L("MPEG and DVD"), extensions: ["mpg", "mpeg", "vob", "m2v", "m1v"]),
        Group(title: L("Transport streams"), extensions: ["ts", "m2ts", "mts", "m2t"]),
        Group(title: L("Windows Media"), extensions: ["wmv", "asf", "wma"]),
        Group(title: L("Flash and RealMedia"), extensions: ["flv", "f4v", "rm", "rmvb"]),
        Group(title: L("Other video"), extensions: ["ogv", "ogm", "mxf", "nut", "wtv", "ivf", "y4m", "dv", "h264", "h265", "hevc"]),
        Group(title: "MP3", extensions: ["mp3", "mp2"]),
        Group(title: L("AAC and M4A"), extensions: ["aac", "m4a"]),
        Group(title: L("WAV and AIFF"), extensions: ["wav", "aif", "aiff", "caf"]),
        Group(title: L("FLAC, Opus and Ogg"), extensions: ["flac", "ogg", "oga", "opus", "spx"]),
        Group(title: L("Other audio"), extensions: ["ape", "wv", "tta", "mpc", "tak", "dts", "ac3", "eac3", "mka", "amr", "mlp", "thd"]),
    ]

    private static let storeKey = "previousDefaultApps"      // type identifier → path of the app that held it before FFWD
    private static var previous: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: storeKey) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: storeKey) }
    }

    /// The app being made the default; tests point these at an installed copy.
    static var appURL = Bundle.main.bundleURL
    static var appID = Bundle.main.bundleIdentifier
    static func isFFWD(_ u: URL?) -> Bool {
        guard let u else { return false }
        return Bundle(url: u)?.bundleIdentifier == appID
    }
    static func handler(_ t: UTType) -> URL? { NSWorkspace.shared.urlForApplication(toOpen: t) }
    static func name(_ u: URL) -> String { FileManager.default.displayName(atPath: u.path).replacingOccurrences(of: ".app", with: "") }

    /// "FFWD", another app's name, "Mixed" or "None" for a group.
    static func status(_ g: Group) -> (text: String, allFFWD: Bool, anyFFWD: Bool) {
        let hs = g.types.map { handler($0) }
        guard !hs.isEmpty else { return (L("Not available"), false, false) }
        let ours = hs.filter { isFFWD($0) }.count
        if ours == hs.count { return ("FFWD", true, true) }
        let names = Set(hs.map { $0.map(name) ?? L("None") })
        return (names.count == 1 ? names.first! : L("Mixed"), false, ours > 0)
    }

    /// Returns how many types could not be changed.
    @MainActor static func makeFFWDDefault(_ types: [UTType], noting: Bool = true) async -> Int {
        var failed = 0
        for t in types where !isFFWD(handler(t)) {      // one FFWD already opens would only cost another confirmation window
            // the app to go back to is whatever holds the type now, noted afresh each time: an older note may name
            // an app the user has since replaced (or one from a change macOS never made)
            if noting, let cur = handler(t), !isFFWD(cur), previous[t.identifier] != cur.path {
                var p = previous; p[t.identifier] = cur.path; previous = p
            }
            do { try await NSWorkspace.shared.setDefaultApplication(at: appURL, toOpen: t) } catch { failed += 1 }
        }
        return failed
    }

    /// The file types macOS still assigns to Flick (`com.amplifyinteractions.flick`, FFWD's identifier until the rename).
    /// No app has that identifier any more, so each opened in whatever other app macOS picked (owner, 2026-12-10: "all
    /// file associations with flick should transition to FFWD however it was set in flick"). Read from LaunchServices'
    /// own preferences through CFPreferences (read only; there is no public call that lists an app's assignments).
    static func flickTypes() -> [UTType] {
        let hs = CFPreferencesCopyAppValue("LSHandlers" as CFString, "com.apple.LaunchServices/com.apple.launchservices.secure" as CFString) as? [[String: Any]] ?? []
        return hs.compactMap { h in
            guard ["LSHandlerRoleAll", "LSHandlerRoleViewer"].contains(where: { h[$0] as? String == "com.amplifyinteractions.flick" }),
                  let id = h["LSHandlerContentType"] as? String else { return nil }
            return UTType(id)
        }
    }

    /// Once, in the real app: if Flick was the default for any of the `common` types FFWD isn't yet, says so in one alert and, on yes,
    /// makes FFWD the default for exactly those (macOS asks the user to confirm each type itself; measured on 27).
    /// "Not Now" leaves them; Settings › General can still do it.
    static let common: Set<String> = ["public.mpeg-4", "com.apple.quicktime-movie", "org.matroska.mkv", "org.webmproject.webm", "public.avi",
                                      "com.apple.m4v-video", "public.mp3", "com.apple.m4a-audio", "org.xiph.flac", "com.microsoft.waveform-audio"]
    @MainActor static func takeOverFromFlick() {
        let key = "defaultAppsFromFlick"
        guard Bundle.main.bundleIdentifier == "com.amplifyinteractions.ffwd", !UserDefaults.standard.bool(forKey: key) else { return }
        // only the common kinds: macOS confirms every type in its own dialog, and all 49 of Flick's meant 49 dialogs
        // (owner, 2026-12-10, chose the common ones); the rest are in Settings › General
        let types = flickTypes().filter { common.contains($0.identifier) && !isFFWD(handler($0)) }
        UserDefaults.standard.set(true, forKey: key)
        guard !types.isEmpty else { return }
        let a = NSAlert()
        a.messageText = L("Flick is now FFWD")
        a.informativeText = String(format: L("Open the common video and audio files Flick opened (%d kinds) in FFWD? macOS asks you to confirm each kind. Other kinds can be set in Settings › General."), types.count)
        a.addButton(withTitle: L("Open in FFWD"))
        a.addButton(withTitle: L("Not Now"))
        guard a.runModal() == .alertFirstButtonReturn else { return }
        // noting: false keeps the app noted from before Flick (copied with Flick's settings), not the stand-in macOS picked since
        Task { @MainActor in _ = await makeFFWDDefault(types, noting: false) }
    }

    /// Puts back the app that held each type before (or, if FFWD was set outside Settings, the next app that can open it).
    @MainActor static func restore(_ types: [UTType]) async -> Int {
        var failed = 0
        for t in types where isFFWD(handler(t)) {
            var target = previous[t.identifier].map { URL(fileURLWithPath: $0) }.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
            if target == nil { target = NSWorkspace.shared.urlsForApplications(toOpen: t).first { !isFFWD($0) } }
            guard let target else { failed += 1; continue }
            do {
                try await NSWorkspace.shared.setDefaultApplication(at: target, toOpen: t)
                var p = previous; p[t.identifier] = nil; previous = p
            } catch { failed += 1 }
        }
        return failed
    }
}

/// Settings › General: which file types open in FFWD.
final class GeneralPane: NSObject {
    let view = NSView()
    private let rows = NSStackView()
    private let status = NSTextField(labelWithString: "")
    private var buttons: [(group: DefaultApps.Group, label: NSTextField, button: NSButton)] = []
    private var checks: [NSButton] = []                      // one per row: which kinds the two top buttons act on
    private let makeAll = NSButton(), restoreAll = NSButton(), autoCheck = NSSwitch(), openPanel = NSSwitch(), autoplayCheck = NSSwitch(), resumeCheck = NSSwitch(), nextCheck = NSSwitch(), anotherPopup = NSPopUpButton(), panCheck = NSSwitch(), pinCheck = NSSwitch(), clickPopup = NSPopUpButton(), hudPopup = NSPopUpButton(), projectsCheck = NSSwitch()
    private let checkAll = NSButton(), uncheckAll = NSButton()
    private let anotherHint = NSTextField(labelWithString: "")
    private static let uncheckedKey = "defaultAppsUnchecked"  // first extension of each unchecked row; every row starts checked
    private var checkedTypes: [UTType] { zip(buttons, checks).filter { $1.state == .on }.flatMap { $0.0.group.types } }
    private var busy = false
    private var runID = 0                                   // which change the buttons are waiting on (a newer one supersedes it)

    override init() {
        super.init()
        typealias S = SettingsStyle
        makeAll.title = L("Use FFWD for Checked"); makeAll.bezelStyle = .rounded
        makeAll.target = self; makeAll.action = #selector(makeAllDefault)
        restoreAll.title = L("Restore Checked"); restoreAll.bezelStyle = .rounded
        restoreAll.target = self; restoreAll.action = #selector(restoreAllDefaults)
        checkAll.title = L("Check All"); checkAll.bezelStyle = .rounded; checkAll.target = self; checkAll.action = #selector(setAllChecks(_:))
        uncheckAll.title = L("Uncheck All"); uncheckAll.bezelStyle = .rounded; uncheckAll.target = self; uncheckAll.action = #selector(setAllChecks(_:))
        makeAll.bezelColor = .controlAccentColor                   // the page's one main action
        let off = Set(UserDefaults.standard.stringArray(forKey: Self.uncheckedKey) ?? [])

        // the file kinds: what they are, then one row each (checkbox, name over extensions, the app that opens it, its button)
        let hint = S.hint(L("Check the kinds of file FFWD should open when you double-click them in Finder, then press Use FFWD for Checked. macOS asks you to confirm each file type. Restore puts back the app each type had before."), width: S.inner)
        var kinds: [NSView] = [S.row(hint), S.row(S.ends([makeAll, restoreAll], [checkAll, uncheckAll]))]
        for g in DefaultApps.groups where !g.types.isEmpty {
            let title = NSTextField(labelWithString: g.title)
            let exts = NSTextField(labelWithString: g.extensions.map { "." + $0 }.joined(separator: " "))
            exts.font = .systemFont(ofSize: 11); exts.textColor = .secondaryLabelColor
            exts.lineBreakMode = .byTruncatingTail
            let names = NSStackView(views: [title, exts]); names.orientation = .vertical; names.alignment = .leading; names.spacing = 1
            let current = NSTextField(labelWithString: "")
            current.textColor = .secondaryLabelColor; current.lineBreakMode = .byTruncatingTail
            let b = NSButton(); b.bezelStyle = .rounded
            b.target = self; b.action = #selector(rowPressed(_:)); b.tag = buttons.count
            let c = NSButton(checkboxWithTitle: "", target: self, action: #selector(checkChanged))
            c.state = off.contains(g.extensions[0]) ? .off : .on
            c.setAccessibilityLabel(g.title)
            checks.append(c)
            names.widthAnchor.constraint(equalToConstant: 232).isActive = true
            for v in [title, exts] { v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
            current.widthAnchor.constraint(equalToConstant: 96).isActive = true
            b.widthAnchor.constraint(equalToConstant: 118).isActive = true
            kinds.append(S.row(S.spread([c, names], [current, b]), vertical: 6))
            buttons.append((g, current, b))
        }
        status.font = .systemFont(ofSize: 11); status.textColor = .secondaryLabelColor
        status.maximumNumberOfLines = 0; status.lineBreakMode = .byWordWrapping; status.cell?.wraps = true
        status.preferredMaxLayoutWidth = S.width - 8; status.widthAnchor.constraint(equalToConstant: S.width - 8).isActive = true
        status.isHidden = true

        let (autoOn, feed) = MainActor.assumeIsolated { (Updater.automatic, Updater.configured) }
        autoCheck.state = autoOn ? .on : .off; autoCheck.isEnabled = feed
        autoCheck.target = self; autoCheck.action = #selector(autoChanged)
        let upHint = feed
            ? L("FFWD looks for a new version about once a day, never while a video plays or a recording runs, and asks before installing. FFWD › Check for Updates… looks now.")
            : L("This copy has no update feed set up. Get new versions from where you got FFWD.")

        openPanel.state = Launch.opensPanel ? .on : .off
        openPanel.target = self; openPanel.action = #selector(openPanelChanged)
        projectsCheck.state = MoreBadge.shown ? .on : .off
        projectsCheck.target = self; projectsCheck.action = #selector(projectsChanged)

        clickPopup.addItems(withTitles: DoubleClick.allCases.map(\.title))
        clickPopup.target = self; clickPopup.action = #selector(videoPrefsChanged)
        for c in [autoplayCheck, resumeCheck, nextCheck, panCheck, pinCheck] { c.target = self; c.action = #selector(videoPrefsChanged) }
        hudPopup.addItems(withTitles: HUDPlace.allCases.map(\.title))
        hudPopup.target = self; hudPopup.action = #selector(videoPrefsChanged)
        anotherPopup.addItems(withTitles: OpenAnother.allCases.map(\.title))
        anotherPopup.target = self; anotherPopup.action = #selector(videoPrefsChanged)
        syncVideoPrefs()

        webCheck.target = self; webCheck.action = #selector(webChanged)
        keepPopup.addItems(withTitles: WebCache.keepChoices.map(WebCache.keepName)); keepPopup.target = self; keepPopup.action = #selector(webChanged)
        limitPopup.target = self; limitPopup.action = #selector(webChanged)      // its items: syncWeb (the presets, a size of the user's own, Other…)
        videosButton.pullsDown = true; videosButton.target = self; videosButton.action = #selector(openCached)
        let finder = NSButton(title: L("Show in Finder"), target: self, action: #selector(showCache))
        let clear = NSButton(title: L("Clear All"), target: self, action: #selector(clearCache))
        cacheUse.textColor = .secondaryLabelColor
        syncWeb()
        webObserver = NotificationCenter.default.addObserver(forName: WebCache.changed, object: nil, queue: .main) { [weak self] _ in self?.syncWeb() }
        // a saved video's long title must not push the buttons off the card
        videosButton.widthAnchor.constraint(lessThanOrEqualToConstant: 190).isActive = true
        videosButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        // after Updates (owner 2026-12-21)
        let exportButton = NSButton(title: L("Export Settings…"), target: self, action: #selector(exportSettings))
        let importButton = NSButton(title: L("Import Settings…"), target: self, action: #selector(importSettings))

        let stack = S.page([
            .init(title: L("When FFWD opens"), card: S.card([
                S.toggle(L("Open dialog at launch"), openPanel, hint: L("Off: FFWD opens a blank player to drop a video on, or click it to choose one. On: the Open dialog comes up as well."))])),
            .init(title: L("When a video opens"), card: S.card([
                S.toggle(L("Play videos when they open"), autoplayCheck, hint: L("Off: a video opens paused on its first picture. A playlist still plays on to its next video.")),
                S.toggle(L("Resume where you left off"), resumeCheck, hint: L("Off: a video starts from the beginning, and where you stop isn’t saved.")),
                S.toggle(L("Autoplay next video in folder"), nextCheck, hint: L("When a video that isn't in a playlist ends, the next one in its folder plays.")),
                S.toggle(L("Two fingers move a zoomed picture"), panCheck, hint: L("Off: two fingers still seek and change the volume when zoomed in. Click and drag moves the picture either way.")),
                S.option(L("Messages appear:"), control: hudPopup)])),
            .init(title: L("Windows"), card: S.card([
                S.option(L("Opening another video:"), hint: Self.togetherHint(.newWindow), control: anotherPopup, hintLabel: anotherHint, orHint: Self.togetherHint(.together)),
                S.option(L("Double-click the picture:"), control: clickPopup),
                S.toggle(L("Pin windows in the last pinned spot"), pinCheck, hint: L("Uses the last pinned window's place and size, unless another window is pinned"))])),
            .init(title: L("Web videos"), card: S.card([
                S.toggle(L("Download web videos for smooth speeds above 2×"), webCheck, hint: L("YouTube and other web videos (through yt-dlp) stream at up to 2× while FFWD saves a copy in the background, then switch to the copy at the same moment. A saved video opens at once next time. Nothing is saved with under 3 GB free.")),
                S.option(L("Keep downloads:"), control: keepPopup),
                S.option(L("Up to:"), control: limitPopup),
                S.row(S.ends([cacheUse], [videosButton, finder, clear]))])),
            // the status line sits under the card; hidden while empty
            .init(title: L("Open with FFWD"), card: S.card(kinds), note: S.inset(status)),
            .init(title: L("Other Projects"), card: S.card([
                S.toggle(L("Show the link to my other projects"), projectsCheck, hint: L("A small icon in the corner of an empty window that opens amplifyinteractions.com. It may include easter eggs, discounts, freebies or surprises from time to time."))])),
            .init(title: L("Updates"), card: S.card([S.toggle(L("Check for updates automatically"), autoCheck, hint: upHint)])),
            .init(title: L("Your Settings"), card: S.card([S.row(S.spread([exportButton, importButton], []))]),
                  note: S.note(L("A file with your settings, shortcuts and presets, for another Mac or after a reinstall. Places in videos, recent files and the Library are not in it."))),
        ])
        anotherHint.stringValue = Self.togetherHint(OpenAnother.choice)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor), stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: view.topAnchor), stack.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor),
            view.widthAnchor.constraint(equalToConstant: 570),
        ])
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
    }

    /// The page's height; it never changes, so it is measured once.
    private(set) lazy var fittingHeight: CGFloat = { view.layoutSubtreeIfNeeded(); return view.fittingSize.height }()

    /// Handlers can change outside FFWD (Finder's Get Info), so this runs whenever the page comes forward, and
    /// only then: it asks LaunchServices about every type, which is no work to do for a page nobody is looking at.
    private var refreshID = 0
    var buttonTitles: [String] { buttons.map { $0.2.title } }
    func refresh() {
        guard view.window?.isVisible == true else { return }
        openPanel.state = Launch.opensPanel ? .on : .off
        projectsCheck.state = MoreBadge.shown ? .on : .off
        syncVideoPrefs()
        refreshID += 1
        let mine = refreshID
        let groups = buttons.map { $0.0 }
        // LaunchServices is asked off the main thread (about 15–50 ms), so switching to this page never waits on it; the old text stays until the answer comes
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let all = groups.map { DefaultApps.status($0) }
            DispatchQueue.main.async {
                guard let self, mine == self.refreshID else { return }
                for ((_, label, button), s) in zip(self.buttons, all) {
                    label.stringValue = s.text
                    button.title = s.allFFWD ? L("Restore") : L("Use FFWD")
                    button.isEnabled = !self.busy
                }
                self.syncTop()
            }
        }
    }

    private func run(_ types: [UTType], make: Bool) {
        guard !busy, !types.isEmpty else { return }
        runID += 1
        let mine = runID
        busy = true; refresh(); status.isHidden = false; status.stringValue = make ? L("Changing… macOS may ask you to confirm each change.") : L("Restoring… macOS may ask you to confirm each change.")
        Task { @MainActor in
            let failed = make ? await DefaultApps.makeFFWDDefault(types) : await DefaultApps.restore(types)
            guard mine == runID else { refresh(); return }             // given up on below, and another change started since
            busy = false; refresh()
            status.isHidden = false; status.stringValue = failed == 0 ? (make ? L("Done. FFWD now opens these.") : L("Done. The earlier apps are back."))
                                             : (failed == 1 ? L("1 type could not be changed (macOS declined, or no other app can open it).") : String(format: L("%d types could not be changed (macOS declined, or no other app can open it)."), failed))
        }
        // macOS may be waiting on a confirmation window, or may never answer: the buttons must not stay dead
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self, self.busy, mine == self.runID else { return }
            self.busy = false; self.refresh()
            self.status.isHidden = false; self.status.stringValue = L("macOS hasn't answered yet. Look for a confirmation window, or try again.")
        }
    }

    /// The two top buttons need something checked; Check All and Uncheck All only what they would change.
    private func syncTop() {
        let on = checks.filter { $0.state == .on }.count
        makeAll.isEnabled = !busy && on > 0; restoreAll.isEnabled = !busy && on > 0
        checkAll.isEnabled = on < checks.count; uncheckAll.isEnabled = on > 0
    }
    @objc private func checkChanged() {
        UserDefaults.standard.set(zip(buttons, checks).filter { $1.state == .off }.map { $0.0.group.extensions[0] }, forKey: Self.uncheckedKey)
        syncTop()
    }
    @objc private func setAllChecks(_ b: NSButton) { for c in checks { c.state = b === checkAll ? .on : .off }; checkChanged() }
    var checkStatesForTest: [Bool] { checks.map { $0.state == .on } }
    var topEnabledForTest: [Bool] { [makeAll, restoreAll, checkAll, uncheckAll].map(\.isEnabled) }
    func pressForTest(checkAll all: Bool) { setAllChecks(all ? checkAll : uncheckAll) }

    @objc private func rowPressed(_ b: NSButton) {
        let g = buttons[b.tag].group
        run(g.types, make: !DefaultApps.status(g).allFFWD)
    }
    @objc private func openPanelChanged() { Launch.opensPanel = openPanel.state == .on }
    @objc private func projectsChanged() { MoreBadge.shown = projectsCheck.state == .on }
    private func syncVideoPrefs() { anotherHint.stringValue = Self.togetherHint(OpenAnother.choice); autoplayCheck.state = OpenPrefs.autoplay ? .on : .off; resumeCheck.state = OpenPrefs.resume ? .on : .off; nextCheck.state = OpenPrefs.nextInFolder ? .on : .off; anotherPopup.selectItem(at: OpenAnother.allCases.firstIndex(of: OpenAnother.choice) ?? 0); clickPopup.selectItem(at: DoubleClick.choice.rawValue); pinCheck.state = PinPlace.last ? .on : .off; panCheck.state = ZoomPan.twoFingers ? .on : .off; hudPopup.selectItem(at: HUDPlace.allCases.firstIndex(of: HUDPlace.choice) ?? 0) }
    private var webObserver: NSObjectProtocol?
    private let webCheck = NSSwitch(), keepPopup = NSPopUpButton(), limitPopup = NSPopUpButton(), videosButton = NSPopUpButton(), cacheUse = NSTextField(labelWithString: "")
    private func syncWeb() {
        webCheck.state = WebCache.enabled ? .on : .off
        keepPopup.selectItem(at: WebCache.keepChoices.firstIndex(of: WebCache.keepDays) ?? 2)
        // the presets, then a size the user typed (when it is none of them), then Other… which asks for one
        let limit = WebCache.limitGB, sizes = WebCache.limitChoices.contains(limit) ? WebCache.limitChoices : WebCache.limitChoices + [limit]
        limitPopup.removeAllItems()
        for g in sizes { limitPopup.addItem(withTitle: WebCache.limitName(g)); limitPopup.lastItem?.tag = g }
        limitPopup.menu?.addItem(.separator())
        limitPopup.addItem(withTitle: L("Other…")); limitPopup.lastItem?.tag = -1
        limitPopup.selectItem(withTag: limit)
        let all = WebCache.entries(), bytes = all.reduce(Int64(0)) { $0 + $1.entry.bytes }
        cacheUse.stringValue = all.isEmpty ? L("No videos saved") : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        // the list: each saved video by its title and size; choosing one plays it
        videosButton.removeAllItems()
        videosButton.addItem(withTitle: String(format: L("Saved Videos (%d)"), all.count))
        for (_, e) in all {
            videosButton.addItem(withTitle: e.title + "  " + ByteCountFormatter.string(fromByteCount: e.bytes, countStyle: .file) + (e.partial == true ? " ◐" : ""))   // ◐ part of a stream
            videosButton.lastItem?.representedObject = e.page
        }
        videosButton.isEnabled = !all.isEmpty
    }
    @objc private func webChanged() {
        WebCache.enabled = webCheck.state == .on
        WebCache.keepDays = WebCache.keepChoices[max(0, keepPopup.indexOfSelectedItem)]
        let g = limitPopup.selectedTag()
        if g >= 0 { WebCache.limitGB = g } else { askLimit() }
        syncWeb()
    }
    /// Other…: the user types the most the saved videos may take, in GB.
    private func askLimit() {
        guard let w = view.window else { return }
        let a = NSAlert(); a.messageText = L("Most space for saved web videos")
        a.informativeText = L("In GB, from 1 to 1000. When saved videos pass this, the ones played longest ago are removed.")
        let field = NSTextField(string: "\(max(1, WebCache.limitGB))"); field.alignment = .right
        let f = NumberFormatter(); f.minimum = 1; f.maximum = 1000; f.allowsFloats = false; field.formatter = f
        let row = NSStackView(views: [field, NSTextField(labelWithString: "GB")]); row.spacing = 6
        field.widthAnchor.constraint(equalToConstant: 70).isActive = true
        row.frame = NSRect(x: 0, y: 0, width: 110, height: 24); a.accessoryView = row
        a.addButton(withTitle: L("Set")); a.addButton(withTitle: L("Cancel")); a.window.initialFirstResponder = field
        a.beginSheetModal(for: w) { [weak self] r in
            if r == .alertFirstButtonReturn, a.window.makeFirstResponder(nil) { self?.setLimit(field.integerValue) }
            self?.syncWeb()
        }
    }
    /// 1…1000 GB; out of range is pulled in (also what a test calls).
    func setLimit(_ gb: Int) { WebCache.limitGB = min(1000, max(1, gb)); syncWeb() }
    var limitTitlesForTest: [String] { limitPopup.itemTitles }
    @objc private func openCached() {
        guard let s = videosButton.selectedItem?.representedObject as? String, let u = URL(string: s) else { return }
        (NSApp.delegate as? AppDelegate)?.open([u])
    }
    @objc private func showCache() {
        try? FileManager.default.createDirectory(at: WebCache.root, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([WebCache.root])
    }
    @objc private func clearCache() { WebCache.clear() }
    /// Every open player shows the change on its HUD (`PlayerView.hdrModeChanged`).
    /// What becomes of several files opened together, under the choice that decides it.
    private static func togetherHint(_ c: OpenAnother) -> String {
        c == .together ? L("Files opened together play side by side") : L("Files opened together become one playlist")
    }
    @objc private func videoPrefsChanged() { OpenPrefs.autoplay = autoplayCheck.state == .on; OpenPrefs.resume = resumeCheck.state == .on; OpenPrefs.nextInFolder = nextCheck.state == .on; OpenAnother.choice = OpenAnother.allCases[max(0, anotherPopup.indexOfSelectedItem)]; anotherHint.stringValue = Self.togetherHint(OpenAnother.choice); DoubleClick.choice = DoubleClick(rawValue: clickPopup.indexOfSelectedItem) ?? .fullScreen; PinPlace.last = pinCheck.state == .on; ZoomPan.twoFingers = panCheck.state == .on; let hp = HUDPlace.allCases[max(0, hudPopup.indexOfSelectedItem)]; if hp != HUDPlace.choice { HUDPlace.choice = hp; NotificationCenter.default.post(name: HUDPlace.changed, object: nil) } }
    func setVideoPrefsForTest(autoplay: Bool, resume: Bool) { autoplayCheck.state = autoplay ? .on : .off; resumeCheck.state = resume ? .on : .off; videoPrefsChanged() }
    @objc private func exportSettings() { SettingsTransfer.export(from: view.window) }
    @objc private func importSettings() { SettingsTransfer.importFile(from: view.window) }
    @objc private func autoChanged() { let on = autoCheck.state == .on; MainActor.assumeIsolated { Updater.automatic = on } }
    @objc private func makeAllDefault() { run(checkedTypes, make: true) }
    @objc private func restoreAllDefaults() { run(checkedTypes, make: false) }
}

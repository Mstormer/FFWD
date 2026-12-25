import AppKit

/// Settings › Add-ons: the browser extension (Firefox, Chrome, Safari) that hands the playing web video to FFWD, and the Alfred
/// workflow that starts a recording. Each row says whether it is set up and offers the one step FFWD can take for it; the
/// browsers' own installs (adding an extension) stay with the user, since FFWD may not drive another app.
final class AddOnsPane: NSViewController {
    /// What the extension's "Open in FFWD" talks to: a native-messaging helper, written per browser (see `BrowserBridge`).
    struct Item {
        let name: String, detail: String, appID: String
        let installed: () -> Bool
        let action: String
        let run: (AddOnsPane) -> Void
    }
    private var items: [Item] = []
    private var statusLabels: [NSTextField] = [], dots: [NSView] = [], buttons: [NSButton] = [], icons: [NSImageView] = []
    private let note = NSTextField(wrappingLabelWithString: "")

    override func loadView() {
        items = [
            Item(name: "Firefox", detail: L("Open in FFWD for Firefox: sends the playing video here, pauses it there, and FFWD carries on from the same moment."),
                 appID: "org.mozilla.firefox", installed: { BrowserBridge.isInstalled(.firefox) }, action: L("Set Up…"),
                 run: { $0.setUp(.firefox) }),
            Item(name: "Chrome", detail: L("The same for Google Chrome."),
                 appID: "com.google.Chrome", installed: { BrowserBridge.isInstalled(.chrome) }, action: L("Set Up…"),
                 run: { $0.setUp(.chrome) }),
            Item(name: "Safari", detail: L("The same for Safari, as a Safari extension."),
                 appID: "com.apple.Safari", installed: { BrowserBridge.safariReady }, action: L("Set Up…"),
                 run: { $0.setUp(.safari) }),
            Item(name: "yt-dlp", detail: L("Lets FFWD play YouTube and other video pages by their address. Installed with Homebrew, or downloaded from yt-dlp’s own releases."),
                 appID: "", installed: { YTDLP.executable != nil }, action: L("Install…"),
                 run: { $0.installYTDLP() }),
            Item(name: "HandBrake", detail: L("Higher-quality H.265 conversion in File › Save Video As…: smaller files than this Mac’s own encoder makes, more slowly. It starts at x265 quality 22, and More Options there changes that."),
                 appID: "", installed: { HandBrake.executable != nil }, action: L("Install…"),
                 run: { $0.installHandBrake() }),
            Item(name: "Alfred", detail: L("The “rec” keyword starts an FFWD audio recording at once."),
                 appID: "com.runningwithcrayons.Alfred", installed: { AlfredWorkflow.isInstalled }, action: L("Install…"),
                 run: { $0.installAlfred() }),
        ]
        typealias S = SettingsStyle
        let card = S.card(items.enumerated().map { row($1, $0) })
        note.stringValue = L("The browser extension is based on Video Speed Controller (MIT License, © 2014 Ilya Grigorik) and its Firefox port. It sends only the video's address, title, time and speed to FFWD on this Mac; nothing leaves your computer. Full licence texts: FFWD › About, and the extension's own settings.")
        note.font = .systemFont(ofSize: 11.5); note.textColor = .secondaryLabelColor; note.isSelectable = false
        note.preferredMaxLayoutWidth = S.width - 8; note.widthAnchor.constraint(equalToConstant: S.width - 8).isActive = true
        note.setContentHuggingPriority(.required, for: .vertical)
        let stack = S.page([.init(title: L("Add-ons"), sub: L("Extras that bring videos and recordings to FFWD from other apps."), card: card, note: S.inset(note))])
        view = stack
        refresh()
    }

    private static let iconSize: CGFloat = 36
    /// Room for every title a button here can take, so `refresh` renaming one never runs into the text beside it.
    private static let buttonWidth: CGFloat = {
        let titles = [L("Set Up…"), L("Set Up Again…"), L("Reinstall…"), L("Install…"), L("Update…"), L("Downloading…")]
        return max(90, titles.map { ceil(NSButton(title: $0, target: nil, action: nil).intrinsicContentSize.width) }.max() ?? 0)
    }()
    private static func logo(_ name: String) -> NSImage? {
        if name == "HandBrake", let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "fr.handbrake.HandBrake") { return NSWorkspace.shared.icon(forFile: u.path) }
        return Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "AddOnLogos").flatMap(NSImage.init(contentsOf:))
    }
    private func row(_ it: Item, _ i: Int) -> NSView {
        let icon = NSImageView()
        icon.imageScaling = .scaleProportionallyUpOrDown
        // a tool that came without an app shows its own logo once it is installed (owner 2026-12-21): its app's icon if that
        // is on this Mac, else the copy in FFWD (AddOnLogos/<name>.png); the arrow while it isn't
        if it.appID.isEmpty, it.installed(), let logo = Self.logo(it.name) { icon.image = logo }
        else if it.appID.isEmpty {
            icon.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 24, weight: .regular))
            icon.contentTintColor = .secondaryLabelColor
        } else if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: it.appID) { icon.image = NSWorkspace.shared.icon(forFile: u.path) }
        else { icon.image = NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 24, weight: .regular)); icon.contentTintColor = .secondaryLabelColor }
        let name = NSTextField(labelWithString: it.name); name.font = .systemFont(ofSize: 13, weight: .semibold)
        // measured and drawn at one width (a last line was cut); wrapping labels are told their width, or the page is measured far too tall
        let detail = SettingsStyle.hint(it.detail, width: SettingsStyle.width - 4 * SettingsStyle.side - Self.iconSize - Self.buttonWidth)
        let dot = NSView(); dot.wantsLayer = true; dot.layer?.cornerRadius = 4
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.widthAnchor.constraint(equalToConstant: 8).isActive = true; dot.heightAnchor.constraint(equalToConstant: 8).isActive = true
        let status = NSTextField(labelWithString: ""); status.font = .systemFont(ofSize: 11.5)
        let statusRow = NSStackView(views: [dot, status]); statusRow.spacing = 6; statusRow.alignment = .centerY
        let text = NSStackView(views: [name, detail, statusRow]); text.orientation = .vertical; text.alignment = .leading; text.spacing = 2
        text.setCustomSpacing(4, after: detail)
        let b = NSButton(title: it.action, target: self, action: #selector(act(_:))); b.tag = i; b.bezelStyle = .rounded; b.controlSize = .regular
        // laid out by hand: a stack view's own insets left the text touching the separators, and every button its own width
        let h = NSView()
        for v in [icon, text, b] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; h.addSubview(v) }
        for v in [name, detail, status] { v.setContentHuggingPriority(.required, for: .vertical); v.setContentCompressionResistancePriority(.required, for: .vertical) }
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: Self.iconSize), icon.heightAnchor.constraint(equalToConstant: Self.iconSize),
            icon.leadingAnchor.constraint(equalTo: h.leadingAnchor, constant: 12), icon.centerYAnchor.constraint(equalTo: h.centerYAnchor),
            text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 12),
            text.topAnchor.constraint(equalTo: h.topAnchor, constant: 10), text.bottomAnchor.constraint(equalTo: h.bottomAnchor, constant: -10),
            text.trailingAnchor.constraint(lessThanOrEqualTo: b.leadingAnchor, constant: -12),
            b.trailingAnchor.constraint(equalTo: h.trailingAnchor, constant: -12), b.centerYAnchor.constraint(equalTo: h.centerYAnchor)])
        statusLabels.append(status); dots.append(dot); buttons.append(b); icons.append(icon)
        return h
    }

    /// Re-read each add-on's state (the page is shown again, or a step finished).
    func refresh() {
        for (i, it) in items.enumerated() where i < statusLabels.count {
            let appThere = it.appID.isEmpty || NSWorkspace.shared.urlForApplication(withBundleIdentifier: it.appID) != nil
            let on = it.installed()
            if on, it.appID.isEmpty, i < icons.count, icons[i].contentTintColor != nil, let logo = Self.logo(it.name) { icons[i].image = logo; icons[i].contentTintColor = nil }   // installed just now
            statusLabels[i].stringValue = on ? L("Set up") : appThere ? L("Not set up") : String(format: L("%@ is not installed"), it.name)
            statusLabels[i].textColor = on ? .secondaryLabelColor : .tertiaryLabelColor
            dots[i].layer?.backgroundColor = (on ? NSColor.systemGreen : NSColor.tertiaryLabelColor).cgColor
            buttons[i].isEnabled = appThere
            // what the button does now: a set-up add-on offers the same step again under a name that says so
            buttons[i].title = it.appID.isEmpty ? (on ? L("Update…") : L("Install…")) : !on ? it.action : it.name == "Alfred" ? L("Reinstall…") : L("Set Up Again…")
        }
    }

    @objc private func act(_ b: NSButton) { items[b.tag].run(self); refresh() }

    private func setUp(_ browser: BrowserBridge.Browser) {
        let a = NSAlert()
        do { try BrowserBridge.install(browser) } catch {
            a.messageText = L("Couldn't set up the helper"); a.informativeText = error.localizedDescription
            a.beginSheetModal(for: view.window!); return
        }
        guard let store = browser.storeURL else { localSteps(browser, a); return }
        // Chrome and Firefox: the store's copy (updated by the browser) or the one inside FFWD
        a.messageText = String(format: L("Add the extension to %@"), browser.name)
        a.informativeText = browser == .chrome
            ? L("FFWD is ready for Chrome. Now add the extension: get it from the Chrome Web Store, where Chrome keeps it up to date, or install the one included with FFWD.")
            : L("FFWD is ready for Firefox. Now add the extension: get it from Firefox Add-ons, where Firefox keeps it up to date, or install the one included with FFWD.")
        a.addButton(withTitle: browser == .chrome ? L("Open Chrome Web Store") : L("Open Firefox Add-ons"))
        a.addButton(withTitle: L("Install Included Extension…")); a.addButton(withTitle: L("Cancel"))
        a.beginSheetModal(for: view.window!) { [weak self] r in
            if r == .alertFirstButtonReturn { browser.openStore(store) }
            else if r == .alertSecondButtonReturn { DispatchQueue.main.async { self?.localSteps(browser, NSAlert()) } }
        }
    }
    private func localSteps(_ browser: BrowserBridge.Browser, _ a: NSAlert) {
        guard let w = view.window else { return }
        a.messageText = String(format: L("Add the extension to %@"), browser.name)
        a.informativeText = browser.steps
        a.addButton(withTitle: browser.openTitle); a.addButton(withTitle: L("Done"))
        a.beginSheetModal(for: w) { r in if r == .alertFirstButtonReturn { browser.open() } }
    }

    /// HandBrake's command-line tool is the user's own (never bundled: its x265 encoder is GPL). Homebrew installs or updates it
    /// in a Terminal window the user can watch; without Homebrew, HandBrake's own download page (its command-line version).
    private func installHandBrake() {
        guard let brew = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            let a = NSAlert(); a.messageText = L("HandBrake installs with Homebrew")
            a.informativeText = L("This Mac has no Homebrew. HandBrake’s site has the command-line version to download; put HandBrakeCLI in /usr/local/bin and FFWD finds it.")
            a.addButton(withTitle: L("Open HandBrake’s Downloads")); a.addButton(withTitle: L("Cancel"))
            a.beginSheetModal(for: view.window!) { r in if r == .alertFirstButtonReturn { NSWorkspace.shared.open(URL(string: "https://handbrake.fr/downloads2.php")!) } }
            return
        }
        // "upgrade" only for a copy Homebrew owns (under its prefix or a Cellar link); a hand-placed one is not brew's to update
        let cmd: String
        if let exe = HandBrake.executable {
            let real = URL(fileURLWithPath: exe).resolvingSymlinksInPath().path
            guard real.hasPrefix("/opt/homebrew/") || real.contains("/Cellar/") else {
                let a = NSAlert(); a.messageText = L("This copy of HandBrake wasn't installed with Homebrew")
                a.informativeText = String(format: L("FFWD found HandBrakeCLI at %@, which Homebrew doesn't manage, so it can't update it. Download the new version from HandBrake's site and replace that file."), exe)
                a.addButton(withTitle: L("Open HandBrake’s Downloads")); a.addButton(withTitle: L("Install with Homebrew")); a.addButton(withTitle: L("Cancel"))
                a.beginSheetModal(for: view.window!) { [weak self] r in
                    if r == .alertFirstButtonReturn { NSWorkspace.shared.open(URL(string: "https://handbrake.fr/downloads2.php")!) }
                    else if r == .alertSecondButtonReturn { self?.runBrew(brew, "install") }
                }
                return
            }
            cmd = "upgrade"
        } else { cmd = "install" }
        runBrew(brew, cmd)
    }
    private func runBrew(_ brew: String, _ cmd: String) {
        // a fresh name each time; the script removes itself when it has run
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("ffwd-handbrake-\(UUID().uuidString).command")
        do {
            try "#!/bin/zsh\n\(brew) \(cmd) handbrake\necho\necho 'Done. You can close this window.'\nrm -f \"$0\"\n".write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        } catch {
            try? FileManager.default.removeItem(at: script)
            let a = NSAlert(); a.messageText = L("Couldn't set up the install step"); a.informativeText = error.localizedDescription
            a.beginSheetModal(for: view.window!); return
        }
        NSWorkspace.shared.open(script)       // Terminal runs it where the user can see it
        for d in [10.0, 30, 60, 120, 300] { DispatchQueue.main.asyncAfter(deadline: .now() + d) { [weak self] in self?.refresh() } }
    }

    /// yt-dlp is the user's own (never bundled): Homebrew installs it in a Terminal window the user can watch.
    private func installYTDLP() {
        let a = NSAlert()
        guard let brew = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first(where: { FileManager.default.isExecutableFile(atPath: $0) }),
              YTDLP.executable != YTDLP.downloaded.path else {
            // No Homebrew (or it was downloaded before): yt-dlp's own macOS build, checked against its published SHA-256
            let b = items.firstIndex { $0.name == "yt-dlp" }.map { buttons[$0] }
            b?.isEnabled = false; b?.title = L("Downloading…")
            Task { @MainActor [weak self] in
                do { try await YTDLP.download(); self?.refresh() } catch {
                    self?.refresh(); guard let w = self?.view.window else { return }
                    a.messageText = L("Couldn't install yt-dlp"); a.informativeText = error.localizedDescription; a.beginSheetModal(for: w, completionHandler: nil)
                }
            }
            return
        }
        let cmd = YTDLP.executable == nil ? "install" : "upgrade"
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("ffwd-yt-dlp.command")
        try? "#!/bin/zsh\n\(brew) \(cmd) yt-dlp\necho\necho 'Done. You can close this window.'\n".write(to: script, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        NSWorkspace.shared.open(script)       // Terminal runs it where the user can see it
        for d in [10.0, 30, 60] { DispatchQueue.main.asyncAfter(deadline: .now() + d) { [weak self] in self?.refresh() } }
    }

    private func installAlfred() {
        guard let u = AlfredWorkflow.bundled else { NSSound.beep(); return }
        NSWorkspace.shared.open(u)            // Alfred asks to import it in its own window
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.refresh() }
    }
}

/// The native-messaging helper the browser extension calls: `ffwd-bridge` (`Bridge/`), copied out of the app bundle, plus a
/// manifest per browser that names it and allows only FFWD's extension.
enum BrowserBridge {
    enum Browser {
        case firefox, chrome, safari
        var name: String { self == .firefox ? "Firefox" : self == .chrome ? "Chrome" : "Safari" }
        /// What the user does in the browser itself (FFWD may not drive it).
        var steps: String {
            switch self {
            case .firefox: return L("Choose Add to Firefox below and confirm in Firefox's own prompt. Then play a video and choose Open in FFWD, or press ⌥⇧F.")
            case .chrome: return L("The included extension goes into Chrome as an unpacked extension:\n\n1. Choose Show Extension below. The “Chrome Extension” folder is selected in Finder, and chrome://extensions is copied.\n2. In Chrome, paste the address into the address bar and press Return.\n3. Turn on Developer mode, top right.\n4. Click Load unpacked and choose that folder.\n\nLeave the folder where it is: Chrome loads the extension from it. Chrome may remind you about developer-mode extensions when it starts.")
            case .safari: return L("FFWD Extension is now in Applications. In Safari, open Settings › Extensions, tick FFWD – Video Speed Control, then allow it on all websites.")
            }
        }
        /// The public store pages (Safari has none: its extension comes only with FFWD).
        var storeURL: URL? {
            switch self {
            case .chrome: return URL(string: "https://chromewebstore.google.com/detail/aimdbccjlhmhfogokiggnffkddighghm")
            case .firefox: return URL(string: "https://addons.mozilla.org/firefox/addon/ffwd/")
            case .safari: return nil
            }
        }
        /// Opens the store page in that browser (the user installs there; FFWD never drives it).
        func openStore(_ u: URL) {
            let id = self == .chrome ? "com.google.Chrome" : "org.mozilla.firefox"
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                NSWorkspace.shared.open([u], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            } else { NSWorkspace.shared.open(u) }
        }
        var openTitle: String { self == .safari ? L("Open Safari Settings") : self == .firefox ? L("Add to Firefox") : L("Show Extension") }
        func open() {
            if self == .chrome { NSPasteboard.general.clearContents(); NSPasteboard.general.setString("chrome://extensions", forType: .string) }
            if self == .firefox, let u = BrowserBridge.package(self), u.pathExtension == "xpi", let ff = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "org.mozilla.firefox") {
                NSWorkspace.shared.open([u], withApplicationAt: ff, configuration: NSWorkspace.OpenConfiguration()); return }   // Firefox shows its own install prompt
            if self == .safari { if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") { NSWorkspace.shared.open(u) }; return }
            if let u = BrowserBridge.package(self) { NSWorkspace.shared.activateFileViewerSelecting([u]) } }
    }
    static let hostName = "com.amplifyinteractions.ffwd"
    /// The extension IDs the helper accepts messages from (from the extension's manifests).
    static let firefoxID = "vsc-feeds@ericlouw.local"
    static var chromeID: String? { "icfbghdedlfaeogfbjflhgoibpfninje" }
    /// The Chrome Web Store copy has its own ID (the store strips the `key`); both may talk to the helper.
    static let chromeStoreID = "aimdbccjlhmhfogokiggnffkddighghm"
    private static var support: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0] }
    private static func manifest(_ b: Browser) -> URL? {
        switch b {
        case .firefox: return support.appendingPathComponent("Mozilla/NativeMessagingHosts/\(hostName).json")
        case .chrome: return support.appendingPathComponent("Google/Chrome/NativeMessagingHosts/\(hostName).json")
        case .safari: return nil
        }
    }
    /// The extension's files inside the app (`Contents/Resources/Extensions`).
    static func package(_ b: Browser) -> URL? {
        let base = Bundle.main.resourceURL?.appendingPathComponent("Extensions")
        let signed = base?.appendingPathComponent("FFWD-Firefox.xpi")
        if b == .firefox, let s = signed, FileManager.default.fileExists(atPath: s.path) { return s }
        if b == .chrome { return chromeCopy }
        let u = base?.appendingPathComponent(b == .firefox ? "Firefox.zip" : "Safari")
        return u.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : base }
    }
    /// Chrome loads an unpacked extension from where it is, so it gets a copy outside the app (an update replaces the bundle).
    static var chromeCopy: URL { support.appendingPathComponent("FFWD/Chrome Extension") }
    static func copyChromeExtension() throws {
        guard let src = Bundle.main.resourceURL?.appendingPathComponent("Extensions/Chrome"), FileManager.default.fileExists(atPath: src.path) else {
            throw NSError(domain: "FFWD", code: 5, userInfo: [NSLocalizedDescriptionKey: L("This copy of FFWD has no Chrome extension inside it.")])
        }
        let fm = FileManager.default
        try fm.createDirectory(at: chromeCopy.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: chromeCopy.path) { try fm.trashItem(at: chromeCopy, resultingItemURL: nil) }   // our own older copy
        try fm.copyItem(at: src, to: chromeCopy)
    }
    static func isInstalled(_ b: Browser) -> Bool { manifest(b).map { FileManager.default.fileExists(atPath: $0.path) } ?? false }
    static var safariReady: Bool { FileManager.default.fileExists(atPath: "/Applications/FFWD Extension.app") }
    /// Copies the Safari app wrapper to /Applications (replacing our own older copy) and opens it once so macOS registers the extension.
    static func installSafari() throws {
        guard let src = Bundle.main.resourceURL?.appendingPathComponent("Extensions/FFWD Extension.app"), FileManager.default.fileExists(atPath: src.path) else {
            throw NSError(domain: "FFWD", code: 3, userInfo: [NSLocalizedDescriptionKey: L("This copy of FFWD has no Safari extension inside it.")])
        }
        let dst = URL(fileURLWithPath: "/Applications/FFWD Extension.app"), fm = FileManager.default
        if fm.fileExists(atPath: dst.path) { try fm.trashItem(at: dst, resultingItemURL: nil) }
        try fm.copyItem(at: src, to: dst)
        let c = NSWorkspace.OpenConfiguration(); c.activates = false
        NSWorkspace.shared.openApplication(at: dst, configuration: c)
    }

    static func install(_ b: Browser) throws {
        if b == .safari { try installSafari(); return }
        if b == .chrome { try copyChromeExtension() }
        guard let m = manifest(b) else { return }
        guard let src = bundledHelper else {
            throw NSError(domain: "FFWD", code: 1, userInfo: [NSLocalizedDescriptionKey: L("This copy of FFWD has no browser helper inside it.")])
        }
        try copyHelper(from: src)
        var json: [String: Any] = ["name": hostName, "description": "Open web videos in FFWD", "path": helper.path, "type": "stdio"]
        if let a = allowed(b) { json[a.key] = a.ids }
        else { throw NSError(domain: "FFWD", code: 2, userInfo: [NSLocalizedDescriptionKey: L("The Chrome extension isn't ready yet.")]) }
        try FileManager.default.createDirectory(at: m.deletingLastPathComponent(), withIntermediateDirectories: true)
        try write(json, to: m)
    }
    private static func allowed(_ b: Browser) -> (key: String, ids: [String])? {
        if b == .firefox { return ("allowed_extensions", [firefoxID]) }
        return chromeID.map { ("allowed_origins", [$0, chromeStoreID].map { "chrome-extension://\($0)/" }) }
    }
    private static func write(_ json: [String: Any], to m: URL) throws {
        try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]).write(to: m, options: .atomic)
    }

    /// Where the manifests point: a copy outside the app, so moving or renaming FFWD doesn't break the browsers.
    static var helper: URL { support.appendingPathComponent("FFWD Browser Bridge/ffwd-bridge") }
    static var bundledHelper: URL? {
        Bundle.main.executableURL.map { $0.deletingLastPathComponent().appendingPathComponent("ffwd-bridge") }
            .flatMap { FileManager.default.isExecutableFile(atPath: $0.path) ? $0 : nil }
    }
    /// A new file renamed into place (never written over: macOS kills a program whose signed file changed under it).
    private static func copyHelper(from src: URL) throws {
        let fm = FileManager.default
        if fm.contentsEqual(atPath: src.path, andPath: helper.path) { return }
        try fm.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        let new = helper.deletingLastPathComponent().appendingPathComponent(".ffwd-bridge-\(UUID().uuidString)")
        try fm.copyItem(at: src, to: new)
        removexattr(new.path, "com.apple.quarantine", 0)      // our own file, out of an app macOS has already let run
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: new.path)
        guard rename(new.path, helper.path) == 0 else {
            try? fm.removeItem(at: new)
            throw CocoaError(.fileWriteUnknown)
        }
    }
    /// At launch: a browser set up earlier gets this version's helper, and one still on the Python script is moved to it. Only
    /// manifests that name a file of ours are touched, and only their path and missing extension IDs.
    static func refresh(from source: URL? = nil) {
        guard let src = source ?? bundledHelper else { return }
        let script = support.appendingPathComponent("FFWD Browser Bridge/host.py").path
        for b in [Browser.firefox, .chrome] {
            guard let m = manifest(b), let d = try? Data(contentsOf: m),
                  var json = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
                  let path = json["path"] as? String, path == script || path == helper.path else { continue }
            guard (try? copyHelper(from: src)) != nil else { return }
            var changed = path != helper.path
            json["path"] = helper.path
            if let a = allowed(b) {
                let have = json[a.key] as? [String] ?? []
                let missing = a.ids.filter { !have.contains($0) }
                if !missing.isEmpty { json[a.key] = have + missing; changed = true }
            }
            if changed { try? write(json, to: m) }
        }
    }
}

/// Extras/FFWD Recording.alfredworkflow, bundled in the app; installed when Alfred has a workflow with its bundle ID.
enum AlfredWorkflow {
    static let bundleID = "com.amplifyinteractions.ffwd.record"
    static var bundled: URL? { Bundle.main.url(forResource: "FFWD Recording", withExtension: "alfredworkflow") }
    static var isInstalled: Bool {
        let fm = FileManager.default
        let prefsFile = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Alfred/prefs.json")
        guard let d = try? Data(contentsOf: prefsFile), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let cur = j["current"] as? String else { return false }
        let dir = URL(fileURLWithPath: (cur as NSString).expandingTildeInPath).appendingPathComponent("workflows")
        for w in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
            if let p = NSDictionary(contentsOf: w.appendingPathComponent("info.plist")), p["bundleid"] as? String == bundleID { return true }
        }
        return false
    }
}

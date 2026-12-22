import AppKit

/// Settings › General › Export Settings… / Import Settings… (owner 2026-12-21): every choice the user made (settings, shortcuts,
/// equalizer and picture presets, recorder and conversion choices) in one property list, for another Mac or after a reinstall.
/// Left out: what FFWD keeps about use rather than choices (places in videos, recent files, the Library, working files), window
/// and panel places AppKit saves, Sparkle's bookkeeping and one-time migration flags. An import writes the file's values over
/// the same keys, leaves the rest alone, and restarts FFWD so every part reads them afresh.
enum SettingsTransfer {
    static let marker = "FFWD settings"
    /// Keys that are use or bookkeeping, not choices.
    private static let skipped: Set<String> = ["positions", "delays", "recentOpens", "workingFiles", "diagnosticsRunning", "trace",
        "migratedFromAppFlickPlayer", "migratedFromFlick", "defaultAppsFromFlick", "previousDefaultApps", "osLanguage", "ytdlpNoticeShown",
        "onboardingSeen", "libraryOpen", "libraryColumnsSized", "pipFrame"]
    private static let sparkleChoices: Set<String> = ["SUEnableAutomaticChecks", "SUAutomaticallyUpdate"]
    static func isChoice(_ k: String) -> Bool {
        if sparkleChoices.contains(k) { return true }
        return !skipped.contains(k) && !k.hasPrefix("NS") && !k.hasPrefix("SU") && !k.hasPrefix("com.apple.") && !k.hasPrefix("Apple")
    }
    private static var domain: String { Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName }

    /// The user's choices as they are stored now.
    static func current() -> [String: Any] {
        (UserDefaults.standard.persistentDomain(forName: domain) ?? [:]).filter { isChoice($0.key) }
    }
    static func data() throws -> Data {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        return try PropertyListSerialization.data(fromPropertyList: [marker: 1, "version": v, "settings": current()] as [String: Any], format: .xml, options: 0)
    }
    enum Problem: Error { case notSettings }
    /// The file's choices written over the stored ones; returns how many. Keys that aren't choices are ignored.
    @discardableResult static func apply(_ d: Data) throws -> Int {
        guard let p = try PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any], p[marker] != nil,
              let s = p["settings"] as? [String: Any] else { throw Problem.notSettings }
        let ud = UserDefaults.standard
        let keep = s.filter { isChoice($0.key) }
        for (k, v) in keep { ud.set(v, forKey: k) }
        return keep.count
    }

    // the panels are made once and kept (CLAUDE.md, "Keep every panel")
    private static let savePanel: NSSavePanel = {
        let p = NSSavePanel(); p.allowedContentTypes = [.propertyList]; p.canCreateDirectories = true; return p
    }()
    private static let openPanel: NSOpenPanel = {
        let p = NSOpenPanel(); p.allowedContentTypes = [.propertyList]; p.allowsMultipleSelection = false; p.canChooseDirectories = false; return p
    }()

    static func export(from w: NSWindow?) {
        let p = savePanel
        p.nameFieldStringValue = "FFWD Settings.plist"; p.message = L("Your settings, shortcuts and presets, to import on another Mac or after a reinstall.")
        let done: (NSApplication.ModalResponse) -> Void = { r in
            guard r == .OK, let url = p.url else { return }
            do { try data().write(to: url, options: .atomic); badge(L("Settings Exported")) }
            catch { alert(L("The settings couldn't be saved."), error.localizedDescription, in: w) }
        }
        if let w { p.beginSheetModal(for: w, completionHandler: done) } else { done(p.runModal()) }
    }

    static func importFile(from w: NSWindow?) {
        let p = openPanel
        p.message = L("Choose a file made with Export Settings….")
        let done: (NSApplication.ModalResponse) -> Void = { r in
            guard r == .OK, let url = p.url else { return }
            DispatchQueue.main.async { confirm(url, in: w) }        // after the panel's sheet has gone
        }
        if let w { p.beginSheetModal(for: w, completionHandler: done) } else { done(p.runModal()) }
    }

    private static func confirm(_ url: URL, in w: NSWindow?) {
        guard let d = try? Data(contentsOf: url), (try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any])?[marker] != nil else {
            alert(L("This isn't an FFWD settings file."), L("Choose a file made with Export Settings…."), in: w); return
        }
        let a = NSAlert()
        a.messageText = L("Import these settings?")
        a.informativeText = L("Settings in the file replace yours, and FFWD restarts to use them. Settings the file doesn't have stay as they are.")
        a.addButton(withTitle: L("Import and Restart")); a.addButton(withTitle: L("Cancel"))
        let go: (NSApplication.ModalResponse) -> Void = { r in
            guard r == .alertFirstButtonReturn else { return }
            do { try apply(d) } catch { alert(L("This isn't an FFWD settings file."), "", in: w); return }
            UserDefaults.standard.synchronize()
            relaunch()
        }
        if let w { a.beginSheetModal(for: w, completionHandler: go) } else { go(a.runModal()) }
    }

    /// A new copy of FFWD, then this one quits (a harness has no bundle to start: it only quits nothing).
    private static func relaunch() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        // the new copy waits for this one to be gone, so nothing this one writes at quit lands after it has read
        let path = Bundle.main.bundlePath, pid = ProcessInfo.processInfo.processIdentifier
        let t = Process(); t.executableURL = URL(fileURLWithPath: "/bin/sh")
        t.arguments = ["-c", "while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done; /usr/bin/open -n \"$0\"", path]
        try? t.run()
        NSApp.terminate(nil)
    }

    private static func alert(_ title: String, _ text: String, in w: NSWindow?) {
        let a = NSAlert(); a.messageText = title; a.informativeText = text
        if let w { a.beginSheetModal(for: w) } else { a.runModal() }
    }
    private static func badge(_ t: String) {
        (NSApp.delegate as? AppDelegate)?.windows.first?.view.badge(t)
    }
}

/// Arrays of saved things read one element at a time (owner 2026-12-21: an update never changes what the user set): a row this
/// build can't read (a command from another version, a field it doesn't know) is left out instead of losing every other one.
enum SafeDecode {
    /// nil when the data is not a JSON array at all; `dropped` says how many elements were left out.
    static func each<T: Decodable>(_ t: T.Type, from d: Data) -> (items: [T], dropped: Int)? {
        guard let raw = (try? JSONSerialization.jsonObject(with: d)) as? [Any] else { return nil }
        let items = raw.compactMap { e in (try? JSONSerialization.data(withJSONObject: e)).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
        return (items, raw.count - items.count)
    }
}

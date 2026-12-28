import AppKit
import Network
import AVFoundation
import AVKit
import CFFmpeg
import MediaAccessibility
import UniformTypeIdentifiers

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    var windows: [PlayerWindowController] = []
    private var openedAny = false

    func applicationWillFinishLaunching(_ n: Notification) {
        // 0.2.2 and earlier kept ffmpeg remux copies here
        try? FileManager.default.removeItem(at: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Flick"))   // the old name: 0.2.2 leftovers
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        if Bundle.main.bundleIdentifier != nil { DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) { WebCache.prune(); TempFiles.sweep() } }   // old saved web videos go
        if Bundle.main.bundleIdentifier != nil { DispatchQueue.global(qos: .utility).async { BrowserBridge.refresh() } }   // the browser helper follows the app
        if Bundle.main.bundleIdentifier != nil { FrameStats.on = true }       // late pictures are counted for the bug report (one locked add per picture)
        buildMenu()
        let args = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
        if !args.isEmpty { open(args.map { URL(fileURLWithPath: $0) }) }
        if CommandLine.arguments.contains("--record") { newRecording(start: true) }
        MainActor.assumeIsolated { Updater.shared.scheduleFirstCheck() }          // a timer only: nothing of Sparkle loads until it fires
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { DefaultApps.takeOverFromFlick() } }   // a Flick install's file types, once
        // nothing to open: a blank player to drop a video on (Finder's open event arrives inside this wait), and the
        // Open panel as well only when the user asked for it (it can take seconds to appear)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
            guard !openedAny else { return }
            let wc = blankPlayer()
            if Launch.opensPanel { openDocument(nil); tourSoon(wc) }
        }
    }

    /// `ffwd://record` (the Alfred "rec" workflow: `open -b com.amplifyinteractions.ffwd ffwd://record`) opens the
    /// recorder and starts at once; `ffwd://open?url=…&t=…` plays a web address from a time; anything else is ignored. `flick://` (the old name) still works.
    func application(_ app: NSApplication, open urls: [URL]) {
        let schemes: Set<String> = ["ffwd", "flick"]
        let files = urls.filter { !schemes.contains($0.scheme?.lowercased() ?? "") }

        if urls.contains(where: { schemes.contains($0.scheme?.lowercased() ?? "") && $0.host?.lowercased() == "record" }) { newRecording(start: true) }
        // `ffwd://open?url=<http(s) address>&t=<seconds>`: the browser extension hands over the video it paused
        for u in urls where schemes.contains(u.scheme?.lowercased() ?? "") && u.host?.lowercased() == "open" {
            guard let w = Self.handoff(u) else { continue }
            NSApp.activate(); open(w)
        }
        if !files.isEmpty { gather(files) }
    }

    /// One Finder open can come as several deliveries: macOS hands over the files marked as downloaded apart from the others,
    /// 1 to 10 ms later (measured 2026-12-22), and each became a window of its own. They are gathered into one set before anything opens.
    private var arriving: [URL] = [], arrival: DispatchWorkItem?
    private func gather(_ files: [URL]) {
        // the split loses Finder's order: by name, as Finder lists them
        arriving = arriving.isEmpty ? files : (arriving + files).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        arrival?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let all = arriving
            arriving = []; arrival = nil
            open(all)
        }
        arrival = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: w)
    }

    /// The address in `ffwd://open?url=…&t=…&page=…` (Chrome, Edge and Firefox through the native host's `open -b`, Safari through
    /// NSWorkspace: the same two forms), noting its time in `PlayerView.handoffStart` for the view that loads it (after a download too).
    /// `page`: `url` is only the stream that page is playing now, and stops working in a few hours (Vimeo). The video is then
    /// known by its page (recent files, the place it was left), and the stream is what gets played.
    static func handoff(_ u: URL) -> URL? {
        let q = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let sent = q.first(where: { $0.name == "url" })?.value.flatMap(AppDelegate.webURL) else { return nil }
        let w = q.first(where: { $0.name == "page" })?.value.flatMap(AppDelegate.webURL) ?? sent
        PlayerView.handoffStream[w] = w == sent ? nil : sent
        if let t = q.first(where: { $0.name == "t" })?.value.flatMap(Double.init), t.isFinite, t > 1 { PlayerView.handoffStart[w] = t }
        // the speed the browser played at (owner 2026-12-21), FFWD's own range
        if let n = q.first(where: { $0.name == "title" })?.value?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty { PlayerView.handoffTitle[w] = String(n.prefix(300)) }
        if let r = q.first(where: { $0.name == "r" })?.value.flatMap(Float.init), r.isFinite, r > 0 { PlayerView.handoffRate[w] = min(16, max(0.07, r)) }
        return w
    }

    /// File › New Audio Recording. A window that is waiting to record is reused; `start` begins recording at once.
    func newRecording(start: Bool) {
        openedAny = true
        // a second "rec" while one is recording brings that one forward
        let wc = (start ? RecorderWindowController.all.first { $0.state == .recording } : nil)
            ?? RecorderWindowController.all.first { $0.state == .ready } ?? RecorderWindowController()
        wc.showWindow(nil)
        wc.window?.makeKeyAndOrderFront(nil)
        if start { NSApp.activate(); wc.startRecording() }
    }

    /// Quitting with an unsaved recording asks about each one first (its window's Save / Cancel / Delete sheet).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let unsaved = RecorderWindowController.all.filter(\.hasUnsavedAudio)
        guard !unsaved.isEmpty else { return .terminateNow }
        unsaved.forEach { $0.window?.makeKeyAndOrderFront(nil); $0.window?.performClose(nil) }
        return .terminateCancel
    }

    /// Several files, or any folder, open as one window with a playlist; a single file opens on its own.
    func open(_ urls: [URL]) {
        guard urls.count > 1 || (urls.first?.isFileURL == true && urls.first?.hasDirectoryPath == true) || urls.first.map(isFolder) == true else {
            if let u = urls.first { open(u) }
            return
        }
        // side by side (Settings › General): several files chosen at once open a window each, all playing, to compare
        if OpenAnother.choice == .together, urls.count > 1, !urls.contains(where: isFolder) {
            let each = urls.filter { !Playlist.expand([$0]).isEmpty }
            if each.count > 1 { openSideBySide(each); return }
        }
        let items = Playlist.expand(urls)
        guard !items.isEmpty else { return }
        openedAny = true
        urls.forEach { RecentOpens.note($0) }
        if fillBlank(items) { return }
        if openBeside(items) { return }
        present(PlayerWindowController(urls: items))
    }

    /// Settings › General › "Opening another video" (owner, 2026-12-17, a user's request: two videos played at once).
    /// With a video already open: replace it, add to its playlist (both in the front player), or a new window with
    /// every playing video paused first (the default). True: handled here.
    private func openBeside(_ items: [URL]) -> Bool {
        let players = windows.filter { !$0.isEmpty }
        guard !players.isEmpty else { return false }
        let front = (NSApp.mainWindow?.windowController as? PlayerWindowController).flatMap { w in players.contains { $0 === w } ? w : nil } ?? players.last!
        switch OpenAnother.choice {
        case .newWindow: players.forEach { $0.view.pauseForAnother() }; return false
        case .replace: front.show(items)
        case .playlist: front.append(items)
        case .alongside: openOut(items, at: nil, note: false); return true   // one new window with them all, beside the front one; the others play on
        case .together: return false                      // a new window; the others play on
        }
        front.window?.makeKeyAndOrderFront(nil)
        return true
    }

    /// Several videos at once, a window each, tiled across the screen (in rows past four) and all playing.
    private func openSideBySide(_ urls: [URL]) {
        openedAny = true
        urls.forEach { RecentOpens.note($0) }
        let vis = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let cols = urls.count <= 4 ? urls.count : Int(Double(urls.count).squareRoot().rounded(.up))
        let rows = (urls.count + cols - 1) / cols
        let w = (vis.width / CGFloat(cols)).rounded(.down), cellH = (vis.height / CGFloat(rows)).rounded(.down)
        for (i, u) in urls.enumerated() {
            let wc = PlayerWindowController(urls: [u], playing: true)
            let (c, r) = (i % cols, i / cols), h = min(cellH, (w * 9 / 16).rounded())
            wc.window?.setFrame(NSRect(x: vis.minX + CGFloat(c) * w, y: vis.maxY - CGFloat(r) * cellH - (cellH + h) / 2, width: w, height: h), display: false)
            present(wc)
        }
    }

    /// A playlist row dragged out of its window: that video in a new window where it was let go, from where it was if it was up.
    private func tornOff(_ u: URL, _ st: (at: Double, playing: Bool)?, at p: NSPoint) {
        let wc = st.map { PlayerWindowController(urls: [u], at: $0.at, playing: $0.playing) } ?? PlayerWindowController(url: u)
        put(wc, at: p)
        present(wc)
    }
    /// The pointer near the new window's top middle, as if dragged by the title bar, kept on the screen it is on.
    private func put(_ wc: PlayerWindowController, at p: NSPoint) {
        guard let win = wc.window else { return }
        var f = win.frame
        f.origin = NSPoint(x: p.x - f.width / 2, y: p.y - f.height + 14)
        if let vis = (NSScreen.screens.first { $0.frame.contains(p) } ?? NSScreen.main)?.visibleFrame {
            f.origin.x = max(vis.minX, min(f.origin.x, vis.maxX - f.width)); f.origin.y = max(vis.minY, min(f.origin.y, vis.maxY - f.height))
        }
        win.setFrame(f, display: false)
    }

    /// Library rows dragged out of FFWD, or Open in New Window (owner, 2026-12-18, as a playlist row): a window of their own
    /// where they were let go (`p` nil: cascaded from the front player, or centred with none), several as its playlist. As
    /// when opening another: the playing videos pause, unless Open side by side, all playing is chosen.
    @discardableResult func openOut(_ urls: [URL], at p: NSPoint?, note: Bool = true) -> PlayerWindowController {
        let players = windows.filter { !$0.isEmpty }
        if !OpenAnother.choice.keepsPlaying { players.forEach { $0.view.pauseForAnother() } }
        if note { urls.forEach { RecentOpens.note($0) } }
        openedAny = true
        let wc = PlayerWindowController(urls: urls)
        let front = NSApp.orderedWindows.lazy.compactMap { $0.windowController as? PlayerWindowController }.first { w in players.contains { $0 === w } }
        if let p { put(wc, at: p) } else if let f = front?.window?.frame { put(wc, at: NSPoint(x: f.midX + 30, y: f.maxY - 44)) }
        present(wc)
        return wc
    }

    /// Undo of a close: the window again, where it was, with what it had.
    func reopenWindow(_ s: VideoHistory.Snap, ref: VideoHistory.Ref) {
        let wc = PlayerWindowController(urls: s.items, start: s.current, at: s.at, playing: s.playing)
        wc.ref = ref; ref.wc = wc
        if ref.frame.width > 0 { wc.window?.setFrame(ref.frame, display: false) }
        present(wc)
    }

    /// Edit › Undo and Redo when no recorder window is in front: typing in a text field first, then `VideoHistory`.
    @objc func undoEdit(_ s: Any?) {
        if let t = NSApp.keyWindow?.firstResponder as? NSTextView, let u = t.undoManager, u.canUndo { u.undo(); return }
        VideoHistory.shared.undo()
    }
    @objc func redoEdit(_ s: Any?) {
        if let t = NSApp.keyWindow?.firstResponder as? NSTextView, let u = t.undoManager, u.canRedo { u.redo(); return }
        VideoHistory.shared.redo()
    }

    private func present(_ wc: PlayerWindowController) {
        windows.append(wc)
        wc.onClose = { [weak self, weak wc] in
            guard let self, let wc else { return }
            windows.removeAll { $0 === wc }
        }
        wc.onOpen = { [weak self] in self?.openDocument(nil) }
        wc.onTearOff = { [weak self] u, st, p in self?.tornOff(u, st, at: p) }
        if !wc.isEmpty {                                  // Undo closes it again (nothing is recorded while Undo itself reopens one)
            VideoHistory.shared.record(wc.ref, L("Open Video"), before: nil,
                                       after: VideoHistory.Snap(items: wc.items, current: wc.current, at: 0, playing: OpenPrefs.autoplay))
        }
        if let w = wc.window { Self.beforeShowing?(w) }
        wc.showWindow(nil)
        // not under the Open panel at launch: that case starts it once the panel has gone
        if !(wc.isEmpty && Launch.opensPanel) { tourSoon(wc) }
    }

    /// The tour, the first time a player window shows (never in the test harnesses, which have no bundle).
    private func tourSoon(_ wc: PlayerWindowController) {
        guard !Tour.seen, Bundle.main.bundleIdentifier != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak wc] in if let wc, wc.window?.isVisible == true, !Tour.seen { Tour.start(in: wc) } }
    }

    /// A player window with nothing loaded: black, with a place to drop a video or click to open one.
    @discardableResult private func blankPlayer() -> PlayerWindowController {
        openedAny = true
        let wc = PlayerWindowController(urls: [])
        present(wc)
        return wc
    }

    /// Test seam: harnesses park each player window before it is shown (`Bench/lastwindowtest`).
    static var beforeShowing: ((NSWindow) -> Void)?

    /// What is opened next goes into the blank window, if there is one, instead of a second window.
    private func fillBlank(_ items: [URL]) -> Bool {
        guard let blank = windows.first(where: \.isEmpty) else { return false }
        blank.show(items)
        blank.window?.makeKeyAndOrderFront(nil)
        return true
    }

    /// Help › Onboarding: the tour again, over the front player window (a blank one, if no player is open).
    @objc func showOnboarding(_ s: Any?) {
        let wc = (NSApp.mainWindow?.windowController as? PlayerWindowController) ?? windows.last ?? blankPlayer()
        wc.window?.makeKeyAndOrderFront(nil)
        Tour.start(in: wc)
    }

    private func isFolder(_ u: URL) -> Bool {
        guard u.isFileURL else { return false }
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: u.path, isDirectory: &d) && d.boolValue
    }
    /// Closing the last window never quits (owner, 2026-12-14): FFWD stays in the Dock and the menu bar, holding nothing
    /// (`Bench/lastwindowtest` measures CPU and memory then). A click on its Dock icon puts up the blank player.
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, windows.isEmpty, !(Library.made && Library.shared.isOpen && !Library.shared.waiting) { blankPlayer().window?.makeKeyAndOrderFront(nil) }
        return true
    }
    func applicationWillTerminate(_ n: Notification) {
        FFOpen.abortAll()                                   // no read from a slow server holds the way out
        ConvertJob.cancelAll()                              // no encoder outlives FFWD, no half file is left
        Diagnostics.quitting()
        windows.forEach { $0.view.savePosition(); $0.view.endAirPlaySession() }
        PlaybackMemory.flush(wait: true)
        if Library.made { Library.shared.flush() }        // a file added a moment before ⌘Q is on disk
        RecorderWindowController.all.forEach { $0.removeWorkingFileIfDone() }
        Updater.renameFromFlick()
        SoundOutput.tearDown()
    }

    @objc func clearPlaybackCache(_ s: Any?) { PlaybackMemory.clear() }

    /// File › Open URL…: a web address of a video (http, https, HLS .m3u8), played by AVFoundation.
    func openURLPrompt() {
        let alert = NSAlert()
        alert.messageText = L("Open URL")
        alert.informativeText = L("The web address of a video or stream (http or https, including HLS), or a web page yt-dlp can play.")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        field.placeholderString = L("https://example.com/video.mp4")
        alert.accessoryView = field
        alert.addButton(withTitle: L("Open"))
        alert.addButton(withTitle: L("Cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard let u = AppDelegate.webURL(field.stringValue) else { NSSound.beep(); return }
        open(u)
    }

    /// A typed or pasted address as a URL, only if it is http or https with a host.
    static func webURL(_ text: String) -> URL? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let u = URL(string: t), let s = u.scheme?.lowercased(), s == "http" || s == "https", u.host?.isEmpty == false else { return nil }
        return u
    }

    func open(_ url: URL) {
        if isFolder(url) { open([url]); return }
        openedAny = true
        RecentOpens.note(url)   // File › Open Recent and the Dock menu for files; ⌥R's list for both
        if let existing = windows.first(where: { w in w.url.map { $0.isFileURL ? $0.standardizedFileURL.path == url.standardizedFileURL.path : $0 == url } == true }) {
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        if fillBlank([url]) { return }
        if openBeside([url]) { return }
        present(PlayerWindowController(url: url))
    }

    /// ⌘, a second time closes Settings when it is in front; behind another window it comes forward (owner, 2026-12-13).
    @objc func showSettings() {
        if SettingsWindowController.shared.isWindowLoaded, let w = SettingsWindowController.shared.window, w.isVisible, w.isKeyWindow { w.performClose(nil); return }
        SettingsWindowController.shared.reload()
        SettingsWindowController.shared.showWindow(nil)
        SettingsWindowController.shared.window?.makeKeyAndOrderFront(nil)
        SettingsWindowController.shared.window?.makeFirstResponder(nil)   // don't open with a value field selected
    }

    /// FFWD's Open and Save panels are each made once and kept for the life of the app. macOS (27.2) makes the next
    /// panel wait about 4 s, with the app frozen, when an earlier panel was used and then released; with the used
    /// one kept, a new panel takes a quarter of a second (measured 2026-12-01, see CLAUDE.md).
    private lazy var mediaPanel = NSOpenPanel()
    private lazy var addPanel: NSOpenPanel = {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.audiovisualContent] + Playlist.extraExtensions.sorted().compactMap { UTType(filenameExtension: $0) }
        p.allowsOtherFileTypes = true; p.allowsMultipleSelection = true; p.canChooseDirectories = true
        p.prompt = L("Add")
        return p
    }()
    /// Made while nothing is happening, once a playlist shows, so the first + opens at once.
    func warmAddPanel() { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in _ = self?.addPanel } }
    /// The kept Open panel without the recorder button, for adding to a playlist; nil when cancelled.
    func chooseMedia() -> [URL]? {
        let p = addPanel                                  // its own kept panel, set up once: swapping the Open panel's accessory
        guard p.runModal() == .OK else { return nil }     // row each time made + take seconds (owner 2026-12-20)
        let found = Playlist.droppable(p.urls)
        return found.isEmpty ? nil : found
    }
    @objc func openDocument(_ sender: Any?) { runOpenPanel { self.open($0) } }
    /// File › Open in New Window… (⌥⌘O; a user, 2026-12-22): a window of their own whatever "Opening another video" says, several
    /// files as its playlist. A blank window, if there is one, is that window.
    func openInNewWindow() { runOpenPanel { self.openNew($0) } }
    func openNew(_ urls: [URL]) {
        let items = Playlist.expand(urls)
        guard !items.isEmpty else { return }
        urls.forEach { RecentOpens.note($0) }
        if fillBlank(items) { return }
        openOut(items, at: nil, note: false)
    }
    private func runOpenPanel(_ then: ([URL]) -> Void) {
        let p = mediaPanel
        p.allowedContentTypes = [.audiovisualContent] + Playlist.extraExtensions.sorted().compactMap { UTType(filenameExtension: $0) }
        p.allowsOtherFileTypes = true
        p.allowsMultipleSelection = true
        p.canChooseDirectories = true
        // New Audio Recording, at the left above Cancel and Open (the row of buttons itself belongs to macOS)
        let rec = NSButton(title: L("New Audio Recording"), target: self, action: #selector(recordFromOpenPanel(_:)))
        rec.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: nil); rec.imagePosition = .imageLeading
        rec.translatesAutoresizingMaskIntoConstraints = false
        let acc = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 44))
        acc.autoresizingMask = [.width]
        acc.addSubview(rec)
        NSLayoutConstraint.activate([rec.leadingAnchor.constraint(equalTo: acc.leadingAnchor, constant: 20), rec.centerYAnchor.constraint(equalTo: acc.centerYAnchor)])
        p.accessoryView = acc; p.isAccessoryViewDisclosed = true
        recordAfterPanel = false
        let r = p.runModal()
        if recordAfterPanel { newRecording(start: false) } else if r == .OK, !p.urls.isEmpty { then(p.urls) }
    }
    private var recordAfterPanel = false
    @objc private func recordFromOpenPanel(_ s: Any?) { recordAfterPanel = true; mediaPanel.cancel(nil) }

    private func buildMenu() { NSApp.mainMenu = MainMenu.build(self); MainMenu.titleHDRItems() }
}

// MARK: - Window

/// Undo and Redo (⌘Z, ⇧⌘Z) for what happens to the videos (owner, 2026-12-14): opening one, switching to another
/// (Next/Previous, a pick in the playlist, Open Most Recent, a drop, a Library pick), taking one out of a playlist and
/// closing a window. A step remembers each window's videos, which one was up, where it was and whether it played, before
/// and after; undoing a close opens the window again where it was. Playing on to the next video by itself is not a step.
/// The recorder's own edits keep ⌘Z while its window is in front, and a text field keeps its typing.
final class VideoHistory {
    static let shared = VideoHistory()
    /// One player window, kept across a close and its undo (the window that comes back is a new one).
    final class Ref { weak var wc: PlayerWindowController?; var frame = NSRect.zero }
    struct Snap { var items: [URL]; var current: Int; var at: Double; var playing: Bool }
    struct Step { let ref: Ref; let name: String; let before: Snap?; let after: Snap? }   // nil: no window
    private var undos: [Step] = [], redos: [Step] = []
    private var applying = false
    func record(_ ref: Ref, _ name: String, before: Snap?, after: Snap?) {
        guard !applying, before != nil || after != nil else { return }
        undos.append(Step(ref: ref, name: name, before: before, after: after))
        if undos.count > 50 { undos.removeFirst() }
        redos.removeAll()
    }
    var undoName: String? { undos.last?.name }
    var redoName: String? { redos.last?.name }
    func undo() { guard let s = undos.popLast() else { NSSound.beep(); return }; apply(s.ref, s.before); redos.append(s) }
    func redo() { guard let s = redos.popLast() else { NSSound.beep(); return }; apply(s.ref, s.after); undos.append(s) }
    private func apply(_ ref: Ref, _ snap: Snap?) {
        applying = true; defer { applying = false }
        guard let snap else { ref.wc?.window?.close(); return }
        if let wc = ref.wc, wc.window?.isVisible == true { wc.restore(snap) } else { (NSApp.delegate as? AppDelegate)?.reopenWindow(snap, ref: ref) }
        ref.wc?.window?.makeKeyAndOrderFront(nil)
    }
}

final class PlayerWindowController: NSWindowController, NSWindowDelegate {
    var onClose: (() -> Void)?
    /// A playlist row dragged out of the window: the video, where it was if it was the one up, and the screen point it was let go at.
    var onTearOff: ((URL, (at: Double, playing: Bool)?, NSPoint) -> Void)?
    /// Asked when the last video of the window ends; true: handled (the Library, on Play All, plays its next file).
    var onLastFinished: (() -> Bool)?
    /// The player for the current video; a new one per video, so nothing carries over by accident.
    private(set) var view: PlayerView
    private let host = PlayerHost()
    private let list = PlaylistPanel()
    private(set) var items: [URL]
    private(set) var current: Int
    private var infoShown = InfoMemory.shown
    /// The video in the window; nil while the window is blank.
    var url: URL? { items.indices.contains(current) ? items[current] : nil }
    var isEmpty: Bool { items.isEmpty }
    /// The blank window's "click to open" (the app's own Open panel).
    var onOpen: (() -> Void)?
    private(set) var prompt: OpenPrompt?
    /// Picture in Picture: what the window was before it was made small and floating (nil: not in it).
    private var pipSaved: (frame: NSRect, level: NSWindow.Level, behavior: NSWindow.CollectionBehavior, minSize: NSSize, moved: Bool)?
    private var pipChrome: PiPChrome?
    private(set) var pipLocked = false
    var inPiP: Bool { pipSaved != nil }
    var pipButtons: PiPChrome? { pipChrome }
    var playlistShownForTest: Bool { !list.isHidden }
    /// Ambient mode for this window (nil: off). It lasts while the window plays one video after another.
    private(set) var ambient: AmbientGlow?
    /// ` on and off; ⇧` on over every screen, or from the player's screen out to every screen, and off from there.
    func toggleAmbient(allScreens all: Bool = false) {
        if let a = ambient {
            if all, !a.allScreens { a.setAllScreens(true); view.note(L("Ambient Mode on All Screens")); return }
            a.stop(); ambient = nil; view.note(L("Ambient Mode Off")); return
        }
        let a = AmbientGlow(self, allScreens: all)
        ambient = a
        a.bind(view)
        view.note(all ? L("Ambient Mode on All Screens") : L("Ambient Mode On"))
    }
    /// A harness keeps the small window where its test window is parked (the corner of the screen is the user's).
    static var pipPlace: ((NSWindow, NSRect) -> NSRect)?

    convenience init(url: URL) { self.init(urls: [url]) }

    /// This window in Undo and Redo (`VideoHistory`).
    var ref = VideoHistory.Ref()
    /// What Undo and Redo bring back: the videos, the one up, where it is, whether it plays (nil: a blank window).
    var snap: VideoHistory.Snap? {
        guard !isEmpty else { return nil }
        let st = view.reopenState
        return VideoHistory.Snap(items: items, current: current, at: st.at, playing: st.playing)
    }
    /// Records a change made by `change` as one Undo step.
    private func undoable(_ name: String, _ change: () -> Void) {
        let before = snap
        change()
        VideoHistory.shared.record(ref, name, before: before, after: snap)
    }
    /// The window as a step left it (Undo, Redo).
    func restore(_ s: VideoHistory.Snap) {
        prompt?.removeFromSuperview(); prompt = nil
        dropBackdrop()
        items = s.items
        current = min(max(0, s.current), items.count - 1)
        list.set(items, current: current)
        list.isHidden = items.count < 2
        host.needsLayout = true
        updateMenuKeys()
        play(current, autoplay: s.playing, start: s.at)
    }

    init(urls: [URL], start: Int = 0, at: Double? = nil, playing: Bool? = nil) {
        items = urls
        current = start
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let w = max(urls.isEmpty ? PlayerSize.blankMinimum.width : 0, min(PlayerSize.width ?? min(1280, screen.width * 0.7), screen.width))   // the size the last player window was left at
        let rect = NSRect(x: screen.midX - w / 2, y: screen.midY - w * 9 / 32, width: w, height: w * 9 / 16)
        let win = PlayerWindow(contentRect: rect, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                           backing: .buffered, defer: false)
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.backgroundColor = .black
        win.isMovableByWindowBackground = true
        win.collectionBehavior = [.fullScreenPrimary]
        if urls.isEmpty { win.minSize = PlayerSize.blankMinimum }   // the blank window: smaller and the checkbox and controls run into each other (owner, 2026-12-11)
        host.frame = NSRect(origin: .zero, size: rect.size)
        win.contentView = host
        view = PlayerView(frame: host.bounds)
        super.init(window: win)
        sideObs = NotificationCenter.default.addObserver(forName: PlayerView.playlistSideChanged, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }; self.host.needsLayout = true; self.view.needsLayout = true
        }
        win.delegate = self
        host.list = list
        host.addSubview(list)
        host.onDrop = { [weak self] urls in self?.handleDrop(urls) }
        host.hasVideo = { [weak self] in self?.isEmpty == false }
        list.onPick = { [weak self] i in self?.undoable(L("Change Video")) { self?.play(i) } }
        list.onTearOff = { [weak self] i, p in self?.tearOff(i, at: p) }
        list.onRepeat = { [weak self] in self?.cycleRepeat() }
        list.onSide = { [weak self] right in
            guard let self else { return }
            if PlaylistSide.right != right { self.view.run(.togglePlaylistSide) }; self.host.needsLayout = true
            self.list.alphaValue = 1; self.view.keepControlsUp()
        }
        list.onShuffle = { [weak self] in self?.toggleShuffle() }
        list.onAdd = { [weak self] in if let u = (NSApp.delegate as? AppDelegate)?.chooseMedia() { self?.append(u) } }
        list.onRemove = { [weak self] in
            guard let self else { return }
            guard self.items.count > 1 else { NSSound.beep(); return }
            self.undoable(L("Remove from Playlist")) { self.dropCurrent() }
        }
        list.onSort = { [weak self] order in
            guard let self, order != self.items, let now = order.firstIndex(of: self.items[self.current]) else { return }
            self.undoable(L("Sort Playlist")) { self.items = order; self.current = now; self.list.set(order, current: now) }
        }
        refreshModes()
        if items.count > 1 { (NSApp.delegate as? AppDelegate)?.warmAddPanel() }
        list.set(items, current: current)
        list.isHidden = items.count < 2
        install(view)
        ref.wc = self
        if let url {
            view.startPaused = !(playing ?? OpenPrefs.autoplay)
            view.startInfo = infoShown                       // the info as last left, also after a quit (InfoMemory)
            if let at { view.startAt = at }
            view.load(url)
        } else { showPrompt() }
        Library.playerOpened()                         // the Library, if it was left open, docks in the newest player
    }

    /// The Library's panel, slid out of one of this window's edges (nil: slid away). `Library` owns the panel.
    /// Room for the Library inside this window (else it hangs outside as a drawer, even past the screen's edge).
    var libraryFitsInside: Bool { host.libraryFitsInside }
    func dockLibrary(_ v: NSView?, at edge: Library.Place, animated: Bool = true) { host.dock(v, at: edge, animated: animated); if v != nil { view.reveal() } }

    private func showPrompt() {
        let p = OpenPrompt()
        p.onOpen = { [weak self] in self?.onOpen?() }
        p.onToggle = { [weak self] on in
            Launch.opensPanel = on
            self?.view.badge(on ? L("Open dialog at launch: On") : L("Open dialog at launch: Off"))
        }
        host.addSubview(p, positioned: .above, relativeTo: view)
        p.fit()
        prompt = p
        // Until a video is opened the window is the Library drawer's see-through dark material, not plain black (owner,
        // 2026-12-13): the two sit side by side. The player view's own black goes clear for as long; `show` puts it back.
        let e = NSVisualEffectView(frame: host.bounds)
        e.appearance = NSAppearance(named: .darkAqua)
        e.material = .hudWindow; e.blendingMode = .behindWindow; e.state = .active
        e.autoresizingMask = [.width, .height]
        host.addSubview(e, positioned: .below, relativeTo: view)
        backdrop = e
        view.layer?.backgroundColor = NSColor.clear.cgColor
        window?.isOpaque = false; window?.backgroundColor = .clear
    }
    private(set) var backdrop: NSVisualEffectView?
    private func dropBackdrop() {
        guard let e = backdrop else { return }
        e.removeFromSuperview(); backdrop = nil
        view.layer?.backgroundColor = NSColor.black.cgColor
        window?.isOpaque = true; window?.backgroundColor = .black
    }

    required init?(coder: NSCoder) { fatalError() }

    private func install(_ v: PlayerView) {
        v.frame = host.bounds
        v.autoresizingMask = [.width, .height]
        host.addSubview(v, positioned: .below, relativeTo: list)
        v.onSwitch = { [weak self] by in self?.step(by) }
        v.onMaximize = { [weak self] in self?.maximize() }
        v.onPinPlaylist = { [weak self] in self?.togglePinPlaylist() }
        v.playlistPinned = { [weak self] in self?.listPinned ?? false }
        v.onClock = { [weak self] t, r, on in guard let self, !self.list.isHidden else { return }; self.list.clock(at: t, rate: r, playing: on) }
        v.onToggleShuffle = { [weak self] in self?.toggleShuffle() }
        v.shuffleOn = { Shuffle.on }
        v.onReopen = { [weak self] i in self?.reopen(audio: i) }
        v.onReopenAV = { [weak self] then, session in self?.reopenAV(then, session) }
        v.onStreamAudio = { [weak self] i, session in self?.reopen(audio: i, session: session) }
        v.onHome = { [weak self] at, playing, note in self?.reopen(audio: nil, home: (at, playing, note)) }
        v.playlistCount = { [weak self] in self?.items.count ?? 1 }
        v.playlistVisible = { [weak self] in self?.list.isHidden == false }
        v.libraryInsideRight = { [weak self] in self?.host.libraryInsideRight == true }
        v.onTogglePlaylist = { [weak self] in self?.togglePlaylist() }
        v.onFinished = { [weak self] in
            guard let self else { return }
            if let i = self.index(by: 1) { self.play(i, autoplay: true); return }
            if RepeatAll.on, self.items.count > 1 {           // Repeat All: round again (shuffled anew)
                self.shuffled = []
                self.play(Shuffle.on ? Int.random(in: 0..<self.items.count) : 0, autoplay: true); return
            }
            if self.onLastFinished?() == true { return }   // a video from the Library: it decides what comes next
            // a single video, with Settings › General › Autoplay next video in folder on: the next one beside it
            guard self.items.count == 1, OpenPrefs.nextInFolder, let next = Playlist.nextInFolder(after: self.items[0]) else { return }
            self.items[0] = next
            RecentOpens.note(next)
            self.play(0, autoplay: true)
        }
        v.onInfoToggled = { [weak self] on in self?.infoShown = on; InfoMemory.shown = on; self?.host.needsLayout = true }
        v.onWebCached = { [weak self, weak v] in guard let self, self.view === v else { return }; self.reopen(audio: nil) }
        v.pipOn = { [weak self] in self?.inPiP ?? false }
        v.onTogglePiP = { [weak self] in self?.togglePiP() }
        v.ambientOn = { [weak self] in self?.ambient != nil }
        v.ambientEverywhere = { [weak self] in self?.ambient?.allScreens == true }
        v.onToggleAmbient = { [weak self] all in self?.toggleAmbient(allScreens: all) }
        ambient?.bind(v)
        v.gesturesLocked = pipLocked
        v.onChrome = { [weak self] on, d in
            guard let self else { return }
            for p in [self.list, self.host.library].compactMap({ $0 }) where p.alphaValue != (on || (p === self.list && self.listPinned) ? 1 : 0) {
                let show = on || (p === self.list && self.listPinned)
                NSAnimationContext.runAnimationGroup { $0.duration = Motion.d(d); p.animator().alphaValue = show ? 1 : 0 }
            }
        }
        v.pointerOverOverlay = { [weak self] in
            guard let self, let w = self.window else { return false }
            if Library.made, Library.shared.ownsKeys(in: w) { return true }           // typing in the Library's search: it stays up
            if self.list.dragging { return true }                                     // dragged by its header
            let at = self.host.convert(w.mouseLocationOutsideOfEventStream, from: nil)
            return [self.list, self.host.library].compactMap({ $0 }).contains { !$0.isHidden && $0.alphaValue > 0 && $0.frame.contains(at) }
        }
        window?.title = url?.shownName ?? "FFWD"
        if let w = window, Tour.current?.window !== w { w.makeFirstResponder(v) }   // a tour over this window keeps the keys
    }

    /// Switch to another video in the list, keeping volume, mute and the info panel as they were. If the
    /// player was paused it stays paused, and the new video isn't opened until Play.
    func play(_ i: Int, autoplay: Bool? = nil, opening: Bool = false, start: Double? = nil) {
        guard items.indices.contains(i) else { return }
        let url = items[i]
        let old = view
        let playing = autoplay ?? old.isPlayingNow
        let sound = old.soundState
        let external = old.handOverExternalPlayer()          // on an AirPlay screen: the next video keeps the connection
        let picker = external != nil ? old.takeAirPlayPicker() : nil
        let session = external != nil ? old.takeAirPlaySession() : nil     // its stream runs until the player has the next item
        old.unturnWindow()                                   // a turned video's window shape does not pass to the next video
        old.teardown()
        old.removeFromSuperview()
        current = i
        let v = PlayerView(frame: host.bounds)
        if let external { v.forceAVPlayer = true; v.inheritedPlayer = external; v.inheritedSession = session; if let picker { v.adoptAirPlayPicker(picker) } }
        v.startSound = sound
        v.startInfo = infoShown
        v.carry(from: old, loop: false)
        view = v
        install(v)
        list.select(i)
        if let start {                                      // Undo or Redo: where it was, playing or not
            v.startAt = start; v.startPaused = !playing
            v.load(url)
        } else if playing {
            if opening, !OpenPrefs.autoplay { v.startPaused = true }   // just opened, and the user wants it to wait for Play
            v.load(url)
            if list.isHidden { v.announce("\(i + 1) of \(items.count): \(url.deletingPathExtension().lastPathComponent)") }
        } else {
            v.prepare(url)
        }
    }

    /// The same video again, from where it is, on another audio track (every backend but AVPlayer picks its sound
    /// when it opens); volume, speed and the chosen subtitles carry over, and a paused video stays paused.
    func reopenAV(_ then: PlayerView.AVThen, _ session: AirPlaySession? = nil) { reopen(audio: nil, av: then, session: session) }

    /// `session`: the file as a stream, ready to be sent (AirPlay for Matroska). `home`: back from the TV to FFWD's own player, there.
    func reopen(audio i: Int?, av: PlayerView.AVThen? = nil, session: AirPlaySession? = nil, home: (at: Double, playing: Bool, note: String?)? = nil) {
        guard let url else { session?.end(); return }
        let old = view
        let st = old.reopenState
        let sound = old.soundState
        let track = i ?? (session != nil || home != nil ? old.chosenAudio : nil)      // the track heard stays the track heard
        var external = home == nil && session != nil ? old.handOverExternalPlayer() : nil      // another track while on the TV
        var picker = external != nil ? old.takeAirPlayPicker() : nil
        // This Mac, or another TV: the player that holds the connection is kept aside, empty, for the way back
        var leaving = home != nil && home?.note == nil && old.onAirPlayScreen ? old.handOverExternalPlayer() : nil
        var back: AirPlayReturn.Kept?
        if case .back(let name)? = av { back = AirPlayReturn.take(name); if back != nil { leaving = external ?? (old.onAirPlayScreen ? old.handOverExternalPlayer() : nil); external = nil } }
        let leavingPicker = leaving != nil ? picker ?? old.takeAirPlayPicker() : nil, leavingSession = leaving != nil ? old.takeAirPlaySession() : nil
        if let back { external = back.player; picker = back.picker }
        let before = external != nil ? old.takeAirPlaySession() : nil
        old.teardown()
        old.removeFromSuperview()
        if let leaving { AirPlayReturn.keep(leaving, leavingPicker); leavingSession?.end() }
        let v = PlayerView(frame: host.bounds)
        v.startSound = sound
        v.startInfo = infoShown
        v.carry(from: old, loop: true)
        v.startAudio = track
        if let av { v.forceAVPlayer = true; v.startAV = av }
        if let session { v.forceAVPlayer = true; v.startSession = session }
        if let external { v.inheritedPlayer = external; v.inheritedSession = before; if let picker { v.adoptAirPlayPicker(picker) } }
        v.startAt = home?.at ?? st.at
        v.startPaused = !(home?.playing ?? st.playing)
        v.startNote = home?.note
        v.startCaption = st.caption
        v.startCaption2 = old.reopenCaption2
        view = v
        install(v)
        v.load(url)
        if let i { v.announce(String(format: L("Audio track %d"), i + 1)) }
    }

    private var sideObs: NSObjectProtocol?
    /// ⇧L: the playlist stays up while playing (owner 2026-12-20); hiding the playlist unpins it.
    private(set) var listPinned = false
    func togglePinPlaylist() {
        guard items.count > 1 else { view.note(L("No playlist: only one video is open")); return }
        listPinned.toggle()
        if listPinned { if list.isHidden { togglePlaylist() }; list.alphaValue = 1 }
        view.note(listPinned ? L("Playlist Pinned") : L("Playlist Unpinned"))
    }
    private func step(_ by: Int) {
        guard let i = index(by: by) else { NSSound.beep(); return }
        undoable(L("Change Video")) { play(i) }
    }

    /// The video `by` steps on: in list order, or with Shuffle in a shuffled order made once per list (the current one first,
    /// so Previous goes back through what played) and made again when the list changes.
    /// ↑/↓ with the playlist showing walk the list as it is drawn, Shuffle or not (owner 2026-12-21: ↓ jumped from 1 to 3)
    static var inListOrder = false
    private func index(by: Int) -> Int? {
        guard Shuffle.on, !Self.inListOrder, items.count > 2 else { let i = current + by; return items.indices.contains(i) ? i : nil }
        if shuffled.count != items.count || shuffledFor != items || !shuffled.contains(current) {
            shuffled = [current] + items.indices.filter { $0 != current }.shuffled(); shuffledFor = items
        }
        guard let p = shuffled.firstIndex(of: current), shuffled.indices.contains(p + by) else { return nil }
        return shuffled[p + by]
    }
    private var shuffled: [Int] = [], shuffledFor: [URL] = []
    /// Repeat in the playlist's button row: off → the whole list → one video → off (one video is Playback › Loop).
    func cycleRepeat() {
        if view.loopOne { view.toggleLoop(); RepeatAll.on = false; view.note(L("Repeat: Off")) }
        else if RepeatAll.on { RepeatAll.on = false; view.toggleLoop(); view.note(L("Repeat: One")) }
        else { RepeatAll.on = true; view.note(L("Repeat: All")) }
        refreshModes()
    }
    func refreshModes() { list.setModes(repeat: view == nil ? (RepeatAll.on ? 1 : 0) : (view.loopOne ? 2 : RepeatAll.on ? 1 : 0), shuffle: Shuffle.on) }
    func toggleShuffle() {
        defer { refreshModes() }
        Shuffle.on.toggle(); shuffled = []
        view.note(Shuffle.on ? L("Shuffle On") : L("Shuffle Off"))
    }

    /// View › Maximize (⌘0, owner 2026-12-20): the largest window in the video's shape that fits the screen, not full
    /// screen; again from there, back to the size it had.
    func maximize() {
        guard let w = window, !w.styleMask.contains(.fullScreen) else { view.note(L("Leave full screen to maximize")); return }
        let vf = (w.screen ?? NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let content = w.contentRect(forFrameRect: w.frame).size
        let chrome0 = NSSize(width: w.frame.width - content.width, height: w.frame.height - content.height)
        let ar = !WindowAspect.locked ? NSSize(width: vf.width - chrome0.width, height: vf.height - chrome0.height) : w.contentAspectRatio.width > 0 ? w.contentAspectRatio : content
        let chrome = NSSize(width: w.frame.width - content.width, height: w.frame.height - content.height)
        let room = NSSize(width: vf.width - chrome.width, height: vf.height - chrome.height)
        let k = min(room.width / ar.width, room.height / ar.height)
        let size = NSSize(width: (ar.width * k).rounded(.down) + chrome.width, height: (ar.height * k).rounded(.down) + chrome.height)
        let target = NSRect(x: (vf.midX - size.width / 2).rounded(), y: (vf.midY - size.height / 2).rounded(), width: size.width, height: size.height)
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && Self.pipPlace == nil
        if abs(w.frame.width - target.width) < 2, abs(w.frame.height - target.height) < 2, let back = unmaximized {
            unmaximized = nil; w.setFrame(back, display: true, animate: animate); return
        }
        unmaximized = w.frame
        w.setFrame(target, display: true, animate: animate)
    }
    private var unmaximized: NSRect?

    func togglePlaylist() {
        guard items.count > 1 else { view.announce(L("No playlist: only one video is open")); return }
        list.isHidden.toggle()
        if list.isHidden { listPinned = false }
        host.needsLayout = true
        if !list.isHidden { (NSApp.delegate as? AppDelegate)?.warmAddPanel() }
        updateMenuKeys()
        if !list.isHidden { view.reveal() }
    }

    /// Subtitle files dropped on the video are turned on at once, whether it is loaded, playing or paused; anything else opens.
    func handleDrop(_ urls: [URL]) {
        let subs = urls.filter { CaptionParser.sidecarExtensions.contains($0.pathExtension.lowercased()) }
        // dropped together with videos, subtitle files and other non-media (pictures, text, .nfo) stay out of the playlist
        // (owner, 2026-12-13); a folder is still read for its videos, and a file of an unknown kind is still tried
        let play = Playlist.droppable(urls)
        // subtitle files with nothing playable beside them (alone, or with a cover picture or an .nfo) go to the open video
        if !subs.isEmpty, play.isEmpty { if !isEmpty { view.addSubtitleFiles(subs) }; return }
        replace(with: play)
    }

    /// Files or folders dropped on the window become its playlist.
    private func replace(with urls: [URL]) {
        let found = Playlist.expand(urls)
        guard !found.isEmpty else { if !isEmpty { view.flashMessage(L("Nothing to play in what was dropped")) }; return }   // a folder with no videos: say so
        urls.forEach { RecentOpens.note($0) }
        show(found)
    }

    /// These videos (already expanded; one may be a web address) in place of what the window had, playing the first.
    func show(_ found: [URL]) {
        guard !found.isEmpty else { return }
        let before = snap
        defer { VideoHistory.shared.record(ref, before == nil ? L("Open Video") : L("Change Video"), before: before, after: snap) }
        prompt?.removeFromSuperview(); prompt = nil
        dropBackdrop()
        if window?.minSize == PlayerSize.blankMinimum { window?.minSize = NSSize(width: 200, height: 112) }
        items = found
        list.set(items, current: 0)
        list.isHidden = items.count < 2
        host.needsLayout = true
        updateMenuKeys()
        current = 0
        play(0, autoplay: true, opening: true)
    }

    /// Videos added to the end of this window's playlist; what plays now goes on playing (Settings › General, Add to playlist).
    func append(_ found: [URL]) {
        let key: (URL) -> String = { $0.isFileURL ? $0.standardizedFileURL.path : $0.absoluteString }
        let have = Set(items.map(key))
        let new = found.filter { !have.contains(key($0)) }
        guard !new.isEmpty else { view.badge(L("Already in the playlist")); return }
        undoable(L("Add to Playlist")) {
            items += new
            list.set(items, current: current)
            list.isHidden = items.count < 2 ? true : list.isHidden && items.count - new.count > 1
            host.needsLayout = true
            updateMenuKeys()
        }
        view.badge(new.count == 1 ? L("Added to the playlist") : String(format: L("Added %d videos to the playlist"), new.count))
    }

    /// Pin Window (was Picture in Picture): this same window above every app and Space, where and as big as it is, so any number can be
    /// pinned at once (owner 2026-12-22). With `PinPlace.last` it goes to the last pinned window's place, unless another is pinned,
    /// and back when unpinned. The touch button appears on hover (`PiPChrome`).
    func togglePiP() {
        defer { ambient?.refresh(order: true) }               // hidden in Picture in Picture, back after it
        guard let w = window else { return }
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { w.standardWindowButton($0) }
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && Self.pipPlace == nil
        let ar = w.contentAspectRatio.width > 0 ? w.contentAspectRatio : w.frame.size
        if let s = pipSaved {
            PiPFrame.save(w.frame)                              // where and how big the user left it, for any later video
            pipSaved = nil
            pipChrome?.removeFromSuperview(); pipChrome = nil
            pipLocked = false; view.gesturesLocked = false
            w.level = s.level; w.collectionBehavior = s.behavior; w.minSize = s.minSize
            buttons.forEach { $0.isHidden = false }
            if s.moved {
                var f = s.frame                                 // the size it had, in the shape of the video playing now
                f.size.height = (f.width * ar.height / ar.width).rounded()
                w.setFrame(f, display: true, animate: animate)
            } else { rememberSize() }                           // pinned in place: it stays where it is
            host.needsLayout = true
            updateMenuKeys()
            view.note(L("Unpinned"))
            if Library.made { Library.shared.pipChanged() }
            return
        }
        guard !w.styleMask.contains(.fullScreen) else { view.note(L("Leave full screen to pin the window")); return }
        let moves = PinPlace.last && !((NSApp.delegate as? AppDelegate)?.windows.contains { $0 !== self && $0.inPiP } ?? false)
        let screen = (w.screen ?? NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let width = min(480, (screen.width * 0.3).rounded()), height = (width * ar.height / ar.width).rounded()
        var r = NSRect(x: screen.maxX - width - 24, y: screen.minY + 24, width: width, height: height)
        if let last = PiPFrame.saved {                          // the last place and width, in this video's shape (owner 2026-12-20)
            let lw = min(max(last.width, 200), screen.width), lh = (lw * ar.height / ar.width).rounded()
            r = NSRect(x: min(max(last.minX, screen.minX), screen.maxX - lw), y: min(max(last.maxY - lh, screen.minY), screen.maxY - lh), width: lw, height: lh)
        }
        if !moves { r = w.frame } else if let place = Self.pipPlace { r = place(w, r) }
        pipSaved = (w.frame, w.level, w.collectionBehavior, w.minSize, moves)
        w.level = .floating
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.minSize = NSSize(width: 200, height: (200 * ar.height / ar.width).rounded())
        // owner 2026-12-21: Picture in Picture is the player as it always is (window buttons, playlist, info, every gesture),
        // only on top, where and as big as it was left, with the touch button that turns gestures and controls off
        let c = PiPChrome(frame: host.bounds)
        c.autoresizingMask = [.width, .height]
        c.onLock = { [weak self] in self?.togglePiPLock() }
        host.addSubview(c)
        pipChrome = c
        if moves { w.setFrame(r, display: true, animate: animate) }
        host.needsLayout = true
        updateMenuKeys()
        view.note(L("Pinned"))
        if Library.made { Library.shared.pipChanged() }
    }
    /// Remembers Picture in Picture's frame when it ends or its window closes.
    enum PiPFrame {
        static var saved: NSRect? { (UserDefaults.standard.string(forKey: "pipFrame")).map(NSRectFromString).flatMap { $0.width > 0 ? $0 : nil } }
        static func save(_ r: NSRect) { if pipPlace == nil { UserDefaults.standard.set(NSStringFromRect(r), forKey: "pipFrame") } }
    }
    func togglePiPLock() {
        guard inPiP else { return }
        pipLocked.toggle()
        view.gesturesLocked = pipLocked
        pipChrome?.setLocked(pipLocked)
        view.note(pipLocked ? L("Gestures and Controls Off") : L("Gestures and Controls On"))
    }

    /// File › Close (⌘W) on a player (owner, 2026-12-14). With a playlist the video leaves the list and the next one plays;
    /// otherwise false, and the window closes. The Library, if open, stays open (in its own window when it was docked
    /// here); with it closed, closing the last window quits.
    func closeVideo() -> Bool {
        if items.count > 1 { undoable(L("Close Video")) { dropCurrent() }; return true }
        return false
    }

    /// A playlist row dragged out of the window (owner, 2026-12-17): it leaves this list and plays in a window of its own.
    /// The one up carries its place and play state over; this window then shows the next, paused, so the two don't sound at once.
    /// `p` nil: Open in New Window, the new window cascaded from this one (a drag let go inside this window does nothing).
    func tearOff(_ i: Int, at p: NSPoint?) {
        guard items.count > 1, items.indices.contains(i), let frame = window?.frame else { return }
        if let p, frame.contains(p) { return }
        let p = p ?? NSPoint(x: frame.midX + 30, y: frame.maxY - 44)            // tornOff hangs the window's top 14 pt above the point
        let u = items[i]
        let st: (at: Double, playing: Bool)? = i == current ? { let r = view.reopenState; return (r.at, r.playing) }() : nil
        undoable(L("Move to New Window")) {
            if i == current { dropCurrent(autoplay: false); return }
            items.remove(at: i)
            if i < current { current -= 1 }
            list.set(items, current: current)
            list.isHidden = items.count < 2
            host.needsLayout = true
            updateMenuKeys()
        }
        // owner 2026-12-17: the video dragged out plays on its own, so the one here pauses (as when opening another), unless side by side is chosen
        if st == nil, !OpenAnother.choice.keepsPlaying { view.pauseForAnother() }
        onTearOff?(u, st, p)
    }

    private func dropCurrent(autoplay: Bool? = nil) {
        let i = current
        if let p = view.webPage { WebCache.windowClosed(p) }
        items.remove(at: i)
        let n = min(i, items.count - 1)
        list.set(items, current: n)
        list.isHidden = items.count < 2
        host.needsLayout = true
        updateMenuKeys()
        play(n, autoplay: autoplay)
    }

    private func updateMenuKeys() { MainMenu.setPlaylistMode(items.count > 1, visible: !list.isHidden) }
    func windowDidBecomeKey(_ n: Notification) { updateMenuKeys() }

    /// Full screen fills the screen whatever the video's shape: the window's fixed shape would put black bars either side, and
    /// Stretch (or a chosen aspect ratio) could not reach the screen's edges. The shape comes back when leaving.
    func window(_ window: NSWindow, willUseFullScreenContentSize proposedSize: NSSize) -> NSSize { proposedSize }
    func windowWillEnterFullScreen(_ n: Notification) { window?.resizeIncrements = NSSize(width: 1, height: 1) }   // clears contentAspectRatio
    func windowDidExitFullScreen(_ n: Notification) { view.fitWindow() }
    func windowDidFailToEnterFullScreen(_ w: NSWindow) { view.fitWindow() }
    func windowWillClose(_ n: Notification) {
        if let w = window { ref.frame = w.frame; if pipSaved != nil { PiPFrame.save(w.frame) } }
        VideoHistory.shared.record(ref, L("Close Video"), before: snap, after: nil)
        if ref.wc === self { ref.wc = nil }                // Undo opens a new window: AppKit may keep this controller a while
        ambient?.stop(); ambient = nil
        rememberSize(); if let p = view.webPage { WebCache.windowClosed(p) }; view.teardown(); onClose?() }
    func windowDidEndLiveResize(_ n: Notification) { rememberSize() }
    /// A size the user chose, not full screen or Picture in Picture; the height follows each video's shape.
    private func rememberSize() {
        guard let w = window, !inPiP, !w.styleMask.contains(.fullScreen), w.frame.width >= PlayerSize.floor else { return }
        PlayerSize.width = w.frame.width
    }
}

/// Whether the macOS Open panel comes up by itself when FFWD opens with nothing to play (off: only the blank player).
/// What happens when a video is opened (Settings › General): play at once, and start where it was left last time. Both on by
/// default (how FFWD always behaved). A playlist moving on to its next video still plays; Resume off still remembers places,
/// so switching it back on finds them.
/// What opening a video does while another is open (Settings › General; key `whenOpeningAnother`).
/// Two fingers on a zoomed picture (a user, 2026-12-20: they wanted seek and volume kept; click-drag pans either way).
enum ZoomPan {
    static var twoFingers: Bool { get { UserDefaults.standard.bool(forKey: "zoomTwoFingerPan") } set { UserDefaults.standard.set(newValue, forKey: "zoomTwoFingerPan") } }
}

/// What a double-click on the picture does (a user, 2026-12-22, who never wants full screen). The strip beside the window buttons
/// always follows the Mac's own title bar setting.
enum DoubleClick: Int, CaseIterable {
    case fullScreen = 0, maximize = 1, nothing = 2
    static var choice: DoubleClick { get { DoubleClick(rawValue: UserDefaults.standard.integer(forKey: "doubleClickPicture")) ?? .fullScreen } set { UserDefaults.standard.set(newValue.rawValue, forKey: "doubleClickPicture") } }
    var title: String {
        switch self { case .fullScreen: L("Full screen"); case .maximize: L("Maximize"); case .nothing: L("Do nothing") }
    }
}

/// Whether pinning moves the window to where, and as big as, the last pinned one was left (off since 2026-12-22, owner: several
/// windows can be pinned, and with it on they landed on top of each other). Only while no other window is pinned.
enum PinPlace {
    static var last: Bool { get { UserDefaults.standard.bool(forKey: "pinToLastPlace") } set { UserDefaults.standard.set(newValue, forKey: "pinToLastPlace") } }
}

/// Where the HUD badge (volume, speed, messages) sits (a user, 2026-12-20).
enum HUDPlace: Int, CaseIterable {
    case top = 0, topLeft = 1, topRight = 2, center = 3, bottomLeft = 4, bottomRight = 5
    static let changed = Notification.Name("FFWDHUDPlaceChanged")
    static var choice: HUDPlace { get { HUDPlace(rawValue: UserDefaults.standard.integer(forKey: "hudPlace")) ?? .top } set { UserDefaults.standard.set(newValue.rawValue, forKey: "hudPlace") } }
    var title: String {
        switch self {
        case .top: L("Top centre"); case .topLeft: L("Top left"); case .topRight: L("Top right")
        case .center: L("Centre"); case .bottomLeft: L("Bottom left"); case .bottomRight: L("Bottom right")
        }
    }
}

enum OpenAnother: Int, CaseIterable {
    case newWindow = 0, alongside = 4, replace = 1, playlist = 2, together = 3      // in the menu's order; the numbers are what is saved
    /// The videos already playing go on.
    var keepsPlaying: Bool { self == .alongside || self == .together }
    static var choice: OpenAnother {
        get { OpenAnother(rawValue: UserDefaults.standard.integer(forKey: "whenOpeningAnother")) ?? .newWindow }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "whenOpeningAnother") }
    }
    var title: String {
        switch self {
        case .newWindow: L("New window, pause others")
        case .alongside: L("New window, keep playing")
        case .replace: L("Replace current video")
        case .playlist: L("Add to playlist")
        case .together: L("One window per file")
        }
    }
}

enum OpenPrefs {
    static let autoplayKey = "autoplayOnOpen", resumeKey = "resumeOnOpen", subtitlesKey = "subtitlesOnOpen"
    /// Turn on subtitles when a video has any (its own text tracks or a file beside it), in the user's language if one matches.
    /// On by default since it came in (a user, 2026-12-11: having to turn them on each time kept them on IINA).
    /// Which subtitles come first, for turning them on and for ⇧C: a file beside the video (default) or the video's own tracks.
    static var preferSidecars: Bool {
        get { UserDefaults.standard.object(forKey: "preferSidecarSubtitles") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "preferSidecarSubtitles") }
    }
    /// When a single video ends, open the next video in its folder (owner 2026-12-12; off by default).
    static var nextInFolder: Bool {
        get { UserDefaults.standard.bool(forKey: "nextInFolder") }
        set { UserDefaults.standard.set(newValue, forKey: "nextInFolder") }
    }
    static var subtitles: Bool {
        get { UserDefaults.standard.object(forKey: subtitlesKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: subtitlesKey) }
    }
    static var autoplay: Bool {
        get { UserDefaults.standard.object(forKey: autoplayKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: autoplayKey) }
    }
    static var resume: Bool {
        get { UserDefaults.standard.object(forKey: resumeKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: resumeKey) }
    }
}

/// The width of the last player window the user sized; a new window opens at it (its height follows the video).
enum PlayerSize {
    static let key = "playerWindowWidth"
    /// The smallest the blank window (nothing open yet) can be dragged to; with a video it can go smaller.
    static let blankMinimum = NSSize(width: 380, height: 230)
    static let floor: CGFloat = 200                      // narrowest width worth remembering
    static var width: CGFloat? {
        get { let v = UserDefaults.standard.double(forKey: key); return v > 0 ? max(floor, CGFloat(v)) : nil }
        set { UserDefaults.standard.set(newValue.map(Double.init) ?? 0, forKey: key) }
    }
}

enum Launch {
    static let key = "openPanelAtLaunch"
    static var opensPanel: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

/// The middle of a blank player window: a dashed box to drop a video on or click (File › Open…), and under it the
/// switch for the Open panel at launch. Only as big as its contents, so the rest of the window still drags and
/// double-clicks as a player does.
final class OpenPrompt: NSView {
    var onOpen: (() -> Void)?
    var onToggle: ((Bool) -> Void)?
    let box = OpenBox()
    let auto = NSButton(checkboxWithTitle: L("Open dialog at launch"), target: nil, action: nil)

    private let pill = CALayer()
    private var resizeObserver: NSObjectProtocol?, iconObserver: NSObjectProtocol?
    private(set) var more: MoreBadge?

    /// Sized to its contents in the room the window has, so the rest of the window still drags: the dashed box shrinks
    /// as the window does, then loses its hint, its title, and at last goes; the checkbox stays (owner, 2026-12-11).
    func fit() {
        guard let sv = superview else { return }
        let room = sv.bounds.insetBy(dx: 16, dy: 0)
        let w = min(420, room.width)
        // clear of the title bar and the control bar, and of the corner icon where a narrow window would put it over the box
        let underBadge = more?.superview != nil && sv.bounds.midX + w / 2 > sv.bounds.maxX - MoreBadge.side - MoreBadge.margin
        let top = room.maxY - (underBadge ? MoreBadge.side + MoreBadge.margin + 6 : 30), bottom = room.minY + 52
        let avail = top - bottom
        let boxH = min(170, avail - 52)
        let showBox = boxH >= 64 && w >= 180
        let h = showBox ? boxH + 52 : 40
        frame = NSRect(x: (sv.bounds.midX - w / 2).rounded(), y: (bottom + (avail - h) / 2).rounded(), width: w, height: h)
        box.isHidden = !showBox
        box.frame = NSRect(x: 0, y: 52, width: w, height: max(0, boxH))
        box.compact(boxH)
        auto.frame.origin = NSPoint(x: ((w - auto.frame.width) / 2).rounded(), y: 9)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        pill.frame = auto.frame.insetBy(dx: -12, dy: -7); pill.cornerRadius = pill.frame.height / 2
        CATransaction.commit()
    }
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if let o = resizeObserver { NotificationCenter.default.removeObserver(o); resizeObserver = nil }
        if let o = iconObserver { NotificationCenter.default.removeObserver(o); iconObserver = nil }
        more?.removeFromSuperview(); more = superview.flatMap(MoreBadge.add(to:))
        // switched in Settings: the blank window that is up follows at once
        if superview != nil { iconObserver = NotificationCenter.default.addObserver(forName: MoreBadge.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self, let sv = self.superview else { return }
            self.more?.removeFromSuperview(); self.more = MoreBadge.add(to: sv); self.fit()
        } }
        superview?.postsFrameChangedNotifications = true
        if let sv = superview { resizeObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: sv, queue: .main) { [weak self] _ in self?.fit() } }
    }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 420, height: 222))
        appearance = NSAppearance(named: .darkAqua)
        box.frame = NSRect(x: 0, y: 52, width: 420, height: 170)
        box.onPress = { [weak self] in self?.onOpen?() }
        addSubview(box)
        auto.state = Launch.opensPanel ? .on : .off
        auto.target = self; auto.action = #selector(toggled)
        auto.sizeToFit()
        auto.frame.origin = NSPoint(x: ((420 - auto.frame.width) / 2).rounded(), y: 9)
        // a faint pill behind it: an unchecked box on plain black is all but invisible
        pill.frame = auto.frame.insetBy(dx: -12, dy: -7)
        pill.cornerRadius = pill.frame.height / 2
        pill.backgroundColor = NSColor.white.withAlphaComponent(0.10).cgColor
        wantsLayer = true
        layer?.addSublayer(pill)
        addSubview(auto)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func toggled() { onToggle?(auto.state == .on) }
    override var mouseDownCanMoveWindow: Bool { false }
}

/// The dashed box itself; it acts as one button (click, or press through accessibility).
final class OpenBox: NSView {
    var onPress: (() -> Void)?
    private let edge = CAShapeLayer()
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: L("Drop a video here, or click to open"))
    private let hint = NSTextField(labelWithString: L("A folder opens as a playlist."))
    /// Less as the box gets shorter: the hint goes first, then the title (the icon and the dashed edge stay).
    func compact(_ h: CGFloat) { hint.isHidden = h < 130; title.isHidden = h < 95 }
    private var down = false { didSet { edge.fillColor = NSColor.white.withAlphaComponent(down ? 0.10 : hover ? 0.06 : 0.03).cgColor } }
    private var hover = false { didSet { edge.fillColor = NSColor.white.withAlphaComponent(down ? 0.10 : hover ? 0.06 : 0.03).cgColor } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        edge.strokeColor = NSColor.white.withAlphaComponent(0.35).cgColor
        edge.fillColor = NSColor.white.withAlphaComponent(0.03).cgColor
        edge.lineWidth = 1.5; edge.lineDashPattern = [6, 5]
        layer?.addSublayer(edge)
        icon.image = NSImage(systemSymbolName: "arrow.down.to.line", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 30, weight: .regular))
        icon.contentTintColor = NSColor.white.withAlphaComponent(0.7)
        title.font = .systemFont(ofSize: 17, weight: .medium); title.textColor = NSColor.white.withAlphaComponent(0.92)
        hint.font = .systemFont(ofSize: 12); hint.textColor = NSColor.white.withAlphaComponent(0.55)
        for t in [title, hint] { t.alignment = .center; t.lineBreakMode = .byTruncatingTail }
        let stack = NSStackView(views: [icon, title, hint]); stack.orientation = .vertical; stack.spacing = 8; stack.setCustomSpacing(14, after: icon)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([stack.centerXAnchor.constraint(equalTo: centerXAnchor), stack.centerYAnchor.constraint(equalTo: centerYAnchor),
                                     stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -24)])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        setAccessibilityElement(true); setAccessibilityRole(.button); setAccessibilityLabel(title.stringValue)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        edge.frame = bounds
        edge.path = CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerWidth: 14, cornerHeight: 14, transform: nil)
    }
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ p: NSPoint) -> NSView? { super.hitTest(p) == nil ? nil : self }   // the labels don't take the click
    override func mouseEntered(with e: NSEvent) { hover = true }
    override func mouseExited(with e: NSEvent) { hover = false }
    override func mouseDown(with e: NSEvent) { down = true }
    override func mouseUp(with e: NSEvent) {
        let inside = bounds.contains(convert(e.locationInWindow, from: nil))
        down = false
        if inside { onPress?() }
    }
    override func accessibilityPerformPress() -> Bool { onPress?(); return true }
}

/// A double-click in the strip beside the window buttons goes straight to the player view: AppKit keeps some of them for its own
/// (invisible) title bar, so what happened there was not FFWD's to decide (2026-12-22). Buttons and panels in the strip keep theirs.
final class PlayerWindow: NSWindow {
    override func sendEvent(_ e: NSEvent) {
        if e.type == .leftMouseDown, e.clickCount == 2, let host = contentView,
           let v = host.hitTest(host.superview?.convert(e.locationInWindow, from: nil) ?? e.locationInWindow) as? PlayerView, v.inTopStrip(e.locationInWindow) {
            v.mouseDown(with: e); return
        }
        if e.type == .magnify { Trace.log("magnify to the window, phase \(e.phase.rawValue) by \(e.magnification) at \(e.locationInWindow)") }
        super.sendEvent(e)
    }
}

/// The window's content: the player, the playlist over its right side, and the drop target for files.
final class PlayerHost: NSView {
    weak var list: PlaylistPanel?
    var onDrop: (([URL]) -> Void)?
    /// The Library's panel while it is slid out of one of this window's edges (`Library.swift` owns it).
    private(set) weak var library: NSView?
    private var libraryEdge = Library.Place.left
    private var listShown: Bool { list?.isHidden == false }
    /// The Library lies over the picture along the right edge: the info panel goes left of it.
    var libraryInsideRight: Bool { library != nil && libraryEdge == .right }
    /// The player lays out again: its info panel keeps clear of the Library.
    private func playerNeedsLayout() { for v in subviews where v is PlayerView { v.needsLayout = true } }

    /// Where the Library sits: clear of the title bar and the control bar like the playlist, which goes to its right when both are on the left.
    /// The least it shows inside a player: its bar, the column heads and two rows (owner 2026-12-21: at the smallest window size it
    /// lay over the traffic lights), and how low it may go to make room: just above the play button.
    static let libraryLeast: CGFloat = 120, libraryLowest: CGFloat = 50
    /// Room inside this player for the Library at that edge, clear of the window's buttons; where there is none it hangs below as a drawer.
    var libraryFitsInside: Bool { bounds.height - PlayerView.belowLights - Self.libraryLeast >= Self.libraryLowest }
    /// Where a right-hand panel starts under the compact info pill (flush at the top), 9 pt below it; nil without one (owner 2026-12-21:
    /// the Library lay over it).
    private var pillBelow: CGFloat? {
        subviews.lazy.compactMap { $0 as? PlayerView }.first.flatMap { v -> CGFloat? in
            let i = v.infoPanelForTest; return !i.isHidden && i.isPinnedRow ? i.fittingHeight + PlayerView.edge : nil }
    }
    private func libraryFrame(_ edge: Library.Place) -> NSRect {
        // on the right, 9 pt from the top as the full info panel (owner 2026-12-21); elsewhere 9 pt below the traffic lights
        let top = edge == .right ? max(PlayerView.edge, pillBelow ?? 0) : PlayerView.belowLights, bottom: CGFloat = 76, h = max(Self.libraryLeast, bounds.height - top - bottom), e = PlayerView.edge
        // its top never above the window's buttons (9 pt below them): in a small window it moves lower, down to just above the play button
        func clear(_ y: CGFloat, _ h: CGFloat) -> CGFloat { max(Self.libraryLowest, min(y, bounds.height - top - h)) }
        // along the bottom it sits 12 pt lower, nearer the timeline (owner, 2026-12-13)
        if edge == .bottom { let bh = min(260, max(Self.libraryLeast, h * 0.6)); return NSRect(x: e, y: clear(bottom - 12, bh), width: bounds.width - 2 * e, height: bh) }
        let beside = edge == .left && listShown ? min(PlaylistPanel.width, bounds.width * 0.4) + 8 : 0
        // at least 300 pt, so the search field keeps room beside the title and buttons (owner 2026-12-21: at 200 it showed one letter)
        let w = min(340, max(300, bounds.width * 0.45 - beside), bounds.width - 2 * e)
        return NSRect(x: edge == .left ? e : bounds.width - e - w, y: clear(bottom, h), width: w, height: h)   // on the left the playlist moves over, to its right (owner, 2026-12-13)
    }
    /// The same place, just outside the window's edge: where the panel slides in from and out to.
    private func libraryAway(_ edge: Library.Place) -> NSRect {
        var r = libraryFrame(edge)
        switch edge { case .bottom: r.origin.y = -r.height; case .right: r.origin.x = bounds.width; default: r.origin.x = -r.width }
        return r
    }
    func dock(_ v: NSView?, at edge: Library.Place, animated: Bool = true) {
        guard let v else {
            guard let old = library else { return }
            library = nil; slideFrom = nil; slideTimer?.invalidate(); slideTimer = nil; needsLayout = true; playerNeedsLayout()
            guard animated else { return }             // the Library moves it to another window itself
            if Motion.reduced {                         // Reduce Motion: it fades where it lies
                NSAnimationContext.runAnimationGroup({ $0.duration = Motion.fade; old.animator().alphaValue = 0 }, completionHandler: { [weak self, weak old] in
                    if let old, old.superview === self, self?.library !== old { old.removeFromSuperview(); old.alphaValue = 1 } })
                return
            }
            NSAnimationContext.runAnimationGroup({ $0.duration = Motion.d(0.22); $0.timingFunction = CAMediaTimingFunction(name: .easeIn)
                old.animator().frame = libraryAway(libraryEdge) }, completionHandler: { [weak self, weak old] in
                if let old, old.superview === self, self?.library !== old { old.removeFromSuperview() } })
            return
        }
        let moving = library === v && libraryEdge != edge, fresh = v.superview !== self
        // back before its Reduce Motion fade-out ended: that fade is stopped, or it would leave the panel unseen
        if !fresh, library !== v { NSAnimationContext.runAnimationGroup { $0.duration = 0; v.animator().alphaValue = 1 }; v.alphaValue = 1 }
        // back during its slide-away: that animation is stopped, or it would carry the panel off and snap it back
        if !fresh, library !== v { v.layer?.removeAllAnimations(); v.frame = slid(edge) }
        library = v; libraryEdge = edge; playerNeedsLayout()
        if fresh || moving {
            v.autoresizingMask = []
            if fresh { v.removeFromSuperview(); addSubview(v, positioned: .above, relativeTo: nil) }
            v.alphaValue = 1
            v.layer?.removeAllAnimations()
            // The slide is worked out per frame from the window as it is then (`slid`), not handed to an animation: the
            // panel often comes inside because the window is growing, and an animation aimed at the size it had when it
            // started left the panel in the middle of the picture (owner's recording, 2026-12-13).
            slideFrom = animated && Motion.d(0.28) > 0 ? CACurrentMediaTime() : nil
            needsLayout = true                                  // the playlist makes room
            v.frame = slid(edge)
            if animated, fresh, Motion.reduced {
                v.alphaValue = 0
                NSAnimationContext.runAnimationGroup { $0.duration = Motion.fade; v.animator().alphaValue = 1 }
            }
            slideTimer?.invalidate(); slideTimer = nil
            if slideFrom != nil {
                let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] t in
                    guard let self, let lib = self.library, self.slideFrom != nil else { t.invalidate(); return }
                    lib.frame = self.slid(self.libraryEdge)
                    if self.slideFrom == nil { t.invalidate(); self.slideTimer = nil }
                }
                RunLoop.main.add(t, forMode: .common); slideTimer = t
            }
        } else { needsLayout = true }
    }
    private var slideFrom: CFTimeInterval?, slideTimer: Timer?
    /// Where the panel is now: on its way in from just outside its edge, or in place.
    private func slid(_ edge: Library.Place) -> NSRect {
        let to = libraryFrame(edge)
        guard let t0 = slideFrom else { return to }
        let t = min(1, (CACurrentMediaTime() - t0) / Motion.d(0.28))
        if t >= 1 { slideFrom = nil; return to }
        let e = CGFloat(1 - pow(1 - t, 3)), from = libraryAway(edge)
        return NSRect(x: from.minX + (to.minX - from.minX) * e, y: from.minY + (to.minY - from.minY) * e, width: to.width, height: to.height)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        // top left, clear of the title bar above and the control bar below (file info goes top right)
        if let library { library.frame = slid(libraryEdge) }
        guard let list, !list.dragging else { return }      // held under the pointer while dragged by its header
        let w = min(PlaylistPanel.width, bounds.width * 0.4)
        let h = max(60, list.fittingHeight(bounds.height - 76 - PlayerView.belowLights))
        if PlaylistSide.right {                           // owner 2026-12-20: either side; left of a Library lying inside on the right
            let maxX = library != nil && libraryEdge == .right ? libraryFrame(.right).minX - 8 : bounds.width - PlayerView.edge
            let width = min(w, max(120, maxX - PlayerView.edge))
            // below the info pill (one pinned row stays top right) with the same 8 pt gap, never over it (owner 2026-12-20)
            let pill = pillBelow
            // 9 pt from the top on the right, as the full info panel (owner 2026-12-21)
            let top = max(PlayerView.edge, pill ?? 0), hh = max(60, min(h, list.fittingHeight(bounds.height - 76 - top)))
            list.frame = NSRect(x: maxX - width, y: bounds.height - top - hh, width: width, height: hh); return
        }
        let x = library != nil && libraryEdge == .left ? libraryFrame(.left).maxX + 8 : PlayerView.edge        // right of a Library lying inside on the left
        list.frame = NSRect(x: x, y: bounds.height - PlayerView.belowLights - h, width: min(w, max(120, bounds.width - x - PlayerView.edge)), height: h)
    }

    private func urls(_ info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }
    /// Pinch on the blank window (no PlayerView to take it): resize about the centre, never under the blank minimum.
    override func magnify(with e: NSEvent) {
        // with a video open a pinch that lands here came up from something lying over it (the Library): the player's
        if let v = subviews.lazy.compactMap({ $0 as? PlayerView }).first { v.magnify(with: e); return }
        guard let w = window, !w.styleMask.contains(.fullScreen), let screen = w.screen?.visibleFrame, e.magnification != 0 else { return }
        let f = w.frame, aspect = f.width / max(1, f.height)
        var width = min(max(f.width * (1 + e.magnification), w.minSize.width, PlayerSize.blankMinimum.width), screen.width)
        var height = max(width / aspect, w.minSize.height)
        if height > screen.height { height = screen.height; width = max(height * aspect, PlayerSize.blankMinimum.width) }
        var r = NSRect(x: (f.midX - width / 2).rounded(), y: (f.midY - height / 2).rounded(), width: width.rounded(), height: height.rounded())
        r = PlayerView.underPointer(r, from: f)
        r.origin.x = min(max(r.minX, screen.minX), screen.maxX - r.width)
        r.origin.y = min(max(r.minY, screen.minY), screen.maxY - r.height)
        w.setFrame(r, display: true)
    }
    /// Only what a drop would use gets the copy pointer: something playable, or subtitle files (HIG audit, 2026-12-13).
    var hasVideo: () -> Bool = { false }                  // subtitle files are only of use to an open video
    private func takes(_ u: [URL]) -> Bool {
        u.contains { !Playlist.droppable([$0]).isEmpty } || (hasVideo() && u.contains { CaptionParser.sidecarExtensions.contains($0.pathExtension.lowercased()) })
    }
    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation { takes(urls(info)) ? .copy : [] }
    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        let u = urls(info)
        guard takes(u) else { return false }
        onDrop?(u)
        return true
    }
}

/// A control-bar button that also takes a drag: past 4 pt the press becomes a drag locked to the way it set out, and
/// `onStep` is called once per `stride` points moved (+1 right or up, −1 left or down). A press that never moves that
/// far is the plain click.
final class DragButton: NSButton {
    var onStep: ((_ sideways: Bool, _ by: Int) -> Void)?
    var stride: CGFloat = 8
    override func mouseDown(with e: NSEvent) {
        guard onStep != nil, isEnabled, let w = window else { super.mouseDown(with: e); return }
        let start = e.locationInWindow
        var sideways: Bool?, done = 0
        highlight(true)
        while let n = w.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            let p = n.locationInWindow, dx = p.x - start.x, dy = p.y - start.y
            if n.type == .leftMouseUp {
                highlight(false)
                if sideways == nil, bounds.insetBy(dx: -4, dy: -4).contains(convert(p, from: nil)) { sendAction(action, to: target) }
                return
            }
            if sideways == nil, max(abs(dx), abs(dy)) > 4 { sideways = abs(dx) >= abs(dy); highlight(false) }
            guard let sideways else { continue }
            let want = Int(((sideways ? dx : dy) / stride).rounded(.towardZero))
            while done != want { let by = want > done ? 1 : -1; done += by; onStep?(sideways, by) }
        }
    }
}

// MARK: - Player view

final class PlayerView: NSView {
    private(set) var backend: Playback?
    private let videoHost = CALayer()          // the backend's own layer goes in here
    /// Ambient mode in full screen (owner 2026-12-21): the glow in the bars around the picture, under it, filling the view
    let ambientBackdrop: CALayer = { let l = CALayer(); l.magnificationFilter = .linear; l.contentsGravity = .resize
        l.actions = ["contents": NSNull(), "frame": NSNull(), "bounds": NSNull(), "position": NSNull(), "opacity": NSNull()]; return l }()
    private let soundArt = CALayer()           // a waveform symbol in place of the picture, for sound-only files
    private let scrubLayer = AVSampleBufferDisplayLayer()
    private let controls = ControlBar()
    let hud = BadgeLabel()
    private let volumeBadge = VolumeBadge()
    private let previewBubble = PreviewBubble()
    private var previewSource: PreviewSource?
    private let captionOverlay = CaptionOverlay()
    private let captionOverlay2 = CaptionOverlay()         // the second subtitle track (SecondSubtitle)
    private(set) var captionChoice2: Int?                 // index into captionSources; nil = none
    private var lastCaptionChoice2: Int?                  // what C turns back on
    var startCaption2: String?                            // title of the second track to choose again after a reopen
    private var mkv: MKVFile?
    private(set) var captionSources: [CaptionSource] = []
    private var mkvCaptions: [Int: Int] = [:]             // a Matroska track's number → its index in captionSources
    private var captionsWhole = false                     // a big file's whole table is in: late stretches add nothing
    private let stretchCaptions = DispatchQueue(label: "ffwd.stretch-captions", qos: .userInitiated)
    private var sidecarTitles: Set<String> = []                 // which of them came from a file beside the video (or dropped on it)
    private(set) var captionChoice: Int?                 // index into captionSources; nil = off
    private var lastCaptionChoice = 0
    private var knownSidecars = Set<String>()                // subtitle files already loaded, so a rescan only adds new ones
    private var scanningSidecars = false                     // one look in the folder at a time
    private var captionIntent = 0                            // counts the user's own subtitle choices: a look that finishes after a newer one adds files but switches nothing
    private let status = BadgeLabel()
    private let infoPanel = InfoPanel()
    private var infoTask: Task<Void, Never>?
    private var loadedURL: URL?
    // 0.4.0: audio tracks, chapters, delays. A track other than AVPlayer's reopens the video (see PlayerWindowController.reopen).
    private(set) var audioNames: [String] = []
    private(set) var audioChoice = 0
    private(set) var chapters: [Chapter] = []
    private(set) var audioDelay = 0.0                       // seconds, + = sound later; kept per file
    private(set) var subtitleDelay = 0.0
    var startAudio: Int?                                    // carried over when the video is reopened for another audio track
    var startAt: Double?
    /// Where a browser handoff (`ffwd://open?url=…&t=…`) left the video, taken by the first view that loads that address.
    static var handoffStart: [URL: Double] = [:]
    /// The browser's speed for an address handed over, taken by the view that loads it (as `handoffStart`).
    static var handoffRate: [URL: Float] = [:]
    /// The stream a browser handed over for a page, kept until quit (or until it stops working).
    static var handoffStream: [URL: URL] = [:]
    /// The browser tab's title for an address handed over (a name until yt-dlp's title or the cache's is known).
    static var handoffTitle: [URL: String] = [:]
    var startPaused = false
    private var openingNotice = false
    var startCaption: String??                              // nil = leave alone, .some(nil) = off, else the title of the track to choose again (indexes change when the sources are rebuilt)
    var onReopen: ((_ audio: Int) -> Void)?
    /// The title yt-dlp found for a web page (shown instead of the address).
    private(set) var resolvedTitle: String?
    /// The web page this view plays (streamed, or from its cached file), for WebCache.
    private(set) var webPage: URL?
    /// What actually plays: the saved copy of a web page, the stream yt-dlp found, else the address or file opened. The info panel reads it.
    private(set) var mediaURL: URL?
    private var cacheTitle = ""
    /// The page's file is ready: the window reopens it there, at the same spot (PlayerWindowController).
    var onWebCached: (() -> Void)?
    /// A stream is playing: download it, hold the speed at 2× meanwhile (AVPlayer stalls above that), and switch when it is on disk.
    private func cacheWhileStreaming(_ av: AVPlayerPlayback, tries: Int = 0) {
        guard let page = webPage, WebCache.enabled, YTDLP.executable != nil, !forceAVPlayer else { return }
        // an HLS asset often reports no length until its item is ready: ask the item for up to 15 s; a live stream (no length) is never saved
        guard duration > 0 || (av.player.currentItem?.duration.seconds).map({ $0.isFinite && $0 > 0 }) == true else {
            if tries < 30, !tornDown { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self, weak av] in if let av { self?.cacheWhileStreaming(av, tries: tries + 1) } } }
            else { Trace.log("webcache: not started (no length)") }
            return
        }
        av.maxRate = 2
        WebCache.fetch(page, title: cacheTitle) { [weak self, weak av] file in
            guard let self, !self.tornDown else { return }
            av?.maxRate = 0
            if file != nil { self.onWebCached?() }
            else if self.rate > 2 { self.flash(self.status, L("Couldn't keep this video on disk: it plays at up to 2×"), width: 440) }
        }
    }
    /// A file just downloaded for this view (`playDownloaded`): the next `load` of its page plays it whatever the cache settings.
    private var directFile: (file: URL, title: String)?
    /// The server sends only whole files (it ignores Range, WebCache.probe): AVFoundation can't stream from it, so the file
    /// comes to disk first, with its progress in the status line, and plays from there through FFWD's own player.
    private func playDownloaded(_ src: URL, page: URL, title: String?, expected: Int64) {
        let was = loadedURL, name = title ?? src.deletingPathExtension().shownName
        webPage = page                                          // a window closed meanwhile stops the download (WebCache.windowClosed)
        if let title { resolvedTitle = title; window?.title = title }
        let msg = L("This site doesn't allow streaming; downloading…")
        flash(status, msg, hold: true, width: 480)              // flashed once (VoiceOver hears it once); the numbers only change the text
        WebCache.download(src, page: page, title: name, expected: expected, progress: { [weak self] n, total in
            guard let self, !self.tornDown, self.loadedURL == was, self.backend == nil, !self.openFailed else { return }
            self.status.stringValue = msg + " " + (total > 0 ? "\(min(100, Int(Double(n) * 100 / Double(total)))) %" : ByteCountFormatter.string(fromByteCount: n, countStyle: .file))
        }) { [weak self] file in
            guard let self, !self.tornDown, self.loadedURL == was, self.backend == nil else { return }
            guard let file else {
                openFailed = true; flash(status, WebCache.failure[WebCache.key(page)] ?? L("Can't open this address"), hold: true, width: 480); return
            }
            Trace.log("web: downloaded whole file, playing \(file.path)")
            status.alphaValue = 0
            directFile = (file, name)
            load(page)
        }
    }
    /// Reopen through AVPlayer (AirPlay needs it), then show the AirPlay menu.
    var onReopenAV: ((_ then: AVThen, _ session: AirPlaySession?) -> Void)?
    enum AVThen: Equatable { case airPlay, back(String) }   // the macOS list; straight back to a TV used before
    var startAV: AVThen?                                    // set on the new view by that reopen
    var forceAVPlayer = false
    /// The previous video's AVPlayer while it plays on an AirPlay screen: used for this video so the screen stays connected.
    var inheritedPlayer: AVPlayer? { didSet { if inheritedPlayer != nil { tookOver = true } } }
    private var tookOver = false                            // this video plays on a player another one had
    /// Test harnesses set this to try the hand-over without an AirPlay screen.
    static var treatAsExternal = false
    // MARK: AirPlay for files AVPlayer can't open: they go to it, and on to the TV, as a stream this Mac makes (`AirStream`)

    /// The video's identity stays the file: only the address AVPlayer opens is the stream's.
    var startSession: AirPlaySession?                       // set on the new view: this file, ready to be sent
    var inheritedSession: AirPlaySession?                   // the previous video's, until its player has this one's item
    var startNote: String?                                  // said once this view plays (back from the TV, and why)
    /// Another audio track of a file on the TV: the window reopens it with the player, and so the TV, kept.
    var onStreamAudio: ((_ audio: Int, _ session: AirPlaySession) -> Void)?
    /// Back to FFWD's own player, at that place.
    var onHome: ((_ at: Double, _ playing: Bool, _ note: String?) -> Void)?
    private var airPlan: AirPlayPlan?                       // nil: not known yet
    private var planning: Task<AirPlayPlan, Never>?
    /// How this file has to be made into a stream after its first try went wrong; the same file reopened keeps it, so each is tried once.
    private(set) var airConvert = false, airSmall = false
    private var mending = false, mendAt: (at: Double, playing: Bool)?      // another stream is being made for the one on the TV
    /// What the stream is made from: the file, or the address FFmpeg reads.
    private var airURL: URL? { isRemote ? (ffAddress || mediaURL?.isFileURL == true ? mediaURL : nil) : loadedURL }
    private var ffAddress = false                           // a web address FFmpeg plays, not AVPlayer
    private let prepStop = Locked(false)
    private var nextPrep: (audio: Int?, failed: ((String?) -> Void)?, done: (AirPlaySession) -> Void)?
    private var preparing = false, homeWork: DispatchWorkItem?, wasOnScreen = false, toldSubtitles = false
    private var heldStart: Double?                          // where the first seek is going: until it lands the player says 0
    private var servedPlayer: AVPlayerPlayback? { (backend as? AVPlayerPlayback).flatMap { $0.served ? $0 : nil } }
    /// The audio track chosen or heard, by its place in the menu; nil with one track.
    var chosenAudio: Int? { audioNames.count > 1 ? audioChoice : nil }
    func takeAirPlaySession() -> AirPlaySession? { (backend as? AVPlayerPlayback)?.takeSession() ?? { defer { inheritedSession = nil }; return inheritedSession }() }
    func endAirPlaySession() {
        prepStop.value = true
        for s in [startSession, inheritedSession, (backend as? AVPlayerPlayback)?.takeSession()] { s?.end() }
        startSession = nil; inheritedSession = nil
    }
    /// Reads the file for sending while it plays on here, then hands over.
    private func prepareStream(audio: Int?, failed: ((String?) -> Void)? = nil, _ done: @escaping (AirPlaySession) -> Void) {
        guard let url = airURL else { failed?(nil); return }
        let page = loadedURL
        flash(status, L("Preparing for AirPlay…"), hold: true, width: 420)
        guard !preparing else { nextPrep = (audio, failed, done); return }
        preparing = true
        Task { @MainActor in
            let r = await AirPlaySession.make(url, AirOptions(audio: audio, texts: airTexts(), from: heldStart ?? shownSeconds, convert: airConvert, small: airSmall), stop: prepStop)
            preparing = false
            let next = nextPrep; nextPrep = nil
            if case .success(let s) = r, tornDown || loadedURL != page || next != nil { s.end() }
            guard !tornDown, loadedURL == page else { return }
            if let next { prepareStream(audio: next.audio, failed: next.failed, next.done); return }      // another track was chosen meanwhile: that one
            status.alphaValue = 0
            switch r {
            case .success(let s): done(s)
            case .failure(let f):
                let why = Self.words(f)
                if let failed { failed(why); return }
                if let why { flash(status, why, width: 460) }
                if mending, let av = servedPlayer { mend(av) }      // this took the place of the stream that is still needed
            }
        }
    }
    private static func words(_ f: AirPlaySession.Failure) -> String? {
        switch f {
        case .noNetwork: return L("Connect this Mac to the TV's network to use AirPlay")
        case .message(let why): return why
        case .unreadable: return L("This file can't be sent with AirPlay")
        case .cancelled: return nil
        }
    }

    /// How a file FFWD plays gets to a TV. Reads headers and a few pictures, so not on the main thread. `ff`: an address FFmpeg reads.
    static func airPlan(of url: URL, ff: Bool) async -> AirPlayPlan {
        await Task.detached(priority: .utility) {
            if !ff, let h = MKVFile(url: url, headerOnly: true) { return AirPlayPlan.plan(tracks: h.tracks, timecodeScale: h.timecodeScale) }
            var plays = false
            if !ff {
                // what macOS opens itself goes as it is: sound, and the video an Apple TV has a decoder for
                let a = AVURLAsset(url: url), video = (try? await a.loadTracks(withMediaType: .video)) ?? []
                plays = (try? await a.load(.isPlayable)) == true
                if plays, let v = video.first, MediaIndex.readsSamplesDirectly(url) {
                    let f = (try? await v.load(.formatDescriptions))?.first
                    if !(f.map(AirFiles.foreign) ?? false) { return .system }
                }
            }
            if let v = AirFiles.describe(url) { return AirPlayPlan.plan(v, container: url.pathExtension.lowercased(), remote: ff) }
            return plays ? .system : .no(ff ? L("AirPlay can't send this kind of video from the web yet") : L("This file can't be sent with AirPlay"))
        }.value
    }
    private func findPlan(_ then: @escaping (AirPlayPlan) -> Void) {
        if let p = airPlan { then(p); return }
        guard let url = airURL else { then(.no(L("This file can't be sent with AirPlay"))); return }
        let t = planning ?? Task { [ffAddress] in await Self.airPlan(of: url, ff: ffAddress) }
        planning = t
        Task { @MainActor [weak self] in
            let p = await t.value
            guard let self, !self.tornDown, self.airURL == url else { return }
            self.airPlan = p
            then(p)
        }
    }

    /// The stream says it can't go on as it is made: once more, another way, at the same place and on the same TV. A second time it comes home.
    private func streamTrouble(_ av: AVPlayerPlayback, _ r: AirStream.Remedy) {
        guard servedPlayer === av, !tornDown, !mending else { return }
        switch r {
        case .fail(let why): streamFailed(av, why); return
        case .convert:
            guard !airConvert, AirPlayPlan.canConvert else { streamFailed(av, L("This file can't be sent with AirPlay")); return }
            airConvert = true
        case .smaller:
            guard !airSmall else { streamFailed(av, L("This Mac can't convert this video fast enough for AirPlay")); return }
            airSmall = true
        }
        Trace.log("airplay: another stream, converted \(airConvert) small \(airSmall)")
        mending = true; mendAt = nil
        mend(av)
    }
    private var pickedAudio: Int?                           // the track of a stream being made, chosen in the menu
    /// Another stream for the one on the TV, with the track chosen last. Asked for again, the newest counts.
    private func mend(_ av: AVPlayerPlayback) {
        prepareStream(audio: pickedAudio ?? chosenAudio, failed: { [weak self, weak av] why in
            guard let self, let av else { return }
            self.mending = false; self.pickedAudio = nil
            self.streamFailed(av, why)
        }) { [weak self, weak av] s in
            guard let self, let av, self.servedPlayer === av else { s.end(); return }
            self.mending = false
            if let i = self.pickedAudio { self.flash(self.hud, s.stream.chosen == i ? self.audioNames[i] : L("AirPlay can't send this audio track")) }
            self.pickedAudio = nil
            if let i = s.stream.chosen { self.audioChoice = i }
            self.listen(to: s, av)
            // its texts are its own: what is on, the delay and the second track have to be there before the player reads it
            let texts = s.stream.subtitles, slot = self.onAirPlayScreen && self.tvText != .never ? self.tvSlot(self.captionChoice, texts) : nil
            _ = texts.set(self.tvLook(texts))
            av.reloadStream(text: slot, with: s, at: self.mendAt?.at)
        }
    }
    private func listen(to s: AirPlaySession, _ av: AVPlayerPlayback) {
        s.stream.onTrouble = { [weak self, weak av] r in DispatchQueue.main.async { if let self, let av { self.streamTrouble(av, r) } } }
    }

    // MARK: subtitles on the TV

    /// How a TV takes a changed text, learnt as it goes and kept until FFWD quits: it asks again after a reselect, only with a fresh item, or never.
    enum TVText { case asks, fresh, never }
    static var tvTexts: [String: TVText] = [:]              // by the TV's name
    static var tvPatience = (settle: 1.5, ask: 5.0)         // a harness shortens them
    /// FFWD's height and width go along only once a TV has been seen to place text rightly.
    static var tvPlacesText = false
    private var tvWork: DispatchWorkItem?, tvFresh: DispatchWorkItem?, tvWatch: Timer?, tvAsked: Set<String> = []
    private var tvKey: String { airPlayName ?? "" }
    private var tvText: TVText { get { Self.tvTexts[tvKey] ?? .asks } set { Self.tvTexts[tvKey] = newValue } }
    /// Every text FFWD has for this video, for the stream.
    private func airTexts() -> [AirText] { captionSources.compactMap { CaptionParser.airText($0, mkv: mkv) } }
    private func tvSlot(_ i: Int?, _ s: AirSubtitles) -> Int? {
        guard let i, captionSources.indices.contains(i), let t = CaptionParser.airText(captionSources[i], mkv: mkv) else { return nil }
        if let n = s.slot(of: t) { return n }
        _ = s.update([t])
        return s.slot(of: t)
    }
    /// The one way a choice of subtitles reaches the TV: which track, the second one, the delay, the place. FFWD's own text stays on the Mac
    /// all the while; the player draws none here (the text is only on while the video is on a screen), so nothing shows twice.
    /// `after`: delay presses come in a row.
    func syncTVSubtitles(after wait: Double = 0) {
        guard servedPlayer != nil else { return }
        tvWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.sendTVSubtitles() }
        tvWork = w
        if wait > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: w) } else { w.perform() }
    }
    private func sendTVSubtitles() {
        tvWork = nil
        guard let av = servedPlayer, let s = av.session?.stream.subtitles, !tornDown, !mending else { return }
        let changed = s.set(tvLook(s))                          // also with none on: one picked in the TV's own menu comes with FFWD's delay
        guard onAirPlayScreen, tvText != .never, let slot = tvSlot(captionChoice, s) else {
            tvFresh?.cancel(); tvFresh = nil; tvWatch?.invalidate(); tvWatch = nil
            if av.streamText != nil { av.showStreamText(nil) }
            return
        }
        guard changed || av.streamText != slot else { return }  // asked twice for the same: what is under way goes on
        tvFresh?.cancel(); tvFresh = nil; tvWatch?.invalidate(); tvWatch = nil
        // a text the player's list hasn't, or a TV that keeps what it has: a fresh item, once the user has settled
        if slot >= av.textsKnown || tvText == .fresh && av.streamText != nil { freshTVSubtitles(slot); return }
        av.showStreamText(slot)
        watchTVText(slot, "\(slot) \(tvLook(s))")
    }
    private func tvLook(_ s: AirSubtitles) -> AirLook {
        var look = AirLook(delay: subtitleDelay)
        if let j = tvSlot(captionChoice2, s) {
            switch SecondSubtitle.place { case .above: look.second = .above(j); case .below: look.second = .below(j); case .top: look.second = .top(j) }
        }
        if Self.tvPlacesText {
            if SubtitlePosition.percent != SubtitlePosition.standard { look.height = Double(SubtitlePosition.percent) }
            if SecondSubtitle.width != SecondSubtitle.standardWidth { look.width = Double(SecondSubtitle.width) }
        }
        return look
    }
    private func freshTVSubtitles(_ slot: Int) {
        tvFresh?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, let av = self.servedPlayer, self.onAirPlayScreen, !self.tornDown else { return }
            self.tvFresh = nil; self.tvAsked = []
            av.reloadStream(text: slot)
            self.watchTVText(slot, nil)
        }
        tvFresh = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.tvPatience.settle, execute: w)
    }
    /// Whether the TV came for the text. `key`: this text in this look, which a TV that has it already needn't ask for again; nil: after a fresh item.
    private func watchTVText(_ slot: Int, _ key: String?) {
        tvWatch?.invalidate()
        if let key, tvAsked.contains(key) { return }
        let since = CACurrentMediaTime(), step = Self.tvPatience.ask / 10
        var waited = 0.0
        let t = Timer(timeInterval: step, repeats: true) { [weak self] t in
            guard let self, let av = self.servedPlayer, !self.tornDown, self.onAirPlayScreen, av.streamText == slot, let s = av.session?.stream.subtitles else { t.invalidate(); return }
            if s.fetchedElsewhere(since: since) { t.invalidate(); if let key { self.tvAsked.insert(key) }; return }
            // only time in which it could have asked counts, not a slow start or a seek
            if av.player.currentItem?.status == .readyToPlay, av.player.timeControlStatus == .playing, self.heldStart == nil, self.target == nil { waited += step }
            guard waited >= (key == nil ? 2 : 1) * Self.tvPatience.ask else { return }
            t.invalidate()
            if key != nil, self.tvText == .asks { Trace.log("airplay: the TV didn't ask for the text again"); self.tvText = .fresh; self.freshTVSubtitles(slot); return }
            Trace.log("airplay: the TV never asks for text")
            self.tvText = .never
            av.showStreamText(nil)
            self.flash(self.status, L("Subtitles show on the Mac, not on the TV"), width: 440)
        }
        t.tolerance = step / 5
        RunLoop.main.add(t, forMode: .common); tvWatch = t
    }
    /// Someone picked in the TV's own menu: FFWD's choice follows, so that a later change here doesn't undo it.
    private func tvChoseText(_ slot: Int?) {
        guard let av = servedPlayer, let s = av.session?.stream.subtitles, onAirPlayScreen, !tornDown else { return }
        captionIntent += 1
        tvFollows = true; defer { tvFollows = false }
        selectCaption(slot.flatMap { n in captionSources.indices.first { i in CaptionParser.airText(captionSources[i], mkv: mkv).flatMap(s.slot) == n } })
    }
    private var tvFollows = false
    /// Said once a video, when what is on can't go to the TV.
    private func tellSubtitlesStay() {
        guard onAirPlayScreen, !toldSubtitles, let i = captionChoice ?? captionChoice2, captionSources.indices.contains(i), case .cues(_, let cues) = captionSources[i] else { return }
        let picture = cues.first?.pic != nil
        guard picture || servedPlayer == nil || tvText == .never else { return }
        toldSubtitles = true
        flash(status, picture ? L("Picture subtitles show on the Mac, not on the TV") : L("Subtitles show on the Mac, not on the TV"), width: 460)
    }

    /// The player went onto or came off a screen (also for a harness, which has none).
    func airPlayChanged() {
        syncAirPlayButton()
        guard let av = servedPlayer else { return }
        homeWork?.cancel(); homeWork = nil
        stuckTimer?.invalidate(); stuckTimer = nil
        if onAirPlayScreen {
            wasOnScreen = true
            watchForStuck(av)
            syncTVSubtitles()
            tellSubtitlesStay()
            return
        }
        syncTVSubtitles()                                       // the text goes off here at once: FFWD draws its own
        // Off the screen in the middle: FFWD's own player goes on from there. Not at once: changing from one TV to another, and going
        // from one video to the next, drop the screen for a moment too.
        guard wasOnScreen || av.wasExternal else { return }
        let w = DispatchWorkItem { [weak self, weak av] in self?.comeHome(av) }
        homeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + max(Self.homeDelay, inheritedAtOpen ? 15 - av.playerAge : 0), execute: w)
    }
    static var homeDelay = 3.0                              // a harness shortens it
    private var inheritedAtOpen = false
    private func comeHome(_ av: AVPlayerPlayback?) {
        guard let av, servedPlayer === av, !tornDown, !onAirPlayScreen else { return }
        let (at, playing) = homeState(av)
        guard duration <= 0 || at < duration - 2 else { return }          // it ended there: the playlist, or nothing, comes next
        Trace.log(String(format: "airplay left at %.1f s, playing %@", at, "\(playing)"))
        onHome?(at, playing, nil)
    }
    private func streamFailed(_ av: AVPlayerPlayback, _ note: String? = nil) {
        guard servedPlayer === av, !tornDown else { return }
        if mending { mendAt = mendAt ?? homeState(av); return }     // it broke while another is being made: that one goes on from here
        let (at, playing) = mendAt ?? homeState(av)
        mendAt = nil
        onHome?(at, playing, note ?? L("The TV couldn't play this video, so it plays here"))
    }
    /// Where FFWD's own player goes on, and whether it plays: a seek still on its way counts as done (the player is paused for it).
    /// The place a screen was left at counts only just after: the player may have jumped since.
    private func homeState(_ av: AVPlayerPlayback) -> (at: Double, playing: Bool) {
        if target != nil { return (shownSeconds, resumeAfterSeek) }
        if let h = heldStart { return (h, !startPaused) }
        let left = av.leftScreen.flatMap { $0.at.isFinite && $0.at > 0 && CACurrentMediaTime() - $0.when < 20 ? $0.at : nil }
        return (left ?? shownSeconds, av.wantsPlay)
    }
    /// A TV that can't reach this Mac (another network, a firewall) may wait for ever without an error.
    private var stuckTimer: Timer?
    static var stuckAfter = 30.0                            // a harness shortens it
    private func watchForStuck(_ av: AVPlayerPlayback) {
        var at = -1.0, since = CACurrentMediaTime()
        let t = Timer(timeInterval: Self.stuckAfter / 10, repeats: true) { [weak self, weak av] t in
            guard let self, let av, self.servedPlayer === av, !self.tornDown else { t.invalidate(); return }
            let now = av.player.currentTime().seconds
            if self.mending { since = CACurrentMediaTime(); return }
            let waits = av.player.timeControlStatus == .waitingToPlayAtSpecifiedRate || self.heldStart != nil || self.target != nil
            if !waits || now != at { at = now; since = CACurrentMediaTime(); return }
            guard CACurrentMediaTime() - since >= Self.stuckAfter else { return }
            t.invalidate()
            Trace.log("airplay: nothing moved for \(Int(Self.stuckAfter)) s")
            self.streamFailed(av, L("The TV can't get the video from this Mac, so it plays here. Check the network and the firewall."))
        }
        t.tolerance = Self.stuckAfter / 50
        RunLoop.main.add(t, forMode: .common); stuckTimer = t
    }
    /// Paused on a TV: the Mac stays awake for an hour, so the TV's remote can play on (`StayAwake`).
    var pausedOnTV: Bool {
        guard servedPlayer != nil, onAirPlayScreen, !isPlayingNow else { tvPausedAt = nil; return false }
        let t = tvPausedAt ?? CACurrentMediaTime()
        tvPausedAt = t
        return CACurrentMediaTime() - t < 3600
    }
    private var tvPausedAt: Double?

    func handOverExternalPlayer() -> AVPlayer? {
        // moving on while the next video is still being prepared: the TV's player goes on to the one after it
        if backend == nil, let p = inheritedPlayer { inheritedPlayer = nil; return p }
        guard let av = backend as? AVPlayerPlayback, av.player.isExternalPlaybackActive || av.wasExternal || Self.treatAsExternal else { return nil }
        // Left in the middle of this video: the next one opens here at once. `wasExternal` waits 15 s to say so, for a player taken
        // over, which drops its screen for a moment between videos; one that opened with this video doesn't.
        if !av.player.isExternalPlaybackActive, !Self.treatAsExternal, !tookOver, let l = av.leftScreen, duration > 0, l.at < duration - 2 { return nil }
        Trace.log("airplay hand-over: external=\(av.player.isExternalPlaybackActive) was=\(av.wasExternal)")
        av.handedOver = true
        av.player.pause()
        return av.player
    }
    /// The route picker goes with the player: the AirPlay connection was made through it, and a new picker starts unconnected.
    func takeAirPlayPicker() -> AVRoutePickerView? { controls.takeAirPlayView() }
    func adoptAirPlayPicker(_ v: AVRoutePickerView) { controls.adoptAirPlayView(v) }
    private(set) var loopOne = UserDefaults.standard.bool(forKey: "loop")
    private(set) var abA: Double? { didSet { controls.loop = (abA, abB) } }
    private(set) var abB: Double? { didSet { controls.loop = (abA, abB) } }
    private var abSeekPending = false, abSeekAt = 0.0
    /// Picture in Picture belongs to the window (it outlives a video): the view asks whether it is on and asks for the switch.
    var pipOn: () -> Bool = { false }
    var onTogglePiP: (() -> Void)?
    /// Ambient mode (`AmbientGlow`, kept by the window controller across videos): its state, the switch, and the tap every
    /// picture of this view's video passes on its way to the screen.
    var ambientOn: () -> Bool = { false }
    var ambientEverywhere: () -> Bool = { false }
    var onToggleAmbient: ((_ allScreens: Bool) -> Void)?
    let ambientTap = AmbientTap()
    /// A seek, a step or another change while paused: an AVPlayer file's glow reads the picture again for a moment.
    var onPictureChanged: (() -> Void)?
    /// Where the picture is on the screen: the player's area, or the part a fitted picture of another shape takes up.
    var ambientPictureOnScreen: NSRect? {
        guard let w = window, backend != nil, videoSize.width > 0, videoSize.height > 0, bounds.width > 0, bounds.height > 0 else { return nil }
        var r = bounds
        let s = shape
        if videoFit == .fit, pictureZoom <= 1, s.width > 0, s.height > 0 {
            let k = min(r.width / s.width, r.height / s.height)
            r = NSRect(x: r.midX - s.width * k / 2, y: r.midY - s.height * k / 2, width: s.width * k, height: s.height * k)
        }
        return w.convertToScreen(convert(r, to: nil))
    }
    var ambientQuarter: Int { quarter }
    /// Why Ambient Mode can't start now (nil: it can): the menu item's dimming and the key's note say the same.
    private var ambientBlocked: String? {
        if window == nil { return L("Ambient Mode needs a video") }
        if inPiP { return L("Unpin the window to use Ambient Mode") }
        return videoSize.width == 0 ? L("Ambient Mode needs a video") : nil
    }
    /// The touch button of Picture in Picture: no pointer gestures and no controls on hover, so nothing is set off by accident.
    var gesturesLocked = false {
        didSet {
            infoPanel.locked = gesturesLocked                  // the info panel takes no clicks either (owner 2026-12-21)
            guard gesturesLocked != oldValue, gesturesLocked else { return }
            hideTimer?.invalidate(); hideTimer = nil
            NSAnimationContext.runAnimationGroup { $0.duration = Motion.d(0.12); controls.animator().alphaValue = 0 }
            chrome(false, 0.12)
        }
    }
    private var nowPlayingWork: DispatchWorkItem?
    /// Media keys and the Now Playing widget: the system extrapolates the time from the rate, so only a change needs telling.
    func nowPlayingChanged() {
        if backend != nil, !tornDown { NowPlaying.shared.update(self) }
        if Bundle.main.bundleIdentifier != nil { StayAwake.shared.update() }      // display on while playing (a harness has no bundle ID)
    }
    private func nowPlayingSoon() {
        nowPlayingWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.nowPlayingChanged() }
        nowPlayingWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }
    var title: String { resolvedTitle ?? loadedURL.map { $0.isFileURL ? $0.deletingPathExtension().lastPathComponent : $0.shownName } ?? "" }
    var nowDuration: Double { duration }
    var nowURL: URL? { tornDown ? nil : loadedURL }
    var nowTime: Double { target == nil ? heldStart ?? shownSeconds : shownSeconds }
    var nowRate: Float { playingOrResuming ? (servedPlayer != nil ? min(rate, 2) : rate) : 0 }
    /// A media key or the Now Playing widget.
    func remote(_ c: NowPlaying.Command) {
        switch c {
        case .play: if !playingOrResuming { togglePlay() }
        case .pause: if playingOrResuming { togglePlay() }
        case .toggle: togglePlay()
        case .skip(let by): skip(by)
        case .seek(let t): seek(seconds: t, settleAfter: 0.25)
        case .next: onSwitch?(1)
        case .previous: onSwitch?(-1)
        }
    }
    var hasPlaylist: Bool { playlistCount() > 1 }
    private var isRemote: Bool { loadedURL.map { !$0.isFileURL } ?? false }
    /// Chosen in the playlist while paused: shown as black with its name, opened only when Play is pressed,
    /// so arrowing through a list doesn't open every file on the way.
    private var pendingURL: URL?

    // the window's playlist (PlayerWindowController owns it)
    var onSwitch: ((Int) -> Void)?
    var onMaximize: (() -> Void)?
    var onPinPlaylist: (() -> Void)?
    var playlistPinned: () -> Bool = { false }
    /// Each clock tick: time, speed, playing (the playlist's total counts down from it).
    var onClock: ((Double, Float, Bool) -> Void)?
    static let playlistSideChanged = Notification.Name("FFWDPlaylistSideChanged")
    var onToggleShuffle: (() -> Void)?
    var shuffleOn: (() -> Bool)?
    var playlistCount: () -> Int = { 1 }
    var playlistVisible: () -> Bool = { false }
    var libraryInsideRight: () -> Bool = { false }
    var onTogglePlaylist: (() -> Void)?
    var onFinished: (() -> Void)?
    var onInfoToggled: ((Bool) -> Void)?
    /// The window's overlays (playlist) fade in and out with the controls; nil duration = at once.
    var onChrome: ((Bool, Double) -> Void)?
    var pointerOverOverlay: () -> Bool = { false }
    /// Carried over from the previous video in the list.
    var startSound: (volume: Float, muted: Bool)?
    /// Test harnesses set this so nothing they open is heard (the audio still runs, just silent).
    static var startMuted = false
    /// Test harnesses set this so Picture in Picture and the AirPlay picker are prepared but never put on screen.
    static var noSystemUI = false
    var systemUIState: (airPlayShown: Bool, airPlayHasPlayer: Bool) { (controls.airPlayIsShown, controls.airPlayHasPlayer) }
    var controlsForTest: ControlBar { controls }
    var airPlayOfferShown: Bool { controls.airPlayOfferIsShown }
    var barFrames: [NSRect] { controls.shownFrames }
    var volumeGreyedForTest: Bool { controls.volumeOnAirPlay }
    var airPlayPickerForTest: AVRoutePickerView? { controls.airPlayPickerIfMade }
    var chromeAlpha: (controls: CGFloat, info: CGFloat) { (controls.alphaValue, infoPanel.isHidden ? 0 : infoPanel.alphaValue) }
    /// Harnesses: is the UI clock running?
    var clockRunning: Bool { clock?.isValid == true }
    var clockWhy: String { "controls \(controls.alphaValue) caption hidden \(captionOverlay.isHidden) abB \(abB != nil) target \(target != nil) backend \(backend != nil)" }
    func testSelectCaption(_ i: Int?) { selectCaption(i) }
    var captionShown: Bool { !captionOverlay.isHidden && !captionOverlay.shownText.isEmpty }
    var inPiP: Bool { pipOn() }
    var controlBarAlphaForTest: CGFloat { controls.alphaValue }
    var subtitlesMenuTitlesForTest: [String] { let m = NSMenu(); fillSubtitlesMenu(m); if audioNames.count > 1 { m.addItem(NSMenuItem.sectionHeader(title: L("Audio"))); fillAudioMenu(m) }; return m.items.map(\.title) }
    var captionFontSizeForTest: CGFloat { captionOverlay.fontSizeForTest }
    var captionChoiceForTest: Int? { captionChoice }
    var captionAttributedForTest: NSAttributedString { captionOverlay.attributedForTest }
    var captionTitlesForTest: [String] { captionSources.map(\.title) }
    var captionChoice2ForTest: Int? { captionChoice2 }
    var hudFrameForTest: CGRect { layoutSubtreeIfNeeded(); return hud.frame }
    func chooseCaptionsForTest(_ a: Int?, _ b: Int?) { selectCaption(a); selectCaption2(b) }
    func toggleSubtitlesForTest() { toggleSubtitles(nil) }
    func captionDragForTest(sideways: Bool, by: Int) { controls.onCaptionDrag?(sideways, by) }
    var captionFramesForTest: (CGRect?, CGRect?) { layoutSubtreeIfNeeded(); captionOverlay.layoutSubtreeIfNeeded(); captionOverlay2.layoutSubtreeIfNeeded(); return (captionOverlay.textFrameForTest, captionOverlay2.textFrameForTest) }
    var captionMenuTitlesForTest: [String] { let m = NSMenu(); fillSubtitlesMenu(m); return m.items.map { ($0.state == .on ? "✓" : "") + ($0.isEnabled ? "" : "(off)") + $0.title } }
    var statusTextForTest: String { status.alphaValue > 0 ? status.stringValue : "" }
    var volumeForTest: Float { backend?.volume ?? -1 }
    var volumeBadgeFrameForTest: NSRect { volumeBadge.frame }
    /// A click on the bar at `f`, as the mouse does it.
    func clickBarForTest(_ f: Double) { controls.scrubber.onBegin?(); controls.scrubber.onMove?(f); controls.scrubber.onEnd?() }
    var clockForTest: (at: Double, of: Double, up: Bool) { (shownSeconds, duration, began) }
    func setInfoForTest(_ on: Bool) { setInfo(on) }
    func changeVolumeForTest(_ by: Float) { changeVolume(by) }
    func setVolumeForTest(_ v: Float) { setVolume(v) }
    func doubleClickVolumeForTest() { controls.volumeSliderForTest.resetTo100() }
    var startInfo = false
    var soundState: (volume: Float, muted: Bool)? { backend.map { (($0 as? AVPlayerPlayback)?.askedVolume ?? $0.volume, $0.isMuted) } ?? startSound }
    /// Playing, or about to (still opening, or mid-seek with play to resume).
    var isPlayingNow: Bool {
        guard pendingURL == nil else { return false }
        guard backend != nil else { return loadedURL != nil && !openFailed && !startPaused }
        return playingOrResuming
    }

    /// Stand in for `url` without opening it: black, its name, and the info panel if that's open.
    func prepare(_ url: URL) {
        pendingURL = url
        loadedURL = url
        controls.duration = 0
        controls.setTime(0, playing: false)
        showControls()
        flash(status, url.deletingPathExtension().lastPathComponent, hold: true)
        if startInfo { setInfo(true) }
    }

    private var engine: ScrubEngine?
    private var index: MediaIndex?
    /// The scrub engine (frame-exact seeking and previews) is up; for the harnesses.
    var engineReady: Bool { engine != nil }
    private(set) var duration: Double = 0
    private var clock: Timer?

    // seeking state
    private var target: Int?                  // engine frame we're heading to (nil = follow the player)
    private var resumeAfterSeek = false
    private var switchingToSoftware = false
    /// Set by teardown(): whatever is still opening in the background must not start playing afterwards.
    private var tornDown = false
    /// Nothing here could open the file (empty, not a media file, or too damaged); the window says so.
    private(set) var openFailed = false
    private var settleWork: DispatchWorkItem?
    private var settleGen = 0
    private var dragging = false
    /// A drag on a file with no frame index (FFPlayback): paused for the drag, where the pointer is, and whether to play on after it.
    private var ffDrag: (at: Double, resume: Bool)?
    private var fmtCache: CMVideoFormatDescription?
    private var exactShown = -1
    private var pendingSettle = false
    private var trimWork: DispatchWorkItem?
    private var pendingTrim: Int?
    private var trimmed = false                  // the idle trim has landed: `target` only keeps the scrub picture on screen, nothing is moving
    private var legibleGroup: AVMediaSelectionGroup?

    static let rates: [Float] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.25, 2.5, 3, 3.5, 4, 5, 6, 8]
    private var rate: Float = {
        let r = UserDefaults.standard.float(forKey: "rate")
        return r > 0 ? r : 1
    }()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        scrubLayer.videoGravity = .resizeAspect; scrubLayer.allowHDR()
        scrubLayer.isHidden = true
        // a stopped clock of its own: without one the layer's image queue polls the host clock about 60 times a second for as long as it holds a picture (the paused, trimmed state)
        var tb: CMTimebase?
        if CMTimebaseCreateWithSourceClock(allocator: nil, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &tb) == noErr, let tb {
            CMTimebaseSetTime(tb, time: .zero); CMTimebaseSetRate(tb, rate: 0)
            scrubLayer.controlTimebase = tb
        }
        for l in [ambientBackdrop, videoHost, scrubLayer] as [CALayer] { layer?.addSublayer(l) }

        captionOverlay.autoresizingMask = [.width, .height]
        addSubview(captionOverlay)
        captionOverlay2.autoresizingMask = [.width, .height]; captionOverlay2.secondary = true
        captionOverlay2.first = captionOverlay; captionOverlay.follower = captionOverlay2
        addSubview(captionOverlay2)
        NotificationCenter.default.addObserver(forName: SubtitleSize.changed, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.needsLayout = true; self?.syncTVSubtitles(after: 0.25) } }   // the badge's place follows the second's
        NotificationCenter.default.addObserver(forName: HUDPlace.changed, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.needsLayout = true; self?.flashMessage(HUDPlace.choice.title) } }
        // the overlay stays upright over a turned picture: `pictureRect` is in the picture's own turned space, so its
        // sides are swapped back about the view's centre (picture subtitles sat in the wrong box at 90° and 270°)
        captionOverlay.videoRect = { [weak self] in
            guard let self else { return .zero }
            let r = self.pictureRect()
            guard self.quarter % 2 == 1 else { return r }
            return CGRect(x: self.bounds.midX - r.height / 2, y: self.bounds.midY - r.width / 2, width: r.height, height: r.width)
        }
        controls.autoresizingMask = [.width]
        addSubview(controls)
        controls.scrubber.onBegin = { [weak self] in self?.beginDrag() }
        controls.scrubber.onMove = { [weak self] f in self?.seek(fraction: f) }
        controls.scrubber.onEnd = { [weak self] in self?.endDrag() }
        controls.scrubber.onStep = { [weak self] by in self?.skip(by) }
        controls.scrubber.onHover = { [weak self] f in self?.preview(at: f) }
        controls.scrubber.onOptionClick = { [weak self] in self?.toggleSeekWave() }
        controls.onPlay = { [weak self] in self?.togglePlay() }
        controls.setRate(rate)        // before any video loads too (a blank player would show the bare word "Button")
        controls.onRate = { [weak self] v in self?.showSpeedMenu(from: v) }
        controls.onCaptions = { [weak self] v in self?.captionsTapped(v) }
        // dragging on the speed figure steps the speed; on the subtitles button, sideways moves the subtitles lower or higher
        // and up or down steps their size (owner, 2026-12-13)
        controls.onRateDrag = { [weak self] by in if by > 0 { self?.faster() } else { self?.slower() } }
        controls.onCaptionDrag = { [weak self] sideways, by in
            guard let self else { return }
            if sideways {
                SubtitlePosition.percent = min(30, max(0, SubtitlePosition.percent + CGFloat(by)))
                self.flash(self.hud, String(format: self.captionChoice2 != nil ? L("Both subtitles' position %d%%") : L("Subtitle position %d%%"), Int(SubtitlePosition.percent)))
            } else if by > 0 { self.largerSubtitles(nil) } else { self.smallerSubtitles(nil) }
        }
        controls.onQuality = { [weak self] v in self?.showQualityMenu(from: v) }
        controls.onAirPlay = { [weak self] in self?.showAirPlay() }
        controls.onFullScreen = { [weak self] in self?.goFullScreen() }
        controls.onMute = { [weak self] in self?.toggleMute(nil) }
        controls.onVolume = { [weak self] v in self?.setVolume(v) }

        for t in [hud, status] {
            t.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
            t.textColor = .white
            t.alignment = .center
            t.wantsLayer = true
            t.alphaValue = 0
            addSubview(t)
        }
        addSubview(volumeBadge)
        addSubview(previewBubble)
        addSubview(infoPanel)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self))
        hdrObservers = [NotificationCenter.default.addObserver(forName: SeekWave.changed, object: nil, queue: .main) { [weak self] _ in self?.applySeekWave() },
                        NotificationCenter.default.addObserver(forName: HDRMode.changed, object: nil, queue: .main) { [weak self] _ in self?.hdrModeChanged() },
                        NotificationCenter.default.addObserver(forName: Picture.adjusted, object: nil, queue: .main) { [weak self] _ in self?.pictureAdjusted() },
                        NotificationCenter.default.addObserver(forName: WindowAspect.changed, object: nil, queue: .main) { [weak self] _ in self?.windowAspectChanged() },
                        NotificationCenter.default.addObserver(forName: AmbientRate.changed, object: nil, queue: .main) { [weak self] _ in
                            guard let self else { return }
                            self.flash(self.hud, String(format: L("Ambient: %d a second"), AmbientRate.fps))
                        },
                        NotificationCenter.default.addObserver(forName: AudioEQ.announced, object: nil, queue: .main) { [weak self] n in
                            guard let self, let t = n.object as? String else { return }
                            self.flash(self.hud, t)
                        },
                        NotificationCenter.default.addObserver(forName: PlayerStyle.changed, object: nil, queue: .main) { [weak self] _ in
                            guard let self else { return }
                            self.styleBadges()
                            self.flash(self.hud, PlayerStyle.current == .ffwd ? L("Controls: FFWD") : L("Controls: Standard"))
                        }]
        styleBadges()
    }
    /// The HUD and status badges: a soft black rounded box.
    private func styleBadges() {
        // both styles: the shared glass (BadgeLabel), a style only recolours (owner 2026-12-12)
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit { hdrObservers.forEach { NotificationCenter.default.removeObserver($0) } }

    override var acceptsFirstResponder: Bool { true }
    override func viewDidMoveToWindow() {
        if let w = window, Tour.current?.window !== w { w.makeFirstResponder(self) }   // a tour over this window keeps the keys
        if let w = window {
            VividRenderer.update(for: w.screen)
            hdrObservers.append(NotificationCenter.default.addObserver(forName: NSWindow.didChangeScreenNotification, object: w, queue: .main) { [weak self] _ in
                guard let self, let w = self.window else { return }
                let was = VividRenderer.current
                VividRenderer.update(for: w.screen)
                if VividRenderer.current != was, HDRMode.current == .vivid { self.redrawForHDRMode() }
            })
        }
    }

    // MARK: Vivid HDR

    private var hdrObservers: [NSObjectProtocol] = []
    /// Switches between Default and Vivid (menu command and Settings both land here through `HDRMode.changed`).
    func toggleHDRMode() { Picture.next() }
    /// The picture sliders over the video's right edge; opened state is shared, so the next video in this window keeps them (`PictureControls`).
    static var pictureControlsOpen = false
    private var pictureControls: PictureControls?
    /// Every panel and message keeps the traffic lights' distance from the window's edge: 9 pt (owner 2026-12-21); on the
    /// left, panels start 9 pt below the lights (9 + 14 + 9).
    static let edge: CGFloat = 9, belowLights: CGFloat = 32
    /// A message where the info panel, the Library lying inside or the picture controls would cover it (owner 2026-12-21: the
    /// volume badge sat under the compact info pill): below a compact pill, left of a full panel (below it when there is no room).
    func clearOfPanels(_ r: NSRect) -> NSRect {
        var panels: [NSRect] = []
        if !infoPanel.isHidden, infoPanel.alphaValue > 0.01 { panels.append(infoPanel.frame) }
        if let p = pictureControls, !p.isHidden, p.alphaValue > 0.01 { panels.append(p.frame) }
        if let h = superview as? PlayerHost {
            if let l = h.library, l.superview != nil { panels.append(convert(l.frame, from: l.superview)) }
            if let l = h.list, l.superview != nil, !l.isHidden, l.alphaValue > 0.01 { panels.append(convert(l.frame, from: l.superview)) }   // owner 2026-12-21
        }
        func free(_ f: NSRect) -> Bool { f.minX >= Self.edge - 0.5 && f.maxX <= bounds.width - Self.edge + 0.5 && f.minY >= 76 && f.maxY <= bounds.height + 0.5
            && !panels.contains { $0.insetBy(dx: -4, dy: -4).intersects(f) } }
        if free(r) { return r }
        // the nearest open place beside a panel (same height or same top; owner 2026-12-21: left of the full info), else under one
        let g: CGFloat = 8
        var spots: [NSRect] = [], under: [NSRect] = []
        for p in panels {
            for y in [r.minY, p.maxY - r.height] {
                spots.append(NSRect(x: p.minX - g - r.width, y: y, width: r.width, height: r.height))
                spots.append(NSRect(x: p.maxX + g, y: y, width: r.width, height: r.height))
            }
            for x in [r.minX, p.minX, p.maxX - r.width] { under.append(NSRect(x: x, y: p.minY - g - r.height, width: r.width, height: r.height)) }
        }
        if !infoPanel.isHidden, infoPanel.compact, infoPanel.frame.insetBy(dx: -4, dy: -4).intersects(r) {   // the compact pill: under it (owner 2026-12-21)
            let f = NSRect(x: r.minX, y: (infoPanel.frame.minY - g - r.height).rounded(), width: r.width, height: r.height)
            if free(f) { return f }
        }
        let d = { (f: NSRect) in hypot(f.midX - r.midX, f.midY - r.midY) }
        let f = spots.filter(free).min { d($0) < d($1) } ?? under.filter(free).min { d($0) < d($1) } ?? r
        return NSRect(x: f.minX.rounded(), y: f.minY.rounded(), width: f.width, height: f.height)
    }
    private var pictureControlsChecked = false     // a new video in a window that had them open shows them at once
    func togglePictureControls() { setPictureControls(pictureControls == nil) }
    func setPictureControls(_ on: Bool, animated: Bool = true) {
        PlayerView.pictureControlsOpen = on
        if on, pictureControls == nil {
            let p = PictureControls(); p.onClose = { [weak self] in self?.setPictureControls(false) }
            pictureControls = p; addSubview(p, positioned: .above, relativeTo: nil)
            p.frame.origin = CGPoint(x: bounds.maxX, y: pictureControlsY(p))
            let to = CGPoint(x: bounds.maxX - PictureControls.width - Self.edge, y: p.frame.origin.y)
            if animated, !Motion.reduced { NSAnimationContext.runAnimationGroup { $0.duration = 0.2; p.animator().setFrameOrigin(to) } } else { p.setFrameOrigin(to) }
            window?.makeFirstResponder(p)
        } else if !on, let p = pictureControls {
            pictureControls = nil
            if animated, !Motion.reduced {
                NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; p.animator().setFrameOrigin(CGPoint(x: bounds.maxX, y: p.frame.origin.y)) }) { p.removeFromSuperview() }
            } else { p.removeFromSuperview() }
            if window?.firstResponder === p { window?.makeFirstResponder(self) }
        }
    }
    private func pictureControlsY(_ p: NSView) -> CGFloat { max(72, min(bounds.maxY - p.frame.height - 48, bounds.midY - p.frame.height / 2 + 20)) }
    var pictureControlsForTest: PictureControls? { pictureControls }
    /// The video is PQ or HLG: from the stream's description for FFWD's own player, from the pictures seen for FFmpeg.
    private var isHDRVideo: Bool {
        if let f = index?.format, let t = CMFormatDescriptionGetExtension(f, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String {
            return t == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String || t == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String
        }
        return (backend as? FFPlayback)?.sawHDR ?? false
    }
    private func hdrModeChanged() {
        guard !tornDown, backend != nil else { return }
        if let p = Picture.active { flash(hud, String(format: pictureAdjustable || p.isNeutral ? L("Picture: %@") : L("Picture: %@ (its sliders can’t change this video)"), p.name), width: pictureAdjustable ? nil : 420) }
        else { flash(hud, isHDRVideo ? HDRMode.current.title : HDRMode.current.plainTitle) }
        redrawForHDRMode()
    }
    /// A preset's slider moved (Settings › Audio/Visual): no badge; a paused picture is decoded again at most 30 times a second,
    /// with the newest figures (each redraw is a decode; a drag sends hundreds of changes).
    private var adjustWork: DispatchWorkItem?
    private func pictureAdjusted() {
        guard !tornDown, backend != nil else { return }
        guard adjustWork == nil else { return }
        let w = DispatchWorkItem { [weak self] in self?.adjustWork = nil; self?.redrawForHDRMode() }
        adjustWork = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.033, execute: w)
    }
    /// AVPlayer's pictures never pass through FFWD (web videos, AirPlay hand-overs, rotated and embedded-caption files), so a preset's
    /// sliders can't reach them: the badge says so. (Core Image filters on its layer were tried 2026-12-13: the layer lost the video's
    /// rotation and showed no change.)
    var pictureAdjustable: Bool { backend is NativePlayback || backend is FFPlayback }
    /// Pictures already queued were mapped the old way: decode the current one again (same frame, play state kept).
    private func redrawForHDRMode() {
        guard !tornDown, let b = backend, b is NativePlayback || b is FFPlayback else { return }
        engine?.redisplay()
        // paused on the scrub layer: its picture is decoded again above. Playing: the next pictures come through the new
        // mapping within a frame or two; a seek here flushed the layer and showed black first (owner: that made the two modes hard to compare)
        guard !b.isPlaying, scrubLayer.isHidden else { return }
        seek(seconds: shownSeconds, settleAfter: 0.05)
    }
    override var mouseDownCanMoveWindow: Bool { pictureZoom == 1 }      // zoomed in, a drag moves the picture

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        // bounds and position, not frame: the layers may carry the picture zoom's transform
        let mid = CGPoint(x: bounds.midX, y: bounds.midY)
        // turned a quarter, the picture's layers are as wide as the view is tall; their transform turns them back into it
        let turned = quarter % 2 == 1 ? CGRect(x: 0, y: 0, width: bounds.height, height: bounds.width) : bounds
        videoHost.bounds = turned; videoHost.position = mid
        ambientBackdrop.frame = bounds
        backend?.layer.frame = videoHost.bounds
        scrubLayer.bounds = turned; scrubLayer.position = mid
        if pictureZoom > 1 { setPictureZoom(pictureZoom, pan: picturePan) } else if quarter != 0 || flipH || flipV { applyPictureZoom() }
        applyVideoFit()
        soundArt.frame = bounds
        CATransaction.commit()
        controls.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 64)
        let hw = hud.frame.width > 0 ? hud.frame.width : 100
        // with a second subtitle at the top, the badge goes to the top edge (as the compact info pill) so it doesn't cover it
        let hudTop: CGFloat = captionChoice2 != nil && SecondSubtitle.onTop ? 8 : 48
        let hx: CGFloat, hy: CGFloat, bottom: CGFloat = 76      // clear of the control bar, shown or not
        let e = Self.edge
        switch HUDPlace.choice {
        case .top: hx = bounds.midX - hw / 2; hy = bounds.maxY - min(hudTop, e) - 32       // as far from the edge as the traffic lights
        case .topLeft: hx = e; hy = bounds.maxY - Self.belowLights - 32                   // under the traffic lights
        case .topRight: hx = bounds.maxX - hw - e; hy = bounds.maxY - e - 32
        case .center: hx = bounds.midX - hw / 2; hy = bounds.midY + 24
        case .bottomLeft: hx = e; hy = bottom
        case .bottomRight: hx = bounds.maxX - hw - e; hy = bottom
        }
        hud.frame = clearOfPanels(NSRect(x: hx, y: hy, width: hw, height: 32))
        status.frame = NSRect(x: bounds.midX - 160, y: bounds.midY - 16, width: 320, height: 32)
        captionOverlay.frame = bounds; captionOverlay2.frame = bounds
        if !pictureControlsChecked, window != nil, bounds.width > 0 { pictureControlsChecked = true; if PlayerView.pictureControlsOpen { setPictureControls(true, animated: false) } }
        else if let p = pictureControls { p.setFrameOrigin(CGPoint(x: bounds.maxX - PictureControls.width - Self.edge, y: pictureControlsY(p))) }
        // one pinned row is a 24 pt pill level with the window's buttons, in every window (owner 2026-12-21: smaller, and not far below
        // the traffic lights); PiP lays out as any window
        infoPanel.compact = infoPanel.isPinnedRow
        var iw = min(infoPanel.fittingWidth, bounds.width - 24)
        let ih = infoPanel.fittingHeight
        // always as far from the top as from the right (owner 2026-12-15/16: first for a pinned row, then for every state)
        // the full panel 8 px (4 pt) from the top and right edge; the compact pill flush in the corner, its round top right
        // following the window's (owner 2026-12-21)
        let top: CGFloat = infoPanel.compact ? 0 : Self.edge, right: CGFloat = infoPanel.compact ? 0 : Self.edge
        // in Picture in Picture the pill stays right of the touch button (24 pt, 10 pt past the zoom button; 8 pt in without
        // buttons) with 8 pt between: in a narrow window it ran under it (owner 2026-12-21); the text then loses its middle
        if infoPanel.compact, pipOn() {
            var lockMax: CGFloat = 8 + 24
            if let z = window?.standardWindowButton(.zoomButton), let sv = z.superview { lockMax = convert(sv.convert(z.frame, to: nil), from: nil).maxX + 10 + 24 }
            iw = max(40, min(iw, bounds.width - right - lockMax - 8))
        }
        // a long list (a Blu-ray remux with dozens of tracks) is cut to the window and scrolls inside (user report 2026-12-12)
        let ihFit = min(ih, max(60, bounds.height - top - 76))
        // with the playlist showing on the right the info goes left; a single pinned row stays where it is (owner 2026-12-20)
        // (PiP too); on the left it goes below the window's buttons (traffic lights, or PiP's ✕), 9 pt below them (owner 2026-12-20, 2026-12-21)
        // also with the Library lying inside along the right edge (owner 2026-12-21: they ended up on top of each other)
        let left = (PlaylistSide.right && playlistVisible() || libraryInsideRight()) && !infoPanel.isPinnedRow
        let ltop = Self.belowLights, lh = min(ih, max(60, bounds.height - ltop - 76))
        infoPanel.place(left ? NSRect(x: Self.edge, y: max(76, bounds.height - ltop - lh), width: iw, height: lh)
                             : NSRect(x: bounds.width - iw - right, y: max(76, bounds.height - top - ihFit), width: iw, height: ihFit))     // slides there after a pin
    }

    // MARK: loading

    func load(_ url: URL) {
        loadedURL = url
        // a web page FFWD has on disk plays from the file, through FFWD's own player (WebCache); `page` stays its key
        let page = url
        let direct = url.isFileURL ? nil : directFile; directFile = nil
        let cached = url.isFileURL ? nil : direct ?? WebCache.hit(page)
        let stream = cached == nil ? PlayerView.handoffStream[page] : nil
        let url = cached?.file ?? stream ?? page
        mediaURL = url
        if let cached { resolvedTitle = cached.title; webPage = page; window?.title = cached.title }
        // the browser's page title for a hand-off, until (or unless) yt-dlp or the cache has a better one (owner 2026-12-21)
        if !page.isFileURL, let t = PlayerView.handoffTitle.removeValue(forKey: page), resolvedTitle == nil { resolvedTitle = t; window?.title = t }
        // a slow open (a file on a network drive, a big index to read) says so after a moment instead of a silent black window
        openingNotice = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self, self.loadedURL == url, self.backend == nil, !self.openFailed, !self.tornDown, self.status.alphaValue == 0 else { return }
            self.openingNotice = true
            self.flash(self.status, url.isFileURL && !url.path.hasPrefix(NSHomeDirectory()) && url.path.hasPrefix("/Volumes/")
                       ? L("Opening… a file on another drive can take a while") : L("Opening…"), hold: true, width: 420)
        }
        Task { @MainActor in
            let opened = CACurrentMediaTime()
            await PlaybackMemory.prime(page)                  // the key its place is saved under, so later saves leave the disk alone
            if tornDown || loadedURL != page { return }
            var size = CGSize.zero
            var pixelHeight: CGFloat = 0                     // where `size` is only a shape (Matroska's display size can be 16×9)
            var asset = SignedHLS.asset(url)
            var newIndex: MediaIndex?
            var playAsset: AVURLAsset?
            var turn: CGImagePropertyOrientation?            // a rotated file (iPhone portrait): AVPlayer turns it; the frame index's pictures aren't
            // AVFoundation plays MPEG program/transport streams too, but its pictures can't be retagged (they
            // look washed out, see DisplayTone): with video they go to FFmpeg; sound alone stays here
            let remote = !url.isFileURL                        // http(s) and HLS: AVFoundation only
            let t0 = CACurrentMediaTime()
            // a server that ignores Range: AVFoundation would stall ~19 s and fail, so a file there is downloaded at once (no yt-dlp needed)
            let looks = remote && startSession == nil          // ready to be sent: which way this address is read was settled before
            var probe = looks ? await WebCache.probe(url) : .other
            if looks { Trace.log(String(format: "web: range probe %@ in %.2f s", "\(probe)", CACurrentMediaTime() - t0)) }
            if tornDown || loadedURL != page { return }
            if WebCache.keepable(probe, url), case .whole(_, let n) = probe { playDownloaded(url, page: page, title: nil, expected: n); return }
            // a direct file AVFoundation can't play (MKV, DTS, AVI… on a server that answers ranges): FFmpeg reads it from the address
            var ffRemote = remote && !looks
            if looks, (try? await asset.load(.isPlayable)) != true, probe == .ranged, WebCache.canFetch(url),
               await Task.detached(operation: { FFOpen.probes(url) }).value {
                Trace.log(String(format: "web: FFmpeg reads the address after %.1f s", CACurrentMediaTime() - t0))
                ffRemote = true
                if tornDown || loadedURL != page { return }
            }
            if remote, !ffRemote, (try? await asset.load(.isPlayable)) != true {
                Trace.log(String(format: "web: isPlayable no after %.1f s", CACurrentMediaTime() - t0))
                // Vimeo refuses yt-dlp without a login: its player page is asked instead
                let typed = stream == nil ? url : page
                if Vimeo.player(for: typed) != nil, let found = await Vimeo.resolve(typed) {
                    if tornDown { return }
                    Trace.log("web: Vimeo's player gave a stream")
                    asset = AVURLAsset(url: found.url); mediaURL = found.url; resolvedTitle = found.title; window?.title = found.title; status.alphaValue = 0
                } else {
                // a web page (YouTube…): the user's own yt-dlp finds the stream behind it, if they have one
                guard YTDLP.executable != nil else {
                    openFailed = true; flash(status, L("This is a web page, not a video file. Install yt-dlp (brew install yt-dlp) to play YouTube links."), hold: true, width: 480); return
                }
                if !YTDLP.noticeShown, YTDLP.executableOverride == nil, !Self.noSystemUI {       // once: say where the address goes
                    YTDLP.noticeShown = true
                    let a = NSAlert()
                    a.messageText = L("Play this page with yt-dlp?")
                    a.informativeText = L("FFWD gives this address to the yt-dlp on your Mac, and yt-dlp contacts the website to find the video. FFWD itself sends nothing. This is shown once.")
                    a.addButton(withTitle: L("Continue")); a.addButton(withTitle: L("Cancel"))
                    if a.runModal() != .alertFirstButtonReturn { openFailed = true; flash(status, L("Not opened: the page needs yt-dlp"), hold: true, width: 400); return }
                }
                flash(status, L("Finding the video…"), hold: true)
                let t1 = CACurrentMediaTime(); defer { Trace.log(String(format: "web: yt-dlp %.1f s", CACurrentMediaTime() - t1)) }
                // (a handed-over stream that no longer plays: forgotten, and the page is asked for afresh)
                if stream != nil { PlayerView.handoffStream[page] = nil }
                if let found = await YTDLP.resolve(stream == nil ? url : page) {
                    if tornDown { return }
                    // the address itself is the file and AVFoundation already said no: download it instead of asking again
                    // (with ranges answered there is nothing a download would change: say so now rather than after a second wait)
                    if found.url.absoluteString == url.absoluteString {
                        if probe == .ranged || !WebCache.canFetch(url) { openFailed = true; flash(status, L("Can't open this address"), hold: true); return }
                        playDownloaded(url, page: page, title: found.title, expected: -1); return
                    }
                    probe = await WebCache.probe(found.url)
                    if tornDown { return }
                    if WebCache.keepable(probe, found.url), case .whole(_, let n) = probe { playDownloaded(found.url, page: page, title: found.title, expected: n); return }
                    asset = SignedHLS.asset(found.url); mediaURL = found.url; resolvedTitle = found.title; window?.title = found.title; status.alphaValue = 0; webPage = page; cacheTitle = found.title
                }
                else if !tornDown { openFailed = true; flash(status, L("yt-dlp couldn't find a video at this address"), hold: true, width: 420); return }
                }
            }
            ffAddress = ffRemote
            // For a TV: AVPlayer gets the stream made from it. Everything else about the video stays the file's.
            var sent: AirPlaySession?, note = startNote
            startNote = nil
            if let s = startSession { sent = s; startSession = nil }
            else if !remote || ffRemote, forceAVPlayer {
                let plan = await Self.airPlan(of: url, ff: ffRemote)
                if tornDown || loadedURL != page { return }
                airPlan = plan
                switch plan {
                case .system: break
                case .no(let why): note = why; forceAVPlayer = false        // plays here
                case .copy, .convert:
                    openingNotice = true; flash(status, L("Preparing for AirPlay…"), hold: true, width: 420)
                    let from = startAt ?? (OpenPrefs.resume ? PlaybackMemory.position(for: page, duration: 0, fresh: false) : nil) ?? 0
                    switch await AirPlaySession.make(url, AirOptions(audio: startAudio, from: from, convert: airConvert, small: airSmall), stop: prepStop) {
                    case .success(let s): sent = s
                    case .failure(let f): note = Self.words(f) ?? note; forceAVPlayer = false
                    }
                }
            }
            // the texts it opens with are in the master before the player reads it
            if let s = sent?.stream, s.subtitles.count == 0 {
                let own = await CaptionParser.ownTexts(url).compactMap { CaptionParser.airText($0, mkv: nil) }
                let texts = await Task.detached { CaptionParser.airTexts(mkv: s.source.mkv, video: url) }.value + own
                _ = s.subtitles.update(texts)
            }
            if tornDown || loadedURL != page { sent?.end(); return }
            let hasVideo = ffRemote || sent != nil ? false : (try? await asset.loadTracks(withMediaType: .video))?.isEmpty == false
            // AVFoundation lists no video for HEVC in MPEG-TS (only the sound), which left those files black: FFmpeg decides there
            let mpegFamily = ["ts", "m2ts", "mts", "m2t", "tp", "trp", "mpg", "mpeg", "vob", "m2v"].contains(url.pathExtension.lowercased())
            let ffVideo = !remote && !hasVideo && mpegFamily ? await Task.detached { FFDemux.hasVideo(url) }.value : false
            let streamVideo = !remote && (hasVideo && !MediaIndex.readsSamplesDirectly(url) || ffVideo)
            let playable = ffRemote || sent != nil ? false : try? await asset.load(.isPlayable)
            // AVFoundation calls some files unplayable that VideoToolbox decodes fine ('hev1'-tagged 4K HDR MP4s): FFWD's own player takes them
            let early = !streamVideo && playable != true && hasVideo && !remote && !forceAVPlayer ? await NativePlayback.make(asset: asset, audioIndex: startAudio) : nil
            if let sent {
                inheritedAtOpen = inheritedPlayer != nil
                let av = AVPlayerPlayback(asset: AVURLAsset(url: sent.master), player: inheritedPlayer, session: sent)
                adopt(av)
                inheritedSession?.end(); inheritedSession = nil                  // the player has this item now
                av.onRateChange = { [weak self] in self?.wakeClock(); self?.nowPlayingChanged() }
                av.onExternalChange = { [weak self] in self?.airPlayChanged() }
                av.onFail = { [weak self, weak av] in if let av { self?.streamFailed(av) } }
                listen(to: sent, av)
                av.onTextChange = { [weak self] in self?.tvChoseText($0) }
                let from = sent.stream.source, m = from.mkv, v = m?.video
                mkv = m; newIndex = from.index
                duration = sent.stream.film(sent.stream.duration)
                chapters = from.chapters
                audioNames = m.map { $0.audioTracks.count > 1 ? MKVCodecs.audioNames($0) : [] } ?? (from.sounds.count > 1 ? sent.stream.audioNames : [])
                if from.index == nil { previewSource = FFThumbnailer(url: remote ? FFOpen.cachedOnly(url) : url) }
                audioChoice = sent.stream.chosen ?? 0
                size = v.map { CGSize(width: $0.displayWidth > 0 ? $0.displayWidth : $0.width, height: $0.displayHeight > 0 ? $0.displayHeight : $0.height) } ?? from.video.display
                pixelHeight = v.map { CGFloat($0.height) } ?? CGFloat(from.video.coded.height)
            } else if !streamVideo, playable == true || early != nil {
                playAsset = asset
                // sound only (MP3, M4A, FLAC, Opus…): FFWD's own output changes speed without a gap; AVPlayer drops the sound for a moment.
                // AirPlay still hands the file to AVPlayer (forceAVPlayer), and AVPlayer plays what FFmpeg here can't decode.
                if !remote, !forceAVPlayer, !hasVideo,
                   let (d, a) = await Task.detached(operation: { [startAudio] in FFAudioPlayback.open(url, audioIndex: startAudio) }).value,
                   let snd = FFAudioPlayback(demux: d, audio: a) {
                    audioNames = d.siblings.count > 1 ? d.siblingNames : []
                    audioChoice = d.ordinal
                    chapters = d.chapters
                    adopt(snd)
                    duration = snd.duration
                    previewSound(url)
                } else if !remote, !forceAVPlayer, let (native, idx) = early != nil ? early : await NativePlayback.make(asset: asset, audioIndex: startAudio) {
                    // decodes only a few frames ahead: about 100 MB less than AVPlayer for 4K
                    adopt(native, index: idx, url)
                    audioNames = native.audioNames
                    audioChoice = native.audioIndex
                    newIndex = idx
                } else {
                    Trace.log("airplay open on \(inheritedPlayer == nil ? "a new" : "the handed-over") player")
                    let av = AVPlayerPlayback(asset: asset, player: forceAVPlayer ? inheritedPlayer : nil, retone: !remote && !forceAVPlayer)
                    adopt(av)
                    av.onRateChange = { [weak self] in self?.wakeClock() }
                    av.onExternalChange = { [weak self] in self?.syncAirPlayButton(); self?.tellSubtitlesStay() }
                    if remote { controls.setQuality(StreamQuality.name(av.maxHeight)) }     // a stream: the quality button
                    let d = (try? await asset.load(.duration).seconds) ?? 0
                    duration = d.isFinite ? d : 0              // a live stream has no length
                    if remote { cacheWhileStreaming(av) }
                    if let g = try? await asset.loadMediaSelectionGroup(for: .audible), g.options.count > 1 {
                        av.audibleGroup = g
                        audioNames = g.options.enumerated().map { "\($0 + 1). \($1.displayName)" }
                        if let w = startAudio, g.options.indices.contains(w) { av.selectAudible(g.options[w]) }
                        audioChoice = av.player.currentItem?.currentMediaSelection.selectedMediaOption(in: g).flatMap { o in g.options.firstIndex(of: o) } ?? 0
                    }
                }
                if let vt = try? await asset.loadTracks(withMediaType: .video).first, let n = try? await vt.load(.naturalSize) {
                    let tf = (try? await vt.load(.preferredTransform)) ?? .identity
                    let r = CGRect(origin: .zero, size: n).applying(tf)
                    size = CGSize(width: abs(r.width), height: abs(r.height))       // issue 22: a portrait iPhone video opened landscape
                    turn = TurnedPreview.orientation(tf)
                }
            } else if remote, !ffRemote {
                // the probe got no answer, and the address is an MP4 or QuickTime file: it may still play from disk
                if probe == .other, WebCache.canFetch(asset.url), ["mp4", "m4v", "mov", "m4a", "3gp"].contains(asset.url.pathExtension.lowercased()) {
                    playDownloaded(asset.url, page: page, title: resolvedTitle, expected: -1); return
                }
                openFailed = true; flash(status, L("Can't open this address"), hold: true); return
            } else if !remote, let (mkv, idx, lazy) = await Task.detached(operation: { () -> (MKVFile, MediaIndex?, MKVLazy?)? in
                          // Matroska natively: parse, index, and play without a demuxer library. The header first:
                          // video only FFmpeg decodes (MPEG-2, VC-1…) skips the full index. A big file with a seek index
                          // plays from its first stretch at once; the whole table is read in the background (MKVLazy).
                          guard let h = MKVFile(url: url, headerOnly: true), let hv = h.video, MKVCodecs.mayPlayNatively(hv) else { return nil }
                          if let lz = MKVLazy(header: h) { return (lz.first.mkv, ScrubEngine.canDecode(lz.first.index) ? lz.first.index : nil, lz) }
                          guard let m = MKVFile(url: url), m.video != nil else { return nil }
                          guard let i = MediaIndex(mkv: m), ScrubEngine.canDecode(i) else { return (m, nil, nil) }
                          return (m, i, nil)
                      }).value, let idx {
                let native = NativePlayback(mkv: mkv, index: idx, audioIndex: startAudio, stretches: lazy.map { ($0, $0.first) })
                mkv.dropPlaybackPackets()
                adopt(native, index: idx, url)
                newIndex = lazy == nil ? idx : nil              // a stretch's index stays with the player; the scrub engine waits for the whole table
                self.mkv = mkv
                audioNames = mkv.audioTracks.count > 1 ? MKVCodecs.audioNames(mkv) : []
                audioChoice = native.audioIndex
                chapters = mkv.chapters
                let v = mkv.video!
                size = CGSize(width: v.displayWidth > 0 ? v.displayWidth : v.width, height: v.displayHeight > 0 ? v.displayHeight : v.height)
                pixelHeight = CGFloat(v.height)
            } else if let (mkv, v, a, extras) = await Task.detached(operation: { [startAudio] () -> (MKVFile?, FFVideo, AudioSource?, FFExtras)? in
                          // WMV, VC-1, VP9 the hardware decoder refuses, AVI, VOB…: decoded in software by the bundled FFmpeg.
                          // Matroska: when FFmpeg decodes all of it, it reads the file as it plays (instant, even on a
                          // network share); otherwise the packet table is read for the system's audio decoders.
                          let head = remote ? nil : MKVFile(url: url, headerOnly: true)
                          let lazy = head.map(MKVCodecs.ffmpegReadsAll) ?? true
                          let mkv = lazy ? head : MKVFile(url: url)
                          let given = lazy ? nil : mkv.flatMap { MKVCodecs.audioChoice($0, index: startAudio) }
                          guard let (v, a, e0) = FFPlayback.open(url, audio: given?.0, audioIndex: startAudio) else { return nil }
                          var e = e0
                          if let mkv {
                              if !mkv.chapters.isEmpty { e.chapters = mkv.chapters }
                              // the packet table path lists Matroska's tracks; read lazily, FFmpeg's own list and choice stand
                              if let given, mkv.audioTracks.count > 1 { e.audioNames = MKVCodecs.audioNames(mkv); e.audioIndex = given.1 }
                          }
                          return (mkv, v, a, e)
                      }).value {
                mkv?.dropPlaybackPackets()
                let ff = FFPlayback(video: v, audio: a)
                adopt(ff)
                self.mkv = mkv
                audioNames = extras.audioNames.count > 1 ? extras.audioNames : []
                audioChoice = extras.audioIndex
                chapters = extras.chapters
                duration = ff.duration
                size = ff.displaySize
                previewSource = FFThumbnailer(url: remote ? FFOpen.cachedOnly(url) : url)   // streaming: only what playback has fetched, no requests
            } else if let (d, a) = await Task.detached(operation: { [startAudio] in FFAudioPlayback.open(url, audioIndex: startAudio) }).value,
                      let snd = FFAudioPlayback(demux: d, audio: a) {
                audioNames = d.siblings.count > 1 ? d.siblingNames : []
                audioChoice = d.ordinal
                chapters = d.chapters
                // no pictures (Opus, Ogg Vorbis, APE…, or video nothing here decodes): the sound alone
                adopt(snd)
                duration = snd.duration
                previewSound(url)
            } else { openFailed = true; flash(status, L("Can't open this file"), hold: true); return }
            // closed, or moved on to another video, while this one was opening: it must not start playing
            if tornDown { backend?.teardown(); return }
            guard let backend else { return }
            if let s = startSound { backend.volume = s.volume; backend.isMuted = s.muted } else { backend.volume = LastVolume.value }
            if Self.startMuted { backend.isMuted = true }
            if startInfo || !infoPanel.isHidden {
                infoTask?.cancel(); infoTask = nil         // read again, now that the decoder is known
                setInfo(true)
            }
            Trace.log(String(format: "open %.1f ms", (CACurrentMediaTime() - opened) * 1000))
            CATransaction.begin(); CATransaction.setDisableActions(true)
            backend.layer.frame = videoHost.bounds
            videoHost.addSublayer(backend.layer)
            applyVideoFit()
            if size.width == 0, url.isFileURL { showSoundArt() }     // a web video has no size yet when it opens (owner saw the waveform over YouTube, 2026-12-12)
            CATransaction.commit()
            videoSize = size
            videoPixelHeight = pixelHeight > 0 ? pixelHeight : size.height
            fitWindow()
            controls.duration = duration
            applyChapterMarks()
            let remembered = PlaybackMemory.delays(for: page)
            audioDelay = remembered.audio; subtitleDelay = remembered.subtitle
            captionOverlay.delay = subtitleDelay; captionOverlay2.delay = subtitleDelay
            if audioDelay != 0, backend.supportsAudioDelay { backend.setAudioDelay(audioDelay) }
            controls.volumeCap = volumeCap
            controls.setVolume(backend.volume, muted: backend.isMuted)
            if size.width > 0, size.height > 0 { pictureAspect = size.width / size.height; previewBubble.aspect = pictureAspect }
            tick()
            // a hand-off from the browser plays on at the browser's speed, and it stays FFWD's speed as any speed change does
            if let r = PlayerView.handoffRate.removeValue(forKey: page), r != rate {
                rate = r; UserDefaults.standard.set(r, forKey: "rate"); flash(hud, PlayerView.label(r), width: speedBadgeWidth(r))
            }
            controls.setRate(rate)
            backend.setRate(rate)
            if startAt == nil, let h = PlayerView.handoffStart.removeValue(forKey: page) { startAt = h }   // continues where the browser paused
            began = true
            if let e = wantedJump, duration > 0 {                    // the user already said where
                let from = e.part.map { $0 * duration } ?? startAt ?? (OpenPrefs.resume ? PlaybackMemory.position(for: page, duration: duration, fresh: false) : nil) ?? 0
                startAt = max(0, min(duration - 0.05, from + e.plus))
            }
            wantedJump = nil
            if let t = startAt ?? (OpenPrefs.resume ? PlaybackMemory.position(for: page, duration: duration, fresh: false) : nil) {
                heldStart = t
                // where it was left last time (or where the video was when it was reopened for another audio track)
                let resuming = startAt == nil
                controls.setTime(t, playing: !startPaused)
                if resuming { flash(status, String(format: L("Resuming at %@"), ControlBar.fmt(t))) }
                backend.seek(to: t) { [weak self, weak backend] ok in
                    // a failed AirPlay item never gets there: the place is kept for the way back (`streamFailed`)
                    guard self?.heldStart != nil else { return }          // the user has gone elsewhere meanwhile: that seek plays on
                    if ok || self?.servedPlayer?.player.currentItem?.status != .failed { self?.heldStart = nil }
                    guard let self, let backend, self.backend === backend, !self.startPaused else { return }
                    backend.play(rate: self.rate); self.wakeClock(); self.nowPlayingChanged()     // playing only now: Now Playing and StayAwake
                }
            } else if !startPaused {
                backend.play(rate: rate); wakeClock()
            } else {
                controls.setTime(0, playing: false)              // opened paused: show the first picture, ready for Play
                backend.seek(to: 0) { [weak self] _ in self?.wakeClock() }
            }
            if openingNotice { openingNotice = false; status.alphaValue = 0 }
            showControls()
            nowPlayingChanged()
            if let p = inheritedPlayer {                        // not taken (a file AVPlayer can't play): let the screen go
                inheritedPlayer = nil
                if (backend as? AVPlayerPlayback)?.player !== p { p.replaceCurrentItem(with: nil) }
            }
            inheritedSession?.end(); inheritedSession = nil         // the player that needed it has let go
            if let note { flash(status, note, width: 480) }
            if let mkv { airPlan = AirPlayPlan.plan(tracks: mkv.tracks, timecodeScale: mkv.timecodeScale) }
            syncAirPlayButton()
            // any other file: a look at its video, after the opening, then the button
            if airPlan == nil, airURL != nil, !(backend is AVPlayerPlayback) || airURL?.isFileURL == true { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, !self.tornDown, self.airPlan == nil else { return }
                self.findPlan { _ in self.syncAirPlayButton() }
            } }
            if let then = startAV { startAV = nil; DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.runAV(then) } }
            if let playAsset { Task { await loadAssetChapters(playAsset) } }
            screenshotAsset = playAsset
            syncAirPlayButton()                                 // the AirPlay button, now that the file is known to be one macOS can play
            // Subtitles first: a big Matroska file opened on a stretch has that stretch's cues at once.
            await loadCaptions(from: url, asset: playAsset)
            if let c = startCaption, !tornDown { selectCaption(c.flatMap { t in captionSources.firstIndex { $0.title == t } }); startCaption = nil
                if let t = startCaption2 { selectCaption2(captionSources.firstIndex { $0.title == t }) }; startCaption2 = nil }
            syncTVSubtitles()
            // Then the whole table, read in the background, takes over, and with it come every cue, the scrub engine
            // and the hover pictures.
            if let native = backend as? NativePlayback, let lz = native.stretches, !tornDown {
                followStretches(lz)
                if let (whole, wholeIndex) = await lz.full(), !tornDown, self.backend === native {
                    native.useWhole(wholeIndex, mkv: whole)
                    lz.unwatch()
                    // not on the main thread: its text may have to come off the slow disk again
                    let every = await withCheckedContinuation { c in stretchCaptions.async { c.resume(returning: whole.tracks.filter { $0.type == 17 }.map { ($0.number, CaptionParser.mkvTrack(whole, $0)) }) } }
                    if tornDown { return }
                    takeCaptions(every, whole: true)
                    whole.dropPlaybackPackets()
                    self.mkv = whole
                    newIndex = wholeIndex
                    syncTVSubtitles()
                }
            }
            // Build the frame index off the main thread; until it lands, seeks go straight to the backend.
            if newIndex == nil, let playAsset, !remote { newIndex = await MediaIndex(asset: playAsset) }
            if tornDown || (ProcessInfo.processInfo.environment["FFWD_NO_ENGINE"] ?? ProcessInfo.processInfo.environment["FLICK_NO_ENGINE"]) != nil { return }   // (the variable: diagnostics only)
            // issue 22: the scrub engine's pictures are the file's own, unturned (they flashed sideways during a drag); a turned file
            // seeks through AVPlayer as a web video does, and only its hover pictures come from the index, turned
            if let idx = newIndex, let turn {
                if !FFStill.isDolbyVision(idx.format) { previewSource = TurnedPreview(Thumbnailer(index: idx), turn) }
            } else if let idx = newIndex, let eng = ScrubEngine(index: idx) {
                eng.onFrame = { [weak self] px, d, exact in
                    self?.display(px)
                    if exact { DispatchQueue.main.async { self?.engineReached(d) } }
                }
                eng.onFail = { [weak self] d in DispatchQueue.main.async { self?.engineFailed(d) } }
                eng.setIdle(!(self.backend ?? backend).isPlaying)      // damaged frames may have swapped players meanwhile
                index = idx
                engine = eng
                // Dolby Vision: the hardware decoder's own pictures are its base layer without the RPU (profile 5 came out cyan
                // and green), so hover pictures come from FFmpeg, which applies it (DoviMapper)
                previewSource = FFStill.isDolbyVision(idx.format) ? FFThumbnailer(url: url) : Thumbnailer(index: idx)
            }
        }
    }

    /// `b` plays this view's video from now on; its end goes to the controls and the playlist.
    private func adopt(_ b: Playback) {
        b.onEnd = { [weak self] in self?.controls.setTime(self?.duration ?? 0, playing: false); self?.finished() }
        backend = b
        (b as? NativePlayback)?.ambientTap = ambientTap; (b as? FFPlayback)?.ambientTap = ambientTap
        if Library.made, let wc = window?.windowController as? PlayerWindowController { Library.shared.videoChanged(in: wc) }   // the Subtitles page follows the video
    }
    private func adopt(_ native: NativePlayback, index: MediaIndex, _ url: URL) {
        adopt(native)
        native.onDamaged = { [weak self, weak native] in if let native { self?.decodeDamaged(native, url) } }
        duration = index.duration
    }

    /// A file of the user's own with sound and no picture: what Edit Audio and Export Audio As… work on.
    var isSoundFile: Bool { soundArt.superlayer != nil && loadedURL?.isFileURL == true && !tornDown }
    /// The file's cover is up (not the waveform symbol).
    private(set) var hasAlbumArt = false
    /// Edit Audio… (⌘E) and Export Audio As… (⇧⌘E): the recorder's editor on a working copy of this file; this player pauses so the two don't sound together.
    func editAudio(export: Bool) {
        guard isSoundFile, let url = loadedURL else { flash(hud, export ? L("Export Audio As… is for audio files") : L("Edit Audio is for audio files"), width: 340); return }
        if playingOrResuming { togglePlay() }
        RecorderWindowController.edit(url, audioIndex: audioNames.count > 1 ? audioChoice : nil, export: export)
    }
    @objc func exportAudio(_ s: Any?) { editAudio(export: true) }
    /// Another video opened in its own window (Settings › General, the default): this one pauses; one still opening opens paused.
    func pauseForAnother() {
        if backend == nil, !tornDown { startPaused = true; return }
        if playingOrResuming { togglePlay() }
    }

    /// Sound-only files: the file's cover where the picture would be, and until it is read (or when there is none) a large
    /// dim waveform, so the window isn't just black.
    private func showSoundArt() {
        let config = NSImage.SymbolConfiguration(pointSize: 96, weight: .light)
            .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor(white: 1, alpha: 0.3)]))
        guard let img = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Audio")?.withSymbolConfiguration(config) else { return }
        let scale = window?.backingScaleFactor ?? 2
        var rect = NSRect(origin: .zero, size: img.size)
        soundArt.contents = img.cgImage(forProposedRect: &rect, context: nil, hints: [.ctm: AffineTransform(scale: scale)])
        soundArt.contentsScale = scale
        soundArt.contentsGravity = .center
        soundArt.frame = videoHost.bounds
        videoHost.addSublayer(soundArt)
        guard let url = loadedURL, url.isFileURL else { return }
        Task { @MainActor [weak self] in
            guard let art = await Task.detached(priority: .utility, operation: { await AlbumArt.image(url) }).value, let self, !self.tornDown, self.soundArt.superlayer != nil else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            self.soundArt.contents = art; self.soundArt.contentsGravity = .resizeAspect; self.soundArt.minificationFilter = .trilinear
            CATransaction.commit()
            self.hasAlbumArt = true
        }
    }
    /// The hover preview of a sound-only file played by FFWD's own output: the waveform around the pointer.
    private func previewSound(_ url: URL) {
        previewSource = AudioPeaks(url: url, audioIndex: startAudio)
        previewBubble.aspect = 3
        applySeekWave()
    }
    /// The seek bar as this file's waveform, or the plain bar again (`SeekWave.on(sound: isSoundFile)`; only a file with an `AudioPeaks`).
    private func applySeekWave() {
        guard !tornDown else { return }                          // a dead view must not start a read nobody stops
        // a video with sound too (owner, 2026-12-13): its sound is read once by a reader of its own, only while the setting is on
        if !(previewSource is AudioPeaks), videoPeaks == nil, SeekWave.on(sound: isSoundFile), canWave, let u = loadedURL { videoPeaks = makeVideoPeaks(u) }
        guard let peaks = (previewSource as? AudioPeaks) ?? videoPeaks else { return }
        let bar = controls.scrubber
        guard SeekWave.on(sound: isSoundFile), duration > 0 else { peaks.watch(nil); bar.wave = nil; return }
        bar.waveLength = max(1, Int(duration * AudioPeaks.perSecond)); bar.wave = bar.wave ?? []
        peaks.watch { [weak self, weak peaks] bins, done in
            guard let self, !self.tornDown, SeekWave.on(sound: isSoundFile), let peaks, self.videoPeaks === peaks || self.previewSource === peaks else { return }   // not a replaced reader's late figures
            self.controls.scrubber.wave = done && bins.isEmpty ? nil : bins            // no sound in it after all: the plain bar
        }
    }
    private var videoPeaks: AudioPeaks?, waveTried = false
    /// The waveform reader for a video's sound: of the track heard, never another (owner, 2026-12-13). With AVPlayer and
    /// several tracks its menu order need not be the file's, so the reader is given the playing track's own ID and shows
    /// nothing when FFmpeg finds no such track. Just after a switch the item still names the old track (`waveHold`):
    /// no reader until it names the new one (`tick` tries again).
    private var waveHold: Int32?
    private func makeVideoPeaks(_ u: URL) -> AudioPeaks? {
        if servedPlayer != nil { return AudioPeaks(url: u, audioIndex: chosenAudio) }          // the stream's track numbers aren't the file's
        guard let av = backend as? AVPlayerPlayback, audioNames.count > 1 else { return AudioPeaks(url: u, audioIndex: startAudio) }
        guard let id = av.audibleTrackID, id != waveHold else { return nil }
        waveHold = nil
        return AudioPeaks(url: u, audioIndex: nil, trackID: id)
    }
    /// A file of the user's own that is open; whether it has sound shows when the reading starts.
    private var canWave: Bool { !tornDown && (previewSource is AudioPeaks || (backend != nil && !isRemote && loadedURL != nil)) }
    /// ⌥-click on the seek bar and View › Waveform Seek Bar. One setting for audio files and videos with sound; not for web video.
    func toggleSeekWave() {
        guard canWave else { flash(hud, L("The waveform seek bar needs a file with sound"), width: 360); return }
        SeekWave.set(!SeekWave.on(sound: isSoundFile), sound: isSoundFile)
        flash(hud, SeekWave.on(sound: isSoundFile) ? L("Seek bar: Waveform") : L("Seek bar: Plain"))
    }

    /// Start the UI clock if it has stopped (playing began, the controls came back, a seek, a setting changed).
    private var inTick = false
    /// A paused clock ticks slowly, so a change made while paused (a seek, a step, a speed or caption change) restarts it: it
    /// ticks at once, and stays fast for a second so a seek that lands late is still painted promptly.
    private var fastUntil = 0.0
    private func wakeClock() {
        guard !inTick, !tornDown else { return }
        fastUntil = CACurrentMediaTime() + 1
        onPictureChanged?()
        if let c = clock, c.isValid {
            // playing, the pending tick is soon enough (as before); paused, it may be a slow one, and the change must show now
            guard backend?.isPlaying != true, c.fireDate.timeIntervalSinceNow > 0.04 else { return }
            c.invalidate()
        }
        tick()
    }

    /// UI clock. 30 Hz only while something on screen moves with it (visible controls, captions);
    /// otherwise 4 Hz, with timer tolerance so macOS can coalesce wakeups. Saves energy during playback.
    private func tick() {
        guard !tornDown else { clock = nil; return }          // a closed player never wakes again
        inTick = true; defer { inTick = false }
        applyVideoFit()                                       // a native player that woke from its suspend has a fresh layer
        // a web video has no size when it opens: taken once the stream says it, so Rotate and Aspect Ratio are not left dimmed
        if videoSize.width == 0, let av = backend as? AVPlayerPlayback, av.playingSize.width > 0 { videoSize = av.playingSize; videoPixelHeight = av.playingSize.height }
        if let h = waveHold, SeekWave.on(sound: isSoundFile), videoPeaks == nil, (backend as? AVPlayerPlayback)?.audibleTrackID.map({ $0 != h }) == true { applySeekWave() }   // the switched track is playing now
        if !waveTried, backend != nil, duration > 0 { waveTried = true; applySeekWave() }   // a video opened with the waveform seek bar on
        if CACurrentMediaTime() - lastSaved > 5, backend?.isPlaying == true { savePosition(now: false) }
        noteFrame()
        if target == nil || trimmed, let b = backend {
            let t = trimmed ? shownSeconds : seekShown ?? b.currentSeconds
            if controls.alphaValue > 0 { controls.setTime(t, playing: b.isPlaying || ffDrag?.resume == true) } else { controls.noteTime(t) }
            onClock?(t, rate, b.isPlaying)
            updateCaptions(t)
            if let a = abA, let e = abB, b.isPlaying {                                                       // A-B loop: back to A
                if t < e { abSeekPending = false }
                else if !abSeekPending || CACurrentMediaTime() - abSeekAt > 1.5 {             // without a frame index the seek leaves `target` nil: ask once, not every tick
                    abSeekPending = true; abSeekAt = CACurrentMediaTime()
                    seek(seconds: a, settleAfter: 0.05)
                }
            }
        }
        // paused, nothing moves with the clock (a change calls `wakeClock`), so the fast rate needs playback, a drag or a recent change
        let busy = backend?.isPlaying == true || dragging || ffDrag != nil || (target != nil && !trimmed) || CACurrentMediaTime() < fastUntil
        let fast = busy && (controls.alphaValue > 0 || !captionOverlay.isHidden || !captionOverlay2.isHidden || abB != nil)
        // paused, with the controls gone and nothing to follow: the clock stops (`wakeClock` starts it again)
        if controls.alphaValue == 0, abB == nil, backend != nil, backend?.isPlaying != true, target == nil || trimmed { clock = nil; return }      // a caption on screen needs no clock while paused: only a seek, a choice or a delay changes it, and each paints it itself
        let interval = fast ? 1.0 / 30 : 0.25
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in self?.tick() }
        timer.tolerance = interval * 0.25
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
    }

    /// The hardware decoder gave up on damaged frames: carry on from the same moment with FFmpeg, which
    /// conceals the damage and keeps the picture moving (the frame index and scrubbing stay as they are).
    private func decodeDamaged(_ native: NativePlayback, _ url: URL) {
        guard backend === native, !switchingToSoftware, !tornDown else { return }
        switchingToSoftware = true
        Task { @MainActor in
            defer { switchingToSoftware = false }
            guard let (v, a, _) = await Task.detached(operation: { [audioChoice] in FFPlayback.open(url, audioIndex: audioChoice) }).value,
                  backend === native, !tornDown else { return }
            // read now, not before the open: the sound kept playing, and the user may have paused meanwhile
            // still on its way to where it was left (the damage is right there): that place, and it plays as it would have
            let at = heldStart ?? native.currentSeconds, playing = native.isPlaying || heldStart != nil && !startPaused
            heldStart = nil
            let ff = FFPlayback(video: v, audio: a)
            ff.volume = native.volume; ff.isMuted = native.isMuted
            ff.setRate(rate)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            ff.layer.frame = videoHost.bounds
            videoHost.insertSublayer(ff.layer, above: native.layer)
            applyVideoFit()
            CATransaction.commit()
            ff.seek(to: at) { [weak self, weak ff, weak native] _ in
                guard let self, let ff, let native else { return }
                native.teardown()
                native.layer.removeFromSuperlayer()
                if playing && self.backend === ff { ff.play(rate: self.rate); self.wakeClock(); self.nowPlayingChanged() }
            }
            native.pause()
            adopt(ff)
            if audioDelay != 0, ff.supportsAudioDelay { ff.setAudioDelay(audioDelay) }          // the delay is per file: it goes with the sound
            infoTask?.cancel(); infoTask = nil             // the info panel names the decoder: read again
            if !infoPanel.isHidden { setInfo(true) }
            PlaybackProblems.add(String(format: "damaged frames at %.2f s: now FFmpeg", at))
        }
    }

    private func finished() {
        if loopOne, let b = backend {                      // Loop: this video again (also in a playlist), no resume point to forget
            let start = (abB != nil ? abA : nil) ?? 0
            b.seek(to: start) { [weak self, weak b] _ in
                guard let self, let b, self.backend === b, !self.tornDown else { return }
                b.play(rate: self.rate); self.wakeClock()
                self.controls.setTime(start, playing: true)
            }
            return
        }
        if let u = loadedURL { PlaybackMemory.forget(u) }
        onFinished?()
    }

    /// Remember where this video is (FFWD › Clear Playback Cache forgets).
    func savePosition(now: Bool = true) {
        guard pendingURL == nil, let url = loadedURL, let b = backend, duration > 0 else { return }
        lastSaved = CACurrentMediaTime()
        PlaybackMemory.save(url, at: heldStart ?? currentFrame.flatMap { index?.seconds($0) } ?? b.currentSeconds, duration: duration, now: now)
    }
    private var lastSaved = 0.0

    func teardown() {
        savePosition()
        tornDown = true; ffSwipeWork?.cancel()
        NowPlaying.shared.release(self)
        if Bundle.main.bundleIdentifier != nil { DispatchQueue.main.async { StayAwake.shared.update() } }   // after the window has gone
        infoTask?.cancel()
        engine?.stop()
        (previewSource as? AudioPeaks)?.stop(); videoPeaks?.stop()
        clock?.invalidate(); clock = nil
        prepStop.value = true; homeWork?.cancel(); homeWork = nil; stuckTimer?.invalidate(); stuckTimer = nil
        tvWork?.cancel(); tvWork = nil; tvFresh?.cancel(); tvFresh = nil; tvWatch?.invalidate(); tvWatch = nil
        if backend == nil, isRemote, let u = loadedURL { FFOpen.abort(u) }      // closed while still opening: its reader stops now
        backend?.teardown()
        if let p = inheritedPlayer { inheritedPlayer = nil; p.replaceCurrentItem(with: nil) }   // chosen while paused and never played
        startSession?.end(); startSession = nil; inheritedSession?.end(); inheritedSession = nil
        // a closed player holds nothing (owner, 2026-12-14: no memory, CPU or GPU with every window closed). AppKit may keep the
        // emptied view a while (the window's first responder, its key-view table), so let go of the file, decoders and pictures now.
        backend = nil; engine = nil; index = nil; mkv = nil; previewSource = nil; videoPeaks = nil; screenshotAsset = nil
        scrubLayer.sampleBufferRenderer.flush(removingDisplayedImage: true)
        videoHost.sublayers?.forEach { $0.removeFromSuperlayer() }
        soundArt.contents = nil
    }

    /// Runs on VideoToolbox's output thread: put the picture straight on the display layer.
    private let scrubVivid = VividRenderer(), scrubVividLock = NSLock()
    private func display(_ px: CVPixelBuffer) {
        let px = scrubVividLock.withLock { scrubVivid.process(px) }   // the engine's lanes can call from several threads
        ambientTap.offer(px)
        if fmtCache == nil || !CMVideoFormatDescriptionMatchesImageBuffer(fmtCache!, imageBuffer: px) {
            var f: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: px, formatDescriptionOut: &f)
            fmtCache = f
        }
        guard let fmt = fmtCache else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: px, formatDescription: fmt,
                                                 sampleTiming: &timing, sampleBufferOut: &sb)
        guard let sb else { return }
        if let a = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true) as? [NSMutableDictionary], let d = a.first {
            d[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        scrubLayer.sampleBufferRenderer.enqueue(sb)
    }

    // MARK: seeking

    private var currentFrame: Int? {
        guard let index else { return nil }
        return target ?? index.frame(at: backend?.currentSeconds ?? 0)
    }

    private func seek(toFrame d: Int, settleAfter delay: Double?) {
        guard let engine, let index else { return }
        settleGen &+= 1
        settleWork?.cancel()
        trimWork?.cancel(); pendingTrim = nil; trimmed = false
        if target == nil {
            resumeAfterSeek = playingOrResuming
            heldStart = nil                               // this seek replaces the first one
            backend?.pause()
            engine.setIdle(true)
        }
        // the backend shares the hardware decoder: never let a stale hand-back seek compete with the scrub engine
        backend?.cancelSeeks()
        pendingSettle = false
        target = d
        setScrubVisible(true)
        engine.seek(frame: d)
        controls.setTime(index.seconds(d), playing: resumeAfterSeek)
        updateCaptions(index.seconds(d))
        if let delay {
            let w = DispatchWorkItem { [weak self] in self?.settle() }
            settleWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
        }
    }

    private func engineReached(_ d: Int) {
        Trace.log("app reached \(d) target \(target ?? -1) trim \(pendingTrim ?? -1) settle \(pendingSettle)")
        exactShown = d
        if pendingTrim == d {
            pendingTrim = nil; trimmed = true
            backend?.suspend(); engine?.prefetch([])
        }
        guard pendingSettle, d == target else { return }
        pendingSettle = false
        settle()
    }

    /// The engine couldn't decode the frame it was asked for. Never leave the player waiting on it:
    /// an idle trim is abandoned (the backend still has its picture); a hand-off goes ahead and lets
    /// the backend seek to the exact frame itself.
    private func engineFailed(_ d: Int) {
        Trace.log("app engine failed \(d) target \(target ?? -1)")
        guard d == target else { return }
        if pendingTrim == d {
            pendingTrim = nil
            target = nil
            setScrubVisible(false)
        } else if pendingSettle {
            pendingSettle = false
            exactShown = d
            syncPlayer(d, gen: settleGen)
        }
    }

    /// The user stopped seeking: once the engine has the exact frame on screen, bring AVPlayer to the same
    /// frame and hand the screen back to it. Waiting keeps the two from fighting over the one hardware decoder.
    private func settle() {
        guard let d = target, index != nil else { return }
        if exactShown != d { pendingSettle = true; return }
        let g = settleGen
        if !resumeAfterSeek {
            // paused: give the user a beat to seek again before spending decoder time on AVPlayer
            let w = DispatchWorkItem { [weak self] in
                guard let self, g == self.settleGen, !self.tornDown else { return }
                self.syncPlayer(d, gen: g)
            }
            settleWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
        } else {
            syncPlayer(d, gen: g)
        }
    }

    private func syncPlayer(_ d: Int, gen g: Int, attempt: Int = 0) {
        guard let index else { return }
        Trace.log("app sync \(d) attempt \(attempt)")
        backend?.seek(to: index.middle(d)) { [weak self] ok in
            Trace.log("app sync done \(d) ok \(ok)")
            do {
                guard let self, g == self.settleGen, !self.tornDown else { return }
                // an interrupted seek with nothing newer behind it: try again rather than leave the
                // scrub picture up and the player stopped
                guard ok else {
                    if attempt < 3 { self.syncPlayer(d, gen: g, attempt: attempt + 1) }
                    return
                }
                self.target = nil
                if self.resumeAfterSeek {
                    self.engine?.prefetch([])
                    self.engine?.setIdle(false)
                    self.backend?.play(rate: self.rate); self.wakeClock()
                } else if self.engine != nil {
                    self.prefetchAround(index.seconds(d))
                    self.scheduleTrim()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    guard g == self.settleGen else { return }
                    CATransaction.begin(); CATransaction.setDisableActions(true)
                    self.scrubLayer.isHidden = true
                    self.scrubLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)   // free the last 4K picture
                    CATransaction.commit()
                }
            }
        }
    }

    /// A jump made before the video is up (chosen from the playlist while paused, or still opening), done as soon as it is: the place
    /// on the bar (nil: where it would have started) and seconds from there (owner 2026-12-22: "let me jump where I need to").
    private var wantedJump: (part: Double?, plus: Double)?
    private var began = false                              // the opening video has been sent to its first position
    /// Takes the jump when the video isn't up yet; false: it is, seek as usual. A video waiting for Play opens now, and stays paused.
    private func jumpEarly(to part: Double? = nil, by seconds: Double = 0) -> Bool {
        guard pendingURL != nil || (!began && loadedURL != nil && !openFailed && !tornDown) else { return false }
        wantedJump = part.map { ($0, 0) } ?? (wantedJump?.part, (wantedJump?.plus ?? 0) + seconds)
        if let u = pendingURL { pendingURL = nil; startPaused = true; status.alphaValue = 0; load(u) }
        return true
    }

    private func seek(seconds s: Double, settleAfter delay: Double?) {
        let s = duration > 0 ? max(0, min(duration - 0.001, s)) : max(0, s)
        wakeClock()
        nowPlayingSoon()
        if let index {
            seek(toFrame: index.frame(at: s), settleAfter: delay)
        } else {
            // until it lands the player's clock still reads the old place: the bar and captions stay on the clicked one, or quick
            // clicks on a big MKV still being read made the bar run back to the old place and forward again (a user, 2026-12-21)
            seekGen &+= 1; let g = seekGen
            seekShown = s; seekShownAt = CACurrentMediaTime()
            if heldStart != nil { heldStart = s }             // the first seek hadn't landed: this one plays on in its place
            backend?.seek(to: s) { [weak self] _ in DispatchQueue.main.async { guard let self else { return }; if g == self.seekGen { self.seekShown = nil; if self.heldStart != nil { self.heldStart = nil; if !self.startPaused { self.backend?.play(rate: self.rate) } } }; self.wakeClock() } }   // the clock may have stopped: paint the caption once the seek has landed
            controls.setTime(s, playing: backend?.isPlaying ?? false)
        }
    }

    /// A swipe in progress keeps its own target: each event moves on from where the last one aimed, not
    /// from the picture on screen (which lags while seeks land, so a swipe used to lose most of its travel).
    /// The controls stay up until it ends.
    private var swipeTarget: (seconds: Double, at: CFTimeInterval)?
    var scrollAxis: NSUserInterfaceLayoutOrientation?     // the direction a two-finger gesture started in

    /// The time of the picture on screen (the scrubbed frame while seeking, else the player's clock).
    private var shownSeconds: Double { currentFrame.flatMap { index?.seconds($0) } ?? seekShown ?? backend?.currentSeconds ?? 0 }
    /// Where a seek without the frame index is going, until it has landed (`seek(seconds:)`).
    private var seekShown: Double? { get { CACurrentMediaTime() - seekShownAt < 3 ? seekHeld : nil } set { seekHeld = newValue } }   // a seek that never reports back holds the bar 3 s at most
    private var seekHeld: Double?, seekShownAt = 0.0
    private var seekGen = 0
    /// Playing, or mid-seek with play to resume.
    /// Or on its way to where it starts, to play once there: a pause or a switch at that moment (AirPlay, the next video) counts too.
    private var playingOrResuming: Bool { ffDrag.map(\.resume) ?? (target != nil ? resumeAfterSeek : backend?.isPlaying == true || heldStart != nil && !startPaused) }
    private func setScrubVisible(_ on: Bool) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        scrubLayer.isHidden = !on
        CATransaction.commit()
    }
    /// Decode the frames a paused viewer most likely steps or skips to next.
    private func prefetchAround(_ s: Double) {
        guard let index, let engine else { return }
        engine.prefetch([s + 5, s - 5, s + 1, s - 1].filter { $0 >= 0 && $0 < index.duration }.map(index.frame(at:)))
    }

    private func swipe(_ by: Double) {
        if jumpEarly(by: by) { return }
        guard duration > 0 else { return }
        let now = CACurrentMediaTime()
        let from = swipeTarget.flatMap { now - $0.at < 0.4 ? $0.seconds : nil }
            ?? shownSeconds
        let t = max(0, min(duration - 0.001, from + by))
        swipeTarget = (t, now)
        showControls()
        // FFmpeg-played files frame through as a drag on the bar does (owner, 2026-12-11), not one exact seek per step
        if index == nil, !dragging, let ff = backend as? FFPlayback {
            ffScrub(ff, t)
            finishSwipe(after: 0.25)              // a mouse wheel has no lift: settle once the notches stop; a trackpad lift comes sooner
            return
        }
        seek(seconds: t, settleAfter: 0.25)
    }

    private var ffSwipeWork: DispatchWorkItem?
    private func finishSwipe(after delay: Double) {
        ffSwipeWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, !self.dragging else { return }
            self.swipeTarget = nil
            self.finishFFScrub()
        }
        ffSwipeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, delay), execute: w)
    }

    /// The fingers left the trackpad: hand the picture back to the player at once instead of after the 0.25 s a mouse wheel's notches need.
    private func endSwipe(after delay: Double) {
        if ffDrag != nil, !dragging { finishSwipe(after: delay); return }
        guard target != nil else { swipeTarget = nil; return }
        settleWork?.cancel()
        let go = { [weak self] in
            guard let self, self.target != nil else { return }
            self.swipeTarget = nil
            self.engine?.settle()
            self.settle()
        }
        if delay <= 0 { go(); return }
        let w = DispatchWorkItem(block: go)
        settleWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }

    private func skip(_ by: Double) {
        if jumpEarly(by: by) { return }
        seek(seconds: shownSeconds + by, settleAfter: 0.25)
    }

    private func stepFrame(_ n: Int) {
        guard pendingURL == nil else { return }
        if index == nil, let ff = backend as? FFPlayback { ff.step(n); wakeClock(); return }      // the step lands later: the clock stays fast a moment
        guard let d = currentFrame, let index else { return }
        seek(toFrame: index.step(d, by: n), settleAfter: 0.4)
        noteFrame(force: true)
    }

    private func beginDrag() {
        dragging = true
        engine?.warm()
        showControls()
    }

    private func seek(fraction f: Double) {
        if jumpEarly(to: f) { return }
        // no frame index: pictures from the player's own decoder (FFPlayback.scrub), the exact frame when let go
        if index == nil, dragging, let ff = backend as? FFPlayback, pendingURL == nil {
            ffScrub(ff, duration > 0 ? max(0, min(duration - 0.001, f * duration)) : 0)
            return
        }
        // a web video (AVPlayer, no index): paused for the drag, one quick seek in flight at a time, the exact spot when let go.
        // An exact seek per move soon after opening made AVPlayer drop to paused for good (owner, 2026-12-12, YouTube over HLS).
        if index == nil, dragging, let av = backend as? AVPlayerPlayback, duration > 0 {
            let t = max(0, min(duration - 0.001, f * duration))
            if ffDrag == nil { ffDrag = (t, av.isPlaying); av.pause() }
            ffDrag?.at = t
            av.scrub(to: t)
            wakeClock()
            controls.setTime(t, playing: ffDrag?.resume == true)
            updateCaptions(t)
            return
        }
        seek(seconds: f * duration, settleAfter: nil)
    }

    /// One live position on an FFmpeg-played file, from the bar or a sideways swipe: pictures from the player's own
    /// decoder as it goes (`FFPlayback.scrub`), the exact frame at `finishFFScrub`.
    private func ffScrub(_ ff: FFPlayback, _ s: Double) {
        if ffDrag == nil {
            ffDrag = (s, ff.isPlaying); ff.pause()           // playing on would decode ahead and could end the file mid-drag
            ff.onDragPicture = { [weak self] img in guard let self, self.ffDrag != nil, self.previewBubble.alphaValue > 0 else { return }; self.previewBubble.setPicture(img, key: 0) }
        }
        ffDrag?.at = s
        ff.scrub(to: s)
        wakeClock()
        controls.setTime(s, playing: ffDrag?.resume == true)
        updateCaptions(s)
    }

    /// Let go: the exact frame, then play again if it was playing.
    private func finishFFScrub() {
        guard let d = ffDrag else { return }
        ffDrag = nil
        backend?.seek(to: d.at) { [weak self, weak b = backend] _ in
            guard let self, let b, self.backend === b, !self.tornDown else { return }
            if d.resume, self.ffDrag == nil { b.play(rate: self.rate) }
            self.wakeClock()
        }
        nowPlayingSoon()
    }

    private func endDrag() {
        dragging = false
        swipeTarget = nil; ffSwipeWork?.cancel()          // a swipe's pending finish is this one
        finishFFScrub()
        engine?.settle()
        settle()
        scheduleHide()
    }

    // MARK: playback

    @objc func togglePlay() {
        Trace.log("app toggle target \(target ?? -1) playing \(backend?.isPlaying ?? false) exact \(exactShown)")
        trimWork?.cancel(); trimmed = false
        // an idle trim still waiting for its frame: the player was never let go, so play from where it is rather
        // than wait for the scrub decoder (which may never get there; see FrameEngine.chase)
        if let d = pendingTrim, d == target {
            Trace.log("app trim abandoned \(d)")
            settleGen &+= 1
            target = nil
            setScrubVisible(false)
        }
        pendingTrim = nil
        if let u = pendingURL {
            pendingURL = nil
            status.alphaValue = 0
            load(u)                                     // opens and plays
            return
        }
        if !began, loadedURL != nil, !openFailed {              // still opening: Play and Pause decide how it starts
            startPaused.toggle()
            controls.setTime(controls.time, playing: !startPaused)
            return
        }
        if ffDrag != nil {
            ffDrag?.resume.toggle()
        } else if target != nil {
            resumeAfterSeek.toggle()
            settleWork?.cancel()
            settle()
        } else if heldStart != nil {                             // the first seek is on its way: how it goes on once there
            startPaused = playingOrResuming
            if startPaused { backend?.pause() }
        } else if backend?.isPlaying == true {
            backend?.pause()
            engine?.setIdle(true)
            scheduleTrim()
            prefetchAround(backend?.currentSeconds ?? 0)
        } else {
            engine?.prefetch([])
            engine?.setIdle(false)
            backend?.play(rate: rate); wakeClock()
        }
        controls.setTime(controls.time, playing: playingOrResuming)
        // paused: the seek bar comes up for a second, then fades (owner 2026-12-21); the list and info stay as they are
        if isPlayingNow { scheduleHide() } else { showControls(paused: true); scheduleHide(after: 1); savePosition() }
        nowPlayingChanged()
    }

    private func setRate(_ r: Float) {
        rate = r
        UserDefaults.standard.set(r, forKey: "rate")
        backend?.setRate(r)
        controls.setRate(r)
        nowPlayingChanged()
        volumeBadge.hide()
        flash(hud, PlayerView.label(r), width: speedBadgeWidth(r))
        // AirPlay was opened but no TV chosen: FFWD's own player has every speed
        if r > 2, let av = servedPlayer, !onAirPlayScreen, !wasOnScreen, !av.wasExternal, let onHome { let s = homeState(av); onHome(s.at, s.playing, nil); return }
        if r > 2, let av = backend as? AVPlayerPlayback, av.maxRate > 0 { flash(status, av.served ? L("AirPlay plays at up to 2×") : L("Plays at 2× until the video is downloaded for faster speeds…"), width: 460) }
    }

    /// The speed badge keeps one width up to "0.25×", so it doesn't jump, and grows for longer ones: 10× and up were cut to "1…×"
    /// (owner 2026-12-22). 26 pt: the label's 8 pt sides, the text cell's own margins and room to spare.
    func speedBadgeWidth(_ r: Float) -> CGFloat {
        func w(_ t: String) -> CGFloat { ceil(NSAttributedString(string: t, attributes: [.font: hud.font!]).size().width) }
        return max(w("0.00×") + 14, w(Self.label(r)) + 26)
    }

    static func label(_ r: Float) -> String {
        r == r.rounded() ? String(format: "%.0f×", r) : String(format: "%g×", r)
    }

    /// The highest volume this video can really play at: a web stream can't pass 100% (AVFoundation runs no tap on HLS sound),
    /// so its controls stop there instead of showing a boost that does nothing (owner 2026-12-21)
    var volumeCap: Float { (backend as? AVPlayerPlayback)?.streamed == true ? 1 : Boost.maxVolume }
    private func changeVolume(_ by: Float) {
        guard let b = backend else { return }
        if onAirPlayScreen { flash(hud, L("Use the TV's volume on AirPlay")); return }
        if by > 0, volumeCap <= 1, b.volume >= 1 { flash(hud, L("Streams play at most at 100%")); return }
        // past 100% FFWD's own gain goes on (to 200%), never the Mac's volume
        // whole steps (keys, a wheel) land on whole percents; a trackpad's small steps (0.003) are kept as they are, or a slow swipe
        // would round away to nothing, except that crossing 100% stops there once (the detent between the system range and the boost)
        let old = b.volume, raw = max(0, min(volumeCap, old + by))
        b.volume = abs(by) >= 0.01 ? (raw * 100).rounded() / 100 : ((old - 1) * (raw - 1) < 0 ? 1 : raw)
        if by != 0, b.isMuted { b.isMuted = false }
        LastVolume.value = b.volume
        hud.alphaValue = 0
        volumeBadge.show(b.volume, muted: b.isMuted, cap: volumeCap, in: bounds)
        volumeBadge.frame = clearOfPanels(volumeBadge.frame)
        controls.setVolume(b.volume, muted: b.isMuted)
    }

    /// From the control-bar slider: the slider itself shows the level, so no badge.
    private func setVolume(_ v: Float) {
        guard let b = backend else { return }
        if onAirPlayScreen { controls.setVolume(b.volume, muted: b.isMuted); flash(hud, L("Use the TV's volume on AirPlay")); return }
        b.volume = max(0, min(volumeCap, v))
        LastVolume.value = b.volume
        if b.isMuted && v > 0 { b.isMuted = false }
        controls.setVolume(b.volume, muted: b.isMuted)
        scheduleHide()
    }

    // MARK: timeline preview

    private var hoverAt: Double?, hoverWave = false, pictureAspect: CGFloat = 16 / 9
    /// ⌥ pressed or let go while the pointer rests on the bar: the bubble changes at once.
    override func flagsChanged(with e: NSEvent) {
        if let f = hoverAt, !dragging, hoverWave != e.modifierFlags.contains(.option) { preview(at: f) }
        super.flagsChanged(with: e)
    }

    /// Hovering or dragging on the seek bar: the time there and the keyframe at or before it.
    private func preview(at f: Double?) {
        hoverAt = f
        guard let f, duration > 0, controls.alphaValue > 0 || dragging else { previewBubble.show(false); return }
        // ⌥ held over a video's bar: the sound around the pointer, as an audio file shows it (owner, 2026-12-13)
        let wave = !(previewSource is AudioPeaks) && !dragging && canWave && NSEvent.modifierFlags.contains(.option)
        if wave, videoPeaks == nil, let u = loadedURL { videoPeaks = makeVideoPeaks(u) }
        if wave != hoverWave {
            hoverWave = wave
            previewBubble.aspect = wave ? 3 : pictureAspect; previewBubble.setPicture(nil, key: -1)
        }
        if !wave { engine?.warm() }
        let t = f * duration
        previewBubble.setTime(ControlBar.fmt(t))
        let bar = convert(controls.scrubber.bounds, from: controls.scrubber)
        let w = PreviewBubble.width, h = previewBubble.height
        let cx = bar.minX + controls.scrubber.x(at: f)
        previewBubble.frame = NSRect(x: max(8, min(bounds.width - w - 8, cx - w / 2)), y: bar.maxY + 6, width: w, height: h)
        previewBubble.show(true)
        guard let th = wave ? videoPeaks : previewSource, ffDrag == nil else { return }      // an FFmpeg drag fills the bubble with its own pictures
        th.spacing = dragging ? 0.08 : 0          // leave the decoder to the main picture while dragging
        th.request(seconds: t) { [weak self] img, k in
            guard let self, self.previewBubble.alphaValue > 0, self.hoverWave == wave else { return }
            self.previewBubble.setPicture(img, key: k)
        }
    }

    @objc func faster() { setRate(Self.rates.first { $0 > rate + 0.001 } ?? Self.rates.last!) }
    @objc func slower() { setRate(Self.rates.last { $0 < rate - 0.001 } ?? Self.rates.first!) }

    // MARK: captions

    /// Embedded tracks (AVPlayer renders them, in the user's system caption style), Matroska text tracks,
    /// and subtitle files sitting next to the video. Turned on automatically when the user's Accessibility
    /// setting prefers captions.
    private func loadCaptions(from url: URL, asset: AVURLAsset?) async {
        var sources: [CaptionSource] = []
        legibleGroup = try? await asset?.loadMediaSelectionGroup(for: .legible)
        guard !tornDown else { return }
        (backend as? AVPlayerPlayback)?.legibleGroup = legibleGroup
        if let group = legibleGroup {
            sources += group.embeddedCaptions.map { .embedded($0) }
        }
        var own: [Int: Int] = [:]
        if let mkv {
            for t in mkv.tracks where t.type == 17 { own[t.number] = sources.count; sources.append(CaptionParser.mkvTrack(mkv, t)) }
        } else if servedPlayer != nil { sources += await CaptionParser.ownTexts(url) }      // an MP4's, which AVPlayer shows itself at home
        let sidecars: [(URL, CaptionSource)] = url.isFileURL == false ? [] : await Task.detached { CaptionParser.sidecars(for: url).compactMap { u in CaptionParser.load(u).map { (u, $0) } } }.value
        guard !tornDown else { return }
        // A file dropped (or found by C) while this was loading is already listed and may be showing: it keeps its
        // place and its index, and the video's own subtitles go after it.
        let early = captionSources
        let fresh = sidecars.filter { !knownSidecars.contains($0.0.path) }
        knownSidecars.formUnion(fresh.map { $0.0.path })
        sources += fresh.map { $0.1 }
        sidecarTitles.formUnion(fresh.map { $0.1.title })
        captionSources = early + sources
        mkvCaptions = own.mapValues { $0 + early.count }
        refreshCaptionButton()
        guard captionChoice == nil else { return }
        if let item = (backend as? AVPlayerPlayback)?.player.currentItem, let group = legibleGroup,
           let current = item.currentMediaSelection.selectedMediaOption(in: group),
           let i = sources.firstIndex(where: { if case .embedded(let o) = $0 { return o == current }; return false }) {
            captionChoice = early.count + i        // AVPlayer already applied the system caption preference
        } else if MACaptionAppearanceGetDisplayType(.user) == .alwaysOn || OpenPrefs.subtitles, let first = preferredCaption() {
            selectCaption(first)
        }
    }

    /// A big Matroska file plays from stretches until the whole of it is read: each stretch brings its own subtitle cues.
    private func followStretches(_ lz: MKVLazy) {
        lz.watch { [weak self, stretchCaptions] part in
            stretchCaptions.async {
                let parts = part.tracks.filter { $0.type == 17 }.map { ($0.number, CaptionParser.mkvTrack(part, $0)) }
                DispatchQueue.main.async { self?.takeCaptions(parts, whole: false) }
            }
        }
    }

    private func takeCaptions(_ parts: [(Int, CaptionSource)], whole: Bool) {
        if tornDown || (captionsWhole && !whole) { return }
        captionsWhole = whole
        for (number, source) in parts {
            guard let i = mkvCaptions[number], captionSources.indices.contains(i),
                  case .cues(let title, let old) = captionSources[i], case .cues(_, let new) = source else { continue }
            let cues = whole ? new : CaptionParser.merge(old, new)
            captionSources[i] = .cues(title: title, cues: cues)
            if captionChoice == i { captionOverlay.grow(cues); captionOverlay.update(time: shownSeconds) }
            if captionChoice2 == i { captionOverlay2.grow(cues); captionOverlay2.update(time: shownSeconds) }
        }
    }

    private func preferredCaption() -> Int? {
        let langs = (MACaptionAppearanceCopySelectedLanguages(.user).takeRetainedValue() as? [String] ?? []) + Locale.preferredLanguages
        let usable = orderedCaptions()
        for l in langs {
            let code = String(l.prefix(2))
            if let i = usable.first(where: { captionSources[$0].title.lowercased().contains(Locale.current.localizedString(forLanguageCode: code)?.lowercased() ?? "~") }) { return i }
        }
        return usable.first
    }

    /// The usable subtitles, the preferred kind first (Settings › General: files beside the video, or the video's own tracks).
    private func orderedCaptions() -> [Int] {
        let usable = captionSources.indices.filter { if case .unsupported = captionSources[$0] { return false }; return true }
        let side = usable.filter { sidecarTitles.contains(captionSources[$0].title) }, own = usable.filter { !sidecarTitles.contains(captionSources[$0].title) }
        return OpenPrefs.preferSidecars ? side + own : own + side
    }
    /// Subtitles › Next Subtitles (keyless since ⇧C became the second track): the next subtitle in that order, round and round (C still turns them off and on).
    func cycleSubtitles() {
        let order = orderedCaptions()
        guard !order.isEmpty else { flash(hud, noSubtitlesMessage); return }
        let next = captionChoice.flatMap { order.firstIndex(of: $0) }.map { order[($0 + 1) % order.count] } ?? order[0]
        captionIntent += 1
        selectCaption(next)
        flash(hud, String(format: L("Subtitles: %@"), captionSources[next].title))
    }

    private func updateCaptions(_ t: Double) { captionOverlay.update(time: t); captionOverlay2.update(time: t) }

    /// Whether a track can be the second one: text FFWD draws itself (AVPlayer's own captions are one at a time).
    private func canBeSecond(_ i: Int) -> Bool { if case .cues = captionSources[i] { return true }; return false }

    /// The second subtitle track (nil: none). Never the same track as the first.
    private func selectCaption2(_ i: Int?) {
        defer { if !tvFollows { syncTVSubtitles() } }
        captionOverlay2.set([])
        guard let i, captionSources.indices.contains(i), canBeSecond(i), i != captionChoice, case .cues(_, let cues) = captionSources[i] else { captionChoice2 = nil; needsLayout = true; refreshCaptionButton(); return }
        captionChoice2 = i; lastCaptionChoice2 = i; needsLayout = true
        captionOverlay2.set(cues)
        captionOverlay2.update(time: shownSeconds)
        refreshCaptionButton()
    }

    /// ⇧C: the second track off if on; else on (the last one, or the next text track in the ⇧C order that isn't the first's),
    /// turning the first on too when it was off.
    func toggleSecondSubtitles() {
        if captionChoice2 != nil { selectCaption2(nil); flash(hud, L("Second Subtitles Off")); return }
        if captionChoice == nil, let i = preferredCaption() { lastCaptionChoice2 = lastCaptionChoice2.flatMap { $0 == i ? nil : $0 }; selectCaption(i) }
        guard captionChoice != nil else { flash(hud, noSubtitlesMessage); return }
        if captionChoice2 != nil { flash(hud, String(format: L("Second subtitles: %@"), captionSources[captionChoice2!].title)); return }   // C's own restore brought it back
        let pick = [lastCaptionChoice2].compactMap { $0 }.filter { captionSources.indices.contains($0) } + orderedCaptions()
        guard let j = pick.first(where: { canBeSecond($0) && $0 != captionChoice }) else { flash(hud, L("No second subtitle track")); return }
        selectCaption2(j)
        flash(hud, String(format: L("Second subtitles: %@"), captionSources[j].title))
    }

    @objc func chooseCaption2(_ s: NSMenuItem) {
        if s.tag >= 0, captionChoice == nil { flash(hud, L("Turn subtitles on first")); return }
        selectCaption2(s.tag < 0 ? nil : s.tag)
        if s.tag < 0 { lastCaptionChoice2 = nil }
        flash(hud, captionChoice2.map { String(format: L("Second subtitles: %@"), captionSources[$0].title) } ?? L("Second Subtitles Off"))
    }

    /// The first track; off turns the second off too, and turning on from off brings the last second track back (C).
    private func selectCaption(_ i: Int?) {
        let wasOff = captionChoice == nil
        if let i, i == captionChoice2 { selectCaption2(nil) }      // the second can't show the first's track
        if i == nil, captionChoice2 != nil { captionOverlay2.set([]); captionChoice2 = nil }
        selectFirstCaption(i)
        if wasOff, captionChoice != nil, captionChoice2 == nil, let j = lastCaptionChoice2 { selectCaption2(j) }
    }

    private func selectFirstCaption(_ i: Int?) {
        defer { if !tvFollows { syncTVSubtitles() }; tellSubtitlesStay() }
        let item = (backend as? AVPlayerPlayback)?.player.currentItem
        let group = legibleGroup
        captionChoice = i
        defer { refreshCaptionButton() }
        captionOverlay.set([])
        if let group { item?.select(nil, in: group) }
        guard let i, captionSources.indices.contains(i) else { return }
        lastCaptionChoice = i
        switch captionSources[i] {
        case .embedded(let o): if let group { item?.select(o, in: group) }
        case .cues(_, let cues):
            captionOverlay.set(cues)
            updateCaptions(shownSeconds)
        case .unsupported: captionChoice = nil
        }
    }

    /// `extras`: Add Subtitle File… and the three size commands, for the subtitles button's menu. The menu bar's Subtitles
    /// submenu leaves them out: File and View already list them (owner, 2026-12-13: they showed twice).
    func fillSubtitlesMenu(_ menu: NSMenu, extras: Bool = true) {
        let off = menu.addItem(withTitle: L("Off"), action: #selector(chooseCaption(_:)), keyEquivalent: "")
        off.tag = -1
        off.state = captionChoice == nil ? .on : .off
        if !captionSources.isEmpty { menu.addItem(.separator()) }
        for (i, src) in captionSources.enumerated() {
            let it = menu.addItem(withTitle: src.title, action: #selector(chooseCaption(_:)), keyEquivalent: "")
            it.tag = i
            it.state = captionChoice == i ? .on : .off
            if case .unsupported = src { it.isEnabled = false; it.action = nil }
        }
        // the second track, for learning a language: text tracks only, never the first's own
        let seconds = captionSources.indices.filter { canBeSecond($0) }
        if seconds.count > 1 || (seconds.count == 1 && captionChoice != seconds[0]) {
            menu.addItem(.separator())
            menu.addItem(NSMenuItem.sectionHeader(title: L("Second Subtitles")))
            let none = menu.addItem(withTitle: L("Off"), action: #selector(chooseCaption2(_:)), keyEquivalent: "")
            none.tag = -1; none.state = captionChoice2 == nil ? .on : .off
            for i in seconds {
                let it = menu.addItem(withTitle: captionSources[i].title, action: #selector(chooseCaption2(_:)), keyEquivalent: "")
                it.tag = i; it.state = captionChoice2 == i ? .on : .off
                if i == captionChoice || captionChoice == nil { it.isEnabled = false; it.action = nil }
            }
        }
        guard extras else { return }
        menu.addItem(.separator())
        menu.addItem(withTitle: L("Add Subtitle File…"), action: #selector(addSubtitleFile(_:)), keyEquivalent: "")
        if OpenSubtitles.enabled { menu.addItem(withTitle: L("Search Online Subtitles…"), action: #selector(searchOnlineSubtitles(_:)), keyEquivalent: "") }
        menu.addItem(.separator())
        menu.addItem(withTitle: L("Larger Subtitles"), action: #selector(largerSubtitles(_:)), keyEquivalent: "").isEnabled = SubtitleSize.scale < SubtitleSize.steps.last!
        menu.addItem(withTitle: L("Smaller Subtitles"), action: #selector(smallerSubtitles(_:)), keyEquivalent: "").isEnabled = SubtitleSize.scale > SubtitleSize.steps.first!
        menu.addItem(withTitle: L("Default Subtitle Size"), action: #selector(defaultSubtitleSize(_:)), keyEquivalent: "").isEnabled = SubtitleSize.scale != 1
    }

    private func announceSubtitleSize() {
        if onAirPlayScreen, servedPlayer?.streamText != nil { flash(status, L("The TV sets the size of its subtitles"), width: 440) }
        flash(hud, String(format: L("Subtitle size %d%%"), Int((SubtitleSize.scale * 100).rounded())))
    }
    @objc func searchOnlineSubtitles(_ s: Any?) { searchOnline() }
    @objc func largerSubtitles(_ s: Any?) { if SubtitleSize.step(1) { announceSubtitleSize() } else { flash(hud, L("Subtitles are at their largest")) } }
    @objc func smallerSubtitles(_ s: Any?) { if SubtitleSize.step(-1) { announceSubtitleSize() } else { flash(hud, L("Subtitles are at their smallest")) } }
    @objc func defaultSubtitleSize(_ s: Any?) { SubtitleSize.scale = 1; announceSubtitleSize() }

    @objc func chooseCaption(_ s: NSMenuItem) {
        captionIntent += 1
        selectCaption(s.tag < 0 ? nil : s.tag)
        flash(hud, captionChoice.map { String(format: L("Subtitles: %@"), captionSources[$0].title) } ?? L("Subtitles Off"))
    }

    /// Said when nothing can be turned on: a file whose only subtitles are in a format FFWD can't draw says so (a user read
    /// "No Subtitles Found" beside an info panel listing ten PGS tracks, 2026-12-12)
    private var noSubtitlesMessage: String {
        captionSources.contains { if case .unsupported = $0 { return true }; return false }
            ? L("These subtitles are in a format FFWD can't show yet") : L("No Subtitles Found")
    }
    private var hasUsableCaption: Bool { captionSources.contains { if case .unsupported = $0 { return false }; return true } }

    /// Looks again in the video's folder (and its Subs folder) for subtitle files that weren't there when it opened
    /// or that failed to read then, and hands `then` the index of the first one added (nil: nothing new). One look
    /// at a time, marked before the work starts so a second key press can't start another.
    private func lookForSidecars(_ then: @escaping (Int?) -> Void) {
        guard let url = loadedURL, url.isFileURL, !tornDown, !scanningSidecars else { then(nil); return }
        scanningSidecars = true
        let known = knownSidecars
        Task { @MainActor in
            let found: [(URL, CaptionSource)] = await Task.detached {
                CaptionParser.sidecars(for: url).filter { !known.contains($0.path) }.compactMap { u in CaptionParser.load(u).map { (u, $0) } }
            }.value
            scanningSidecars = false
            guard !tornDown, loadedURL == url else { return }
            let new = found.filter { !knownSidecars.contains($0.0.path) }          // not dropped on the video meanwhile
            let first = new.isEmpty ? nil : captionSources.count
            for (u, src) in new { knownSidecars.insert(u.path); captionSources.append(src); sidecarTitles.insert(src.title) }
            refreshCaptionButton()
            then(first)
        }
    }

    /// C and the Subtitles command: off if on. Otherwise on, after a quick look in the folder for files that
    /// appeared since the video opened (a new file wins over the old choice). A second press while that look is
    /// still under way is not a new look; if the user chose something else meanwhile, the look only adds files.
    @objc func toggleSubtitles(_ s: Any?) {
        if captionChoice != nil { captionIntent += 1; selectCaption(nil); flash(hud, L("Subtitles Off")); return }
        guard !scanningSidecars else { return }
        captionIntent += 1
        let intent = captionIntent
        let had = hasUsableCaption
        if had, let i = captionSources.indices.contains(lastCaptionChoice) ? lastCaptionChoice : preferredCaption() {
            selectCaption(i); flash(hud, captionChoice == nil ? L("No Subtitles") : L("Subtitles On"))      // at once; the look goes on behind it
        } else { flash(hud, L("Looking for subtitles…")) }
        lookForSidecars { [weak self] first in
            guard let self, intent == self.captionIntent else { return }
            if let first { self.selectCaption(first); self.flash(self.hud, L("Subtitles On")) }
            else if !had {
                if let i = self.preferredCaption() { self.selectCaption(i); self.flash(self.hud, L("Subtitles On")) } else { self.flash(self.hud, self.noSubtitlesMessage) }
            }
        }
    }

    /// The captions button: with nothing listed, look in the folder first and only then offer the menu.
    private func captionsTapped(_ v: NSView) {
        guard !hasUsableCaption, !scanningSidecars else { showSubtitlesMenu(from: v); return }
        captionIntent += 1
        let intent = captionIntent
        lookForSidecars { [weak self] first in
            guard let self, intent == self.captionIntent else { return }
            if let first { self.selectCaption(first); self.flash(self.hud, L("Subtitles On")) } else { self.showSubtitlesMenu(from: v) }
        }
    }

    /// Subtitle files dropped on the video or chosen in the panel: loaded and shown from the current moment on,
    /// whether it is playing or paused.
    /// Subtitles › Search Online Subtitles…: the Library panel's Subtitles page, for this player. No account needed (see OpenSubtitles).
    func searchOnline() {
        guard OpenSubtitles.enabled, loadedURL != nil, backend != nil, let wc = window?.windowController as? PlayerWindowController else { return }
        Library.shared.showSubtitles(for: wc)
    }

    func addSubtitleFiles(_ urls: [URL]) {
        guard backend != nil else { return }
        var first: Int?
        for u in urls {
            guard let src = CaptionParser.load(u) else { flash(hud, String(format: L("Can't read %@"), u.lastPathComponent)); continue }
            knownSidecars.insert(u.path)
            sidecarTitles.insert(src.title)
            if let i = captionSources.firstIndex(where: { $0.title == src.title }) { captionSources[i] = src; first = first ?? i }
            else { captionSources.append(src); first = first ?? captionSources.count - 1 }
        }
        if let first { captionIntent += 1; selectCaption(first); flash(hud, L("Subtitles On")) }
    }

    private static let subtitlePanel = NSOpenPanel()
    @objc func addSubtitleFile(_ s: Any?) {
        guard let w = window else { return }
        let p = PlayerView.subtitlePanel                    // kept, like the app's other panels (see `mediaPanel`)
        p.allowedContentTypes = CaptionParser.sidecarExtensions.compactMap { UTType(filenameExtension: $0) }
        p.allowsOtherFileTypes = true
        p.allowsMultipleSelection = true
        p.message = "Choose a subtitle file (SRT, WebVTT or ASS)"
        p.beginSheetModal(for: w) { [weak self] r in
            guard let self, r == .OK else { return }
            self.addSubtitleFiles(p.urls)
        }
    }

    // MARK: audio tracks, chapters, delays, screenshots (0.4.0)

    private var screenshotAsset: AVURLAsset?

    /// A track of the audio menu. AVPlayer switches live; every other backend reopens the video where it is.
    func selectAudioTrack(_ i: Int) {
        guard audioNames.indices.contains(i), i != pickedAudio ?? audioChoice, let b = backend else { return }
        if let av = servedPlayer {                          // the stream again with that track, the TV kept
            pickedAudio = i
            if mending { mend(av); return }
            prepareStream(audio: i, failed: { [weak self] why in
                self?.pickedAudio = nil
                if let self, let why { self.flash(self.status, why, width: 460) }
            }) { [weak self] s in
                self?.pickedAudio = nil
                guard s.stream.chosen == i else { s.end(); self?.flash(self!.hud, L("AirPlay can't send this audio track")); return }
                self?.onStreamAudio?(i, s)
            }
            return
        }
        if let av = b as? AVPlayerPlayback, let g = av.audibleGroup, g.options.indices.contains(i) {
            let before = av.audibleTrackID
            av.selectAudible(g.options[i])
            audioChoice = i; startAudio = i
            // the waveform follows the track heard: the old one goes now, the new one comes when the item names the new track
            if let old = videoPeaks { old.watch(nil); old.stop(); videoPeaks = nil; controls.scrubber.wave = nil }
            waveHold = before; hoverWave = false
        } else { onReopen?(i); return }
        flash(hud, audioNames[i])
    }
    @objc func chooseAudio(_ s: NSMenuItem) { selectAudioTrack(s.tag) }
    private func cycleAudio() {
        guard audioNames.count > 1 else { flash(hud, L("No other audio track")); return }
        selectAudioTrack((audioChoice + 1) % audioNames.count)
    }
    func fillAudioMenu(_ menu: NSMenu) {
        guard !audioNames.isEmpty else { menu.addItem(withTitle: L("Only One Audio Track"), action: nil, keyEquivalent: "").isEnabled = false; return }
        for (i, n) in audioNames.enumerated() {
            let it = menu.addItem(withTitle: n, action: #selector(chooseAudio(_:)), keyEquivalent: "")
            it.tag = i
            it.state = i == audioChoice ? .on : .off
        }
    }

    /// For the reopen: where the video is and whether it plays.
    var reopenCaption2: String? { captionChoice2.flatMap { captionSources.indices.contains($0) ? captionSources[$0].title : nil } }
    var reopenState: (at: Double, playing: Bool, caption: String?) { (heldStart ?? shownSeconds, isPlayingNow, captionChoice.flatMap { captionSources.indices.contains($0) ? captionSources[$0].title : nil }) }
    /// What a new view for the same window keeps: the pins stay until the user unpins, hides or closes (CLAUDE.md), and the A-B
    /// loop stays when it is the same file again (an audio-track change), not for another video.
    func carry(from old: PlayerView, loop: Bool) {
        controlsPinned = old.controlsPinned; infoPinned = old.infoPinned
        infoPanel.rows = old.infoPanel.rows; infoPanel.pin = old.infoPanel.pin                   // a pinned section or row stays as it was on the next video (owner 2026-12-20)
        if loop { airConvert = old.airConvert; airSmall = old.airSmall }
        if loop { abA = old.abA; abB = old.abB; aspect = old.aspect; quarter = old.quarter; turnBase = old.turnBase; flipH = old.flipH; flipV = old.flipV }      // reopened: the same video, so the same picture shape
    }

    private func applyChapterMarks() {
        controls.scrubber.marks = duration > 0 ? chapters.map { $0.start / duration }.filter { $0 > 0.002 && $0 < 0.998 } : []
    }

    /// Chapters of an AVFoundation file (MP4/MOV chapter tracks, HLS), read once playing.
    private func loadAssetChapters(_ asset: AVURLAsset) async {
        guard chapters.isEmpty else { return }
        var out: [Chapter] = []
        if let locales = try? await asset.load(.availableChapterLocales), !locales.isEmpty,
           let groups = try? await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: Locale.preferredLanguages) {
            for g in groups.prefix(10_000) {
                let t = g.timeRange.start.seconds
                guard t.isFinite, t >= 0 else { continue }
                var title = ""
                if let item = g.items.first(where: { $0.identifier == .commonIdentifierTitle }) { title = (try? await item.load(.stringValue)) ?? "" }
                out.append(Chapter(start: t, title: title))
            }
        }
        // AVFoundation reads QuickTime chapter tracks only; MP4's Nero "chpl" list is FFmpeg's to read (the header, no probing)
        if out.isEmpty, asset.url.isFileURL {
            let u = asset.url
            out = await Task.detached(priority: .utility) { FFDemux.chapters(of: u) }.value
        }
        guard !tornDown, !out.isEmpty, chapters.isEmpty else { return }
        chapters = out.sorted { $0.start < $1.start }
        applyChapterMarks()
    }

    private func goToChapter(next: Bool) {
        guard !chapters.isEmpty else { flash(hud, L("No chapters")); return }
        let now = shownSeconds
        guard let t = next ? Chapters.next(chapters, after: now) : Chapters.previous(chapters, before: now) else { if next { flash(hud, L("Last chapter")) }; return }
        seek(seconds: t, settleAfter: 0.25)
        if let i = Chapters.index(chapters, at: t) { flash(hud, Chapters.title(chapters, i)) }
    }
    @objc func chooseChapter(_ s: NSMenuItem) {
        guard chapters.indices.contains(s.tag) else { return }
        seek(seconds: chapters[s.tag].start, settleAfter: 0.25)
        flash(hud, Chapters.title(chapters, s.tag))
    }
    func fillChaptersMenu(_ menu: NSMenu) {
        guard !chapters.isEmpty else { menu.addItem(withTitle: L("No Chapters"), action: nil, keyEquivalent: "").isEnabled = false; return }
        let cur = Chapters.index(chapters, at: shownSeconds)
        for (i, c) in chapters.enumerated() {
            let it = menu.addItem(withTitle: "\(Chapters.title(chapters, i))  (\(ControlBar.fmt(c.start)))", action: #selector(chooseChapter(_:)), keyEquivalent: "")
            it.tag = i
            it.state = i == cur ? .on : .off
        }
    }

    // MARK: loop, A-B loop, Picture in Picture, AirPlay (0.4.1)

    func toggleLoop() {
        loopOne.toggle()
        UserDefaults.standard.set(loopOne, forKey: "loop")
        flash(hud, L(loopOne ? "Loop On" : "Loop Off"))
    }

    /// A-B loop in three presses: sets A, sets B (and loops between them), clears both.
    func toggleABLoop() {
        guard backend != nil else { return }
        let t = shownSeconds
        if abA == nil { abA = t; flash(hud, String(format: L("Loop start (A) set at %@"), ControlBar.fmt(t))) }
        else if abB == nil {
            guard t > abA! + 0.2 else { flash(hud, L("Loop end (B) must come after A")); return }
            abB = t
            flash(hud, String(format: L("Looping %@"), ControlBar.fmt(abA!) + " – " + ControlBar.fmt(t)))
        } else { abA = nil; abB = nil; flash(hud, L("A-B Loop Off")) }
    }
    var abLoopTitle: String { abA == nil ? L("Set Loop Start (A)") : abB == nil ? L("Set Loop End (B)") : L("Clear A-B Loop") }

    /// A file AVFoundation can play. Picture in Picture and AirPlay belong to AVPlayer, so FFWD's own player
    /// (native MP4, Matroska, FFmpeg) hands the file over to it where it can.
    private func avCapable() -> Bool { screenshotAsset != nil }

    /// Picture in Picture is the player window itself, made small and kept above every app and Space (`PlayerWindowController.togglePiP`),
    /// so every backend, gesture and key works as in the window. A video with no picture has nothing to float.
    func togglePiP() {
        if !inPiP { guard backend != nil, !tornDown, soundArt.superlayer == nil else { flash(hud, L("Only a video with a picture can be pinned")); return } }
        onTogglePiP?()
    }
    func note(_ text: String) { flash(hud, text) }

    /// The button, the menu bar and the key: a menu of names, one click each (owner, 2026-12-22: no checkboxes, no added layers).
    /// macOS makes the first connection to a TV only from its own list, which another process draws, so an app can't restyle it, read
    /// it or pick in it. After that the player that connected is kept (`AirPlayReturn`) and a name is enough.
    /// ⌥: the macOS list, for a Mac or a speaker.
    func showAirPlay() {
        guard backend != nil else { return }
        if isRemote && !ffAddress || NSApp.currentEvent?.modifierFlags.contains(.option) == true && NSApp.currentEvent?.type != .keyDown { goAV(.airPlay); return }
        if Self.noSystemUI, AirPlayScreens.forTest == nil { goAV(.airPlay); return }
        guard !lookingForTV else { return }
        lookingForTV = true
        let slow = DispatchWorkItem { [weak self] in self.map { $0.flash($0.status, L("Looking for a TV…"), hold: true) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: slow)      // most answer sooner: no flicker
        let known = onAirPlayScreen || !AirPlayReturn.names.isEmpty
        AirPlayScreens.look(atMost: known ? 0.6 : 2) { [weak self] found in
            guard let self else { return }
            slow.cancel(); self.lookingForTV = false
            guard !self.tornDown, self.backend != nil else { return }
            self.status.alphaValue = 0
            // nil: not allowed to look. One TV, never used: its name is in the macOS list, so that opens at once
            guard found != nil || known else { self.goAV(.airPlay); return }
            if !known, found!.count == 1 { self.airPlayTo(found![0]); return }
            let items = self.airPlayItems(found ?? [])
            self.popAirPlay(items.isEmpty ? self.noTVItems() : items)
        }
    }
    /// Where the video can go from here; where it is now, the button says.
    func airPlayItems(_ found: [String]) -> [NSMenuItem] {
        let now = airPlayName
        var items: [NSMenuItem] = []
        if onAirPlayScreen { items.append(NSMenuItem(title: L("This Mac"), action: #selector(airPlayHome), keyEquivalent: "")) }
        for n in Set(found + AirPlayReturn.names).subtracting([now ?? ""]).sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            let i = NSMenuItem(title: n, action: #selector(airPlayPick(_:)), keyEquivalent: "")
            i.representedObject = n; items.append(i)
        }
        items.forEach { $0.target = self }
        return items
    }
    @objc private func airPlayPick(_ i: NSMenuItem) { if let n = i.representedObject as? String { airPlayTo(n) } }
    private func airPlayTo(_ name: String) {
        if AirPlayReturn.names.contains(name) { goAV(.back(name)) } else { AirPlayReturn.expected = name; goAV(.airPlay) }
    }
    /// The TV this video is on, as far as FFWD can know: the name picked, or the only one around.
    var airPlayName: String? { onAirPlayScreen ? (backend as? AVPlayerPlayback).flatMap { AirPlayReturn.name(of: $0.player) } : nil }
    private func popAirPlay(_ items: [NSMenuItem]) {
        showControls()
        let m = NSMenu()
        m.autoenablesItems = false
        items.forEach { m.addItem($0) }
        guard !Self.noSystemUI else { return }
        let v = controls.airPlayAnchor
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: v.bounds.maxY + 4), in: v)
        scheduleHide()
    }
    @objc private func airPlayHome() {
        guard let av = backend as? AVPlayerPlayback, onAirPlayScreen else { return }
        let s = homeState(av)
        onHome?(s.at, s.playing, nil)
    }
    private var lookingForTV = false
    func noTVItems() -> [NSMenuItem] {
        let none = NSMenuItem(title: L("No TV Found on This Network"), action: nil, keyEquivalent: "")
        none.isEnabled = false
        let again = NSMenuItem(title: L("Look Again"), action: #selector(airPlayLook), keyEquivalent: "")
        let all = NSMenuItem(title: L("Show All AirPlay Devices…"), action: #selector(airPlayList), keyEquivalent: "")
        again.target = self; all.target = self
        return [none, .separator(), again, all]
    }
    @objc private func airPlayLook() { showAirPlay() }
    @objc private func airPlayList() { AirPlayReturn.expected = nil; goAV(.airPlay) }
    private func goAV(_ then: AVThen) {
        // back to the TV needs the player that was there, so a video AVPlayer has already is reopened on it
        if let av = backend as? AVPlayerPlayback, then == .airPlay || onReopenAV == nil {
            // AVPlayer plays more on the Mac than a TV does (AV1 or ProRes with subtitles in the file, a turned video)
            guard onReopenAV != nil, !av.served, !onAirPlayScreen, airURL?.isFileURL == true else { runAV(.airPlay); return }
            findPlan { [weak self] plan in
                guard let self, self.backend === av else { return }
                self.syncAirPlayButton()
                switch plan {
                case .no(let why): self.flash(self.status, why, width: 480)
                case .copy, .convert: self.prepareStream(audio: self.chosenAudio) { [weak self] s in self?.onReopenAV?(then, s) }
                case .system: self.runAV(.airPlay)
                }
            }
            return
        }
        if onReopenAV != nil, airURL != nil, !(backend is AVPlayerPlayback) || airPlan != nil {
            findPlan { [weak self] plan in
                guard let self else { return }
                self.syncAirPlayButton()
                switch plan {
                case .no(let why): self.flash(self.status, why, width: 480)
                case .copy, .convert: self.prepareStream(audio: self.chosenAudio) { [weak self] s in self?.onReopenAV?(then, s) }
                case .system: self.handOver(then)
                }
            }
            return
        }
        handOver(then)
    }
    private func handOver(_ then: AVThen) {
        guard avCapable() || backend is AVPlayerPlayback, !isRemote else { flash(hud, L("This file can't be sent with AirPlay")); return }
        flash(hud, L("Switching to the system player…"))
        onReopenAV?(then, nil)
    }
    private func runAV(_ then: AVThen) {
        guard let av = backend as? AVPlayerPlayback, !tornDown else { return }
        showControls()
        guard case .back(let name) = then else { if !Self.noSystemUI { controls.airPlay.clickButton() }; return }
        DispatchQueue.main.asyncAfter(deadline: .now() + AirPlayReturn.patience) { [weak self, weak av] in
            guard let self, let av, self.backend as? AVPlayerPlayback === av, !self.tornDown else { return }
            Trace.log("airplay straight back: \(self.onAirPlayScreen ? "worked" : "no screen")")
            guard !self.onAirPlayScreen else { return }
            AirPlayReturn.expected = name                   // connects anew, through the macOS list
            self.homeWork?.cancel(); self.homeWork = nil    // not while someone chooses in it
            if !Self.noSystemUI { self.controls.airPlay.clickButton() }
        }
    }
    /// The route picker belongs on the bar only while AVPlayer plays the file.
    /// Any other file macOS can play shows a plain AirPlay button that hands the file over first.
    func syncAirPlayButton() {
        controls.setVolumeOnAirPlay(onAirPlayScreen)
        if onAirPlayScreen, let p = (backend as? AVPlayerPlayback)?.player { AirPlayReturn.on(p) }
        controls.setAirPlay(onTV: onAirPlayScreen, name: airPlayName, player: (backend as? AVPlayerPlayback)?.player, available: backend != nil && canAirPlay)
    }
    private var canAirPlay: Bool {
        switch airPlan {
        case .copy, .convert: return onReopenAV != nil && airURL != nil
        case .no: return false
        case .system, nil: return avCapable() && !isRemote
        }
    }

    private static func delayText(_ d: Double) -> String { d == 0 ? "0 s" : String(format: "%+.1f s", d) }

    /// `by` nil resets. Kept per file.
    private func changeAudioDelay(_ by: Double?) {
        guard let b = backend else { return }
        guard b.supportsAudioDelay else { flash(hud, L("Audio delay isn't available for this file")); return }
        audioDelay = by.map { (max(-10, min(10, audioDelay + $0)) * 1000).rounded() / 1000 } ?? 0
        b.setAudioDelay(audioDelay)
        if let u = loadedURL { PlaybackMemory.saveDelays(u, audio: audioDelay, subtitle: subtitleDelay) }
        flash(hud, String(format: L("Audio delay %@"), Self.delayText(audioDelay)))
    }
    private func changeSubtitleDelay(_ by: Double?) {
        guard backend != nil else { return }
        guard captionChoice != nil else { flash(hud, L("Turn subtitles on first")); return }
        if let c = captionChoice, captionSources.indices.contains(c), case .embedded = captionSources[c] {
            flash(hud, L("Built-in captions can't be delayed")); return
        }
        subtitleDelay = by.map { (max(-60, min(60, subtitleDelay + $0)) * 1000).rounded() / 1000 } ?? 0
        captionOverlay.delay = subtitleDelay; captionOverlay2.delay = subtitleDelay
        updateCaptions(shownSeconds)
        syncTVSubtitles(after: 0.25)
        if let u = loadedURL { PlaybackMemory.saveDelays(u, audio: audioDelay, subtitle: subtitleDelay) }
        flash(hud, String(format: L("Subtitle delay %@"), Self.delayText(subtitleDelay)))
    }

    private static let videoSavePanel = NSSavePanel()       // kept, like the app's other panels (see `mediaPanel`)
    private static let saveFormat = SaveFormatView()
    /// File › Save Video As… (owner 2026-12-13). Same as original: a web video's saved copy moves out of the cache to the place
    /// chosen (still downloading: the place is asked now and the file put there when it is ready); a file on disk is copied.
    /// Or H.265 in an MP4: by the Mac's own encoder, or by the user's HandBrake when it is installed (`ConvertJob`).
    func saveWebVideo() {
        guard let url = loadedURL, let w = window, url.isFileURL || webPage != nil else { flash(hud, L("This video can't be saved: it plays straight from its address"), width: 440); return }
        let page = webPage, have = page.flatMap { WebCache.saved($0) }
        if page != nil, have == nil, !(WebCache.enabled && YTDLP.executable != nil) {
            flash(hud, L("Turn on downloading web videos in Settings › General to save this one"), width: 480); return
        }
        let local = page == nil ? url : nil                         // a file of the user's own: never moved, only copied or converted
        let title = have?.title ?? (page != nil ? (cacheTitle.isEmpty ? resolvedTitle ?? "" : cacheTitle) : url.deletingPathExtension().lastPathComponent)
        let srcExt = local?.pathExtension.lowercased() ?? "mp4"
        Task { @MainActor [weak self] in
            // the Mac's own encoder reads what AVFoundation reads (a saved web video is always an MP4)
            let fast = local == nil ? true : ((try? await AVURLAsset(url: url).load(.isPlayable)) == true)
            let sound = local == nil && have == nil ? true : await Task.detached { FFDemux.hasSound(have?.file ?? url) }.value
            guard let self, !self.tornDown || page != nil else { return }
            let p = Self.videoSavePanel, f = Self.saveFormat
            f.hasPicture = !self.isSoundFile; f.sourceExtension = srcExt; f.fastPossible = fast; f.hasSound = sound
            let base = WebCache.fileName(title)
            func name(_ k: ConvertPrefs.Kind) {
                let ext = k.ext(srcExt)
                let stem = (p.nameFieldStringValue as NSString).deletingPathExtension
                p.allowedContentTypes = UTType(filenameExtension: ext).map { [$0] } ?? []
                p.nameFieldStringValue = (stem.isEmpty ? base : stem) + "." + ext
            }
            p.canCreateDirectories = true; p.accessoryView = f; p.isExtensionHidden = false
            // a file of the user's own: a name that can't be mistaken for the original's
            p.nameFieldStringValue = base + (local != nil ? f.kind.suffix : "")
            name(f.kind)
            f.onKind = { k in
                if local != nil { p.nameFieldStringValue = base + k.suffix }
                name(k)
            }
            p.beginSheetModal(for: w) { [weak self] r in
                f.onKind = nil
                guard r == .OK, let dest = p.url else { return }
                var opts = f.chosen; let win = self?.window
                if local != nil, let self, self.audioNames.count > 1 { opts.audioIndex = self.audioChoice }
                if let local, dest.standardizedFileURL == local.standardizedFileURL { self?.saveNote(L("Choose another name: that is the video itself"), in: win); NSSound.beep(); return }
                let run: (URL) -> Void = { [opts] src in
                    if opts.kind == .original {
                        do {
                            if let page {
                                // a window still showing this page keeps the cached copy until it closes
                                let playing = NSApp.windows.contains { ($0.windowController as? PlayerWindowController)?.view.webPage.map(WebCache.key) == WebCache.key(page) }
                                try WebCache.moveOut(page, to: dest, playing: playing)
                            } else { try WebCache.copy(src, to: dest) }
                            self?.saveNote(String(format: L("Saved to %@"), dest.deletingLastPathComponent().lastPathComponent), in: win)
                        } catch { self?.saveNote(L("Couldn't save the video"), in: win); NSSound.beep(); Trace.log("save video: \(error)") }
                    } else {
                        ConvertWindowController(job: ConvertJob(source: src, destination: dest, options: opts)).run()
                    }
                }
                if let local { run(local); return }
                guard let page else { return }
                if let s = WebCache.saved(page) { run(s.file); return }
                // not on disk yet: join (or start) the download, and save when it lands; the window may have moved on to the file by then
                if let self { self.flash(self.hud, L("Saving when the download finishes…"), width: 360) }
                WebCache.fetch(page, title: self?.cacheTitle ?? "") { file in
                    if let s = WebCache.saved(page), file != nil { run(s.file) }
                    else if win == nil || !(win!.isVisible || win!.isMiniaturized) { NSSound.beep() }      // the window was closed and the download stopped with it: no HUD is left to say so
                    else { self?.saveNote(L("Couldn't download this video to save it"), in: win) }
                }
            }
        }
    }
    /// A HUD line on whichever view the window shows now (a web video's view is replaced when its file is ready).
    private func saveNote(_ text: String, in win: NSWindow? = nil) {
        let v = tornDown ? ((win?.windowController as? PlayerWindowController)?.view ?? self) : self
        v.flash(v.hud, text, width: 420)
    }

    /// The frame on screen, at the video's own size, as a PNG in Pictures/FFWD.
    func takeScreenshot() {
        guard let b = backend, let url = loadedURL, !tornDown, duration > 0 || screenshotAsset != nil else { return }
        let t = shownSeconds
        let asset = screenshotAsset, served = servedPlayer != nil
        let dv = index.flatMap { FFStill.isDolbyVision($0.format) ? $0 : nil }    // FFmpeg would tint it green and purple
        flash(hud, L("Saving screenshot…"))
        Task { @MainActor in
            var image: CGImage?
            // Dolby Vision: FFmpeg first, which applies the picture's RPU (DoviMapper); the hardware decoder hands out its base
            // layer with the RPU only attached for the screen to apply, so a still made from it is the raw IPT (profile 5: cyan)
            if let dv, b is NativePlayback {
                let vivid = HDRMode.current == .vivid
                image = await Task.detached {
                    (vivid ? FFStill.frame(url: url, at: t, vividOnly: true) : nil) ?? FFStill.frame(url: url, at: t)
                        ?? (vivid ? FFStill.frame(index: dv, at: t, vividOnly: true) : nil) ?? FFStill.frame(index: dv, at: t)
                }.value
            }
            // Vivid: the picture as FFWD maps it, in SDR (a PNG has no HDR); nil for an SDR video, which goes on as before
            if image == nil, HDRMode.current == .vivid, url.isFileURL, b is NativePlayback || b is FFPlayback {
                image = await Task.detached { FFStill.frame(url: url, at: t, vividOnly: true) }.value
            }
            if image != nil {}
            else if let asset {
                let g = AVAssetImageGenerator(asset: asset)
                g.appliesPreferredTrackTransform = true
                g.videoComposition = (b as? AVPlayerPlayback)?.retone          // as it is on screen
                g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
                image = try? await g.image(at: CMTime(seconds: t, preferredTimescale: 90000)).image
                if image == nil, url.isFileURL { image = await Task.detached { FFStill.frame(url: url, at: t) }.value }   // a codec AVFoundation can't decode
            } else if b is FFPlayback || b is NativePlayback || served {
                image = await Task.detached { FFStill.frame(url: url, at: t) }.value
            } else { image = nil }
            guard let image, !tornDown else { flash(hud, L("Can't save a screenshot of this")); return }
            if let name = Screenshot.save(image, for: url, at: t) { flash(hud, String(format: L("Saved to Pictures/FFWD: %@"), name)) } else { flash(hud, L("Can't save the screenshot")) }
        }
    }

    // MARK: idle memory trim

    /// Paused and untouched for 3 s: put the exact current frame on the scrub layer, then let the playback
    /// backend drop its video decoder. Play or seek rebuilds it through the normal hand-off.
    private func scheduleTrim() {
        trimWork?.cancel()
        // a player on a TV keeps its item (`suspend` refuses): trimming here only froze FFWD's clock when the TV's remote played on
        if let av = backend as? AVPlayerPlayback, av.served || av.wasExternal || onAirPlayScreen { return }
        guard engine != nil else { return }
        let w = DispatchWorkItem { [weak self] in self?.trimIdle() }
        trimWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: w)
    }

    private func trimIdle() {
        trimWork = nil
        guard let backend, let index, let engine, !backend.isPlaying, !backend.isSuspended, !dragging else { return }
        let d = target ?? index.frame(at: backend.currentSeconds)
        Trace.log("app trim \(d)")
        settleGen &+= 1
        resumeAfterSeek = false
        target = d; trimmed = false
        pendingTrim = d
        setScrubVisible(true)
        engine.setIdle(true)
        engine.seek(frame: d)
        engine.redisplay()
    }

    // MARK: menu commands (every player command is in the menu bar; keys arrive through it)

    @objc func toggleInfo(_ s: Any?) { setInfo(infoPanel.isHidden) }
    var infoPanelForTest: InfoPanel { infoPanel }
    @objc func toggleMute(_ s: Any?) {
        guard let b = backend else { return }
        if onAirPlayScreen { flash(hud, L("Use the TV's volume on AirPlay")); return }
        b.isMuted.toggle()
        hud.alphaValue = 0
        volumeBadge.show(b.volume, muted: b.isMuted, cap: volumeCap, in: bounds)
        volumeBadge.frame = clearOfPanels(volumeBadge.frame)
        controls.setVolume(b.volume, muted: b.isMuted)
    }
    @objc private func chooseRate(_ s: NSMenuItem) { if let r = s.representedObject as? Float { setRate(r) } }

    /// The speed button: every step in a menu that opens above it, the current one ticked.
    private func showSpeedMenu(from v: NSView) {
        let m = NSMenu()
        for r in Self.rates.reversed() {
            let i = m.addItem(withTitle: Self.label(r), action: #selector(chooseRate(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = r
            i.state = abs(rate - r) < 0.001 ? .on : .off
        }
        if !Self.rates.contains(where: { abs($0 - rate) < 0.001 }) {      // a Settings step like 1.1×: show it too
            let i = m.insertItem(withTitle: Self.label(rate), action: nil, keyEquivalent: "", at: 0)
            i.state = .on; i.isEnabled = false
        }
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: v.bounds.maxY + 4), in: v)
        scheduleHide()
    }

    /// The captions button: the same list as Subtitles › Subtitle Track.
    /// A streamed video (web address on AVPlayer): the heights to cap it at, the choice kept as the default for the next stream.
    func fillQualityMenu(_ menu: NSMenu) {
        guard let av = backend as? AVPlayerPlayback, av.isStream else {
            menu.addItem(withTitle: L("Only for Streamed Videos"), action: nil, keyEquivalent: "").isEnabled = false; return
        }
        for h in StreamQuality.heights {
            let now = av.playingHeight
            let title = h == 0 && now > 0 ? String(format: L("Auto (now %@)"), "\(now)p") : StreamQuality.name(h)
            let it = menu.addItem(withTitle: title, action: #selector(chooseQuality(_:)), keyEquivalent: "")
            it.tag = h; it.target = self
            it.state = h == av.maxHeight ? .on : .off
        }
    }

    @objc func chooseQuality(_ s: NSMenuItem) {
        guard let av = backend as? AVPlayerPlayback else { return }
        StreamQuality.height = s.tag
        av.maxHeight = s.tag
        controls.setQuality(StreamQuality.name(s.tag))
        flash(hud, String(format: L("Quality: %@"), StreamQuality.name(s.tag)))
    }

    private func showQualityMenu(from v: NSView) {
        let m = NSMenu()
        fillQualityMenu(m)
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: v.bounds.maxY + 4), in: v)
        scheduleHide()
    }

    private func showSubtitlesMenu(from v: NSView) {
        let m = NSMenu()
        fillSubtitlesMenu(m)
        if audioNames.count > 1 {                          // the sound tracks, beside the subtitles
            m.addItem(.separator())
            m.addItem(NSMenuItem.sectionHeader(title: L("Audio")))
            fillAudioMenu(m)
        }
        for i in m.items where i.action != nil { i.target = self }
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: v.bounds.maxY + 4), in: v)
        scheduleHide()
    }

    private func refreshCaptionButton() {
        let usable = captionSources.contains { if case .unsupported = $0 { return false }; return true }
        controls.setCaptions(available: usable, on: captionChoice != nil, both: captionChoice2 != nil)
    }
    @objc func performShortcutItem(_ s: NSMenuItem) {
        guard let c = s.representedObject as? Command else { return }
        perform(Shortcut(action: c.action, key: "", modifiers: 0, value: c.value))
    }

    /// Titles follow state; items without ⌘ only fire for the key player window (so typing elsewhere is safe).
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if !item.keyEquivalent.isEmpty, !item.keyEquivalentModifierMask.contains(.command), window != NSApp.keyWindow || Library.focused(in: window) { return false }
        if let c = item.representedObject as? Command {
            switch c.action {
            case .playPause:
                item.title = pendingURL != nil || !playingOrResuming ? L("Play") : L("Pause")
                return pendingURL != nil || backend != nil
            case .mute: item.title = backend?.isMuted == true ? L("Unmute") : L("Mute")
            case .toggleController: item.title = controlsHiddenByUser ? L("Show Controls") : L("Hide Controls"); return true
            case .nextVideo, .previousVideo: return playlistCount() > 1
            case .toggleSecondSubtitles: item.state = captionChoice2 != nil ? .on : .off; return backend != nil
            case .saveWebVideo: return loadedURL?.isFileURL == true || webPage != nil
            case .editAudio, .exportAudio: return isSoundFile
            case .togglePlaylist:
                item.title = playlistVisible() ? L("Hide Playlist") : L("Show Playlist")
                return true                                    // with one video it says why there is no list
            case .toggleInfo:
                item.title = infoPanel.isHidden ? L("Show Info") : L("Hide Info")
                return loadedURL != nil
            case .pinInfo: item.title = infoPinned ? L("Unpin Info") : L("Pin Info"); return loadedURL != nil
            case .pinPlaylist: item.title = playlistPinned() ? L("Unpin Playlist") : L("Pin Playlist"); return playlistCount() > 1
            case .pinControlBar: item.title = controlsPinned ? L("Unpin Controls") : L("Pin Controls"); return true
            case .toggleSeekWave: item.state = SeekWave.on(sound: isSoundFile) ? .on : .off; return canWave
            case .rotateRight, .rotateLeft: return backend != nil && videoSize.width > 0      // nothing to turn in a sound file
            case .flipHorizontal, .flipVertical:
                item.state = (c.action == .flipHorizontal ? flipH : flipV) ? .on : .off
                return backend != nil && videoSize.width > 0
            case .windowScale: return backend != nil && videoSize.width > 0 && window?.styleMask.contains(.fullScreen) == false   // dimmed in full screen; the key says to leave it
            case .toggleAmbient, .toggleAmbientAll:
                item.state = ambientOn() && (c.action == .toggleAmbientAll) == ambientEverywhere() ? .on : .off
                return ambientOn() || ambientBlocked == nil || (c.action == .toggleAmbientAll && window?.styleMask.contains(.fullScreen) == true && !inPiP && videoSize.width > 0)
            case .videoFit: item.title = videoFit.menuTitle; return backend != nil
            case .togglePictureControls: item.state = pictureControls != nil ? .on : .off; return true
            case .toggleHDRMode: item.title = L("Next Picture Mode"); item.state = .off; return true   // a verb, as the HIG asks of toggled items ("Default" alone read as a state)
            case .cycleAspect, .customAspect: if c.action == .customAspect { item.state = aspect.map { !AspectRatio.isPreset($0) } == true ? .on : .off }; return backend != nil && videoSize.width > 0
            case .setAspect: item.state = aspect.map { abs($0 - c.value) < 0.001 } == true ? .on : .off; return backend != nil && videoSize.width > 0
            case .resetAspect: item.state = aspect == nil ? .on : .off; return backend != nil && videoSize.width > 0
            case .nextFrame, .previousFrame: return index != nil
            case .setSpeed: item.state = abs(rate - Float(c.value)) < 0.001 ? .on : .off
            case .toggleFullScreen:                  // a plain-key row (the ⌘ and keyless ones are the window's own item)
                item.title = window?.styleMask.contains(.fullScreen) == true ? L("Exit Full Screen") : L("Enter Full Screen")
                return true
            case .closeWindow: return true
            case .cycleAudioTrack: return audioNames.count > 1
            case .audioDelayEarlier, .audioDelayLater, .resetAudioDelay: return backend?.supportsAudioDelay == true
            case .subtitleDelayEarlier, .subtitleDelayLater, .resetSubtitleDelay: return captionChoice != nil
            case .nextChapter, .previousChapter: return !chapters.isEmpty
            case .openURL: return true
            case .searchSubtitles: return OpenSubtitles.enabled && backend != nil && loadedURL != nil
            case .toggleLoop: item.state = loopOne ? .on : .off; return true
            case .togglePlaylistSide: item.title = Shortcuts.title(.togglePlaylistSide, 0); return true
            case .toggleShuffle: item.state = shuffleOn?() == true ? .on : .off; return playlistCount() > 2
            case .lockAspect: item.state = WindowAspect.locked ? .on : .off; return true
            case .toggleABLoop: item.title = abLoopTitle; item.state = abB != nil ? .on : .off; return backend != nil
            case .pictureInPicture:
                item.title = inPiP ? L("Unpin Window") : L("Pin Window")
                return backend != nil
            case .airPlay: return backend != nil
            default: break
            }
            return backend != nil
        }
        return backend != nil
    }

    // MARK: input

    // MARK: configurable shortcuts (Settings)

    private var controlsHiddenByUser = false
    private var rateBeforeReset: Float?

    /// Runs a command as its key would (harnesses).
    func run(_ a: ShortcutAction, value: Double = 0) { perform(Shortcut(action: a, key: "", modifiers: 0, value: value)) }
    private func perform(_ sc: Shortcut) {
        let v = Float(sc.value)
        func round2(_ r: Float) -> Float { (r * 100).rounded() / 100 }
        switch sc.action {
        case .toggleController:
            controlsHiddenByUser.toggle()
            if controlsHiddenByUser { controlsPinned = false }
            if controlsHiddenByUser {
                hideTimer?.invalidate(); hideTimer = nil
                NSAnimationContext.runAnimationGroup { $0.duration = Motion.d(0.15); controls.animator().alphaValue = 0 }
            } else { showControls() }
            flash(hud, L(controlsHiddenByUser ? "Controls Hidden" : "Controls Shown"))
        case .slower: setRate(max(0.07, round2(rate - v)))
        case .faster: setRate(min(16, round2(rate + v)))
        case .rewind: skip(-sc.value)
        case .advance: skip(sc.value)
        case .jumpToPercent:
            let part = min(100, max(0, sc.value))
            if !jumpEarly(to: part / 100) {
                guard duration > 0 else { return }
                seek(seconds: duration * part / 100, settleAfter: 0.25)
            }
            flash(hud, String(format: "%g%%", part))
        case .resetSpeed:
            // like Video Speed Controller: 1× and back to where you were
            if rate != 1 { rateBeforeReset = rate; setRate(1) } else if let r = rateBeforeReset { setRate(r) }
        case .preferredSpeed:
            if rate != v { rateBeforeReset = rate; setRate(v) } else { setRate(rateBeforeReset ?? 1) }
        case .playPause: togglePlay()
        case .mute: toggleMute(nil)
        case .toggleSubtitles: toggleSubtitles(nil)
        case .stepFaster: faster()
        case .stepSlower: slower()
        case .setSpeed: setRate(v)
        case .nextFrame: stepFrame(1)
        case .previousFrame: stepFrame(-1)
        case .togglePlaylist:
            onTogglePlaylist?()
            if playlistCount() > 1 { flash(hud, L(playlistVisible() ? "Playlist Shown" : "Playlist Hidden")) }
        case .pinInfo: togglePinInfo()
        case .pinPlaylist: onPinPlaylist?()
        case .pinControlBar: togglePinControls()
        case .toggleSeekWave: toggleSeekWave()
        case .videoFit: cycleVideoFit()
        case .toggleHDRMode: toggleHDRMode()
        case .togglePictureControls: togglePictureControls()
        case .saveWebVideo: saveWebVideo()
        case .editAudio: editAudio(export: false)
        case .exportAudio: editAudio(export: true)
        case .zoomIn: zoomStep(in: true)
        case .zoomOut: zoomStep(in: false)
        case .zoomReset:                                   // Maximize (owner 2026-12-20; raw name kept): a zoomed picture back to whole, else the window to the screen
            if pictureZoom > 1.001 { zoomOutSmoothly(); flash(hud, L("Whole picture")) } else { onMaximize?() }
        case .cycleAspect: cycleAspect()
        case .rotateRight: rotate(by: 1)
        case .flipHorizontal: flip(horizontal: true)
        case .flipVertical: flip(horizontal: false)
        case .windowScale: setWindowScale(CGFloat(v), name: Shortcuts.title(.windowScale, Double(v)))
        case .toggleAmbient, .toggleAmbientAll:
            let fullAll = sc.action == .toggleAmbientAll && window?.styleMask.contains(.fullScreen) == true && !inPiP && videoSize.width > 0
            if !ambientOn(), !fullAll, let why = ambientBlocked { flash(hud, why); return }
            onToggleAmbient?(sc.action == .toggleAmbientAll)
        case .rotateLeft: rotate(by: -1)
        case .setAspect: setAspect(Double(v))
        case .customAspect: askCustomAspect()
        case .resetAspect: setAspect(nil)
        case .toggleInfo: toggleInfo(nil); flash(hud, L(infoPanel.isHidden ? "Info Off" : "Info On"))
        case .toggleFullScreen: goFullScreen()
        case .closeWindow: window?.closeEvenFaded(nil)
        case .addSubtitleFile: addSubtitleFile(nil)
        case .previousVideo: onSwitch?(-1)
        case .nextVideo: onSwitch?(1)
        case .volumeUp: changeVolume(0.05)
        case .volumeDown: changeVolume(-0.05)
        case .openFile, .openInNewWindow, .openMostRecent, .showHelp, .newRecording, .checkForUpdates, .showLibrary: (NSApp.delegate as? AppDelegate)?.performApp(sc.action)
        case .cycleAudioTrack: cycleAudio()
        case .audioDelayEarlier: changeAudioDelay(-sc.value)
        case .audioDelayLater: changeAudioDelay(sc.value)
        case .resetAudioDelay: changeAudioDelay(nil)
        case .subtitleDelayEarlier: changeSubtitleDelay(-sc.value)
        case .subtitleDelayLater: changeSubtitleDelay(sc.value)
        case .resetSubtitleDelay: changeSubtitleDelay(nil)
        case .cycleSubtitles: cycleSubtitles()
        case .toggleSecondSubtitles: toggleSecondSubtitles()
        case .subtitlesLarger: largerSubtitles(nil)
        case .subtitlesSmaller: smallerSubtitles(nil)
        case .resetSubtitleSize: defaultSubtitleSize(nil)
        case .nextChapter: goToChapter(next: true)
        case .previousChapter: goToChapter(next: false)
        case .screenshot: takeScreenshot()
        case .openURL: (NSApp.delegate as? AppDelegate)?.performApp(.openURL)
        case .searchSubtitles: searchOnline()
        case .toggleLoop: toggleLoop()
        case .toggleShuffle: onToggleShuffle?()
        case .lockAspect: WindowAspect.locked.toggle()
        case .togglePlaylistSide:
            PlaylistSide.right.toggle()
            NotificationCenter.default.post(name: PlayerView.playlistSideChanged, object: nil)
            flash(hud, PlaylistSide.right ? L("Playlist on the Right") : L("Playlist on the Left"))
        case .toggleABLoop: toggleABLoop()
        case .pictureInPicture: togglePiP()
        case .airPlay: showAirPlay()
        case .trimRecording, .splitRecording: break          // the recorder window's own
        }
    }

    /// The arrow keys are the player's: take them before the menu bar, so a menu item can never swallow
    /// them (Previous/Next Video and Volume share them, depending on whether the playlist shows).
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard window?.firstResponder === self, (123...126).contains(e.keyCode),
              e.modifierFlags.intersection([.command, .control]).isEmpty, Shortcuts.shared.match(e) != nil else { return super.performKeyEquivalent(with: e) }
        keyDown(with: e)
        return true
    }

    /// Every key is a row of the Settings table; the playlist decides whether the volume keys mean volume or
    /// Previous/Next Video (see `Shortcuts.effective`). Esc leaves full screen and isn't configurable.
    override func keyDown(with e: NSEvent) {
        if var sc = Shortcuts.shared.match(e) {
            sc.action = Shortcuts.effective(sc, playlist: playlistCount() > 1, visible: playlistVisible())
            let arrow = sc.key == MainMenu.key(NSUpArrowFunctionKey) || sc.key == MainMenu.key(NSDownArrowFunctionKey)
            PlayerWindowController.inListOrder = arrow && playlistVisible(); defer { PlayerWindowController.inListOrder = false }
            perform(sc)
            return
        }
        if e.keyCode == 53 { if window?.styleMask.contains(.fullScreen) == true {
            if ambientOn() { onToggleAmbient?(false) }        // Esc ends Ambient Mode with full screen (owner 2026-12-21); F keeps it
            window?.toggleFullScreen(nil) } }
        else if e.keyCode == 48, Library.tabIn() {}      // Tab with the Library open: its search field (a Tab row of the table wins, above)
        else { super.keyDown(with: e) }
    }

    /// A double-click: full screen, or out of Picture in Picture back to the window as it was. A single click does nothing
    /// (owner 2026-12-16, issue 11: playing or pausing on a single click had to wait out the double-click time, up to a second;
    /// right-click plays and pauses). Clicks on the control bar and other overlays never reach this view.
    override func mouseDown(with e: NSEvent) {
        if e.clickCount == 2 { if gesturesLocked { return }; doubleClicked(onTop: inTopStrip(e.locationInWindow)); return }
        super.mouseDown(with: e)
    }
    /// The strip the window buttons sit in: a title bar to the user, though FFWD draws none.
    func inTopStrip(_ p: NSPoint) -> Bool {
        guard let w = window, !w.styleMask.contains(.fullScreen), w.styleMask.contains(.titled) else { return false }
        return p.y >= w.contentLayoutRect.maxY
    }
    /// Acts once the button is up, and only if neither the pointer nor the window moved: a three-finger drag that follows a tap
    /// arrives as a second click held down, and used to go full screen instead of moving the window (a user, 2026-12-22). The
    /// button is watched directly, as macOS moves the window itself and may keep the mouse-up.
    private func doubleClicked(onTop: Bool) {
        let at = NSEvent.mouseLocation, frame = window?.frame.origin ?? .zero
        clickWatch?.invalidate()
        let t = Timer(timeInterval: 0.01, repeats: true) { [weak self] t in
            guard let self, let w = self.window else { t.invalidate(); return }
            let p = NSEvent.mouseLocation
            if hypot(p.x - at.x, p.y - at.y) > 4 || w.frame.origin != frame { t.invalidate(); return }
            guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
            t.invalidate()
            self.doubleClickAction(onTop: onTop)
        }
        clickWatch = t
        RunLoop.main.add(t, forMode: .common)
    }
    private var clickWatch: Timer?
    func doubleClickAction(onTop: Bool) {
        if onTop {      // System Settings › Desktop & Dock: Zoom ("Maximize"), Fill, Minimize or No Action
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
            case "None": break
            case "Minimize": window?.miniaturize(nil)
            default: onMaximize?()
            }
            return
        }
        switch DoubleClick.choice {
        case .fullScreen: goFullScreen()
        case .maximize: if window?.styleMask.contains(.fullScreen) == true { goFullScreen() } else { onMaximize?() }
        case .nothing: break
        }
    }
    /// Full screen from Picture in Picture: back to the window first (the small floating window can't go full screen).
    private func goFullScreen() {
        if inPiP { onTogglePiP?() }
        window?.toggleFullScreen(nil)
    }

    override func scrollWheel(with e: NSEvent) {
        // Two fingers right = forward, whatever the natural-scrolling setting. Like dragging the playhead:
        // about one and a half timeline widths of finger travel cross the whole video, within 0.05-0.5 s a
        // point (fine moves in short clips, a few minutes a swipe in long films); a mouse's sideways wheel
        // steps 5 s a notch.
        if gesturesLocked { return }
        // Zoomed in, two fingers move the picture, never seek or change the volume (owner 2026-12-12: a pan seeked under the zoom
        // and the picture jumped about); the momentum tail is dropped so the picture stops when the fingers lift
        if pictureZoom > 1.001, ZoomPan.twoFingers {
            guard e.momentumPhase.isEmpty, e.hasPreciseScrollingDeltas else { return }
            let k: CGFloat = e.isDirectionInvertedFromDevice ? 1 : -1
            setPictureZoom(pictureZoom, pan: CGPoint(x: picturePan.x + k * e.scrollingDeltaX, y: picturePan.y - k * e.scrollingDeltaY))
            return
        }
        // Fingers up: the trackpad sends momentum events only after a real flick, so wait a beat for them (each one replaces this) and settle if none come, as letting go of the scrub bar does.
        if e.phase.contains(.ended) || e.phase.contains(.cancelled), swipeTarget != nil { endSwipe(after: 0.07) }
        if e.momentumPhase.contains(.ended) || e.momentumPhase.contains(.cancelled), swipeTarget != nil { endSwipe(after: 0) }      // the coasting is over
        // One gesture does one thing (owner 2026-12-12: a diagonal swipe seeked and changed the volume at once): the direction of
        // its first movement decides, held through the fingers' lift and the coasting. A mouse wheel (no phases) decides per notch.
        if e.phase.contains(.began) || e.phase.contains(.mayBegin) { scrollAxis = nil }
        let gesture = !e.phase.isEmpty || !e.momentumPhase.isEmpty
        if scrollAxis == nil || !gesture, e.scrollingDeltaX != 0 || e.scrollingDeltaY != 0 {
            scrollAxis = abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) ? .horizontal : .vertical
        }
        if scrollAxis == .horizontal {
            guard e.scrollingDeltaX != 0 else { return }
            let right = Double(e.isDirectionInvertedFromDevice ? e.scrollingDeltaX : -e.scrollingDeltaX)
            let track = Double(max(200, controls.scrubber.frame.width))
            swipe(right * (e.hasPreciseScrollingDeltas ? min(0.5, max(0.05, duration / (track * 1.5))) : 5))
            return
        }
        // Two fingers up = louder, whatever the natural-scrolling setting; ignore the momentum tail.
        guard e.momentumPhase.isEmpty, e.scrollingDeltaY != 0 else { return }
        let up = Float(e.isDirectionInvertedFromDevice ? -e.scrollingDeltaY : e.scrollingDeltaY)
        changeVolume(e.hasPreciseScrollingDeltas ? up * 0.003 : (up > 0 ? 0.05 : -0.05))
    }

    /// Pinch in / spread out: the window shrinks or grows around its centre (moving over where it would leave the pointer), keeping the video's shape,
    /// from 320 pt wide up to the full width (or height) of the screen.
    /// The first pinch sizes the window, up to the screen. A pinch that starts with the window already as big as it gets (or in
    /// full screen, or with the picture already zoomed) zooms into the picture instead, around the fingers, up to 8×; pinching in
    /// brings it back to the whole picture, and the next pinch sizes the window again (owner 2026-12-12).
    override func magnify(with e: NSEvent) {
        if gesturesLocked { return }
        // a new gesture: it says so, or (its first event went missing) the last one ended or is a while ago
        let now = CACurrentMediaTime(), m = e.magnification
        if e.phase.contains(.began) || e.phase.contains(.mayBegin) || !pinching || now - pinchAt > 0.5 {
            pinchZoomsPicture = backend != nil && (pictureZoom > 1.001 || windowNearMax); pinchBeganZoomed = pictureZoom > Self.pinchSlack
        }
        pinchAt = now; pinching = !(e.phase.contains(.ended) || e.phase.contains(.cancelled))
        // One gesture, one stage (owner, 2026-12-13): a spread that grows the window to the screen stops there and the next
        // spread zooms the picture; a pinch that brings a zoomed picture back to whole stops there and the next shrinks the window.
        // Not where the stage has next to nothing left (under 6 %): such a pinch seemed to do nothing at all (owner 2026-12-22), so it goes on.
        // A pinch that starts with the picture whole on a window at the screen's size shrinks the window (2026-12-12: it could not).
        if pinchZoomsPicture, !pinchBeganZoomed, m < 0, pictureZoom <= 1.001 { pinchZoomsPicture = false }
        if pinchZoomsPicture, pictureZoom > 1.001 || windowAtMax {
            zoomPicture(by: m, at: convert(e.locationInWindow, from: nil)); if pictureZoom > Self.pinchSlack { pinchBeganZoomed = true }
        } else { zoomWindow(by: m, pinched: true) }
        Trace.log("pinch phase \(e.phase.rawValue) by \(m) picture \(pinchZoomsPicture) window \(window?.frame.size ?? .zero) zoom \(pictureZoom)")
    }
    /// ⌘= / ⌘-: what a pinch does, a step at a time. Bigger grows the window until it fills the screen, then zooms into the
    /// picture; smaller zooms out first, then shrinks the window (owner 2026-12-12).
    func flashMessage(_ text: String) { flash(hud, text) }
    func zoomStep(in bigger: Bool) {
        guard backend != nil else { return }
        let mid = NSPoint(x: bounds.midX, y: bounds.midY), before = window?.frame.size ?? .zero
        func windowMoved() -> Bool { let a = window?.frame.size ?? .zero; return abs(a.width - before.width) > 2 || abs(a.height - before.height) > 2 }
        // the window step comes first unless the picture is zoomed; a window step that can't move (at the screen's edge, held by its
        // shape or its minimum) hands over to the picture, so a press never does nothing (owner 2026-12-12: the switch was erratic)
        if bigger {
            if pictureZoom > 1.001 || windowAtMax { zoomPicture(by: 0.25, at: mid) }
            else { zoomWindow(by: 0.2); if !windowMoved() { zoomPicture(by: 0.25, at: mid) } }
        } else if pictureZoom > 1.001 {
            // the last step out lands exactly on the whole picture, never between two presses
            if pictureZoom / 1.25 < 1.05 { setPictureZoom(1, pan: .zero) } else { setPictureZoom(pictureZoom / 1.25, pan: CGPoint(x: picturePan.x / 1.25, y: picturePan.y / 1.25)) }
        } else { zoomWindow(by: -1 / 6) }
        let text = pictureZoom > 1.001 ? String(format: L("Zoom %d%%"), Int((pictureZoom * 100).rounded()))
            : windowMoved() ? (bigger ? L("Bigger") : L("Smaller")) : (window?.styleMask.contains(.fullScreen) == true ? L("Whole picture") : (bigger ? L("Largest size") : L("Smallest size")))
        flash(hud, text)
    }
    /// Right-click while playing: pause and show the menu (Playback and View); while paused: play, no menu (owner 2026-12-12).
    override func rightMouseDown(with e: NSEvent) {
        guard !gesturesLocked, backend != nil else { super.rightMouseDown(with: e); return }
        if isPlayingNow {
            togglePlay()
            NSMenu.popUpContextMenu(contextMenu(), with: e, for: self)
        } else { togglePlay() }
    }
    /// The video's menu: copies of the menu bar's Playback and View menus, so it always offers the same commands and keys.
    private func contextMenu() -> NSMenu {
        let m = NSMenu()
        for title in [L("Playback"), L("View")] {
            guard let src = NSApp.mainMenu?.items.first(where: { $0.title == title })?.submenu else { continue }
            if !m.items.isEmpty { m.addItem(.separator()) }
            for item in src.items where !item.isHidden {
                let c = item.copy() as! NSMenuItem
                if let sub = item.submenu { c.submenu = sub.copy() as? NSMenu; c.submenu?.delegate = sub.delegate }
                m.addItem(c)
            }
        }
        return m
    }
    /// Two-finger double tap: back to the whole picture.
    override func smartMagnify(with e: NSEvent) { if pictureZoom > 1.001 { setPictureZoom(1, pan: .zero) } else { super.smartMagnify(with: e) } }

    private var pinchZoomsPicture = false
    private var pinchBeganZoomed = false
    private var pinching = false, pinchAt = 0.0
    /// Less than this left to grow, or to zoom out: not a stage of its own (see `magnify`).
    private static let pinchSlack: CGFloat = 1.06
    private(set) var pictureZoom: CGFloat = 1
    /// ⌘0 on a zoomed picture eases back to whole over 0.3 s, as Maximize grows the window (owner 2026-12-20).
    private var zoomOutTimer: Timer?
    private func zoomOutSmoothly() {
        zoomOutTimer?.invalidate()
        let s0 = pictureZoom, p0 = picturePan, start = CACurrentMediaTime(), d = Motion.d(0.3)
        guard d > 0 else { setPictureZoom(1, pan: .zero); return }
        let t = Timer(timeInterval: 1 / 120, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            let x = min(1, (CACurrentMediaTime() - start) / d), e = CGFloat(1 - pow(1 - x, 3))      // ease out
            self.setPictureZoom(s0 + (1 - s0) * e, pan: CGPoint(x: p0.x * (1 - e), y: p0.y * (1 - e)))
            if x >= 1 { t.invalidate(); self.zoomOutTimer = nil; self.setPictureZoom(1, pan: .zero) }
        }
        zoomOutTimer = t
        RunLoop.main.add(t, forMode: .common)
    }
    private var picturePan = CGPoint.zero
    /// The window can't grow any further: full screen, or as wide or as tall as the screen allows.
    private var windowAtMax: Bool {
        guard let w = window else { return false }
        if w.styleMask.contains(.fullScreen) { return true }
        guard let s = w.screen?.visibleFrame else { return false }
        return w.frame.width >= s.width - 4 || w.frame.height >= s.height - 4
    }
    private var windowNearMax: Bool {
        if windowAtMax { return true }
        guard let f = window?.frame, let s = window?.screen?.visibleFrame, f.width > 0, f.height > 0 else { return false }
        return min(s.width / f.width, s.height / f.height) < Self.pinchSlack
    }
    /// The zoom a slow spread has asked for while it is still too small to show (`setPictureZoom` takes up to 1.001 as whole): kept from
    /// event to event as `zoomCarry` is, or a slow spread on a full window never began to zoom (2026-12-22).
    private var pictureCarry: CGFloat = 1
    private func zoomPicture(by m: CGFloat, at p: NSPoint) {
        let s0 = pictureZoom == 1 && pictureCarry <= 1.001 ? pictureCarry : pictureZoom, s1 = min(max(s0 * (1 + m), 1), 8)
        pictureCarry = s1
        guard s1 != s0 else { return }
        // keep the spot under the fingers where it is
        let d = CGPoint(x: p.x - bounds.midX, y: p.y - bounds.midY)
        let u = CGPoint(x: (d.x - picturePan.x) / s0, y: (d.y - picturePan.y) / s0)
        setPictureZoom(s1, pan: CGPoint(x: d.x - s1 * u.x, y: d.y - s1 * u.y))
    }
    /// The picture's zoom and offset; the offset is held so the picture always covers the player.
    func setPictureZoom(_ s: CGFloat, pan: CGPoint) {
        let mx = (s - 1) * bounds.width / 2, my = (s - 1) * bounds.height / 2
        pictureZoom = s
        picturePan = s <= 1.001 ? .zero : CGPoint(x: min(max(pan.x, -mx), mx), y: min(max(pan.y, -my), my))
        if s <= 1.001 { pictureZoom = 1 }
        applyPictureZoom()
    }
    private func applyPictureZoom() {
        var t = pictureZoom == 1 ? CATransform3DIdentity
            : CATransform3DConcat(CATransform3DMakeScale(pictureZoom, pictureZoom, 1), CATransform3DMakeTranslation(picturePan.x, picturePan.y, 0))
        if flipH || flipV { t = CATransform3DConcat(CATransform3DMakeScale(flipH ? -1 : 1, flipV ? -1 : 1, 1), t) }   // a mirror of what is seen, before the zoom
        if quarter != 0 { t = CATransform3DConcat(CATransform3DMakeRotation(-CGFloat(quarter) * .pi / 2, 0, 0, 1), t) }   // the turn first, then the zoom on what is seen
        CATransaction.begin(); CATransaction.setDisableActions(true)
        videoHost.transform = t; scrubLayer.transform = t
        CATransaction.commit()
    }
    /// Zoomed in, a drag moves the picture instead of the window.
    override func mouseDragged(with e: NSEvent) {
        guard pictureZoom > 1 else { super.mouseDragged(with: e); return }
        setPictureZoom(pictureZoom, pan: CGPoint(x: picturePan.x + e.deltaX, y: picturePan.y - e.deltaY))
    }

    /// ⌘1 Actual Size, ⌘2 Double Size, ⌘3 Half Size (owner 2026-12-17): at 1× one video pixel on one screen pixel (owner chose screen
    /// pixels over QuickTime's one per point: on a Retina laptop 1080p is 540 pt tall and sharp, and the three keys give three sizes).
    /// The height follows the video's pixels (`videoPixelHeight`, turned with the picture), the width the shape on screen, so
    /// anamorphic video, a chosen ratio and a quarter turn keep their shape. Too big: the largest that fits; too small: the smallest
    /// window; the HUD says which. Kept round the window's middle and on the screen; picture zoom goes back to whole.
    func setWindowScale(_ m: CGFloat, name: String) {
        guard let w = window, let screen = w.screen, m > 0 else { return }
        if w.styleMask.contains(.fullScreen) { flash(hud, L("Leave full screen to change the window size")); return }
        let s = shape, vis = screen.visibleFrame
        guard s.width > 0, s.height > 0, videoSize.width > 0, videoSize.height > 0, videoPixelHeight > 0 else { return }
        let pixels = quarter % 2 == 1 ? videoPixelHeight * videoSize.width / videoSize.height : videoPixelHeight
        var height = pixels * m / screen.backingScaleFactor, width = height * s.width / s.height
        let shrink = min(1, vis.width / width, vis.height / height); width *= shrink; height *= shrink
        let grow = max(1, 320 / width); width *= grow; height *= grow                  // 320 pt: the smallest pinch and ⌘− make it
        let content = w.contentRect(forFrameRect: w.frame)
        let c = NSRect(x: (content.midX - width / 2).rounded(), y: (content.midY - height / 2).rounded(), width: width.rounded(), height: height.rounded())
        var f = w.frameRect(forContentRect: c)
        f.origin.x = min(max(f.minX, vis.minX), vis.maxX - f.width); f.origin.y = min(max(f.minY, vis.minY), vis.maxY - f.height)
        if pictureZoom > 1.001 { setPictureZoom(1, pan: .zero) }
        zoomCarry = nil
        w.setFrame(f, display: true)
        flash(hud, shrink < 1 ? L("Largest size") : grow > 1 ? L("Smallest size") : name)
    }

    /// A harness's pointer (nil: the real one).
    static var pointerForTest: NSPoint?
    /// A window sized by a pinch stays under the pointer: shrunk round its middle it slipped out from under the fingers, and the next
    /// pinches went to whatever lay behind (owner 2026-12-22: "pinch might work once, then … stop working for a bit"). `r` is moved
    /// only as far as that takes, with room at the edges, more at the top, where window managers take a pinch on a title bar.
    static func underPointer(_ r: NSRect, from old: NSRect) -> NSRect {
        let p = pointerForTest ?? NSEvent.mouseLocation
        guard old.contains(p) else { return r }
        let side = min(20, r.width / 4), top = min(40, r.height / 4)
        // never more room than the pointer had: a pinch near an edge must not make the window jump
        let l = min(side, p.x - old.minX), rt = min(side, old.maxX - p.x), b = min(side, p.y - old.minY), t = min(top, old.maxY - p.y)
        var o = r
        o.origin.x = min(max(o.minX, p.x + rt - o.width), p.x - l)
        o.origin.y = min(max(o.minY, p.y + t - o.height), p.y - b)
        o.origin.x = min(o.minX.rounded(.down), p.x); o.origin.y = min(o.minY.rounded(.down), p.y)
        return o
    }
    private var zoomCarry: CGFloat?
    func zoomWindow(by m: CGFloat, pinched: Bool = false) {
        guard let w = window, !w.styleMask.contains(.fullScreen), let screen = w.screen?.visibleFrame, m != 0 else { return }
        let f = w.frame
        let aspect = f.width / max(1, f.height)
        // the unrounded width is carried from event to event: a slow spread on a small window asks for under half a point
        // a time, and rounding each one away left the window stuck at its smallest (owner, 2026-12-13)
        let from = zoomCarry.map { abs($0.rounded() - f.width) < 1.5 ? $0 : f.width } ?? f.width
        var width = min(max(from * (1 + m), inPiP ? 200 : 320), screen.width)
        var height = width / aspect
        if height > screen.height { height = screen.height; width = height * aspect }
        zoomCarry = width
        width = width.rounded(); height = height.rounded()
        var r = NSRect(x: (f.midX - width / 2).rounded(), y: (f.midY - height / 2).rounded(), width: width, height: height)
        if pinched { r = Self.underPointer(r, from: f) }
        r.origin.x = min(max(r.minX, screen.minX), screen.maxX - r.width)
        r.origin.y = min(max(r.minY, screen.minY), screen.maxY - r.height)
        w.setFrame(r, display: true)
    }

    override func mouseMoved(with e: NSEvent) { if !gesturesLocked { showControls(); warmForPlay() } }

    /// The pointer moving over a paused player: Play may be next, so have the player ready (issue 11). Before the idle trim, the trim
    /// waits again; after it, the player decodes its picture again now (a 4K file far from a keyframe took about 0.4 s at the press).
    private func warmForPlay() {
        guard backend?.isPlaying == false, ffDrag == nil, !dragging else { return }
        if let w = trimWork, !w.isCancelled, pendingTrim == nil, target == nil { scheduleTrim(); return }
        guard trimmed, let d = target, !resumeAfterSeek else { return }
        trimmed = false
        settleGen &+= 1
        syncPlayer(d, gen: settleGen)
    }
    override func mouseExited(with e: NSEvent) { scheduleHide(after: 0.15) }

    /// Pointer over the traffic-light corner: keep everything up while the user reaches for a button.
    private var overWindowButtons: Bool {
        guard let w = window else { return false }
        let p = w.mouseLocationOutsideOfEventStream
        return p.x >= 0 && p.x < 90 && p.y <= w.frame.height && p.y > w.frame.height - 36
    }

    /// The close/minimise/zoom buttons appear only while the pointer is over the player, with the controls.
    private func setWindowButtons(visible: Bool, duration: Double) {
        guard let w = window, !w.styleMask.contains(.fullScreen) else { return }
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { w.standardWindowButton($0) }
        guard buttons.contains(where: { $0.alphaValue != (visible ? 1 : 0) }) else { return }        // already there (every pointer move asks)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Motion.d(duration)
            for b in buttons { b.animator().alphaValue = visible ? 1 : 0 }
        } completionHandler: {
            if !visible { NotificationCenter.default.post(name: .windowButtonsFaded, object: w) }
        }
    }

    /// The playlist and the info panel: shown with the controls; while playing they fade with them.
    private func chrome(_ on: Bool, _ duration: Double) {
        onChrome?(on, duration)
        let infoOn = on || (infoPinned && !infoPanel.isHidden)
        guard infoPanel.alphaValue != (infoOn ? 1 : 0) else { return }
        NSAnimationContext.runAnimationGroup { $0.duration = Motion.d(duration); infoPanel.animator().alphaValue = infoOn ? 1 : 0 }
    }

    /// The playlist was dragged to a side: shown again, the fade timer started afresh (owner 2026-12-20: it faded on landing).
    func keepControlsUp() { showControls() }
    /// `paused`: a pause brings the timeline up for a second even with PiP's touch button off (owner 2026-12-21).
    private func showControls(paused: Bool = false) {
        wakeClock()
        if gesturesLocked {                             // Picture in Picture with the touch button off: nothing comes up,
            guard paused else { return }                // except the timeline for a second after a pause (no list, info or buttons)
            if let b = backend { controls.setTime(b.currentSeconds, playing: false) }
            NSAnimationContext.runAnimationGroup { $0.duration = Motion.d(0.12); controls.animator().alphaValue = 1 }
            return
        }
        NSCursor.setHiddenUntilMouseMoves(false)
        chrome(true, 0.12)
        if controls.alphaValue == 0, target == nil, let b = backend { controls.setTime(b.currentSeconds, playing: b.isPlaying) }
        if controlsHiddenByUser { setWindowButtons(visible: true, duration: 0.12); scheduleHide(); return }
        if controls.alphaValue < 1 {
            NSAnimationContext.runAnimationGroup { $0.duration = Motion.d(0.12); controls.animator().alphaValue = 1 }
        }
        setWindowButtons(visible: true, duration: 0.12)
        scheduleHide()
    }

    /// The tour holds the control bar up while it points at it.
    var pinControls = false { didSet { if pinControls { showControls() } else { scheduleHide() } } }
    /// ⇧V and ⇧I: the user keeps the control bar, or the info panel, on screen instead of letting them fade while playing.
    /// How the picture sits where the window isn't the video's shape (full screen, mostly): whole with bars, filling with the
    /// edges cut, or stretched to the corners. Kept for every video. An AirPlay screen is not FFWD's to shape (macOS has no setting).
    enum VideoFit: Int {
        case fit, fill, stretch
        var gravity: AVLayerVideoGravity { self == .fit ? .resizeAspect : self == .fill ? .resizeAspectFill : .resize }
        var menuTitle: String { self == .fit ? L("Picture: Fit") : self == .fill ? L("Picture: Fill") : L("Picture: Stretch") }
        var next: VideoFit { VideoFit(rawValue: (rawValue + 1) % 3)! }
    }
    private(set) var videoFit = VideoFit(rawValue: UserDefaults.standard.integer(forKey: "videoFit")) ?? .fit
    /// The video is playing on an AirPlay screen: the screen plays the file itself, so FFWD's volume, mute and picture shape don't reach it.
    var onAirPlayScreen: Bool { (backend as? AVPlayerPlayback).map { $0.player.isExternalPlaybackActive || Self.treatAsExternal } ?? false }
    func cycleVideoFit() {
        // an AirPlay screen shows the file itself, whole: saying so beats a key that seems to do nothing
        if onAirPlayScreen { flash(hud, L("Fit, Fill and Stretch don't apply on AirPlay")); return }
        videoFit = videoFit.next
        UserDefaults.standard.set(videoFit.rawValue, forKey: "videoFit")
        CATransaction.begin(); CATransaction.setDisableActions(true); applyVideoFit(); CATransaction.commit()
        flash(hud, videoFit.menuTitle)
    }
    /// The shape the picture is drawn in: the chosen aspect ratio, else the video's own.
    private var shape: CGSize { aspect.map { CGSize(width: $0 * 1000, height: 1000) } ?? (quarter % 2 == 1 ? CGSize(width: videoSize.height, height: videoSize.width) : videoSize) }
    /// Quarter turns clockwise, 0…3 (Video › Rotate Clockwise / Counterclockwise; owner 2026-12-13). For this playback only, like
    /// `aspect`. `videoHost` and the scrub layer are turned whole (`layout`, `applyPictureZoom`), so everything inside them (the
    /// backend's layer, Fit/Fill/Stretch, a chosen ratio) works in the turned picture's own space; subtitles and controls stay upright.
    private(set) var quarter = 0
    /// Video › Flip: mirrored left to right / top to bottom, as seen (after a turn); per playback like the turn.
    private(set) var flipH = false, flipV = false
    func flip(horizontal: Bool) {
        if onAirPlayScreen { flash(hud, L("Rotation doesn't apply on AirPlay")); return }
        guard backend != nil, videoSize.width > 0, videoSize.height > 0 else { return }
        if horizontal { flipH.toggle() } else { flipV.toggle() }
        CATransaction.begin(); CATransaction.setDisableActions(true); applyPictureZoom(); CATransaction.commit()
        flash(hud, horizontal ? (flipH ? L("Flipped Horizontally") : L("Flip Horizontally: Off")) : (flipV ? L("Flipped Vertically") : L("Flip Vertically: Off")))
    }
    /// The window turns about its middle and comes back to the same size and place after a full turn (owner, 2026-12-13:
    /// `fitWindow` kept the bottom edge and the width, so each turn moved it and a tall one shrank it for good). The size and
    /// middle are noted at the first turn and again whenever the window is not where the last turn left it (moved or resized).
    private var turnBase: (size: CGSize, mid: CGPoint, left: NSRect)?
    private func turnWindow(from before: Int) {
        guard WindowAspect.locked, aspect == nil, !pipOn(), let w = window, !w.styleMask.contains(.fullScreen) else { fitWindow(); return }
        let now = w.frame
        if turnBase == nil || turnBase!.left != now {
            turnBase = (before % 2 == 1 ? CGSize(width: now.height, height: now.width) : now.size, CGPoint(x: now.midX, y: now.midY), now)
        }
        guard let base = turnBase else { return }
        var sz = quarter % 2 == 1 ? CGSize(width: base.size.height, height: base.size.width) : base.size
        let vis = w.screen?.visibleFrame
        if let vis { let k = min(1, vis.width / sz.width, vis.height / sz.height); sz = CGSize(width: (sz.width * k).rounded(), height: (sz.height * k).rounded()) }
        var f = NSRect(x: (base.mid.x - sz.width / 2).rounded(), y: (base.mid.y - sz.height / 2).rounded(), width: sz.width, height: sz.height)
        if let vis { f.origin.x = max(vis.minX, min(f.origin.x, vis.maxX - f.width)); f.origin.y = max(vis.minY, min(f.origin.y, vis.maxY - f.height)) }
        w.contentAspectRatio = sz
        w.setFrame(f, display: true)
        turnBase?.left = w.frame
    }
    /// The window back to the shape it had before the turn (a new video opens in its place: `carry` drops the turn, and `fitWindow` keeps the width).
    func unturnWindow() {
        // only a window this view turned and that still stands where the turn left it: one turned in full screen or PiP, or
        // moved or resized since, keeps its frame and `fitWindow` shapes it
        guard WindowAspect.locked, quarter % 2 == 1, aspect == nil, !pipOn(), let w = window, !w.styleMask.contains(.fullScreen), let base = turnBase, base.left == w.frame else { turnBase = nil; return }
        var sz = base.size
        let mid = base.mid
        var r = NSRect(x: (mid.x - sz.width / 2).rounded(), y: (mid.y - sz.height / 2).rounded(), width: sz.width, height: sz.height)
        if let vis = w.screen?.visibleFrame {
            let k = min(1, vis.width / sz.width, vis.height / sz.height); sz = CGSize(width: (sz.width * k).rounded(), height: (sz.height * k).rounded())
            r = NSRect(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2, width: sz.width, height: sz.height)
            r.origin.x = max(vis.minX, min(r.origin.x, vis.maxX - r.width)); r.origin.y = max(vis.minY, min(r.origin.y, vis.maxY - r.height))
        }
        w.contentAspectRatio = r.size; w.setFrame(r, display: true)
        turnBase = nil
    }
    func rotate(by q: Int) {
        if onAirPlayScreen { flash(hud, L("Rotation doesn't apply on AirPlay")); return }
        guard backend != nil, videoSize.width > 0, videoSize.height > 0 else { return }
        let before = quarter
        quarter = ((quarter + q) % 4 + 4) % 4
        if pictureZoom > 1 { setPictureZoom(1, pan: .zero) }
        needsLayout = true; layoutSubtreeIfNeeded()
        CATransaction.begin(); CATransaction.setDisableActions(true); applyPictureZoom(); CATransaction.commit()
        turnWindow(from: before)
        needsLayout = true
        flash(hud, quarter == 0 ? L("Rotation: None") : String(format: L("Rotation: %d°"), quarter * 90))
    }
    /// The video's own shape (zero for sound only).
    private(set) var videoSize = CGSize.zero
    var videoSizeForTest: CGSize { videoSize }
    var hasScrubEngineForTest: Bool { engine != nil }
    /// The video's height in pixels, for Actual Size (`videoSize` is only a shape for a Matroska file whose display size is a ratio).
    private(set) var videoPixelHeight: CGFloat = 0
    /// Where the picture goes inside the player, for a chosen aspect ratio: whole (Fit), covering with the edges cut (Fill), or the
    /// whole area (Stretch). With no ratio chosen the layers fill the area and the layer's own gravity does the same (`videoFit.gravity`).
    private func pictureRect() -> CGRect {
        let b = videoHost.bounds
        guard var a = aspect, b.width > 0, b.height > 0, videoFit != .stretch else { return b }
        if quarter % 2 == 1 { a = 1 / a }                       // the ratio is of the picture as seen; `b` is its turned space
        let wide = b.width / b.height > a                       // the player is wider than the picture
        let w = (wide == (videoFit == .fit)) ? b.height * a : b.width, h = (wide == (videoFit == .fit)) ? b.height : b.width / a
        return CGRect(x: b.midX - w / 2, y: b.midY - h / 2, width: w, height: h)
    }
    private func applyVideoFit() {
        // with a ratio chosen the layers are shaped to it and stretched into that shape; else gravity does it. Every layer is
        // fixed here, not only the current one: a suspended native player brings back a new layer (revive), and the scrub layer is separate.
        let g = aspect == nil ? videoFit.gravity : .resize, r = pictureRect()
        let b = videoHost.bounds
        func set(_ l: CALayer) {
            let want = aspect == nil ? b : r
            if let p = l as? AVPlayerLayer { if p.videoGravity != g { p.videoGravity = g } }
            else if let d = l as? AVSampleBufferDisplayLayer { if d.videoGravity != g { d.videoGravity = g } }
            else { l.sublayers?.forEach(set); return }
            // turned or zoomed, the scrub layer carries a transform: its size and position, never its frame
            if (quarter != 0 || flipH || flipV || pictureZoom != 1), l === scrubLayer {
                let bb = CGRect(origin: .zero, size: want.size), pos = CGPoint(x: self.bounds.midX, y: self.bounds.midY)     // as layout() puts it: the zoom and turn are in the transform
                if l.bounds != bb { l.bounds = bb }; if l.position != pos { l.position = pos }
            }
            else if l.frame != want { l.frame = want }
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        videoHost.masksToBounds = true; layer?.masksToBounds = true
        set(videoHost); set(scrubLayer)
        CATransaction.commit()
    }
    /// The aspect ratio chosen for this video (width over height); nil = the video's own. Kept for this playback only: a new video is a new view.
    private(set) var aspect: Double?
    /// The window takes the picture's shape (not in full screen: there it fills the screen, and the shape comes back on leaving).
    func fitWindow() {
        let s = shape
        guard s.width > 0, s.height > 0, let w = window, !w.styleMask.contains(.fullScreen) else { return }
        // unlocked (issue 23): any shape; a window is fitted to its first video only, later ones keep the shape the user gave it
        if !WindowAspect.locked {
            w.resizeIncrements = NSSize(width: 1, height: 1)          // clears contentAspectRatio
            if Self.freeShaped.contains(ObjectIdentifier(w)) { applyVideoFit(); return }
            Self.freeShaped.insert(ObjectIdentifier(w))
        }
        else { w.contentAspectRatio = s }
        var f = w.frame
        f.size.height = f.width * s.height / s.width
        if let vis = w.screen?.visibleFrame, f.height > vis.height {   // a remembered width with a tall video: fit the screen
            f.size = NSSize(width: vis.height * s.width / s.height, height: vis.height)
        }
        if let vis = w.screen?.visibleFrame { f.origin.y = max(vis.minY, min(f.origin.y, vis.maxY - f.height)) }
        if f != w.frame { w.setFrame(f, display: true) }
    }
    /// Windows already fitted to a video while the aspect ratio is unlocked: they keep the shape the user gives them.
    static var freeShaped = Set<ObjectIdentifier>()
    /// Lock Window Aspect Ratio turned on or off: on takes the picture's shape again, off frees the window as it stands.
    func windowAspectChanged() {
        if window?.isKeyWindow == true || window?.isMainWindow == true { flash(hud, WindowAspect.locked ? L("Window Aspect Ratio: Locked") : L("Window Aspect Ratio: Free")) }
        guard let w = window, !w.styleMask.contains(.fullScreen), !pipOn() else { return }
        if WindowAspect.locked { Self.freeShaped.remove(ObjectIdentifier(w)); fitWindow() }
        else { w.resizeIncrements = NSSize(width: 1, height: 1); Self.freeShaped.insert(ObjectIdentifier(w)) }
    }
    func setAspect(_ r: Double?, badge: Bool = true) {
        if onAirPlayScreen { flash(hud, L("Aspect ratios don't apply on AirPlay")); return }
        aspect = r
        applyVideoFit()
        fitWindow()
        if badge { flash(hud, String(format: L("Aspect Ratio: %@"), r.map(AspectRatio.name) ?? L("Default"))) }
    }
    /// Default, then each preset, then Default again.
    func cycleAspect() {
        let all = AspectRatio.presets.map(\.ratio)
        guard let a = aspect, let i = all.firstIndex(where: { abs($0 - a) < 0.001 }) else { setAspect(aspect == nil ? all[0] : nil); return }
        setAspect(i + 1 < all.count ? all[i + 1] : nil)
    }
    /// Custom…: asks for W:H in a sheet.
    func askCustomAspect() {
        guard let w = window else { return }
        let alert = NSAlert()
        alert.messageText = L("Custom Aspect Ratio")
        alert.informativeText = L("Enter the width and height of the picture, such as 16:9 or 2.2:1.")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.stringValue = aspect.map(AspectRatio.name) ?? ""
        field.placeholderString = "16:9"
        alert.accessoryView = field
        alert.addButton(withTitle: L("Set"))
        alert.addButton(withTitle: L("Cancel"))
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: w) { [weak self] r in
            guard let self, r == .alertFirstButtonReturn else { return }
            if let v = AspectRatio.parse(field.stringValue) { self.setAspect(v) } else { self.flash(self.hud, L("That is not an aspect ratio")) }
        }
    }
    var videoGravities: [AVLayerVideoGravity] {
        var out: [AVLayerVideoGravity] = []
        func walk(_ l: CALayer) { if let p = l as? AVPlayerLayer { out.append(p.videoGravity) } else if let d = l as? AVSampleBufferDisplayLayer { out.append(d.videoGravity) }; l.sublayers?.forEach(walk) }
        walk(videoHost); walk(scrubLayer)
        return out
    }
    private(set) var controlsPinned = false
    private(set) var infoPinned = InfoMemory.pinned
    /// Quick Look: the control bar stays up from the start, no badge (there is no pointer to bring it back).
    func pinControlsQuietly() { controlsPinned = true; controlsHiddenByUser = false; showControls() }
    func togglePinControls() {
        controlsPinned.toggle()
        if controlsPinned { controlsHiddenByUser = false; showControls() } else { scheduleHide() }
        flash(hud, L(controlsPinned ? "Controls Pinned" : "Controls Unpinned"))
    }
    func togglePinInfo() {
        infoPinned.toggle(); InfoMemory.pinned = infoPinned
        if infoPinned, infoPanel.isHidden { setInfo(true) }
        chrome(true, 0.12)
        if !infoPinned { scheduleHide() }
        flash(hud, L(infoPinned ? "Info Pinned" : "Info Unpinned"))
    }
    func tourView(_ t: ControlBar.TourTarget) -> NSView { controls.tourView(t) }
    func tourRect(_ t: ControlBar.TourTarget) -> NSRect? {
        let v = controls.tourView(t)
        return v.isHidden || v.window == nil ? nil : v.convert(v.bounds, to: nil)
    }

    /// The controls fade `s` seconds after the last call. One timer serves every pointer move: it only moves the deadline.
    private var hideAt = 0.0, hideTimer: Timer?
    private func scheduleHide(after s: Double = 0.8) {
        if pinControls || controlsPinned { hideTimer?.invalidate(); hideTimer = nil; return }
        if NSWorkspace.shared.isVoiceOverEnabled { hideTimer?.invalidate(); hideTimer = nil; return }   // HIG: avoid time-boxed UI for assistive tech
        hideAt = CACurrentMediaTime() + s
        if let t = hideTimer, t.isValid, t.fireDate.timeIntervalSinceNow <= s { return }       // the pending timer fires first and re-arms for the new deadline
        hideTimer?.invalidate()
        let t = Timer(timeInterval: s, repeats: false) { [weak self] _ in self?.hideTimerFired() }
        RunLoop.main.add(t, forMode: .common)
        hideTimer = t
    }
    private func hideTimerFired() {
        hideTimer = nil
        let left = hideAt - CACurrentMediaTime()
        if left > 0.01 {                                                    // the deadline moved while this waited
            let t = Timer(timeInterval: left, repeats: false) { [weak self] _ in self?.hideTimerFired() }
            RunLoop.main.add(t, forMode: .common); hideTimer = t
            return
        }
        guard !dragging, !controls.isMouseInside, !overWindowButtons, !pointerOverOverlay() else { return }
        NSAnimationContext.runAnimationGroup { $0.duration = Motion.d(0.25); controls.animator().alphaValue = 0 }
        if isPlayingNow { chrome(false, 0.25) }   // paused: the list and info stay up
        previewBubble.show(false)
        setWindowButtons(visible: false, duration: 0.25)
        if window?.isKeyWindow == true { NSCursor.setHiddenUntilMouseMoves(true) }
    }

    // MARK: file info

    /// What decodes this file, for the info panel.
    private var decoderName: String {
        switch backend {
        case let n as NativePlayback: return n.usesFFmpegAudio ? "Hardware video, FFmpeg audio" : "Hardware (VideoToolbox)"
        case is FFPlayback: return "Software (FFmpeg)"
        case is AVPlayerPlayback: return "AVFoundation"
        default: return "—"
        }
    }

    /// This video for Help › Submit Bug Report: what the info panel lists (without the file's name), how it is being played, how
    /// evenly its pictures are timed, and the screen it is on. A report of judder had nothing to go on (a user, 2026-12-13).
    func reportText(check: Bool = true) async -> String {
        guard let url = loadedURL else { return "  (nothing open)\n" }
        // what the person sees, before anything decodes again: only a paused picture can be read back
        let screen = playingOrResuming ? nil : shownPicture()
        var noScreen = "not readable"
        if #unavailable(macOS 14.4) { noScreen = "not readable before macOS 14.4" }
        // FFWD's own picture changes are not faults
        let adjusted = Picture.active != nil || HDRMode.current == .vivid && screen.map { VividRenderer.isHDR($0) } == true
        if adjusted { noScreen = "not compared, picture adjustments are on" }
        let at = shownSeconds, layer = scrubLayer.isHidden ? "the player" : "the exact-frame layer"
        var out = url.isFileURL ? "  File type: .\(url.pathExtension.lowercased())\n" : "  A web video (\(webPage != nil ? "page through yt-dlp" : "direct address"))\n"
        if url.isFileURL || webPage == nil {
            let info = await MediaInfo.load(url, mkv: mkv, decoder: decoderName)
            for sec in info.sections {
                out += "  \(sec.title)\n"
                for (k, v) in sec.rows where k != L("Name") { out += "    \(k): \(v)\n" }
            }
        }
        guard !tornDown else { return out }
        out += "  Playback\n    Player: \(backend.map { String(describing: type(of: $0)) } ?? "none") (\(decoderName))\n"
        out += String(format: "    Speed: %.2f×, %@, at %.1f of %.1f s\n", rate, playingOrResuming ? "playing" : "paused", shownSeconds, duration)
        out += "    Picture: \(HDRMode.current == .vivid ? "Vivid" : "Default")\(Picture.active.map { p in String(format: " with a preset (brightness %g, contrast %g, saturation %g, gamma %g, hue %g)", p.brightness, p.contrast, p.saturation, p.gamma, p.hue) } ?? ""), \(videoFit), video \(Int(videoSize.width))×\(Int(videoSize.height)) in a \(Int(bounds.width))×\(Int(bounds.height)) pt view\(window?.styleMask.contains(.fullScreen) == true ? ", full screen" : "")\n"
        if let ix = index, ix.byPTS.count > 2, ix.timescale > 0 {
            // gaps between pictures in the order they are shown: an uneven file judders in any player that doesn't smooth it
            var gaps = [Double](); gaps.reserveCapacity(ix.byPTS.count)
            var last = ix.samples[Int(ix.byPTS[0])].pts
            for i in ix.byPTS.dropFirst() { let t = ix.samples[Int(i)].pts; gaps.append(Double(t - last) * 1000 / Double(ix.timescale)); last = t }
            let sorted = gaps.sorted(), mid = sorted[sorted.count / 2], off = gaps.filter { abs($0 - mid) > max(0.5, mid * 0.1) }.count
            out += String(format: "    Frame times: %d pictures, %.3f per second on average; gap between pictures median %.2f ms, shortest %.2f, longest %.2f; %d gaps (%.1f%%) more than 10%% off the median\n",
                          ix.byPTS.count, Double(gaps.count) / max(0.001, gaps.reduce(0, +) / 1000), mid, sorted.first!, sorted.last!, off, Double(off) * 100 / Double(gaps.count))
        } else { out += "    Frame times: not read for this player\n" }
        out += "    Picture from: \(layer)\n" + subtitleReport(at: at)
        if check, url.isFileURL {
            let length = duration
            out += await Task.detached(priority: .userInitiated) { DriveReport.text(url, duration: length) }.value
            guard !tornDown else { return out }
        }
        if !check { out += "  Picture check: only for the window in front\n" }
        else if url.isFileURL, let ix = index {
            out += await Task.detached(priority: .userInitiated) { BlockCheck.text(url: url, index: ix, at: at, screen: adjusted ? nil : screen, noScreen: noScreen) }.value
        } else if (backend as? NativePlayback)?.stretches != nil {
            out += "  Picture check: still reading this large file, make the report again in a moment\n"
        } else { out += "  Picture check: only for MP4, MOV and Matroska files on FFWD's own player\n" }
        guard !tornDown else { return out }
        if let sc = window?.screen {
            let hz = sc.maximumFramesPerSecond, lo = sc.maximumRefreshInterval > 0 ? 1 / sc.maximumRefreshInterval : 0
            out += String(format: "    Screen: up to %d Hz%@, %d×%d pt at %.0f×, extra brightness now %.1f×\n", hz, lo > 0 && Int(lo.rounded()) != hz ? String(format: " (variable, down to %.0f Hz)", lo) : "",
                          Int(sc.frame.width), Int(sc.frame.height), sc.backingScaleFactor, sc.maximumExtendedDynamicRangeColorComponentValue)
        }
        return out
    }

    /// For the bug report (a user's picture subtitles showed nothing, and the report couldn't say why): which are on, how the
    /// file stores them, what loading made of them and what should be on screen now. No text, pictures or names.
    private func subtitleReport(at t: Double) -> String {
        var out = "  Subtitles shown\n"
        for n in mkv?.tracks.filter({ $0.type == 17 }) ?? [] {
            out += "    File's track \(n.number): \(n.codecID), stored \(n.storage), \(mkv?.packets[n.number]?.count ?? 0) blocks\n"
        }
        for (i, s) in captionSources.enumerated() {
            switch s {
            case .embedded: out += "    Choice \(i + 1): built in, drawn by macOS\n"
            case .unsupported: out += "    Choice \(i + 1): cannot be shown\n"
            case .cues(_, let c): out += "    Choice \(i + 1): \(c.first?.pic.map { "pictures, track \($0.0.track), \($0.0.failed) failed" } ?? "text"), \(c.count) lines\n"
            }
        }
        for (name, choice) in [("First", captionChoice), ("Second", captionChoice2)] {
            guard let i = choice, captionSources.indices.contains(i) else { out += "    \(name) on: none\n"; continue }
            out += "    \(name) on: choice \(i + 1)"
            if case .cues(_, let c) = captionSources[i] {
                let time = t - captionOverlay.delay
                if let cue = c.last(where: { $0.start <= time && $0.end > time }) {
                    if let (d, n) = cue.pic {
                        if let p = d.picture(n) { out += "; now a \(p.image.width)×\(p.image.height) picture at (\(Int(p.rect.minX)), \(Int(p.rect.minY))) of \(Int(p.canvas.width))×\(Int(p.canvas.height))" }
                        else { out += "; a picture is due now and there is none" }
                    } else { out += "; a line of \(cue.text.count) characters is due now" }
                } else { out += "; nothing due now" }
            }
            out += "\n"
        }
        out += String(format: "    Delay %.1f s, size %d%%, height %d%%\n", captionOverlay.delay, Int(SubtitleSize.scale * 100), Int(SubtitlePosition.percent))
        return out
    }

    private func shownPicture() -> CVPixelBuffer? {
        func find(_ l: CALayer) -> AVSampleBufferDisplayLayer? {
            if let d = l as? AVSampleBufferDisplayLayer, !d.isHidden { return d }
            return l.sublayers?.reversed().lazy.compactMap(find).first
        }
        let layer = scrubLayer.isHidden ? find(videoHost) : scrubLayer
        if #available(macOS 14.4, *) { return layer?.sampleBufferRenderer.displayedPixelBuffer() }
        return nil
    }

    /// The info panel's Frame row: the frame on screen, counted from 1, of how many. Exact where there is a frame table
    /// (MP4, MOV, Matroska); from the frame rate on a file FFmpeg plays (≈); none for web, AVPlayer or sound-only files.
    /// Place of the frame on screen in presentation order (0 = first), where there is a frame table.
    var frameOrdinal: Int? {
        guard let index, !index.byPTS.isEmpty else { return nil }
        if let d = target, let i = index.byPTS.firstIndex(of: Int32(d)) { return i }
        return index.ordinal(at: shownSeconds)
    }
    private var lastFrameNote = 0.0
    private func noteFrame(force: Bool = false) {
        guard !infoPanel.isHidden else { return }
        let playing = backend?.isPlaying == true
        let now = CACurrentMediaTime()
        if playing, !force, now - lastFrameNote < 0.25 { return }    // a few times a second while it plays
        lastFrameNote = now
        var line: String?
        if let index, let o = frameOrdinal {
            line = String(format: L("%@ of %@"), (o + 1).formatted(), index.byPTS.count.formatted())
        } else if let ff = backend as? FFPlayback, ff.frameRate > 0 {
            let n = Int((shownSeconds * ff.frameRate).rounded(.down)) + 1
            let total = duration > 0 ? Int((duration * ff.frameRate).rounded()) : 0
            line = "≈ " + (total > 0 ? String(format: L("%@ of %@"), min(n, total).formatted(), total.formatted()) : n.formatted())
        }
        infoPanel.setFrame(line)
    }

    private func setInfo(_ on: Bool) {
        // hiding unpins it (⇧I) but keeps the row a click picked: that choice is remembered (owner 2026-12-21, replacing "shown again: every line", 2026-12-15)
        if !on { infoPinned = false; InfoMemory.pinned = false }
        infoPanel.isHidden = !on
        onInfoToggled?(on)
        if on { showControls() }                       // up with the controls, fading with them while playing
        guard on, infoTask == nil, let url = loadedURL else { return }
        // a web video: read what plays (its saved file or stream), named by its title rather than the page's address
        let src = mediaURL ?? url, name = url.isFileURL ? nil : title
        infoPanel.opening(name ?? url.lastPathComponent); needsLayout = true
        infoTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let info = await MediaInfo.load(src, mkv: self.mkv, decoder: self.decoderName, name: name)
            guard !Task.isCancelled else { return }
            self.infoPanel.show(info)
            self.noteFrame(force: true)
            self.needsLayout = true
        }
    }

    /// Bring the controls and overlays up (then they fade again if playing).
    func reveal() { showControls() }

    /// A short message in the middle of the picture (the playlist's "3 of 12: name" when it's hidden).
    func announce(_ text: String) { flash(status, text) }
    /// The small badge every setting change shows.
    func badge(_ text: String) { flash(hud, text) }

    private func flash(_ f: NSTextField, _ text: String, hold: Bool = false, width: CGFloat? = nil) {
        f.stringValue = text
        wakeClock()
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        let w = min(width ?? max(90, f.attributedStringValue.size().width + 28), bounds.width - 40)
        f.lineBreakMode = .byTruncatingMiddle
        f.frame.size.width = w
        if f === hud { needsLayout = true; layoutSubtreeIfNeeded() } else { f.frame.origin.x = bounds.midX - w / 2 }
        flashFades[ObjectIdentifier(f)]?.cancel()
        flashFades[ObjectIdentifier(f)] = nil
        // a fade still running from the last flash would otherwise finish after this one and hide it
        NSAnimationContext.runAnimationGroup { $0.duration = Motion.d(0); f.animator().alphaValue = 1 }
        f.alphaValue = 1
        if hold { return }
        let work = DispatchWorkItem { [weak f] in
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = Motion.d(0.5)
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                f?.animator().alphaValue = 0
            })
        }
        flashFades[ObjectIdentifier(f)] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }
    private var flashFades: [ObjectIdentifier: DispatchWorkItem] = [:]
}


/// The one backing of every panel and badge over the picture (owner 2026-12-21: the playlist, Library, info panel, volume and
/// speed badges each looked different): the HUD material blended inside the window, with the same dark tint so text reads
/// over a bright picture, 10 pt corners.
enum Glass {
    static let radius: CGFloat = 10, shade: CGFloat = 0.3
    static func make() -> NSVisualEffectView { let e = NSVisualEffectView(); style(e); return e }
    static func style(_ e: NSVisualEffectView, radius r: CGFloat = radius) {
        e.material = .hudWindow; e.blendingMode = .withinWindow; e.state = .active
        e.wantsLayer = true; e.layer?.cornerRadius = r; e.layer?.masksToBounds = true
        if !e.subviews.contains(where: { $0.identifier == tint }) {
            let t = NSView(); t.identifier = tint; t.wantsLayer = true; t.layer?.backgroundColor = NSColor.black.withAlphaComponent(shade).cgColor
            t.frame = e.bounds; t.autoresizingMask = [.width, .height]; e.addSubview(t, positioned: .below, relativeTo: nil)
        }
    }
    private static let tint = NSUserInterfaceItemIdentifier("glassTint")
}
/// A rounded message badge whose text sits in the middle of the box, vertically as well.
final class BadgeLabel: NSTextField {
    override class var cellClass: AnyClass? { get { CenteredCell.self } set {} }
    // the same glass as the playlist, Library and info panel (owner 2026-12-21); the text sits on it in `inner`
    private let glass = Glass.make(), inner = NSTextField(labelWithString: "")

    convenience init() {
        self.init(frame: .zero)
        isEditable = false; isSelectable = false; isBordered = false; drawsBackground = false
        appearance = NSAppearance(named: .darkAqua)
        inner.cell = CenteredCell(textCell: ""); inner.isEditable = false; inner.isSelectable = false; inner.isBordered = false; inner.drawsBackground = false
        addSubview(glass); addSubview(inner)
    }
    override var stringValue: String { get { inner.stringValue } set { inner.stringValue = newValue; needsLayout = true } }
    override var attributedStringValue: NSAttributedString { get { inner.attributedStringValue } set { inner.attributedStringValue = newValue } }
    override var font: NSFont? { get { inner.font } set { inner.font = newValue } }
    override var textColor: NSColor? { get { inner.textColor } set { inner.textColor = newValue } }
    override var alignment: NSTextAlignment { get { inner.alignment } set { inner.alignment = newValue } }
    override var lineBreakMode: NSLineBreakMode { get { inner.lineBreakMode } set { inner.lineBreakMode = newValue } }
    override func layout() { super.layout(); glass.frame = bounds; inner.frame = bounds.insetBy(dx: 8, dy: 0) }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }

    final class CenteredCell: NSTextFieldCell {
        override func titleRect(forBounds r: NSRect) -> NSRect {
            var t = super.titleRect(forBounds: r)
            let h = cellSize(forBounds: r).height
            t.origin.y = r.minY + (r.height - h) / 2
            t.size.height = h
            return t
        }
        override func drawInterior(withFrame f: NSRect, in v: NSView) { super.drawInterior(withFrame: titleRect(forBounds: f), in: v) }
    }
}

// MARK: - Controls

/// Reduce Motion: fades and slides run instantly.
enum Motion {
    private static var reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    private static let watch = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { _ in
        reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    /// Reads the setting once and again when it changes (a pointer move asks several times).
    static func d(_ seconds: Double) -> Double { _ = watch; return reduce ? 0 : seconds }
    /// Reduce Motion is on: a slide becomes a short fade (`fade`), never a jump.
    static var reduced: Bool { _ = watch; return reduce }
    static let fade = 0.15
}

/// A text label that VoiceOver can press (the right-hand time on the control bar switches between length and time left).
final class PressLabel: NSTextField {
    var onPress: (() -> Void)?
    override func accessibilityPerformPress() -> Bool { onPress?(); return onPress != nil }
}

final class ControlBar: NSView {
    enum TourTarget { case seekBar, speed, captions }
    func tourView(_ t: TourTarget) -> NSView { t == .seekBar ? scrubber : t == .speed ? rateButton : captionsButton }
    let scrubber = Scrubber()
    private let play = NSButton()
    private let timeLabel = NSTextField(labelWithString: "0:00")
    private var shownSec = -1, shownRemaining = false      // what setTime last formatted
    private let durLabel = PressLabel(labelWithString: "0:00")
    private let rateButton = DragButton()
    private let muteButton = NSButton()
    var volumeSliderForTest: VolumeSlider { volume }
    private let volume = VolumeSlider(value: 1, minValue: 0, maxValue: Double(Boost.maxVolume), target: nil, action: nil)
    private let gradient = CAGradientLayer()
    private var fadeReach: CGFloat = 0                   // how far the fade goes above the bar
    private let pill = CALayer()                       // the FFWD style's backing (PlayerStyle), in place of the gradient
    private var styleObserver: NSObjectProtocol?
    private var style = PlayerStyle.current
    /// Both styles keep the gradient up from the bottom edge; FFWD only turns the speed and the played bar coral (owner
    /// 2026-12-12: no dark bar, no new elements, colour only).
    func applyStyle() {
        style = PlayerStyle.current
        let ffwd = style == .ffwd
        gradient.isHidden = false; pill.isHidden = true
        pill.backgroundColor = PlayerStyle.pillColor()
        scrubber.accent = ffwd ? PlayerStyle.coral : .white
        setRate(Float(playbackRate)); needsLayout = true
    }
    var onPlay: (() -> Void)?
    var onRate: ((NSView) -> Void)?
    var onCaptions: ((NSView) -> Void)?
    /// A drag on the speed figure or the subtitles button, a step at a time (`DragButton`): +1 right or up, −1 left or down.
    var onRateDrag: ((Int) -> Void)?, onCaptionDrag: ((_ sideways: Bool, _ by: Int) -> Void)?
    var onQuality: ((NSView) -> Void)?
    private let qualityButton = NSButton()
    private var qualityShown = false
    /// A streamed video: the quality button, with the cap it is set to.
    func setQuality(_ name: String) {
        qualityShown = true
        qualityButton.attributedTitle = NSAttributedString(string: name, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor(white: 1, alpha: 0.75)])
        qualityButton.toolTip = String(format: L("Stream quality: %@"), name)
        needsLayout = true
    }
    @objc private func tapQuality() { onQuality?(qualityButton) }
    var onFullScreen: (() -> Void)?
    private let captionsButton = DragButton()
    /// AirPlay: the system's route picker, on the bar only while AVPlayer plays the file.
    /// The AirPlay button is made when a video that can use it opens (the first one costs about 20 ms, which a file that can't use it needn't pay).
    private var airPlayView: AVRoutePickerView?
    var airPlay: AVRoutePickerView {
        if let v = airPlayView { return v }
        let v = AVRoutePickerView()
        v.isRoutePickerButtonBordered = false
        v.isHidden = true
        v.alphaValue = 0                                // never seen: it lies under FFWD's button and only opens the macOS list from there
        v.setAccessibilityElement(false); v.setAccessibilityHidden(true)
        addSubview(v, positioned: .below, relativeTo: airPlayOffer)
        airPlayView = v
        return v
    }
    private var airPlayShown = false
    /// FFWD's own button (`showAirPlay`): the symbol, and on a TV "On TV" on coral. Apple's says neither, and its click only opens the list.
    var onAirPlay: (() -> Void)?
    private var airPlayOfferView: NSButton?
    private var airPlayOffer: NSButton {
        if let b = airPlayOfferView { return b }
        let b = NSButton()
        b.isBordered = false; b.contentTintColor = .white; b.isHidden = true
        b.wantsLayer = true; b.layer?.cornerRadius = 8; b.imageHugsTitle = true; b.imagePosition = .imageOnly
        b.image = NSImage(systemSymbolName: "airplayvideo", accessibilityDescription: "AirPlay")?.withSymbolConfiguration(.init(pointSize: 14, weight: .semibold))
        b.target = self; b.action = #selector(tapAirPlay)
        b.toolTip = L("AirPlay"); b.setAccessibilityLabel(L("AirPlay"))
        addSubview(b)
        airPlayOfferView = b
        return b
    }
    private var airPlayOfferShown = false, airPlayOnTV = false
    /// Where the menu opens: the button, or the last one on the bar when a narrow window has dropped it.
    var airPlayAnchor: NSView { airPlayOfferShown && !airPlayOffer.isHidden ? airPlayOffer : fullButton }
    var airPlaySaysOnTV: Bool { airPlayOnTV && airPlayOffer.imagePosition == .imageLeading }
    private var airPlayTV: String?
    private var onTVTitle: NSAttributedString {
        let n = airPlayTV ?? L("On TV")
        return NSAttributedString(string: " " + (n.count > 18 ? n.prefix(17).trimmingCharacters(in: .whitespaces) + "…" : n), attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor(srgbRed: 0.17, green: 0.06, blue: 0.04, alpha: 1)])
    }
    @objc private func tapAirPlay() { onAirPlay?() }
    var airPlayOfferIsShown: Bool { airPlayOfferShown }      // not isHidden: a narrow bar hides it for lack of room
    private let fullButton = NSButton()
    var onMute: (() -> Void)?
    var onVolume: ((Float) -> Void)?
    var duration: Double = 0 { didSet { refreshDuration(); markLoop(); needsLayout = true } }
    /// The A-B loop's points in seconds, shown on the seek bar as red lines (owner 2026-12-13).
    var loop: (a: Double?, b: Double?) = (nil, nil) { didSet { markLoop() } }
    private func markLoop() { scrubber.loopMarks = duration > 0 ? [loop.a, loop.b].compactMap { $0 }.map { max(0, min(1, $0 / duration)) } : [] }
    /// The right-hand time shows what is left ("-12:34") instead of the length; click it to switch.
    private var showRemaining = UserDefaults.standard.bool(forKey: "showRemaining")
    /// The playback speed: the time left is real time at this speed (10 minutes of video left at 2x shows "-5:00").
    private var playbackRate: Double = 1
    private func refreshDuration() {
        durLabel.stringValue = showRemaining ? "-" + Self.fmt(max(0, duration - time) / playbackRate) : Self.fmt(duration)
    }
    @objc private func tapDuration() {
        showRemaining.toggle()
        UserDefaults.standard.set(showRemaining, forKey: "showRemaining")
        refreshDuration()
        updateDurationHelp()
        needsLayout = true
    }
    private func updateDurationHelp() {
        durLabel.toolTip = showRemaining ? L("Time left at this speed (click for total length)") : L("Total length (click for time left)")
        durLabel.setAccessibilityLabel(showRemaining ? L("Time left") : L("Total length"))
    }
    private(set) var time: Double = 0
    var isMouseInside: Bool {
        guard let w = window else { return false }
        return bounds.contains(convert(w.mouseLocationOutsideOfEventStream, from: nil))
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // Increase Contrast: a near-opaque backing instead of the soft fade
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        if contrast { gradient.colors = [NSColor(white: 0, alpha: 0.92).cgColor, NSColor(white: 0, alpha: 0.6).cgColor] }
        else {
            // a squared fade (nine stops) reaching 24 pt above the bar: a straight two-colour ramp ended at the bar's top in a
            // visible edge (owner 2026-12-15: "could be just a touch smoother"). It runs out flat; behind the controls about as
            // dark as before (0.45 at 20 pt, was 0.48). A cosine S-curve over 40 pt was tried first: no edge, but too heavy.
            let n = 9, stops = (0..<n).map { Double($0) / Double(n - 1) }
            gradient.colors = stops.map { NSColor(white: 0, alpha: 0.75 * (1 - $0) * (1 - $0)).cgColor }
            gradient.locations = stops.map { NSNumber(value: $0) }
        }
        fadeReach = contrast ? 0 : 24
        gradient.startPoint = CGPoint(x: 0.5, y: 0); gradient.endPoint = CGPoint(x: 0.5, y: 1)
        layer?.addSublayer(gradient)
        pill.cornerRadius = 20; pill.isHidden = true
        layer?.addSublayer(pill)
        play.isBordered = false
        play.contentTintColor = .white
        play.target = self; play.action = #selector(tapPlay)
        rateButton.isBordered = false
        rateButton.setAccessibilityLabel(L("Playback speed"))
        rateButton.toolTip = L("Playback speed: click for a menu, or drag sideways to change it")
        rateButton.setAccessibilityHelp(L("Click for a menu, or drag sideways to change the speed"))
        captionsButton.setAccessibilityHelp(L("Click for a menu. Drag sideways to move subtitles lower or higher, or up and down to change their size"))
        for b in [captionsButton, fullButton] { b.isBordered = false; b.contentTintColor = .white; b.target = self }
        captionsButton.action = #selector(tapCaptions); captionsButton.setAccessibilityLabel(L("Subtitles")); captionsButton.toolTip = L("Subtitles")
        fullButton.action = #selector(tapFull); fullButton.setAccessibilityLabel(L("Full screen"))
        setCaptions(available: false, on: false)
        rateButton.target = self; rateButton.action = #selector(tapRate)
        rateButton.onStep = { [weak self] sideways, by in if sideways { self?.onRateDrag?(by) } }
        captionsButton.onStep = { [weak self] sideways, by in self?.onCaptionDrag?(sideways, by) }
        qualityButton.isBordered = false; qualityButton.target = self; qualityButton.action = #selector(tapQuality)
        qualityButton.setAccessibilityLabel(L("Stream quality")); qualityButton.isHidden = true
        for l in [timeLabel, durLabel] {
            l.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            l.textColor = NSColor(white: 1, alpha: 0.9)
        }
        durLabel.alignment = .right
        durLabel.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(tapDuration)))
        updateDurationHelp()
        durLabel.setAccessibilityRole(.button)
        durLabel.setAccessibilityElement(true)
        durLabel.onPress = { [weak self] in self?.tapDuration() }
        muteButton.isBordered = false
        muteButton.contentTintColor = .white
        muteButton.target = self; muteButton.action = #selector(tapMute)
        volume.controlSize = .small
        volume.isContinuous = true
        volume.appearance = NSAppearance(named: .darkAqua)
        volume.trackFillColor = .white
        volume.target = self; volume.action = #selector(slideVolume)
        volume.setAccessibilityLabel(L("Volume"))
        volume.toolTip = L("Volume (↑ ↓ or two-finger swipe); the right half boosts past 100%. Double-click: 100%")
        volume.setAccessibilityCustomActions([NSAccessibilityCustomAction(name: L("Set volume to 100%")) { [weak self] in self?.volume.resetTo100(); return true }])
        [play, muteButton, volume, timeLabel, scrubber, durLabel, rateButton, captionsButton, qualityButton, fullButton].forEach(addSubview)
        setTime(0, playing: true)
        setVolume(1, muted: false)
        refreshTips()
        shortcutObserver = NotificationCenter.default.addObserver(forName: Shortcuts.changed, object: nil, queue: .main) { [weak self] _ in self?.refreshTips() }
        styleObserver = NotificationCenter.default.addObserver(forName: PlayerStyle.changed, object: nil, queue: .main) { [weak self] _ in self?.applyStyle() }
        applyStyle()
    }
    private var shortcutObserver: NSObjectProtocol?
    deinit { [shortcutObserver, styleObserver].compactMap { $0 }.forEach(NotificationCenter.default.removeObserver) }

    /// "Mute (M)": the tooltip names the key the shortcut table has now, so a remapped key shows correctly.
    private func tip(_ title: String, _ a: ShortcutAction) -> String {
        guard let k = Shortcuts.shared.items.first(where: { $0.action == a && !$0.key.isEmpty })?.label else { return title }
        return "\(title) (\(k))"
    }
    private var isPlaying = true, isMuted = false, isFullScreen = false
    func refreshTips() {
        play.toolTip = tip(L("Play/Pause"), .playPause)
        play.setAccessibilityLabel(isPlaying ? L("Pause") : L("Play"))
        muteButton.toolTip = tip(isMuted ? L("Unmute") : L("Mute"), .mute)
        fullButton.toolTip = tip(isFullScreen ? L("Exit full screen") : L("Full screen"), .toggleFullScreen)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        gradient.frame = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height + fadeReach)   // past the top: a layer only, clicks unchanged
        pill.frame = NSRect(x: PlayerView.edge, y: 8, width: max(0, bounds.width - 2 * PlayerView.edge), height: 40)      // centred on the controls' row (mid)
        CATransaction.commit()
        // Every element sized to what it draws, 20 pt from the edges and 20 pt apart (HIG: consistent spacing); in the pill,
        // 20 pt inside its ends.
        let edge: CGFloat = 20, gap: CGFloat = 20, mid: CGFloat = 28
        func place(_ v: NSView, _ x: CGFloat, _ w: CGFloat, _ h: CGFloat) { v.frame = NSRect(x: x, y: (mid - h / 2).rounded(), width: w, height: h) }
        let playW = Self.playWidth
        let muteW = Self.speakerWidth
        let labelW = ceil(NSAttributedString(string: Self.fmt(max(duration, 600)).replacingOccurrences(of: #"\d"#, with: "0", options: .regularExpression),
                                             attributes: [.font: timeLabel.font!]).size().width) + 4   // + the label's own 2 pt insets
        let rateW = ceil(rateButton.attributedTitle.size().width)
        let fs = window?.styleMask.contains(.fullScreen) == true
        let fullName = fs ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        if fullButton.image?.accessibilityDescription != fullName {
            fullButton.image = NSImage(systemSymbolName: fullName, accessibilityDescription: fullName)?.withSymbolConfiguration(.init(pointSize: 14, weight: .semibold))
        }
        if fs != isFullScreen { isFullScreen = fs; refreshTips() }
        fullButton.setAccessibilityLabel(fs ? L("Exit full screen") : L("Full screen"))
        let fullW = ceil(fullButton.image?.size.width ?? 16), capW = ceil(captionsButton.image?.size.width ?? 20)
        let durW = labelW + (showRemaining ? ceil(NSAttributedString(string: "-", attributes: [.font: durLabel.font!]).size().width) : 0)
        // A narrow window: controls leave one at a time, least needed first, so what stays keeps its size and spacing and the
        // seek bar keeps some length (before, everything stayed and overlapped). Their keys and menu items still work.
        let qualW = ceil(qualityButton.attributedTitle.size().width)
        var on = (volume: true, dur: true, air: airPlayOfferShown, onTV: airPlayOnTV, captions: true, mute: true, time: true, rate: true, quality: qualityShown)
        let tvW = airPlayOnTV ? ceil((airPlayOffer.image?.size.width ?? 18) + onTVTitle.size().width) + 16 : 24      // 8 pt inside each end
        func airW() -> CGFloat { on.onTV ? tvW : 24 }
        func room() -> CGFloat {
            var used = edge + playW + gap + edge + fullW + gap
            if on.time { used += labelW - 4 + gap }
            if on.captions { used += capW + gap }
            if on.quality { used += qualW + gap }
            if on.air { used += airW() + gap }
            if on.volume { used += 72 + gap }
            if on.mute { used += muteW + gap }
            if on.rate { used += rateW + gap }
            if on.dur { used += durW - 4 + gap }
            return bounds.width - used
        }
        let least: CGFloat = 56
        if room() < least { on.volume = false }
        if room() < least { on.dur = false }
        if room() < least { on.onTV = false }                   // the words first, then the button
        if room() < least { on.air = false }
        if room() < least { on.quality = false }
        if room() < least { on.captions = false }
        if room() < least { on.mute = false }
        if room() < least { on.time = false }
        if room() < least { on.rate = false }
        volume.isHidden = !on.volume; durLabel.isHidden = !on.dur; captionsButton.isHidden = !on.captions; qualityButton.isHidden = !on.quality
        muteButton.isHidden = !on.mute; timeLabel.isHidden = !on.time; rateButton.isHidden = !on.rate
        if airPlayOfferShown { airPlayOffer.isHidden = !on.air; airPlayOffer.imagePosition = on.onTV ? .imageLeading : .imageOnly }
        var x = edge
        place(play, x, playW, 28); x += playW + gap
        if on.time { place(timeLabel, x - 2, labelW, 16); x += labelW - 4 + gap }
        var r = bounds.width - edge
        place(fullButton, r - fullW, fullW, 24); r -= fullW + gap
        if on.captions { place(captionsButton, r - capW, capW, 24); r -= capW + gap }
        if on.quality { place(qualityButton, r - qualW, qualW, 24); r -= qualW + gap }
        if airPlayShown { place(airPlay, (on.air ? r : bounds.width - edge) - 24, 24, 24) }      // unseen: where the macOS list points
        if on.air { place(airPlayOffer, r - airW(), airW(), 24); r -= airW() + gap }
        if on.volume { place(volume, r - 74, 76, 20); r -= 72 + gap }          // the slider draws its knob 2 pt inside its frame
        if on.mute { place(muteButton, r - muteW, muteW, 24); r -= muteW + gap }
        if on.rate { place(rateButton, r - rateW, rateW, 24); r -= rateW + gap }
        if on.dur { place(durLabel, r - durW + 2, durW, 16); r -= durW - 4 + gap }
        // the bar's track is inset 6 pt inside its frame
        place(scrubber, x - 6, max(24, r - x + 12), 28)
    }

    static let playWidth: CGFloat = ["play.fill", "pause.fill"]
        .compactMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 16, weight: .semibold))?.size.width }
        .max() ?? 16

    /// Widest of the speaker glyphs, so the slider doesn't shift when the icon changes.
    static let speakerWidth: CGFloat = ["speaker.slash.fill", "speaker.wave.1.fill", "speaker.wave.2.fill", "speaker.wave.3.fill"]
        .compactMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 14, weight: .semibold))?.size.width }
        .max() ?? 20

    /// Hidden controls: remember the time without touching any view.
    func noteTime(_ t: Double) { time = t }

    func setTime(_ t: Double, playing: Bool) {
        time = t
        let sec = t.isFinite ? Int(t) : -2, mode = showRemaining      // the text changes only with the whole second (or the mode): no formatting between
        if sec != shownSec || mode != shownRemaining {
            shownSec = sec; shownRemaining = mode
            let label = Self.fmt(t)
            if timeLabel.stringValue != label {          // only when the second changes
                timeLabel.stringValue = label
                scrubber.timeText = String(format: L("%@ of %@"), label, Self.fmt(duration))
                if showRemaining { refreshDuration() }
            }
        }
        scrubber.progress = duration > 0 ? t / duration : 0
        let name = playing ? "pause.fill" : "play.fill"
        if play.image?.accessibilityDescription != name {
            play.image = NSImage(systemSymbolName: name, accessibilityDescription: name)?
                .withSymbolConfiguration(.init(pointSize: 16, weight: .semibold))
        }
        if playing != isPlaying { isPlaying = playing; refreshTips() }
    }

    func setRate(_ r: Float) {
        playbackRate = r > 0 ? Double(r) : 1
        if showRemaining { refreshDuration() }
        rateButton.attributedTitle = NSAttributedString(string: PlayerView.label(r), attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
            .foregroundColor: style == .ffwd ? PlayerStyle.coral : r == 1 ? NSColor(white: 1, alpha: 0.75) : NSColor.systemYellow])
        needsLayout = true
    }

    @objc private func tapPlay() { onPlay?() }
    @objc private func tapRate() { onRate?(rateButton) }
    var airPlayIsShown: Bool { airPlayShown }
    /// The picker leaves with its player for the next video's bar (still bound to the player, so the connection stays).
    var airPlayPickerIfMade: AVRoutePickerView? { airPlayView }
    func takeAirPlayView() -> AVRoutePickerView? {
        guard let v = airPlayView else { return nil }
        airPlayView = nil; airPlayShown = false
        return v
    }
    func adoptAirPlayView(_ v: AVRoutePickerView) {
        airPlayView?.removeFromSuperview()
        addSubview(v, positioned: .below, relativeTo: airPlayOffer)      // moves it from the old bar
        v.isHidden = true
        airPlayView = v; airPlayShown = false
    }
    var airPlayHasPlayer: Bool { airPlayView?.player != nil }
    /// The frames of the controls on the bar now (a harness checks that none overlap at any width).
    var shownFrames: [NSRect] { layoutSubtreeIfNeeded(); return subviews.filter { !$0.isHidden && $0.alphaValue > 0 }.map(\.frame) }
    func setAirPlay(onTV: Bool = false, name: String? = nil, player: AVPlayer?, available: Bool = false) {
        let on = player != nil, offer = on || available
        if offer != airPlayOfferShown, offer || airPlayOfferView != nil {
            airPlayOfferShown = offer
            airPlayOffer.isHidden = !offer
            needsLayout = true
        }
        if onTV != airPlayOnTV || name != airPlayTV {
            airPlayOnTV = onTV; airPlayTV = name
            let b = airPlayOffer
            b.attributedTitle = onTV ? onTVTitle : NSAttributedString()
            b.contentTintColor = onTV ? NSColor(srgbRed: 0.17, green: 0.06, blue: 0.04, alpha: 1) : .white
            b.layer?.backgroundColor = onTV ? PlayerStyle.coral.cgColor : nil
            b.setAccessibilityLabel(onTV ? L("AirPlay") + ", " + (name ?? L("On TV")) : L("AirPlay"))
            b.toolTip = onTV ? name ?? L("AirPlay") : L("AirPlay")
            needsLayout = true
        }
        guard on || airPlayView != nil else { return }               // nothing to show and nothing made yet
        airPlay.player = player
        guard on != airPlayShown else { return }
        airPlayShown = on
        airPlay.isHidden = !on
        needsLayout = true
    }
    @objc private func tapCaptions() { onCaptions?(captionsButton) }
    @objc private func tapFull() { onFullScreen?() }

    /// Dimmed while the video has no subtitles; filled while they show.
    func setCaptions(available: Bool, on: Bool, both: Bool = false) {
        let name = on ? "captions.bubble.fill" : "captions.bubble"
        captionsButton.image = NSImage(systemSymbolName: name, accessibilityDescription: name)?.withSymbolConfiguration(.init(pointSize: 14, weight: .semibold))
        captionsButton.alphaValue = available ? 1 : 0.4              // dimmed when nothing is listed, but still clickable: it looks in the folder
        captionsButton.isEnabled = true
        captionsButton.toolTip = both ? L("Two subtitles: click for a menu, drag sideways to move both, up or down to resize both") : available ? L("Subtitles: click for a menu, drag sideways to move them, up or down to resize") : L("Subtitles: click to look for a file")
        needsLayout = true
    }

    @objc private func tapMute() { onMute?() }
    @objc private func slideVolume() { onVolume?(Float(volume.doubleValue)) }

    static func speakerSymbol(_ v: Float, muted: Bool) -> String {
        let pct = Int((v * 100).rounded())
        return muted || pct == 0 ? "speaker.slash.fill" : pct < 34 ? "speaker.wave.1.fill" : pct < 67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }

    /// Slider at the level, speaker glyph for the level (crossed out when muted).
    /// On an AirPlay screen the volume belongs to the TV: the slider and the mute button are greyed out and say why.
    private(set) var volumeOnAirPlay = false
    func setVolumeOnAirPlay(_ on: Bool) {
        guard on != volumeOnAirPlay else { return }
        volumeOnAirPlay = on
        volume.isEnabled = !on; muteButton.isEnabled = !on
        volume.alphaValue = on ? 0.4 : 1; muteButton.alphaValue = on ? 0.4 : 1
        if on { volume.toolTip = L("Use the TV's volume on AirPlay"); muteButton.toolTip = L("Use the TV's volume on AirPlay") } else { volume.toolTip = L("Volume (↑ ↓ or two-finger swipe); the right half boosts past 100%. Double-click: 100%"); refreshTips() }
    }
    /// The slider's top: 200%, or 100% for a web stream.
    var volumeCap: Float = Boost.maxVolume { didSet { volume.maxValue = Double(volumeCap) } }
    func setVolume(_ v: Float, muted: Bool) {
        if abs(volume.doubleValue - Double(v)) > 0.001 { volume.doubleValue = Double(v) }
        let name = Self.speakerSymbol(v, muted: muted)
        if muteButton.image?.accessibilityDescription != name {
            muteButton.image = NSImage(systemSymbolName: name, accessibilityDescription: name)?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .semibold))
        }
        muteButton.setAccessibilityLabel(muted ? L("Unmute") : L("Mute"))
        if muted != isMuted { isMuted = muted; refreshTips() }
    }

    static func fmt(_ s: Double) -> String {
        guard s.isFinite else { return "0:00" }
        let t = Int(max(0, s))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
}

/// What the plan needs to know of files AVPlayer or FFmpeg opens.
enum AirFiles {
    /// Headers and a few pictures of a file FFmpeg reads. Harnesses put their own here.
    static var describe: (URL) -> AirVideo? = { AirFFSource.describe($0) }
    /// Video macOS opens in an MP4 or MOV but a TV can't play as it is: all but MPEG-4 and the H.264 and HEVC every Apple TV decodes.
    static func foreign(_ f: CMFormatDescription) -> Bool {
        let c = String(decoding: withUnsafeBytes(of: CMFormatDescriptionGetMediaSubType(f).bigEndian, Array.init), as: UTF8.self)
        return !["avc1", "avc3", "hvc1", "hev1", "dvh1", "dvhe", "mp4v"].contains(c) || AirPlayPlan.plays(f) == false
    }
}

/// Whether a TV is around: a short Bonjour look, only when asked (a click), never in the background. `AVRouteDetector` can't answer it:
/// it says yes for this Mac's own entry and for other Macs nearby. Macs and speakers don't count as a TV; the menu still leads to them.
enum AirPlayScreens {
    static var forTest: [String]?
    static func isTV(model: String?) -> Bool {
        guard let m = model?.lowercased() else { return true }                 // says nothing: let macOS's list decide
        return !["mac", "imac", "audioaccessory", "airport", "iphone", "ipad"].contains { m.hasPrefix($0) }
    }
    /// The names of the TVs that answer: `atMost` seconds when none does, a moment after the first one otherwise. nil: may not look.
    static func look(atMost: Double, _ done: @escaping ([String]?) -> Void) {
        if let t = forTest { DispatchQueue.main.async { done(t) }; return }
        let o = NWParameters(); o.includePeerToPeer = true
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: "_airplay._tcp", domain: nil), using: o)
        var over = false, names: Set<String> = []
        func finish(_ found: [String]?) { guard !over else { return }; over = true; b.cancel(); if let found, found.count == 1 { AirPlayReturn.only = found[0] } else { AirPlayReturn.only = nil }; done(found) }
        b.browseResultsChangedHandler = { all, _ in
            let first = names.isEmpty
            for r in all {
                guard case .service(let name, _, _, _) = r.endpoint else { continue }
                if case .bonjour(let t) = r.metadata, !isTV(model: t["model"]) { continue }
                names.insert(name)
            }
            if first, !names.isEmpty { DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { finish(names.sorted()) } }
        }
        b.stateUpdateHandler = { st in switch st { case .failed, .waiting: finish(nil); default: break } }      // no permission, or no Bonjour
        b.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + atMost) { finish(names.sorted()) }
    }
}

/// The players that were on a TV, by the TV's name, with the picker that connected each. macOS keeps a screen with its player, and
/// gives apps no way to connect one by name; `allowsExternalPlayback` is the public switch that takes a player off its screen and lets
/// it back on. Kept empty until FFWD quits (or the TV doesn't answer), so the macOS list is needed once per TV.
enum AirPlayReturn {
    typealias Kept = (player: AVPlayer, picker: AVRoutePickerView?)
    private static var kept: [String: Kept] = [:]
    private static let known = NSMapTable<AVPlayer, NSString>.weakToStrongObjects()
    /// The name picked in FFWD's menu while the macOS list is up, and the only TV around: what a new connection is called.
    static var expected: String?, only: String?
    static var patience = 8.0                               // a harness shortens it
    static var names: [String] { Array(kept.keys) }
    static func name(of p: AVPlayer) -> String? { known.object(forKey: p) as String? }
    /// This player is on a screen now.
    static func on(_ p: AVPlayer) {
        if let n = expected ?? (name(of: p) == nil ? only : nil) { known.setObject(n as NSString, forKey: p) }
        expected = nil
        if let n = name(of: p), kept[n]?.player !== p { kept[n] = nil }
    }
    static func keep(_ p: AVPlayer, _ v: AVRoutePickerView?) {
        p.allowsExternalPlayback = false
        p.replaceCurrentItem(with: nil)
        v?.removeFromSuperview()
        kept[name(of: p) ?? L("TV")] = (p, v)
        Trace.log("airplay: off this screen, player kept (\(kept.count))")
    }
    static func take(_ name: String) -> Kept? {
        let k = kept.removeValue(forKey: name)
        k?.player.allowsExternalPlayback = true
        Trace.log("airplay straight back: asked, player \(k == nil ? "gone" : "there")")
        return k
    }
    static func drop() { kept = [:]; expected = nil; only = nil }
}

extension AVRoutePickerView {
    /// Opens the picker as a click on its button would (the view is the button's container).
    func clickButton() { (subviews.compactMap { $0 as? NSButton }.first)?.performClick(nil) }
}

final class Scrubber: NSView {
    /// The played part and the knob: white, or coral in the FFWD style.
    var accent: NSColor = .white { didSet { if accent != oldValue { needsDisplay = true } } }
    /// Chapter starts as fractions of the length, drawn as small gaps in the bar.
    var marks: [Double] = [] { didSet { needsDisplay = true } }
    var onBegin: (() -> Void)?
    var onMove: ((Double) -> Void)?
    var onEnd: (() -> Void)?
    var onStep: ((Double) -> Void)?           // VoiceOver increment/decrement: seconds to skip
    var onHover: ((Double?) -> Void)?         // pointer over the bar (or dragging): position 0...1, nil when gone
    /// The A and B of an A-B loop as fractions of the length: red lines 2 points wide, three times the bar's height.
    var loopMarks: [Double] = [] { didSet { if loopMarks != oldValue { needsDisplay = true } } }
    private func drawLoopMarks(barHeight h: CGFloat) {
        guard !loopMarks.isEmpty else { return }
        NSColor.systemRed.setFill()
        let tall = min(bounds.height, h * 3)
        for m in loopMarks { NSRect(x: (x(at: m) - 1).rounded(), y: bounds.midY - tall / 2, width: 2, height: tall).fill() }
    }
    /// ⌥-click: the bar and the waveform change places (an audio file); it doesn't seek.
    var onOptionClick: (() -> Void)?
    /// An audio file's loudness figures, evenly spaced over `waveLength` of them for the whole file (those not read yet draw
    /// as a thin line): the bar is drawn as this waveform, the played part in `accent`. nil: the plain bar.
    var wave: [Float]? { didSet { barKey = nil; needsDisplay = true } }
    var waveLength = 0 { didSet { barKey = nil } }
    /// The bar heights worked out for the figures: kept until the figures, the size or the contrast setting change, so a hover redraw scans nothing.
    private var barTalls: [CGFloat] = []
    private var barKey: [CGFloat]?
    private var pressed = false, optionPress = false
    var timeText = "0:00"                     // spoken value, e.g. "1:23 of 16:10"
    var progress: Double = 0 {
        // redraw only on a visible move from what was last DRAWN (not from the last value set, or small steps never add up): a waveform
        // when the bar that is the played edge changes; the two ends always
        didSet {
            if progress == drawnProgress { return }
            if wave != nil, waveLength > 0 {
                let n = max(1, Int((bounds.width - 12) / 3))
                if Int((Double(n) * progress).rounded()) != drawnBar || progress == 0 || progress == 1 { needsDisplay = true }
                else if hover != nil, abs(progress - drawnProgress) * Double(bounds.width) >= 0.5 { needsDisplay = true }   // the playhead line under the pointer moves by the point
            } else if abs(progress - drawnProgress) * Double(bounds.width) >= 0.5 || progress == 0 || progress == 1 { needsDisplay = true }
        }
    }
    private var drawnProgress = -1.0, drawnBar = -1
    private var hover: CGFloat?
    /// Progress runs right-to-left in RTL languages (HIG: flip progress controls).
    private var rtl: Bool { userInterfaceLayoutDirection == .rightToLeft }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel(L("Playback position"))
    }
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }

    override func accessibilityValue() -> Any? { timeText }
    override func accessibilityPerformIncrement() -> Bool { onStep?(rtl ? -5 : 5); return true }
    override func accessibilityPerformDecrement() -> Bool { onStep?(rtl ? 5 : -5); return true }

    private func fraction(_ e: NSEvent) -> Double {
        let x = convert(e.locationInWindow, from: nil).x
        let f = Double(max(0, min(1, (x - 6) / (bounds.width - 12))))
        return rtl ? 1 - f : f
    }

    override func mouseDown(with e: NSEvent) {
        optionPress = e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .option && onOptionClick != nil
        if optionPress { onOptionClick?(); return }
        pressed = true; onBegin?(); progress = fraction(e); onMove?(progress); onHover?(progress)
    }
    override func mouseDragged(with e: NSEvent) { if optionPress { return }; progress = fraction(e); onMove?(progress); onHover?(progress) }
    override func mouseUp(with e: NSEvent) {
        if optionPress { optionPress = false; return }
        pressed = false
        onEnd?()
        if !bounds.contains(convert(e.locationInWindow, from: nil)) { hover = nil; needsDisplay = true; onHover?(nil) }
    }
    override func mouseMoved(with e: NSEvent) { hover = convert(e.locationInWindow, from: nil).x; needsDisplay = true; onHover?(fraction(e)) }
    override func mouseExited(with e: NSEvent) { guard !pressed else { return }; hover = nil; needsDisplay = true; onHover?(nil) }

    /// Where position `f` sits along the bar, in this view's coordinates.
    func x(at f: Double) -> CGFloat { 6 + (bounds.width - 12) * CGFloat(rtl ? 1 - f : f) }

    override func draw(_ r: NSRect) {
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        drawnProgress = progress; drawnBar = Int((Double(max(1, Int((bounds.width - 12) / 3))) * progress).rounded())
        if let wave, waveLength > 0 {
            // a bar every 3 points, as tall as the loudest moment it covers; the played ones filled with the bar's colour
            let left: CGFloat = 6, width = bounds.width - 12, n = max(1, Int(width / 3)), room = bounds.height - 4, mid = bounds.midY
            let playedTo = Int((Double(n) * progress).rounded())
            let rest = NSColor(white: 1, alpha: contrast ? 0.55 : 0.3)
            let key: [CGFloat] = [CGFloat(wave.count), CGFloat(waveLength), bounds.width, bounds.height, contrast ? 1 : 0]
            if barKey != key {
                barKey = key
                barTalls = (0..<n).map { i in
                    let a = i * waveLength / n, b = max(a + 1, (i + 1) * waveLength / n)
                    var v: Float = -1
                    if a < wave.count { for k in a..<min(b, wave.count) { v = max(v, wave[k]) } }
                    return v < 0 ? 1.5 : max(2, CGFloat(pow(Double(v), 0.6)) * room)
                }
            }
            let played = NSBezierPath(), unplayed = NSBezierPath()            // two fills, not one per bar
            for i in 0..<n {
                let tall = barTalls[i], col = rtl ? n - 1 - i : i
                (i < playedTo ? played : unplayed).append(NSBezierPath(roundedRect: NSRect(x: left + CGFloat(col) * 3, y: mid - tall / 2, width: 2, height: tall), xRadius: 1, yRadius: 1))
            }
            rest.setFill(); unplayed.fill()
            accent.setFill(); played.fill()
            if !marks.isEmpty { NSColor(white: 0, alpha: 0.7).setFill(); for m in marks { NSRect(x: x(at: m) - 1, y: 2, width: 2, height: room).fill() } }
            if hover != nil { accent.setFill(); NSRect(x: x(at: progress) - 1, y: 1, width: 2, height: bounds.height - 2).fill() }
            drawLoopMarks(barHeight: bounds.height / 3)     // the waveform is the bar here: its full height
            return
        }
        let h: CGFloat = hover != nil ? 6 : 4
        let track = NSRect(x: 6, y: bounds.midY - h / 2, width: bounds.width - 12, height: h)
        NSColor(white: 1, alpha: contrast ? 0.5 : 0.25).setFill()
        NSBezierPath(roundedRect: track, xRadius: h / 2, yRadius: h / 2).fill()
        var done = track; done.size.width *= progress
        if rtl { done.origin.x = track.maxX - done.width }
        accent.setFill()
        NSBezierPath(roundedRect: done, xRadius: h / 2, yRadius: h / 2).fill()
        if !marks.isEmpty {
            NSColor(white: 0, alpha: 0.7).setFill()
            for m in marks { NSRect(x: x(at: m) - 1, y: track.minY, width: 2, height: h).fill() }
        }
        if hover != nil {
            let kx = rtl ? done.minX : done.maxX
            let k = NSRect(x: kx - 6, y: bounds.midY - 6, width: 12, height: 12)
            NSBezierPath(ovalIn: k).fill()
        }
        drawLoopMarks(barHeight: h)
    }
}

// MARK: - Volume badge (top centre)

/// Speaker glyph, percentage and a thin level bar, shown top centre (where the speed shows) while the
/// volume changes, then fading as soon as it stops changing.
final class VolumeBadge: NSView {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let level = CALayer()
    private let levelTrack = CALayer()
    private var hideWork: DispatchWorkItem?
    private var shownSymbol = "", lastAnnounced = 0.0, announceWork: DispatchWorkItem?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        appearance = NSAppearance(named: .darkAqua)
        let glass = Glass.make(); glass.frame = bounds; glass.autoresizingMask = [.width, .height]; addSubview(glass); glass.layer?.zPosition = -1   // as the panels (owner 2026-12-21); behind the level bar's layers
        icon.contentTintColor = .white
        icon.symbolConfiguration = .init(pointSize: 13, weight: .semibold)
        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        label.textColor = .white
        label.alignment = .right
        levelTrack.backgroundColor = NSColor(white: 1, alpha: 0.25).cgColor
        levelTrack.cornerRadius = 1.5
        level.backgroundColor = NSColor.white.cgColor
        level.cornerRadius = 1.5
        addSubview(icon); addSubview(label)
        layer?.addSublayer(levelTrack); layer?.addSublayer(level)
        alphaValue = 0
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// `cap`: the most this video can play at (100% for a web stream, which can't be boosted): the bar is full there (owner 2026-12-21).
    func show(_ v: Float, muted: Bool, cap: Float = Boost.maxVolume, in host: NSRect) {
        let pct = Int((v * 100).rounded())
        let symbol = ControlBar.speakerSymbol(v, muted: muted)
        if symbol != shownSymbol { shownSymbol = symbol; icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }      // the image only changes now and then
        label.stringValue = muted ? L("Muted") : "\(pct)%"
        let w: CGFloat = 104, h: CGFloat = 44
        // top centre, centred on the speed badge's line (same corner radius and backing)
        // follows Settings › General › Messages appear, as the other messages do (a user, 2026-12-20)
        let e = PlayerView.edge, top = host.maxY - e - h, x: CGFloat, y: CGFloat      // along the top: as far in as the traffic lights
        switch HUDPlace.choice {
        case .top: x = host.midX - w / 2; y = top
        case .topLeft: x = e; y = host.maxY - PlayerView.belowLights - h
        case .topRight: x = host.maxX - w - e; y = top
        case .center: x = host.midX - w / 2; y = host.midY + 24 - (h - 32) / 2
        case .bottomLeft: x = e; y = 76
        case .bottomRight: x = host.maxX - w - e; y = 76
        }
        frame = NSRect(x: x.rounded(), y: y.rounded(), width: w, height: h)
        // 12 pt side padding; the icon and figure share one row, the level bar sits 8 pt below it
        icon.frame = NSRect(x: 12, y: 20, width: 22, height: 16)
        label.frame = NSRect(x: 38, y: 20, width: w - 50, height: 16)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        levelTrack.frame = NSRect(x: 12, y: 9, width: w - 24, height: 3)
        level.frame = NSRect(x: 12, y: 9, width: (w - 24) * CGFloat(muted ? 0 : min(v, cap) / max(cap, 0.01)), height: 3)
        level.backgroundColor = (v > 1 ? NSColor.systemOrange : NSColor.white).cgColor
        CATransaction.commit()
        alphaValue = 1
        // a swipe sends dozens of steps a second: VoiceOver hears one every 0.3 s, and the last value 0.3 s after the previous one
        announceWork?.cancel()
        let say = muted ? L("Muted") : String(format: L("Volume %d percent"), pct)
        let post = { [weak self] in
            guard let self else { return }
            self.lastAnnounced = CACurrentMediaTime()
            NSAccessibility.post(element: self, notification: .announcementRequested,
                                 userInfo: [.announcement: say, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
        let wait = lastAnnounced + 0.3 - CACurrentMediaTime()
        if wait <= 0 { post() } else {
            let w = DispatchWorkItem(block: post); announceWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: w)
        }
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup { $0.duration = Motion.d(0.5); self?.animator().alphaValue = 0 }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// Gone at once (the speed badge is taking the spot).
    func hide() { hideWork?.cancel(); alphaValue = 0 }
}


// MARK: - Picture in Picture buttons

/// The two buttons of the Picture in Picture window, shown only while the pointer is over it: ✕ (top left) goes back to the
/// window as it was, and the touch button (top right) switches gestures and the controls off or on. Everything else passes
/// through to the player underneath.
/// Picture in Picture's one extra control (owner 2026-12-21: the player as usual, on top, plus this): the touch button, shown on
/// hover beside the window's own buttons, turns gestures and the hover controls off and on.
final class PiPChrome: NSView {
    var onLock: (() -> Void)?
    /// A disc exactly as big as its frame: an image button's alignment insets come from its symbol (24×32 before, owner 2026-12-16).
    final class Disc: NSButton { override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero } }
    let lockButton = Disc()
    private var hideWork: DispatchWorkItem?

    override init(frame: NSRect) {
        super.init(frame: frame)
        let b = lockButton
        b.isBordered = false; b.target = self; b.action = #selector(lockPressed); b.alphaValue = 0; b.imagePosition = .imageOnly; b.imageScaling = .scaleNone
        b.wantsLayer = true; b.layer?.cornerRadius = 12
        // the same glass as the panels, behind the glyph (owner 2026-12-21: the black and white discs stood out)
        let g = NSVisualEffectView(); Glass.style(g, radius: 12); g.frame = NSRect(x: 0, y: 0, width: 24, height: 24)
        g.autoresizingMask = [.width, .height]; b.addSubview(g); g.layer?.zPosition = -1
        addSubview(b)
        setLocked(false)
        NotificationCenter.default.addObserver(forName: .windowButtonsFaded, object: nil, queue: .main) { [weak self] n in
            guard let self, self.locked, !self.cornered, (n.object as? NSWindow) === self.window else { return }
            self.cornered = true; self.needsLayout = true
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// 10 pt right of the zoom button, centred on the window's buttons; 8 pt in from the top left without them.
    override func layout() {
        super.layout()
        if locked && cornered {   // the window's buttons hide while gestures are off, so once they have faded it takes their corner (owner 2026-12-21)
            let top = window?.standardWindowButton(.zoomButton).map { z in bounds.maxY - (convert(z.convert(z.bounds, to: nil), from: nil).midY + 12) } ?? 4
            lockButton.frame = NSRect(x: top.rounded(), y: bounds.maxY - top.rounded() - 24, width: 24, height: 24)   // as high as beside the buttons, as far in from the left
        } else if let z = window?.standardWindowButton(.zoomButton), z.superview != nil {
            let r = convert(z.convert(z.bounds, to: nil), from: nil)
            lockButton.frame = NSRect(x: r.maxX + 8, y: (r.midY - 12).rounded(), width: 24, height: 24)
        } else { lockButton.frame = NSRect(x: 8, y: bounds.maxY - 32, width: 24, height: 24) }
    }

    /// On glass like the panels: a white glyph, red while gestures are off (the one thing to notice).
    private func style(_ b: NSButton, _ symbol: String, lit: Bool) {
        b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        b.contentTintColor = lit ? .systemRed : NSColor.white.withAlphaComponent(0.9)
        b.layer?.backgroundColor = nil
    }
    private var locked = false, cornered = false
    func setLocked(_ on: Bool) {
        locked = on; if !on { cornered = false }; needsLayout = true
        let label = on ? L("Turn Gestures and Controls On") : L("Turn Gestures and Controls Off")
        style(lockButton, on ? "hand.raised.slash" : "hand.tap", lit: on)
        lockButton.setAccessibilityLabel(label); lockButton.toolTip = label
    }
    @objc private func lockPressed() { onLock?() }

    // only the button takes clicks; the rest of the window is the player's
    override func hitTest(_ p: NSPoint) -> NSView? { let v = super.hitTest(p); return v === lockButton || v?.isDescendant(of: lockButton) == true ? lockButton : nil }   // its glass is a subview (owner 2026-12-21: clicks stopped)
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { show() }
    override func mouseMoved(with e: NSEvent) { show() }
    override func mouseExited(with e: NSEvent) { fade(to: 0) }
    private func show() {
        fade(to: 1)
        hideWork?.cancel()
        guard !NSWorkspace.shared.isVoiceOverEnabled else { return }         // HIG: no time-boxed controls for assistive tech
        let w = DispatchWorkItem { [weak self] in self?.fade(to: 0) }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: w)
    }
    private func fade(to a: CGFloat) {
        guard lockButton.alphaValue != a else { return }
        NSAnimationContext.runAnimationGroup { $0.duration = Motion.d(0.12); lockButton.animator().alphaValue = a }
    }
}

extension URL {
    /// A name for a window or a Now Playing entry: the file name, or for a web address its last part, or the host ("/" is no name).
    var shownName: String {
        let n = lastPathComponent
        return isFileURL || (!n.isEmpty && n != "/") ? n : (host ?? "Stream")
    }
}

/// The control bar's volume slider: a double-click sets 100% (the middle, before the boost).
final class VolumeSlider: NSSlider {
    func resetTo100() { doubleValue = 1; sendAction(action, to: target) }
    override func mouseDown(with e: NSEvent) {
        if e.clickCount == 2 { resetTo100(); return }
        super.mouseDown(with: e)
    }
}

/// The volume last set (keys, swipes, the slider), for every video opened after it, also after a relaunch (owner,
/// 2026-12-17). The level only: a mute is not carried into a new window.
enum LastVolume {
    static var value: Float {
        get { let v = UserDefaults.standard.object(forKey: "volume") as? Float ?? 1; return max(0, min(Boost.maxVolume, v)) }
        set { UserDefaults.standard.set(newValue, forKey: "volume") }
    }
}

extension Notification.Name { static let windowButtonsFaded = Notification.Name("FFWDWindowButtonsFaded") }

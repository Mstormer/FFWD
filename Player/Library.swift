import AppKit
import AVFoundation
import CFFmpeg
import UniformTypeIdentifiers

/// The Library: a saved list of files that outlives the player windows (a window's own playlist goes when it closes).
/// Kept in `Application Support/FFWD/Library.json`; files only (web addresses may come later). First written by jamienk
/// (pull request 5) as a separate Finder-style window; since 2026-12-13 it is a dark panel like the playlist that slides
/// out of the player's left, right or bottom edge (`Place`, the user's choice) or sits in a small window of its own.
/// One panel for the whole app: docked, it lives in the front player window and follows the user to another.
/// Double-click or Return plays the file in that window as its only video; with Play All the Library hands the window
/// the next file as listed when one ends (`PlayerWindowController.onLastFinished`). A file with a remembered place
/// asks where to start, unless the user chose a fixed answer (`Start`).
/// While the caret is in the search field, the player's keys without ⌘ are off (`typing`), so typing
/// and the arrow keys stay in the list; a click on the video gives them back.
final class Library: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSSearchFieldDelegate, NSWindowDelegate, NSMenuItemValidation {
    static let shared: Library = { made = true; return Library() }()
    private(set) static var made = false               // quitting asks, so it never builds the Library just to flush it

    struct Item: Codable {
        var path: String
        var bookmark: Data?           // finds the file again after a move or rename
        var duration: Double?         // seconds; 0 = couldn't tell, nil = not looked at yet
        var added: Date
        var url: URL { URL(fileURLWithPath: path) }
    }

    /// Where the panel shows. The three edges are inside the front player window.
    enum Place: Int, CaseIterable {
        case left, right, bottom, window
        var title: String { [L("Show on the Left"), L("Show on the Right"), L("Show at the Bottom"), L("Show in a Separate Window")][rawValue] }
        /// Each kind of place remembers its own columns: a side has room for two, the bottom and the window for more.
        var columnsName: String { self == .window ? "FFWDLibraryColumnsWindow" : self == .bottom ? "FFWDLibraryColumnsBottom" : "FFWDLibraryColumnsSide" }
        var wide: Bool { self == .bottom || self == .window }
    }
    /// Where a file with a remembered place starts when played from the Library.
    enum Start: Int, CaseIterable {
        case ask, beginning, resume
        var title: String { [L("Ask Where to Start"), L("Always Start from the Beginning"), L("Always Start at the Last Position")][rawValue] }
    }

    private static let onTopKey = "libraryOnTop", playAllKey = "libraryPlayAll", startKey = "libraryStart", openKey = "libraryOpen"
    private static let placeKey = "libraryPlace", dockKey = "libraryDock"
    private static var ud: UserDefaults { .standard }

    private(set) var place: Place {
        get { Place(rawValue: Self.ud.integer(forKey: Self.placeKey)) ?? .left }
        set { Self.ud.set(newValue.rawValue, forKey: Self.placeKey); if newValue != .window { Self.ud.set(newValue.rawValue, forKey: Self.dockKey) } }
    }
    /// The edge it was docked at last (where the "back into the player" button sends it).
    private var lastDock: Place { Place(rawValue: Self.ud.integer(forKey: Self.dockKey)) ?? .left }
    private var start: Start {
        get { Start(rawValue: Self.ud.integer(forKey: Self.startKey)) ?? .ask }
        set { Self.ud.set(newValue.rawValue, forKey: Self.startKey) }
    }
    private var playsAll: Bool {
        get { Self.ud.bool(forKey: Self.playAllKey) }
        set { Self.ud.set(newValue, forKey: Self.playAllKey) }
    }
    private var onTop: Bool {
        get { Self.ud.bool(forKey: Self.onTopKey) }
        set { Self.ud.set(newValue, forKey: Self.onTopKey); applyOnTop() }
    }
    private(set) var isOpen: Bool {
        get { Self.ud.bool(forKey: Self.openKey) }
        set { Self.ud.set(newValue, forKey: Self.openKey) }
    }
    /// `testFile`: a harness keeps its own list (Bench/anothertest wrote its clips into the owner's, 2026-12-22).
    static var testFile: URL?
    private static var file: URL {
        testFile ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FFWD/Library.json")
    }

    private var items: [Item] = []
    private var shown: [Int] = []                    // indices into `items`: filtered by the search, in the table's sort order
    private var missing: Set<String> = []            // paths not on disk when last looked (dimmed); looked up off the main thread
    private var places: [String: Double] = [:]       // remembered positions by path, read once per `refresh`, not per row
    private var probing = false
    private var noProbe: Set<String> = []             // paths whose file was not there when asked: asked again once it is
    let panel = LibraryPanel()
    private let table = LibraryTable()
    private let search = NSSearchField()
    private let title = NSTextField(labelWithString: L("Library"))
    private let empty = NSTextField(labelWithString: L("Drop files here, or click + to add them."))
    private let more = NSButton(), mover = NSButton(), closer = NSButton(), add = NSButton()
    private var bar: NSStackView?, listScroll: NSScrollView?

    /// Which page the panel shows: the Library, or the Subtitles page (`SubtitlePage`, Subtitles › Search Online Subtitles…).
    /// Not kept between launches: the panel reopens as the Library.
    enum Page { case library, subtitles }
    private(set) var page = Page.library
    private var subsMade: SubtitlePage?
    private weak var subsFor: PlayerWindowController?      // the player the Subtitles page searches for
    private var subs: SubtitlePage {
        if let s = subsMade { return s }
        let s = SubtitlePage(); subsMade = s
        s.query.delegate = self; s.query.isHidden = true; s.body.isHidden = true
        bar?.insertArrangedSubview(s.query, at: 2)
        s.body.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(s.body)
        if let bar { NSLayoutConstraint.activate([s.body.topAnchor.constraint(equalTo: bar.bottomAnchor), s.body.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 6),
                                                  s.body.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -6), s.body.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -6)]) }
        s.onFile = { [weak self] dest, left in
            guard let v = self?.subsFor?.view else { return }
            v.addSubtitleFiles([dest])
            if let left, left < 5 { v.flashMessage(String(format: L("%d subtitle downloads left today"), max(0, left))) }
        }
        return s
    }
    private func setPage(_ p: Page) {
        page = p
        let subtitles = p == .subtitles
        if subtitles || subsMade != nil { subs.query.isHidden = !subtitles; subs.body.isHidden = !subtitles }
        title.stringValue = subtitles ? L("Subtitles") : L("Library")
        floatingMade?.title = title.stringValue
        panel.setAccessibilityLabel(title.stringValue)
        closer.toolTip = subtitles ? L("Close Subtitles") : L("Close the Library"); closer.setAccessibilityLabel(closer.toolTip)
        for v in [search, add, more] as [NSView] { v.isHidden = subtitles }
        listScroll?.isHidden = subtitles
        empty.isHidden = subtitles || !items.isEmpty
    }
    /// Subtitles › Search Online Subtitles… for this player: the panel opens (or turns) to the Subtitles page and searches;
    /// again while that page is up for the same player, it closes.
    func showSubtitles(for wc: PlayerWindowController) {
        guard OpenSubtitles.enabled, let url = wc.view.nowURL else { return }
        if isOpen, page == .subtitles, subsFor === wc, !waiting { close(); return }
        subsFor = wc
        setPage(.subtitles)
        subs.show(video: url)
        if isOpen, dockedIn === wc || floatingShown { settle(in: wc) } else { open(in: wc) }
        DispatchQueue.main.async { [weak self] in self?.focusSearch() }
    }
    /// A video was put in a player: with the Subtitles page up for it, the page searches for the new one.
    func videoChanged(in wc: PlayerWindowController) {
        guard isOpen, page == .subtitles, subsFor === wc, let url = wc.view.nowURL else { return }
        subs.show(video: url)
    }
    private var shownAs: Place?                       // the place the columns are set up for
    private weak var dockedIn: PlayerWindowController?
    private var floatingMade: NSPanel?                // its own window, made the first time it is wanted
    private var floating: NSPanel { if let f = floatingMade { return f }; let f = makeFloating(); floatingMade = f; return f }
    private var floatingShown: Bool { floatingMade?.isVisible == true }
    private lazy var openPanel: NSOpenPanel = {       // kept: a released panel makes the next one slow (see CLAUDE.md, "Keep every panel")
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true; p.canChooseDirectories = true; p.canChooseFiles = true
        p.allowedContentTypes = [.audiovisualContent] + Playlist.extraExtensions.sorted().compactMap { UTType(filenameExtension: $0) }
        p.prompt = L("Add")
        return p
    }()

    private static let columns: [(id: String, title: String, width: CGFloat, side: Bool, wide: Bool)] = [
        ("name", L("Name"), 220, true, true), ("path", L("Path"), 210, false, true), ("kind", L("Kind"), 150, false, true),
        ("duration", L("Duration"), 70, true, true), ("position", L("Last Position"), 92, false, false), ("added", L("Date Added"), 130, false, false)]
    private static let timeColumns: Set<String> = ["duration", "position"]

    private override init() {
        super.init()
        build()
        load()
        let nc = NotificationCenter.default
        for n in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            nc.addObserver(self, selector: #selector(appActiveChanged(_:)), name: n, object: nil)
        }
        nc.addObserver(self, selector: #selector(mainChanged(_:)), name: NSWindow.didBecomeMainNotification, object: nil)
        nc.addObserver(self, selector: #selector(windowClosing(_:)), name: NSWindow.willCloseNotification, object: nil)
        for n in [NSWindow.didResizeNotification, NSWindow.didMoveNotification, NSWindow.willEnterFullScreenNotification,
                  NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            nc.addObserver(self, selector: #selector(playerMoved(_:)), name: n, object: nil)
        }
    }

    // MARK: - Showing it

    /// View › Library: slides it out, or away again.
    func toggle() {
        if page == .subtitles { setPage(.library); if isOpen { refresh(); focusSearch() } else { open() }; return }   // from the Subtitles page, ⌘L is the Library
        if isOpen, waiting { waiting = false; settle(fallback: true) } else if isOpen { close() } else { open() }
    }

    func open(in target: PlayerWindowController? = nil) {
        isOpen = true; waiting = false
        refresh()
        settle(in: target, fallback: true)
    }

    func close() {
        isOpen = false; waiting = false
        detach(slide: true)
        floatingMade?.orderOut(nil)
    }

    /// At launch, and whenever a player window opens: back where it was if it was open (a harness has no bundle ID
    /// and places it itself). Checks the saved flag first, so a launch without the Library never loads it.
    static func playerOpened() {
        guard Bundle.main.bundleIdentifier != nil, ud.bool(forKey: openKey) else { return }
        DispatchQueue.main.async { shared.refresh(); shared.settle(fallback: shared.place == .window) }
    }

    /// Puts the open panel where `place` says: beside `target` or the front player window, or in its own window.
    /// At an edge it is a drawer: a small window of its own that comes out from underneath the player's edge and stays
    /// attached to it, outside the picture. Only where a drawer cannot be (full screen, or no room left on the screen
    /// on that side) does it lie over the picture inside the window instead, as the playlist does.
    /// With an edge chosen and no player window to attach to, `fallback` shows it in its own window for now.
    func settle(in target: PlayerWindowController? = nil, fallback: Bool = false) {
        guard isOpen else { return }
        waiting = false
        let p = place
        setColumns(for: p)
        let wc = p == .window ? nil : (target ?? playerWindow(dockable: true))   // Picture in Picture too (owner 2026-12-20: it stays a drawer to drag files from and snap)
        if let wc, let w = wc.window {
            floatingMade?.orderOut(nil)
            // open already beside another player: it changes windows at once. The slide is for opening and closing, not for
            // every click between two players (HIG audit, 2026-12-13)
            let hop = dockedIn != nil && dockedIn !== wc
            if dockedIn !== wc { detach(hop: hop) }
            dockedIn = wc
            style(docked: true)
            // too small a window for it inside (it would cover the traffic lights): a drawer at another edge where one fits, else at
            // its own edge even where that runs off the screen (owner 2026-12-21). The chosen edge stays as it was.
            let cramped = !w.styleMask.contains(.fullScreen) && !wc.libraryFitsInside
            let q = cramped && !fits(p, beside: w) ? [Place.right, .left, .bottom].first { $0 != p && fits($0, beside: w) } ?? p : p
            if q != p { setColumns(for: q) }
            if fits(q, beside: w) || cramped {
                let p = q
                if inside { wc.dockLibrary(nil, at: p, animated: false); inside = false }   // it changes windows: an animation still running would carry it out of the drawer
                panel.tucked = p == .left ? .maxX : p == .right ? .minX : .maxY
                panel.outside = true
                barTop?.constant = p == .bottom ? 8 : 0      // the player's shadow falls on the bottom drawer's first points
                slideOut(p, from: w, animated: !hop)
            } else {
                hideDrawer(animated: false)
                panel.outside = false; barTop?.constant = 0
                inside = true
                wc.dockLibrary(panel, at: p, animated: !hop)
            }
        } else if p == .window || fallback || floatingShown {
            detach()
            style(docked: false); barTop?.constant = 0
            if panel.superview !== floating.contentView, let c = floating.contentView {
                seat(in: c)
            }
            applyOnTop()
            floating.orderFront(nil)
        }
    }

    /// Away from the player window it was attached to, whichever way it was shown there.
    private func detach(slide: Bool = false, hop: Bool = false) {   // slide: closing, it slides out of sight; else it is on its way to another window
        if inside { dockedIn?.dockLibrary(nil, at: place, animated: slide); inside = false }
        hideDrawer(animated: dockedIn != nil && !hop)
        dockedIn = nil
    }

    // MARK: - The drawer

    /// A harness keeps the drawer out of sight and says it always fits (its player window is parked off the screen).
    static var drawerHook: ((NSWindow) -> Void)?
    static var alwaysFits = false
    private var drawerMade: LibraryDrawer?
    private var drawerEdge = Place.left
    private var drawerTurn = 0                         // which slide a finished animation belongs to
    private var inside = false                         // lying over the picture inside `dockedIn`, not beside it
    private var drawer: LibraryDrawer {
        if let d = drawerMade { return d }
        let d = LibraryDrawer(contentRect: NSRect(x: 0, y: 0, width: 340, height: 400), styleMask: [.borderless, .resizable], backing: .buffered, defer: false)
        d.isOpaque = false; d.backgroundColor = .clear; d.hasShadow = true
        d.isReleasedWhenClosed = false; d.hidesOnDeactivate = false; d.animationBehavior = .none
        d.isMovable = false
        d.setAccessibilityTitle(L("Library"))
        Self.drawerHook?(d)
        drawerMade = d
        return d
    }

    /// Where the drawer sits beside `w`: against the edge, a little of it tucked under the window so the two read as one.
    /// `away`: wholly underneath the window, where it slides out from and back to.
    private func drawerFrame(_ p: Place, beside w: NSWindow, away: Bool = false) -> NSRect {
        let f = w.frame, tuck: CGFloat = 3                 // just under the edge: its controls stay clear of the window
        if p == .bottom {                                  // narrower than the window by a twelfth each side (owner's sketch, 2026-12-13)
            let h = min(250, f.height - 40), inset = max(14, (f.width / 12).rounded())
            return NSRect(x: f.minX + inset, y: away ? f.minY + 2 : f.minY - h + tuck, width: f.width - inset * 2, height: h)
        }
        var wd = min(320, f.width - 40)
        if let s = w.screen?.visibleFrame {              // less room on that side: a narrower drawer, down to 200
            // only the window's own screen counts, a second one next door too (owner, 2026-12-13: never pushed off the screen)
            let room = (p == .left ? f.minX - s.minX : s.maxX - f.maxX) + tuck
            if room < wd, room >= 200 { wd = room.rounded(.down) }
        }
        let inset = max(14, (f.height / 25).rounded())
        let x = p == .left ? (away ? f.minX + 2 : f.minX - wd + tuck) : (away ? f.maxX - wd - 2 : f.maxX - tuck)
        return NSRect(x: x, y: f.minY + inset, width: wd, height: f.height - inset * 2)
    }

    /// Room for the whole drawer on the window's own screen, and not in full screen.
    private func fits(_ p: Place, beside w: NSWindow) -> Bool {
        guard !w.styleMask.contains(.fullScreen) else { return false }
        if Self.alwaysFits { return true }
        guard let vis = w.screen?.visibleFrame else { return false }
        let r = drawerFrame(p, beside: w), i = r.intersection(vis)                 // the window's own screen only: it then lies inside
        return !i.isNull && i.width * i.height >= 0.98 * r.width * r.height
    }

    /// The panel into a window's content view, filling it. A slide still running from where it lay inside a player
    /// would go on moving it there (owner's recording, 2026-12-13: the drawer came out empty after a resize).
    private func seat(in c: NSView) {
        panel.removeFromSuperview()
        NSAnimationContext.runAnimationGroup { $0.duration = 0; panel.animator().frame = c.bounds }
        panel.layer?.removeAllAnimations()
        panel.alphaValue = 1; panel.frame = c.bounds; panel.autoresizingMask = [.width, .height]
        c.addSubview(panel)
    }
    /// The drawer to its frame at once, ending a slide that is still running (it would finish at the old place).
    private func put(_ d: NSWindow, at f: NSRect) {
        NSAnimationContext.runAnimationGroup { $0.duration = 0; d.animator().setFrame(f, display: true) }
        d.setFrame(f, display: true)
    }
    private func slideOut(_ p: Place, from w: NSWindow, animated: Bool = true) {
        let d = drawer
        if panel.superview !== d.contentView, let c = d.contentView {
            seat(in: c)
        }
        drawerTurn += 1
        let shown = drawerFrame(p, beside: w)
        d.level = w.level                                // a floating Picture in Picture window takes its drawer up with it
        if d.parent === w, drawerEdge == p, d.isVisible { put(d, at: shown); return }    // the window was resized
        d.parent?.removeChildWindow(d)
        drawerEdge = p
        d.setFrame(drawerFrame(p, beside: w, away: true), display: false)
        w.addChildWindow(d, ordered: .below)             // underneath the player: it comes out from behind its edge
        NSAnimationContext.runAnimationGroup { $0.duration = 0; d.animator().alphaValue = 1 }   // ends a fade-out still running
        d.alphaValue = 1
        guard animated else { put(d, at: shown); return }
        if Motion.reduced {                               // Reduce Motion: in place, with a short fade
            put(d, at: shown); d.alphaValue = 0
            NSAnimationContext.runAnimationGroup { $0.duration = Motion.fade; d.animator().alphaValue = 1 }
            return
        }
        let turn = drawerTurn
        NSAnimationContext.runAnimationGroup({ $0.duration = Motion.d(0.3); $0.timingFunction = CAMediaTimingFunction(name: .easeOut)
            d.animator().setFrame(shown, display: true) }, completionHandler: { [weak self, weak w] in
            // the window may have been resized while it slid: end where the edge is now
            guard let self, let w, self.drawerTurn == turn, d.parent === w else { return }
            d.setFrame(self.drawerFrame(p, beside: w), display: true) })
    }

    private func hideDrawer(animated: Bool) {
        guard let d = drawerMade, d.isVisible || d.parent != nil else { return }
        drawerTurn += 1
        let turn = drawerTurn
        let done = { [weak self] in
            guard let self, self.drawerTurn == turn else { return }
            d.parent?.removeChildWindow(d); d.orderOut(nil)
        }
        guard animated, let w = d.parent else { done(); return }
        if Motion.reduced {
            NSAnimationContext.runAnimationGroup({ $0.duration = Motion.fade; d.animator().alphaValue = 0 }, completionHandler: { done(); if d.parent == nil { d.alphaValue = 1 } })
            return
        }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.22; $0.timingFunction = CAMediaTimingFunction(name: .easeIn)
            d.animator().setFrame(self.drawerFrame(self.drawerEdge, beside: w, away: true), display: true) }, completionHandler: done)
    }

    /// The player window changed size or place, or went into or out of full screen: the drawer keeps to its edge, or
    /// gives way to the panel inside the window where there is no room for it.
    @objc private func playerMoved(_ n: Notification) {
        guard isOpen, let w = n.object as? NSWindow, w === dockedIn?.window else { return }
        if n.name == NSWindow.willEnterFullScreenNotification { hideDrawer(animated: false); return }
        if n.name == NSWindow.didResizeNotification, !inside, drawerEdge == place, fits(place, beside: w), let d = drawerMade, d.parent === w {
            put(d, at: drawerFrame(place, beside: w)); return
        }
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(resettle), object: nil)
        perform(#selector(resettle), with: nil, afterDelay: n.name == NSWindow.didMoveNotification ? 0.3 : 0)
    }
    @objc private func resettle() { if let wc = dockedIn { settle(in: wc) } }

    // MARK: - Pulling it off and snapping it back (owner, 2026-12-13)

    private var grabbing = false
    /// A press on the panel's bare parts. Dragging the drawer more than a few points pulls it off its edge into its own
    /// window, which then follows the pointer; let go near a player window's left, right or bottom edge and it snaps
    /// back there as a drawer. Its own loop, because the panel changes windows mid-drag.
    func grab(_ e: NSEvent) {
        // also when it lies over the picture inside a player (full screen, or no room beside the window): the owner could
        // only get it out of there with the button (2026-12-13)
        guard let w = panel.window, w === drawerMade || w === floatingMade || inside else { return }
        let start = NSEvent.mouseLocation
        var win = w, origin = w.frame.origin, pulled = w === floatingMade
        grabbing = true
        while let n = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: true), n.type != .leftMouseUp {
            let m = NSEvent.mouseLocation
            if !pulled {
                guard hypot(m.x - start.x, m.y - start.y) > 12 else { continue }
                pulled = true
                let f = inside ? w.convertToScreen(panel.convert(panel.bounds, to: nil)) : w.frame
                if inside { dockedIn?.dockLibrary(nil, at: place, animated: false); inside = false }
                hideDrawer(animated: false); dockedIn = nil
                place = .window
                floating.setFrame(floating.frameRect(forContentRect: f), display: false)   // the same size, where it was
                settle()
                win = floating; origin = win.frame.origin
            }
            win.setFrameOrigin(NSPoint(x: origin.x + m.x - start.x, y: origin.y + m.y - start.y))
            hint(snapTarget())
        }
        grabbing = false
        hint(nil)
        if pulled { snapIfNear() }
    }

    /// The separate window was let go within reach of a player window's edge: it becomes that edge's drawer.
    private func snapIfNear() {
        if let (wc, edge) = snapTarget() { place = edge; settle(in: wc) }
    }
    /// The player window and edge the separate window would snap to where it is now, if any.
    private func snapTarget() -> (PlayerWindowController, Place)? {
        guard isOpen, place == .window, floatingMade != nil, floatingShown else { return nil }
        // by where the pointer holds it, not the window's middle (owner, 2026-12-13): the edge the pointer is nearest,
        // within reach on either side of it and alongside the window
        // or the panel's own side: dropped against the right edge with the pointer on its header's left end (owner, same day)
        let m = NSEvent.mouseLocation, reach: CGFloat = 56, g = floatingMade?.frame ?? .zero
        var best: (PlayerWindowController, Place, CGFloat)?
        for wc in (NSApp.delegate as? AppDelegate)?.windows ?? [] {
            guard let w = wc.window, w.isVisible else { continue }
            let f = w.frame
            let alongY = min(g.maxY, f.maxY) - max(g.minY, f.minY) > 40 || (m.y > f.minY - reach && m.y < f.maxY + reach)
            let alongX = min(g.maxX, f.maxX) - max(g.minX, f.minX) > 40 || (m.x > f.minX - reach && m.x < f.maxX + reach)
            let left = min(abs(m.x - f.minX), abs(g.minX - f.minX), abs(g.maxX - f.minX))
            let right = min(abs(m.x - f.maxX), abs(g.maxX - f.maxX), abs(g.minX - f.maxX), g.maxX > f.maxX && g.minX < f.maxX ? 0 : .infinity)
            let bottom = min(abs(m.y - f.minY), abs(g.minY - f.minY), abs(g.maxY - f.minY), g.minY < f.minY && g.maxY > f.minY ? 0 : .infinity)
            let leftOver: CGFloat = g.minX < f.minX && g.maxX > f.minX ? 0 : .infinity      // lying across the edge
            for (edge, d, along) in [(Place.left, min(left, leftOver), alongY), (.right, right, alongY), (.bottom, bottom, alongX)]
            where along && d < reach && d < (best?.2 ?? .infinity) { best = (wc, edge, d) }
        }
        return best.map { ($0.0, $0.1) }                 // where no drawer fits (a large window, full screen) it lies inside at that edge
    }
    /// While the separate window is dragged within reach: a line in FFWD's colour along the edge it would snap to, as
    /// long as the drawer would be there (owner, 2026-12-13). Gone when it is out of reach or let go.
    private var hintMade: NSPanel?
    private func hint(_ t: (PlayerWindowController, Place)?) {
        guard let (wc, edge) = t, let w = wc.window else { hintMade?.parent?.removeChildWindow(hintMade!); hintMade?.orderOut(nil); return }
        let h = hintMade ?? {
            let h = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            h.isOpaque = false; h.backgroundColor = .clear; h.hasShadow = false; h.ignoresMouseEvents = true
            h.isReleasedWhenClosed = false; h.hidesOnDeactivate = false; h.animationBehavior = .none
            let v = NSView(); v.wantsLayer = true; v.layer?.backgroundColor = PlayerStyle.coral.cgColor; v.layer?.cornerRadius = 2
            h.contentView = v
            hintMade = h
            return h
        }()
        let d = drawerFrame(edge, beside: w), f = w.frame, t: CGFloat = 4
        let into: CGFloat = fits(edge, beside: w) ? 0 : 8       // docking inside: the line sits just inside the edge, on screen
        let r = edge == .bottom ? NSRect(x: d.minX, y: f.minY - t / 2 + into, width: d.width, height: t)
            : NSRect(x: (edge == .left ? f.minX + into : f.maxX - into) - t / 2, y: d.minY, width: t, height: d.height)
        h.setFrame(r, display: true)
        if h.parent !== w { h.parent?.removeChildWindow(h); w.addChildWindow(h, ordered: .above) }
    }
    /// Dragged by its title bar: the same snap once the button is up.
    func windowDidMove(_ n: Notification) {
        guard n.object as? NSWindow === floatingMade, !grabbing, isOpen, place == .window else { return }
        if NSEvent.pressedMouseButtons != 0 { hint(snapTarget()) }
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(dropped), object: nil)
        perform(#selector(dropped), with: nil, afterDelay: 0.15)
    }
    @objc private func dropped() {
        if NSEvent.pressedMouseButtons != 0 { perform(#selector(dropped), with: nil, afterDelay: 0.15); return }
        hint(nil)
        snapIfNear()
    }

    func move(to p: Place, in target: PlayerWindowController? = nil) {
        place = p
        if !isOpen { open(in: target) } else { settle(in: target, fallback: true) }
    }

    /// The docked panel goes with the user to the player window they bring forward.
    @objc private func mainChanged(_ n: Notification) {
        guard isOpen, place != .window, let wc = (n.object as? NSWindow)?.windowController as? PlayerWindowController, wc !== dockedIn else { return }
        settle(in: wc)
    }
    @objc private func windowClosing(_ n: Notification) {
        guard let w = n.object as? NSWindow else { return }
        if w === floatingMade, isOpen, dockedIn == nil { isOpen = false; return }   // its own close button
        guard isOpen, w === dockedIn?.window else { return }
        // no other player to go to: straight into its own window where it is on screen now, so it never vanishes
        // (owner, 2026-12-14: it was gone for half a second, then came back)
        let others = ((NSApp.delegate as? AppDelegate)?.windows ?? []).contains { $0.window !== w && $0.window?.isVisible == true && !$0.inPiP }
        // a drawer stays exactly as it is, where it is, only no longer held by the closing window: same corners, same
        // insets (owner, 2026-12-14: as its own window its corners changed and the bottom one shifted up). The next player
        // takes it back (`settle` → `detach` → `slideOut`).
        if !others, !inside, let d = drawerMade, d.parent === w, d.isVisible {
            w.removeChildWindow(d)
            dockedIn = nil
            panel.tucked = nil
            d.orderFront(nil)
            return
        }
        // lying inside the closing player: into the drawer's plain window at exactly the same place and size, with the
        // same insets (owner, 2026-12-14: through the separate window it shifted and its corners changed)
        if !others, inside, let pw = panel.window {
            let onScreen = pw.convertToScreen(panel.convert(panel.bounds, to: nil))
            dockedIn?.dockLibrary(nil, at: place, animated: false); inside = false; dockedIn = nil
            let d = drawer
            if let c = d.contentView { seat(in: c) }
            panel.outside = true; panel.tucked = nil
            d.setFrame(onScreen, display: true)
            NSAnimationContext.runAnimationGroup { $0.duration = 0; d.animator().alphaValue = 1 }; d.alphaValue = 1
            d.orderFront(nil)
            return
        }
        if !others, let pw = panel.window {
            let onScreen = pw.convertToScreen(panel.convert(panel.bounds, to: nil))
            if inside { dockedIn?.dockLibrary(nil, at: place, animated: false) }
            hideDrawer(animated: false); inside = false; dockedIn = nil
            style(docked: false); barTop?.constant = 0
            if let c = floating.contentView { seat(in: c) }
            floating.setFrame(floating.frameRect(forContentRect: onScreen), display: true)
            applyOnTop()
            floating.orderFront(nil)
            return
        }
        if inside { dockedIn?.dockLibrary(nil, at: place, animated: false) }     // out of the closing window's view
        hideDrawer(animated: false); inside = false; dockedIn = nil
        // into another player window, else its own window: closing the last player leaves the Library open (owner, 2026-12-14)
        DispatchQueue.main.async { [weak self] in self?.settle(fallback: true) }
    }
    /// A player window went into or out of Picture in Picture: the small window has no room for the panel.
    func pipChanged() {
        guard isOpen else { return }
        if let wc = dockedIn { settle(in: wc) } else { settleOrWait() }   // stays with the player as it shrinks or grows (owner 2026-12-20)
    }
    /// Open, but with no player window to sit beside (its only one closed or went into Picture in Picture): nothing is
    /// shown, no window of its own appears unasked, and it comes back with the next player window. ⌘L then shows it.
    private(set) var waiting = false
    private func settleOrWait() {
        guard isOpen else { return }
        if place == .window || playerWindow(dockable: true) != nil { waiting = false; settle(fallback: place == .window) } else { waiting = true }
    }

    /// The player window a Library file goes into, or the panel docks in: the one in Picture in Picture (playing only),
    /// else the front one (a blank one included).
    func playerWindow(dockable: Bool = false) -> PlayerWindowController? {
        let all = (NSApp.delegate as? AppDelegate)?.windows ?? []
        if !dockable, let pip = all.first(where: \.inPiP) { return pip }
        // only windows on show: a closing one is still listed for a moment, and the panel docked back into it (2026-12-14)
        let front = NSApp.orderedWindows.lazy.filter(\.isVisible).compactMap { $0.windowController as? PlayerWindowController }.first
        return front ?? all.last
    }

    /// The list or the search field has the keyboard: the player's keys without ⌘ stay out of the way (`validateMenuItem`).
    func ownsKeys(in w: NSWindow) -> Bool { panel.window === w && typing }
    /// For the menu bar, without making the Library just to ask.
    static var typingNow: Bool { ud.bool(forKey: openKey) && shared.isOpen && shared.typing }
    static func holdsNow(_ w: NSWindow) -> Bool { w is LibraryDrawer }
    /// Open and sitting with this player (drawer or inside it).
    func isWith(_ wc: PlayerWindowController) -> Bool { isOpen && dockedIn === wc }
    /// Open in its own window, with no player beside it (tests).
    var standsAlone: Bool { isOpen && dockedIn == nil && (floatingShown || leftBehind) }
    /// The drawer still on show after its player closed, with no player to hold it.
    var leftBehind: Bool { drawerMade.map { $0.isVisible && $0.parent == nil } ?? false }
    /// The caret is in the search field. Only then do the player's keys step aside; with the list or the bare panel
    /// active, Space, ← and → and every other player key still work the video (owner, 2026-12-13). The list keeps
    /// ↑, ↓, Return and Delete for itself (`LibraryTable.keyDown`).
    var typing: Bool {
        guard let v = panel.window?.firstResponder as? NSView else { return false }
        return v.isDescendant(of: search) || subsMade.map { v.isDescendant(of: $0.query) } == true
    }
    /// The drawer or the separate window.
    func holds(_ w: NSWindow) -> Bool { w === drawerMade || w === floatingMade }
    // Where the keys go (owner, 2026-12-13): ⌘L opens with the caret in the search field; Tab there hands the keys back
    // to the player and ↓ goes to the first result; in the list ↑ and ↓ move (round from either end to the other), Return plays, Tab or Escape is the
    // player again; Tab in the player with the Library open is the search field.
    func focusSearch() {
        guard isOpen, let w = panel.window else { return }
        if holds(w) { w.makeKey() }
        w.makeFirstResponder(page == .subtitles ? subs.query : search)
    }
    /// The list, at its first row (from the search field: the first result).
    func focusList() {
        guard isOpen, let w = panel.window else { return }
        let table = page == .subtitles ? subs.table : self.table
        w.makeFirstResponder(table)
        if table.numberOfRows > 0 { table.selectRowIndexes([0], byExtendingSelection: false); table.scrollRowToVisible(0) }
    }
    func focusPlayer() {
        guard let wc = keyTarget(), let w = wc.window else { return }
        if let own = panel.window, own !== w { own.makeFirstResponder(nil) }    // or `typing` still says the caret is in the search field
        w.makeFirstResponder(wc.view); w.makeKey()
    }
    /// The caret or the selection is in the Library while it lies inside this player window. The player's plain-key menu
    /// items step aside then (the menu bar sees a key before the list or the search field does: ↓ turned the volume
    /// down instead of going to the first result, owner 2026-12-13); what the list has no use for it sends on itself.
    static func focused(in w: NSWindow?) -> Bool {
        guard ud.bool(forKey: openKey), shared.isOpen, let v = w?.firstResponder as? NSView else { return false }
        return v.isDescendant(of: shared.panel)
    }
    /// Tab in a player: the search field, if the Library is open.
    static func tabIn() -> Bool {
        guard ud.bool(forKey: openKey), shared.isOpen, shared.panel.window != nil else { return false }
        shared.focusSearch(); return true
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)): focusPlayer(); return true
        case #selector(NSResponder.moveDown(_:)): focusList(); return true
        default: return false
        }
    }
    /// A ⌥ or ⌃ key (no ⌘) that is a row for one of FFWD's own commands, done here; false for anything else.
    static func appCommand(_ e: NSEvent) -> Bool {
        guard !e.modifierFlags.contains(.command), !e.modifierFlags.intersection([.control, .option]).isEmpty,
              let sc = Shortcuts.shared.match(e), sc.action.isAppLevel, let app = NSApp.delegate as? AppDelegate else { return false }
        app.performApp(sc.action); return true
    }
    /// The window is the Library's own (its drawer or its separate window).
    func owns(_ w: NSWindow) -> Bool { w === drawerMade || w === floatingMade }
    /// A key the Library has no use for goes to the video it would play into.
    func sendToPlayer(_ e: NSEvent) { keyTarget()?.view.keyDown(with: e) }
    /// The same window its files play into, so Space after Return acts on the video just started.
    func keyTarget() -> PlayerWindowController? { playerWindow() }

    // MARK: - The panel

    /// A harness keeps the Library's own window out of sight (the screen is the user's).
    static var windowHook: ((NSWindow) -> Void)?
    private func makeFloating() -> NSPanel {
        let w = LibraryDrawer(contentRect: NSRect(x: 0, y: 0, width: 620, height: 320), styleMask: [.titled, .closable, .resizable, .utilityWindow, .hudWindow],
                        backing: .buffered, defer: false)
        w.title = title.stringValue
        w.minSize = NSSize(width: 300, height: 160)
        w.isReleasedWhenClosed = false
        w.hidesOnDeactivate = false
        w.center()
        w.setFrameAutosaveName("FFWDLibraryPanel")
        w.delegate = self
        Self.windowHook?(w)
        return w
    }

    private func button(_ b: NSButton, _ symbol: String, _ tip: String, _ sel: Selector) {
        b.title = ""; b.isBordered = false; b.imagePosition = .imageOnly; b.bezelStyle = .accessoryBarAction
        b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?.withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        b.contentTintColor = .secondaryLabelColor
        b.toolTip = tip; b.setAccessibilityLabel(tip)
        b.target = self; b.action = sel
        b.widthAnchor.constraint(equalToConstant: 22).isActive = true; b.heightAnchor.constraint(equalToConstant: 20).isActive = true
    }

    private func build() {
        title.font = .systemFont(ofSize: 11, weight: .semibold); title.textColor = .secondaryLabelColor
        title.setContentHuggingPriority(.required, for: .horizontal)
        search.placeholderString = L("Search")
        search.sendsSearchStringImmediately = true
        search.delegate = self; search.target = self; search.action = #selector(searchChanged(_:))
        search.controlSize = .small; search.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        search.setContentHuggingPriority(.defaultLow, for: .horizontal)
        search.setAccessibilityLabel(L("Search the Library by name"))
        button(add, "plus", L("Add Files…"), #selector(addFiles(_:)))
        button(more, "ellipsis.circle", L("Library Options"), #selector(showOptions(_:)))
        button(mover, "macwindow.on.rectangle", "", #selector(toggleWindow(_:)))
        button(closer, "xmark", L("Close the Library"), #selector(closeClicked(_:)))
        let bar = NSStackView(views: [title, search, add, more, mover, closer]); self.bar = bar
        bar.orientation = .horizontal; bar.spacing = 4
        bar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 4, right: 8)
        bar.translatesAutoresizingMaskIntoConstraints = false

        for c in Self.columns {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(c.id))
            let h = LibraryHeaderCell(textCell: c.title)
            h.alignment = Self.timeColumns.contains(c.id) ? .right : .natural
            col.headerCell = h
            col.width = c.width; col.minWidth = Self.timeColumns.contains(c.id) ? 66 : 40      // a time column never loses its title
            col.sortDescriptorPrototype = NSSortDescriptor(key: c.id, ascending: true)
            table.addTableColumn(col)
        }
        table.headerView = LibraryHeader(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
        table.rowHeight = 24
        table.intercellSpacing = NSSize(width: 8, height: 2)
        table.backgroundColor = .clear
        table.style = .plain
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = true
        table.columnAutoresizingStyle = .noColumnAutoresizing                 // `fitColumns` gives the name what is left
        table.dataSource = self; table.delegate = self
        table.target = self; table.doubleAction = #selector(playClicked(_:))
        table.onDelete = { [weak self] in self?.byKey = true; self?.removeSelected(nil); self?.byKey = false }
        table.onReturn = { [weak self] in self?.byKey = true; self?.playSelected(nil); self?.byKey = false }
        table.registerForDraggedTypes([.fileURL])
        table.setAccessibilityLabel(L("Library"))
        let header = NSMenu(); header.delegate = self          // right-click a column title: which columns show, like Finder's list view
        table.headerView?.menu = header
        let rowMenu = NSMenu(); rowMenu.delegate = self
        table.menu = rowMenu

        let scroll = NSScrollView(); listScroll = scroll
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true; scroll.autohidesScrollers = true
        scroll.horizontalScrollElasticity = .none
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipChanged(_:)), name: NSView.frameDidChangeNotification, object: scroll.contentView)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        empty.font = .systemFont(ofSize: 12); empty.textColor = .tertiaryLabelColor; empty.alignment = .center
        empty.lineBreakMode = .byWordWrapping; empty.maximumNumberOfLines = 0
        empty.translatesAutoresizingMaskIntoConstraints = false
        panel.onDrop = { [weak self] urls in if self?.page == .library { self?.add(Playlist.droppable(urls)) } }   // drops are sifted; files chosen in Add Files… are taken as they are
        panel.onGrab = { [weak self] e in self?.grab(e) }
        panel.addSubview(bar); panel.addSubview(scroll); panel.addSubview(empty)
        let top = bar.topAnchor.constraint(equalTo: panel.topAnchor); barTop = top
        NSLayoutConstraint.activate([
            top, bar.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor), scroll.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -6), scroll.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -6),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor), empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            empty.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -24),
        ])
    }

    /// In the player: a rounded dark panel with its own title and close button. In its window: the window supplies both.
    private func style(docked: Bool) {
        panel.docked = docked
        title.isHidden = !docked; closer.isHidden = !docked
        let tip = docked ? L("Move to a Separate Window") : L("Move Back into the Player")
        mover.image = NSImage(systemSymbolName: docked ? "macwindow.on.rectangle" : "arrow.down.backward.square", accessibilityDescription: tip)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        mover.toolTip = tip; mover.setAccessibilityLabel(tip)
    }

    /// Each kind of place keeps its own widths, order, hidden columns and sort (`Place.columnsName`).
    private func setColumns(for p: Place) {
        guard shownAs.map({ $0.columnsName }) != p.columnsName else { shownAs = p; return }
        shownAs = p
        table.autosaveTableColumns = false
        for c in Self.columns { table.tableColumn(withIdentifier: .init(c.id))?.isHidden = !(p.wide ? c.wide : c.side) }
        table.autosaveName = p.columnsName                      // after the defaults, so a saved set-up wins
        table.autosaveTableColumns = true
        fitColumns()
        reload()
    }

    /// The Name column takes the width the others leave, so the list is exactly as wide as the panel and never scrolls
    /// sideways over empty space (owner, 2026-12-13: names were cut to a few letters beside a wide blank). Only when the
    /// other columns alone are wider than the panel does it scroll. Each place keeps its own widths (`columnsName`).
    private var barTop: NSLayoutConstraint?              // extra space above the header row
    private var fitting = false
    private var fitWidth: CGFloat = 0                    // the clip width the columns were last fitted for
    private func fitColumns() {
        if !fitting { fitWidth = 0 }                     // a fit that is skipped below leaves the next width change to redo it
        guard !fitting, let clip = table.enclosingScrollView?.contentView, clip.bounds.width > 50,
              let name = table.tableColumn(withIdentifier: .init("name")), !name.isHidden else { return }
        fitting = true; defer { fitting = false }
        fitWidth = clip.bounds.width
        // no column wider than its longest entry (owner, same day: the rest was empty space); a narrower one the user set stays
        let gap = table.intercellSpacing.width
        var others: CGFloat = 0
        let path = table.tableColumn(withIdentifier: .init("path")).flatMap { $0.isHidden ? nil : $0 }
        for c in table.tableColumns where !c.isHidden && c !== name {
            let n = max(c.minWidth, need(c))
            c.maxWidth = n
            if c.width > n || !sized.contains(c.identifier.rawValue + (shownAs?.columnsName ?? "")) { c.width = n }
            if c !== path { others += c.width + gap }
        }
        // the name comes first; a long path gets what is then left (it is cut at its start), never under 80
        let room = clip.bounds.width - others - gap - (path == nil ? 0 : 80 + gap)
        let w = max(120, min(need(name), room))
        if abs(name.width - w) > 0.5 { name.width = w }
        if let path { let pw = max(80, min(path.width, clip.bounds.width - others - gap - w - gap)); if abs(path.width - pw) > 0.5 { path.width = pw } }
    }
    /// Columns the user has dragged narrower, per place: those keep their width; the rest follow their content.
    private var sized: Set<String> {
        get { Set(Self.ud.stringArray(forKey: "libraryColumnsSized") ?? []) }
        set { Self.ud.set(Array(newValue), forKey: "libraryColumnsSized") }
    }
    func tableViewColumnDidResize(_ n: Notification) {
        if !fitting, let c = n.userInfo?["NSTableColumn"] as? NSTableColumn, c.identifier.rawValue != "name", let p = shownAs,
           (NSApp.currentEvent?.type == .leftMouseDragged || NSApp.currentEvent?.type == .leftMouseUp) {
            sized.insert(c.identifier.rawValue + p.columnsName)
        }
        fitColumns()
    }
    @objc private func clipChanged(_ n: Notification) {
        guard table.enclosingScrollView?.contentView.bounds.width != fitWidth else { return }   // height-only changes and repeats: the fit would come out the same
        fitColumns()
    }

    /// Kept on top (its own window only): above FFWD's windows, and a full-screen player, while FFWD is the active app,
    /// a normal window otherwise; with a player in Picture in Picture it floats over every app and Space along with it.
    private func applyOnTop() {
        guard let floating = floatingMade else { return }
        let pinned = onTop
        let pip = (NSApp.delegate as? AppDelegate)?.windows.contains(where: \.inPiP) == true
        floating.level = pinned && (NSApp.isActive || pip) ? .floating : .normal
        floating.collectionBehavior = !pinned ? [] : pip ? [.canJoinAllSpaces, .fullScreenAuxiliary] : [.fullScreenAuxiliary]
    }
    @objc private func appActiveChanged(_ n: Notification) { if isOpen { applyOnTop() } }
    @objc private func searchChanged(_ s: Any?) { reload() }
    func windowDidBecomeKey(_ n: Notification) { refresh(); applyOnTop() }      // Last Position changes while videos play; PiP may have changed

    // MARK: - The list

    private func load() {
        let f = Self.file
        guard FileManager.default.fileExists(atPath: f.path) else { return }
        guard let d = try? Data(contentsOf: f), let saved = try? JSONDecoder().decode([Item].self, from: d) else {
            // unreadable: keep it beside, so the first save does not overwrite the user's list (an older such copy goes to the Trash)
            let aside = f.deletingLastPathComponent().appendingPathComponent("Library (unreadable).json")
            if FileManager.default.fileExists(atPath: aside.path) { try? FileManager.default.trashItem(at: aside, resultingItemURL: nil) }
            if (try? FileManager.default.moveItem(at: f, to: aside)) == nil { keepFile = true }   // could not: never write over it
            return
        }
        items = saved
        probeDurations()
    }

    private var keepFile = false                       // Library.json is unreadable and could not be moved away: not written
    private var saveDirty = false, saveWork: DispatchWorkItem?   // a coalesced save waiting (probing writes durations one by one)
    /// A save that can wait: at most one write every 2 s while durations come in. `flush` and the end of the probes write what is waiting.
    private func saveSoon() {
        saveDirty = true
        guard saveWork == nil else { return }
        let w = DispatchWorkItem { [weak self] in self?.saveWork = nil; if self?.saveDirty == true { self?.save() } }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: w)
    }
    private func save() {
        saveDirty = false; saveWork?.cancel(); saveWork = nil
        guard !keepFile else { return }
        let f = Self.file, snapshot = items
        Self.disk.async {
            try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let d = try? JSONEncoder().encode(snapshot) { try? d.write(to: f, options: .atomic) }
        }
    }
    private static let disk = DispatchQueue(label: "ffwd.library", qos: .utility)         // writes only
    private static let scan = DispatchQueue(label: "ffwd.library.scan", qos: .utility)   // asks the disk about files: may hang on a dead volume, so never the writes' queue
    /// Blocks until every queued write is on disk (the app is quitting).
    /// Adds still being read from the disk are finished here first (their main-thread step would never run once the app quits).
    func flush() {
        let waiting = adding; adding = []
        for (_, urls) in waiting { apply(Self.items(in: urls)) }
        if saveDirty { save() }                       // durations still waiting for their coalesced write
        Self.disk.sync {}
    }
    private static let addQ = DispatchQueue(label: "ffwd.library.add", qos: .userInitiated)   // not `scan`: a refresh stuck on a dead volume must not hold up an add
    private var adding: [(Int, [URL])] = [], addTurn = 0
    private static func items(in urls: [URL]) -> [Item] {
        var seen = Set<String>(), found: [Item] = []
        for u in Playlist.expand(urls) where u.isFileURL {
            let p = u.standardizedFileURL.path
            guard seen.insert(p).inserted else { continue }
            found.append(Item(path: p, bookmark: try? u.bookmarkData(), duration: nil, added: Date()))
        }
        return found
    }
    private func apply(_ found: [Item]) {
        var have = Set(items.map(\.path))
        for i in found where have.insert(i.path).inserted { items.append(i) }
        save(); reload(); probeDurations()
    }

    /// Files (folders become their videos, as a drop on a player does), each once.
    /// Folder walking and bookmarks happen off the main thread (a big or network folder must not stall the window); the
    /// items are added there in the order the calls came, each path once.
    func add(_ urls: [URL]) {
        addTurn += 1
        let turn = addTurn
        adding.append((turn, urls))
        Self.addQ.async { [weak self] in
            let found = Self.items(in: urls)
            DispatchQueue.main.async {
                guard let self, let k = self.adding.firstIndex(where: { $0.0 == turn }) else { return }   // gone from the list: quitting took it
                self.adding.remove(at: k)
                self.apply(found)
            }
        }
    }

    /// What changes behind the list's back: which files are still there (and where a moved one went, by its bookmark)
    /// and the remembered positions. The disk is asked off the main thread: a sleeping drive must not stall the window.
    func refresh() {
        places = [:]
        if table.tableColumn(withIdentifier: .init("position"))?.isHidden == false || table.sortDescriptors.first?.key == "position" {
            for i in items { if let t = PlaybackMemory.position(for: i.url, duration: i.duration ?? 0) { places[i.path] = t } }
        }
        reload()
        let snapshot = items
        Self.scan.async { [weak self] in
            var gone: Set<String> = [], moved: [String: (String, Data?)] = [:]
            for i in snapshot where !FileManager.default.fileExists(atPath: i.path) {
                var stale = false
                if let b = i.bookmark, let u = try? URL(resolvingBookmarkData: b, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &stale),
                   FileManager.default.fileExists(atPath: u.path) {
                    moved[i.path] = (u.standardizedFileURL.path, stale ? try? u.bookmarkData() : b)
                } else { gone.insert(i.path) }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                for j in self.items.indices { if let m = moved[self.items[j].path] { self.items[j].path = m.0; self.items[j].bookmark = m.1 } }
                if !moved.isEmpty { self.save() }
                let back = self.noProbe.subtracting(gone)          // files that were away and are here now: measure them
                if !back.isEmpty { self.noProbe.subtract(back); self.probeDurations() }
                guard gone != self.missing || !moved.isEmpty else { return }
                self.missing = gone
                self.reload()
            }
        }
    }

    /// Rebuild `shown` from the search and the sort, keeping the selection. Asks the disk nothing.
    private func reload() {
        let selected = Set(table.selectedRowIndexes.compactMap { shown.indices.contains($0) && items.indices.contains(shown[$0]) ? items[shown[$0]].path : nil })   // `shown` can be stale after the list changed
        let q = search.stringValue.trimmingCharacters(in: .whitespaces)
        var idx = Array(items.indices)
        if !q.isEmpty { idx = idx.filter { (items[$0].path as NSString).lastPathComponent.localizedCaseInsensitiveContains(q) } }   // the name from the path string: no URL, no stat
        if let s = table.sortDescriptors.first, let key = s.key {
            // text sort keys made once per reload, not twice per comparison
            let words: [String] = key == "kind" ? items.map(kind) : key == "path" || !["duration", "position", "added"].contains(key) ? items.map { key == "path" ? $0.path : ($0.path as NSString).lastPathComponent } : []
            func less(_ a: Int, _ b: Int) -> Bool {
                let x = items[a], y = items[b]
                switch key {
                case "path", "kind": return words[a].localizedStandardCompare(words[b]) == .orderedAscending
                case "duration": return (x.duration ?? 0) < (y.duration ?? 0)
                case "position": return (places[x.path] ?? 0) < (places[y.path] ?? 0)
                case "added": return x.added < y.added
                default: return words[a].localizedStandardCompare(words[b]) == .orderedAscending
                }
            }
            idx.sort { s.ascending ? less($0, $1) : less($1, $0) }
        }
        shown = idx
        empty.isHidden = page == .subtitles || !items.isEmpty
        table.reloadData(); fitColumns()
        table.selectRowIndexes(IndexSet(shown.indices.filter { selected.contains(items[shown[$0]].path) }), byExtendingSelection: false)
    }

    private var kinds: [String: String] = [:]
    private func kind(_ i: Item) -> String {
        let ext = (i.path as NSString).pathExtension.lowercased()
        if let k = kinds[ext] { return k }
        let k = UTType(filenameExtension: ext)?.localizedDescription ?? ext.uppercased()
        kinds[ext] = k
        return k
    }

    /// Each duration once, one file at a time in the background (AVFoundation where it plays the file, else libavformat).
    private func probeDurations() {
        guard !probing else { return }
        guard let i = items.firstIndex(where: { $0.duration == nil && !noProbe.contains($0.path) }) else { if saveDirty { save() }; return }   // the run is over: write once
        probing = true
        let url = items[i].url, path = items[i].path
        Task { @MainActor [weak self] in
            let d = await Self.duration(of: url)
            guard let self else { return }
            self.probing = false
            if d == nil { self.noProbe.insert(path) }          // an unmounted drive or a file still arriving is not "couldn't tell"
            else if let j = self.items.firstIndex(where: { $0.path == path && $0.duration == nil }) {
                self.items[j].duration = d; self.saveSoon()
                if let r = self.shown.firstIndex(of: j) { self.table.reloadData(forRowIndexes: IndexSet(integer: r), columnIndexes: IndexSet(self.table.tableColumns.indices)) }
            }
            self.probeDurations()
        }
    }

    private static func duration(of url: URL) async -> Double? {      // nil: the file is not there; 0: there, and unreadable
        await Task.detached(priority: .utility) { () async -> Double? in
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let a = AVURLAsset(url: url)
            if (try? await a.load(.isPlayable)) == true, let d = try? await a.load(.duration), d.seconds.isFinite, d.seconds > 0 { return d.seconds }
            var c: UnsafeMutablePointer<AVFormatContext>?
            guard FFOpen.open(&c, url) >= 0, let ctx = c else { return 0.0 }
            defer { FFOpen.close(&c) }
            if ctx.pointee.duration <= 0 { avformat_find_stream_info(ctx, nil) }       // header first; probing only when it has none
            return ctx.pointee.duration > 0 ? Double(ctx.pointee.duration) / Double(AV_TIME_BASE) : 0.0
        }.value
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let col = tableColumn, shown.indices.contains(row) else { return nil }
        let it = items[shown[row]], key = col.identifier.rawValue
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? {
            let c = NSTableCellView(); c.identifier = id
            let t = NSTextField(labelWithString: ""); t.lineBreakMode = .byTruncatingMiddle
            t.translatesAutoresizingMaskIntoConstraints = false
            c.addSubview(t); c.textField = t
            NSLayoutConstraint.activate([t.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2),
                                         t.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -2),
                                         t.centerYAnchor.constraint(equalTo: c.centerYAnchor)])
            return c
        }()
        let t = text(it, key)
        let gone = missing.contains(it.path), time = Self.timeColumns.contains(key)
        cell.textField?.stringValue = t
        cell.textField?.alignment = time ? .right : .natural
        cell.textField?.lineBreakMode = key == "path" ? .byTruncatingHead : .byTruncatingMiddle
        cell.textField?.font = Self.font(key)
        cell.textField?.textColor = gone ? .tertiaryLabelColor : key == "name" ? .labelColor : .secondaryLabelColor
        cell.toolTip = gone ? L("File not found") : key == "name" ? it.url.lastPathComponent : nil
        return cell
    }

    private func text(_ it: Item, _ key: String) -> String {
        switch key {
        case "path": return (it.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        case "kind": return kind(it)
        case "duration": return it.duration.map { $0 > 0 ? ControlBar.fmt($0) : "—" } ?? "…"
        case "position": return places[it.path].map(ControlBar.fmt) ?? ""
        case "added": return DateFormatter.localizedString(from: it.added, dateStyle: .short, timeStyle: .short)
        default: return it.url.deletingPathExtension().lastPathComponent          // as the playlist shows names
        }
    }
    private static func font(_ key: String) -> NSFont {
        timeColumns.contains(key) ? .monospacedDigitSystemFont(ofSize: 11, weight: .regular) : .systemFont(ofSize: key == "name" ? 12 : 11)
    }
    /// What a column needs to show its longest entry (of the first 400 rows) and its title in full.
    private func need(_ col: NSTableColumn) -> CGFloat {
        let key = col.identifier.rawValue, f = Self.font(key)
        var w = (col.headerCell.stringValue as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 10, weight: .medium)]).width + 12 + 16   // title, its margins, the sort arrow
        for r in shown.prefix(400) { w = max(w, (text(items[r], key) as NSString).size(withAttributes: [.font: f]).width + 8) }
        return w.rounded(.up)
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { LibraryRowView() }
    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) { refresh() }

    // dragging files in from Finder, and rows out to other apps
    private var dropSeq = -1, dropOK = false          // the verdict for the drag with this sequence number
    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        guard info.draggingSource as? NSTableView !== table else { return [] }
        let n = info.draggingSequenceNumber
        if dropSeq != n {                              // one look at the pasteboard per drag, not per mouse move
            let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            dropOK = urls.contains(where: { !Playlist.droppable([$0]).isEmpty })   // pictures, text, subtitle files: no drop (stops at the first usable file)
            if dropOK { dropSeq = n }                  // only a yes is kept: files still arriving are looked at again
        }
        guard dropOK else { return [] }
        tableView.setDropRow(-1, dropOperation: .on)                                   // the whole list: new files go at the end
        return .copy
    }
    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let good = Playlist.droppable(urls)
        guard !good.isEmpty else { return false }
        add(good); return true
    }
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        shown.indices.contains(row) ? items[shown[row]].url as NSURL : nil
    }
    /// Rows dragged out of FFWD and let go where nothing takes them become a player of their own there, as a playlist row
    /// does (owner, 2026-12-18). Other apps take them only with ⌥ held as the drag starts (`LibraryTable`); a player
    /// window still takes them as a drop.
    private var draggedRows = IndexSet()
    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        draggedRows = rowIndexes
    }
    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) {
        let rows = draggedRows; draggedRows = []
        guard !rows.isEmpty, operation == [] else { return }
        // let go over the Library or a player that refused it: nothing (the glow's windows and the rest of FFWD's don't count)
        if NSApp.windows.contains(where: { $0.isVisible && $0.frame.contains(p) && ($0 === table.window || $0.windowController is PlayerWindowController) }) { return }
        openOut(rows, at: p)
    }
    /// The rows in a window of their own: one plays as a Library pick does (asking where to start), several as its playlist.
    func openOut(_ rows: IndexSet, at p: NSPoint?) {
        if rows.count > 1 { playAll(rows, out: .some(p)) } else if let r = rows.first { play(row: r, out: .some(p)) }
    }

    // MARK: - Menus (column titles, rows, and the options: the ⋯ button and View › Library Options)

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu === table.menu { contextUp = true }
        if menu === table.headerView?.menu {
            for col in table.tableColumns where col.identifier.rawValue != "name" {          // the name always shows
                let m = menu.addItem(withTitle: col.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
                m.target = self; m.representedObject = col; m.state = col.isHidden ? .off : .on
            }
            return
        }
        guard !clickedRows().isEmpty else { fill(menu); return }
        menu.addItem(withTitle: L("Play"), action: #selector(playSelected(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: L("Open in New Window"), action: #selector(openInNewWindow(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: L("Show in Finder"), action: #selector(reveal(_:)), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: L("Remove from Library"), action: #selector(removeSelected(_:)), keyEquivalent: "").target = self
    }

    /// Every Library command, so each is in the menu bar too (View › Library Options).
    func fill(_ menu: NSMenu) {
        func item(_ t: String, _ sel: Selector, on: Bool = false, tag: Int = 0) {
            let m = menu.addItem(withTitle: t, action: sel, keyEquivalent: "")
            m.target = self; m.state = on ? .on : .off; m.tag = tag
        }
        item(L("Add Files…"), #selector(addFiles(_:)))
        item(L("Add the Current Video"), #selector(addCurrent(_:)))
        item(L("Play"), #selector(playSelected(_:)))
        item(L("Open in New Window"), #selector(openInNewWindow(_:)))
        item(L("Show in Finder"), #selector(reveal(_:)))
        item(L("Remove from Library"), #selector(removeSelected(_:)))
        menu.addItem(.separator())
        item(L("Play All in Order"), #selector(togglePlayAll(_:)), on: playsAll)
        for s in Start.allCases { item(s.title, #selector(chooseStart(_:)), on: start == s, tag: s.rawValue) }
        menu.addItem(.separator())
        for p in Place.allCases { item(p.title, #selector(choosePlace(_:)), on: place == p, tag: p.rawValue) }
        item(L("Keep the Separate Window on Top"), #selector(toggleOnTop(_:)), on: onTop)
        menu.addItem(.separator())
        item(L("Clear All…"), #selector(clearAll(_:)))
    }

    func validateMenuItem(_ m: NSMenuItem) -> Bool {
        switch m.action {
        case #selector(playSelected(_:)), #selector(openInNewWindow(_:)), #selector(reveal(_:)), #selector(removeSelected(_:)): return isOpen && !clickedRows().isEmpty
        case #selector(addCurrent(_:)): return playerWindow()?.url?.isFileURL == true
        case #selector(clearAll(_:)): return !items.isEmpty
        case #selector(toggleOnTop(_:)): return place == .window
        default: return true
        }
    }

    @objc private func showOptions(_ s: Any?) {
        let m = NSMenu(); fill(m)
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: more.bounds.height + 4), in: more)
    }
    @objc private func togglePlayAll(_ s: Any?) { playsAll.toggle() }
    @objc private func chooseStart(_ m: NSMenuItem) { start = Start(rawValue: m.tag) ?? .ask }
    @objc private func choosePlace(_ m: NSMenuItem) { move(to: Place(rawValue: m.tag) ?? .left) }
    @objc private func toggleOnTop(_ s: Any?) { onTop.toggle() }
    @objc private func toggleWindow(_ s: Any?) { move(to: place == .window ? lastDock : .window) }
    @objc private func closeClicked(_ s: Any?) { close() }
    @objc private func toggleColumn(_ m: NSMenuItem) {
        guard let col = m.representedObject as? NSTableColumn else { return }
        col.isHidden.toggle()
        if !col.isHidden, let c = Self.columns.first(where: { $0.id == col.identifier.rawValue }) { col.width = c.width }   // back at its own width
        fitColumns(); refresh()
    }

    /// The rows a menu or command acts on: the clicked row (with the selection if it is part of it), else the selection.
    /// `clickedRow` is only meant for the click's own action: after arrow keys it is still the old click, so a key press
    /// (Return, Delete, a key equivalent) uses the selection. Rows past the end of `shown` (a search shrank it) are dropped.
    private var contextUp = false                      // the rows' context menu is open, or its item is being carried out
    func menuDidClose(_ menu: NSMenu) { if menu === table.menu { DispatchQueue.main.async { [weak self] in self?.contextUp = false } } }   // after the chosen item's action
    private var byKey = false                          // Return or Delete in the list is running: the selection, not an old click
    private func clickedRows() -> IndexSet {
        let c = byKey || !contextUp ? -1 : table.clickedRow       // the clicked row counts only for the row menu it opened
        let rows = c >= 0 && shown.indices.contains(c) ? (table.selectedRowIndexes.contains(c) ? table.selectedRowIndexes : IndexSet(integer: c)) : table.selectedRowIndexes
        return rows.filteredIndexSet { shown.indices.contains($0) }
    }

    @objc private func reveal(_ s: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting(clickedRows().map { items[shown[$0]].url }.filter { !missing.contains($0.path) })
    }

    // MARK: - Commands

    /// The window a sheet of the Library's hangs from: the player the drawer belongs to, not the drawer itself, which
    /// lies underneath the player and took its sheets down there with it (owner, 2026-12-13: the Add panel opened under
    /// the player window). The separate window and the panel inside a player carry their own.
    var sheetHost: NSWindow? { panel.window.map { $0 === drawerMade ? ($0.parent ?? $0) : $0 } }

    @objc func addFiles(_ s: Any?) {
        if !isOpen { open() } else if waiting { toggle() }    // open but out of sight (no player to sit beside): shown first, for its sheet
        guard let w = sheetHost else { return }
        openPanel.beginSheetModal(for: w) { [weak self] r in if r == .OK { self?.add(self?.openPanel.urls ?? []) } }
    }
    @objc private func addCurrent(_ s: Any?) {
        guard let u = playerWindow()?.url, u.isFileURL else { return }
        add([u]); if !isOpen { open() }
    }

    @objc private func removeSelected(_ s: Any?) {
        let gone = Set(clickedRows().map { shown[$0] })
        guard !gone.isEmpty else { return }
        items = items.enumerated().filter { !gone.contains($0.offset) }.map(\.element)
        table.deselectAll(nil)
        save(); reload()
    }

    /// Asks first: the list is the user's work, but the files themselves are never touched.
    @objc private func clearAll(_ s: Any?) {
        guard !items.isEmpty else { return }
        if isOpen, waiting { toggle() }
        let a = NSAlert()
        a.messageText = L("Remove all files from the Library?")
        a.informativeText = L("The files themselves are not deleted.")
        a.addButton(withTitle: L("Clear All")); a.addButton(withTitle: L("Cancel"))
        let done: (NSApplication.ModalResponse) -> Void = { [weak self] r in
            guard r == .alertFirstButtonReturn, let self else { return }
            self.table.deselectAll(nil); self.shown = []          // reload() reads the old rows' selection
            self.items = []; self.save(); self.reload()
        }
        if let w = sheetHost, isOpen { a.beginSheetModal(for: w, completionHandler: done) } else { done(a.runModal()) }
    }

    @objc private func playClicked(_ s: Any?) { if table.clickedRow >= 0 { play(row: table.clickedRow) } }
    @objc private func playSelected(_ s: Any?) {
        let rows = clickedRows()
        if rows.count > 1 { playAll(rows) } else if let r = rows.first { play(row: r) }
    }
    /// The drag-out for the keyboard, VoiceOver and anyone who can't drag.
    @objc private func openInNewWindow(_ s: Any?) { openOut(clickedRows(), at: nil) }
    /// Return or Play with several rows selected (owner, 2026-12-13): they become the player's playlist, in the order
    /// shown, each from where File › Open would start it. Missing files are left out.
    /// `out`: in a new window instead, where the rows were let go (nil inside: cascaded).
    private func playAll(_ rows: IndexSet, out: NSPoint?? = nil) {
        guard let app = NSApp.delegate as? AppDelegate else { return }
        var urls: [URL] = []
        for r in rows where shown.indices.contains(r) {
            let it = items[shown[r]]
            if FileManager.default.fileExists(atPath: it.path) { urls.append(it.url) } else { missing.insert(it.path) }
        }
        if urls.count < rows.count { table.reloadData() }
        guard !urls.isEmpty else { NSSound.beep(); return }
        if let out { app.openOut(urls, at: out) } else if let target = playerWindow() {
            target.view.savePosition()
            urls.forEach { RecentOpens.note($0) }
            target.onLastFinished = nil               // the playlist decides what comes next
            let over = inside && dockedIn === target
            target.show(urls)
            target.window?.orderFront(nil)
            if over { close(); focusPlayer() }        // lying over the picture it gives way to the playlist (owner, 2026-12-13)
        } else { app.open(urls) }
        refresh()
    }

    private func shows(_ w: PlayerWindowController, _ path: String) -> Bool { w.url?.isFileURL == true && w.url?.standardizedFileURL.path == path }

    /// `url` as the only video of `target` (a window in PiP stays in PiP), or of a new window when no player is open; `t` is
    /// where it starts (nil: as File › Open would). When it ends, the Library says what comes next.
    private func start(_ url: URL, in target: PlayerWindowController?, at t: Double?, out: NSPoint?? = nil) {
        guard let app = NSApp.delegate as? AppDelegate else { return }
        if let t { PlayerView.handoffStart[url] = t }
        let wc: PlayerWindowController
        if let out {
            wc = app.openOut([url], at: out)
        } else if let target {
            RecentOpens.note(url)
            target.show([url])                         // its playlist, if it had one, goes: one video
            target.window?.orderFront(nil)
            wc = target
        } else {
            app.open(url)
            guard let w = app.windows.last else { return }
            wc = w
        }
        refresh()                                      // the place the last file was left at
        let path = url.standardizedFileURL.path
        wc.onLastFinished = { [weak self, weak wc] in
            guard let self, let wc, self.shows(wc, path) else { return false }   // something else opened in the window since
            return self.next(after: path, in: wc)
        }
    }

    /// Play All: the next row as shown (skipping missing files), started as Settings › Resume says. False when there is
    /// nothing to hand over (Play One, or the end of the list), so the window's own rules apply (next video in folder).
    private func next(after path: String, in wc: PlayerWindowController) -> Bool {
        guard playsAll, let i = shown.firstIndex(where: { items[$0].path == path }),
              let r = shown.indices.dropFirst(i + 1).first(where: { !missing.contains(items[shown[$0]].path) && FileManager.default.fileExists(atPath: items[shown[$0]].path) }) else { return false }
        table.selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false); table.scrollRowToVisible(r)
        start(items[shown[r]].url, in: wc, at: nil)
        return true
    }

    /// Plays the row's file in the front player window (or the one in Picture in Picture), in place of what it showed; with
    /// Play All the rows after it follow, one at a time. Only the file chosen starts as `Start` says (asking by default);
    /// the rest follow Settings › Resume.
    private func play(row: Int, out: NSPoint?? = nil) {
        guard shown.indices.contains(row), let app = NSApp.delegate as? AppDelegate else { return }
        let it = items[shown[row]], url = it.url
        guard FileManager.default.fileExists(atPath: it.path) else { missing.insert(it.path); table.reloadData(); NSSound.beep(); return }
        app.windows.filter { shows($0, it.path) }.forEach { $0.view.savePosition() }  // its place as of now, not the last 30 s save
        let target = playerWindow()
        func go(at t: Double?) { start(url, in: target, at: t, out: out) }
        guard let t = PlaybackMemory.position(for: url, duration: it.duration ?? 0) else { go(at: nil); return }
        switch start {
        case .beginning: go(at: 0); return
        case .resume: go(at: t); return
        case .ask: break
        }
        guard let w = sheetHost else { go(at: t); return }
        let a = NSAlert()
        a.messageText = String(format: L("Resume “%@”?"), url.lastPathComponent)
        a.informativeText = String(format: L("You stopped at %@."), ControlBar.fmt(t))
        a.addButton(withTitle: String(format: L("Resume at %@"), ControlBar.fmt(t)))
        a.addButton(withTitle: L("Start from Beginning"))
        a.addButton(withTitle: L("Cancel"))
        a.showsSuppressionButton = true                // unticked each time; ticked, it sets `Start`
        a.suppressionButton?.title = L("Always do this")
        a.beginSheetModal(for: w) { [weak self] r in
            let always = a.suppressionButton?.state == .on
            switch r {
            case .alertFirstButtonReturn: if always { self?.start = .resume }; go(at: t)
            case .alertSecondButtonReturn: if always { self?.start = .beginning }; go(at: 0)
            default: break
            }
        }
    }
}

/// The Library's background and frame: the dark translucent panel of the playlist, rounded while it sits in a player.
/// Clicks on it never reach the video underneath (or drag the window), and files dropped anywhere on it are added.
final class LibraryPanel: NSView {
    /// The Library's own keys are taken here, before the menu bar sees them (owner, 2026-12-13: ↓ in the search field did
    /// nothing in the app; the menu holds an item on every arrow, and a key it matches never reached the field): ↓ and
    /// Tab from the search field, and ↑ ↓ Return Tab Escape in the list.
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        // FFWD's own commands (Open Most Recent ⌥R…) work from the Library too, with no player at all: the menu bar
        // never sees a ⌥ or ⌃ key without ⌘ before the search field types it (owner, 2026-12-14: ⌥R typed ®)
        if e.type == .keyDown, Library.appCommand(e) { return true }
        guard e.type == .keyDown, e.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              let fr = window?.firstResponder as? NSView, fr.isDescendant(of: self) else { return super.performKeyEquivalent(with: e) }
        let lib = Library.shared
        if lib.typing {
            if e.keyCode == 125 { lib.focusList(); return true }
            if e.keyCode == 48 { lib.focusPlayer(); return true }
        } else if let t = fr as? LibraryTable, [125, 126, 36, 76, 48, 53].contains(Int(e.keyCode)) { t.keyDown(with: e); return true }
        return super.performKeyEquivalent(with: e)
    }
    /// A pinch over the Library is the player's, as it is over the picture.
    override func magnify(with e: NSEvent) { if let v = Library.shared.keyTarget()?.view { v.magnify(with: e) } else { super.magnify(with: e) } }
    private let effect = NSVisualEffectView()
    private let shade = NSView()
    var onDrop: (([URL]) -> Void)?
    /// `docked`: at a player's edge (rounded, with its own title and close button). `outside`: as the drawer beside the
    /// window, where what shows through is the desktop, not the picture.
    var docked = true { didSet { restyle() } }
    var outside = false { didSet { restyle() } }
    var tucked: NSRectEdge? = .maxX { didSet { if outside { restyle() } } }   // the drawer's side that meets the player: square corners there (nil: none)
    private func restyle() {
        effect.blendingMode = docked && !outside ? .withinWindow : .behindWindow
        effect.layer?.cornerRadius = docked ? 10 : 0
        shade.isHidden = !docked || outside                   // only over a picture do the names need the extra dark
        if docked && outside { effect.maskImage = Self.mask(10, square: tucked) } else { effect.maskImage = nil }
    }
    /// A rounded shape for the drawer's see-through background (a layer's corner radius does not cut behind-window blur).
    private static func mask(_ r: CGFloat, square: NSRectEdge?) -> NSImage {
        let i = NSImage(size: NSSize(width: r * 2 + 1, height: r * 2 + 1), flipped: false) { rect in
            var b = rect                                  // run past the square side, so only the far corners are round
            switch square { case .maxX?: b.size.width += r; case .minX?: b.origin.x -= r; b.size.width += r; case nil: break; default: b.size.height += r }
            NSColor.black.setFill(); NSBezierPath(roundedRect: b, xRadius: r, yRadius: r).fill(); return true }
        i.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r); i.resizingMode = .stretch
        return i
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)
        effect.material = .hudWindow; effect.blendingMode = .withinWindow; effect.state = .active
        effect.wantsLayer = true; effect.layer?.cornerRadius = 10; effect.layer?.masksToBounds = true
        effect.autoresizingMask = [.width, .height]
        addSubview(effect)
        shade.wantsLayer = true; shade.layer?.backgroundColor = NSColor.black.withAlphaComponent(Glass.shade).cgColor   // the shared tint (Glass), only over a picture
        shade.layer?.cornerRadius = 10
        addSubview(shade)
        registerForDraggedTypes([.fileURL])
        setAccessibilityRole(.group); setAccessibilityLabel(L("Library"))
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() { super.layout(); effect.frame = bounds; shade.frame = bounds }
    override var mouseDownCanMoveWindow: Bool { false }
    var onGrab: ((NSEvent) -> Void)?
    override func mouseDown(with e: NSEvent) { onGrab?(e) }   // a press on its bare parts drags it (`Library.grab`)
    override func scrollWheel(with e: NSEvent) {}             // a swipe over the panel's edge is not a seek
    private func urls(_ info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }
    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation { urls(info).contains { !Playlist.droppable([$0]).isEmpty } ? .copy : [] }
    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        let u = urls(info)
        guard !Playlist.droppable(u).isEmpty else { return false }
        onDrop?(u); return true
    }
}

/// The drawer's window: no title bar, but it can take the keyboard (the search field, and the list's own keys).
final class LibraryDrawer: NSPanel {
    override var canBecomeKey: Bool { true }
    /// FFWD's own commands (Open Most Recent ⌥R…) before the search field types them: AppKit offers a ⌥ or ⌃ key
    /// without ⌘ to the field as text first, never to the menu bar or `performKeyEquivalent` (owner, 2026-12-14: ⌥R typed ®).
    override func sendEvent(_ e: NSEvent) {
        if e.type == .keyDown, Library.appCommand(e) { return }
        super.sendEvent(e)
    }
    override var canBecomeMain: Bool { false }
    override func keyDown(with e: NSEvent) { Library.shared.sendToPlayer(e) }   // nothing in it took the key: it is the player's
}

/// Delete removes the selected rows and Return plays the first, as in Finder; Escape hands the keys back to the player.
/// The three are a focused list's own keys (like a text field's), not player commands, so they are not table rows.
final class LibraryTable: NSTableView {
    /// Out of FFWD a row opens where it is let go, so no other app takes it, unless ⌥ is held as the drag starts: then
    /// Finder, Mail and the rest get the file as before.
    override func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation {
        c == .outsideApplication && !NSEvent.modifierFlags.contains(.option) ? [] : .copy
    }
    var onDelete: (() -> Void)?
    var onReturn: (() -> Void)?
    override func keyDown(with e: NSEvent) {
        switch e.charactersIgnoringModifiers?.unicodeScalars.first.map({ Int($0.value) }) {
        case NSDeleteCharacter, NSDeleteFunctionKey: onDelete?()
        case NSCarriageReturnCharacter, NSEnterCharacter: onReturn?()
        case 27, 9, 25: Library.shared.focusPlayer()     // Escape, Tab, ⇧Tab
        case NSUpArrowFunctionKey, NSDownArrowFunctionKey:
            // with the list active, ↑ and ↓ move through it and Return plays the row (owner, 2026-12-13); with ⌘, ⌥ or ⌃
            // held they are still the player's
            guard e.modifierFlags.intersection([.command, .option, .control]).isEmpty else { Library.shared.sendToPlayer(e); return }
            // past either end it comes round to the other (owner, same day)
            let last = numberOfRows - 1, up = e.keyCode == 126
            if last > 0, selectedRowIndexes.count <= 1, up ? selectedRow <= 0 : selectedRow == last {
                let to = up ? last : 0; selectRowIndexes([to], byExtendingSelection: false); scrollRowToVisible(to)
            } else { super.keyDown(with: e) }
        default: Library.shared.sendToPlayer(e)      // Space, ← and → and the rest work the video, not the list
        }
    }
}

/// A quiet selection: a rounded light wash, as the dark panel needs (the system's solid accent bar is too loud on it).
final class LibraryRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.white.withAlphaComponent(isEmphasized ? 0.18 : 0.10).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 1), xRadius: 5, yRadius: 5).fill()
    }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

/// Column titles drawn as small grey labels on the panel itself, with the sort arrow, in place of the system's grey band.
final class LibraryHeaderCell: NSTableHeaderCell {
    override func draw(withFrame f: NSRect, in v: NSView) { drawInterior(withFrame: f, in: v) }
    override func drawInterior(withFrame f: NSRect, in v: NSView) {
        let p = NSMutableParagraphStyle(); p.alignment = alignment; p.lineBreakMode = .byTruncatingTail
        let s = NSAttributedString(string: stringValue, attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .medium),
                                                                     .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: p])
        let h = s.size().height
        s.draw(in: NSRect(x: f.minX + 6, y: f.midY - h / 2, width: f.width - 12, height: h))
    }
    override func drawSortIndicator(withFrame f: NSRect, in v: NSView, ascending: Bool, priority: Int) {
        guard priority == 0, let img = NSImage(systemSymbolName: ascending ? "chevron.up" : "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 8, weight: .bold).applying(.init(paletteColors: [.labelColor]))) else { return }
        let w = NSAttributedString(string: stringValue, attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .medium)]).size().width
        let z = img.size
        let x = alignment == .right ? f.maxX - 6 - w - z.width - 4 : min(f.minX + 6 + w + 4, f.maxX - z.width - 2)
        img.draw(in: NSRect(x: x, y: f.midY - z.height / 2, width: z.width, height: z.height))
    }
}
final class LibraryHeader: NSTableHeaderView {
    override func draw(_ dirtyRect: NSRect) {
        guard let t = tableView else { return }
        for (i, col) in t.tableColumns.enumerated() where !col.isHidden {
            let r = headerRect(ofColumn: i)
            col.headerCell.draw(withFrame: r, in: self)
            if let s = t.sortDescriptors.first, s.key == col.sortDescriptorPrototype?.key {
                col.headerCell.drawSortIndicator(withFrame: r, in: self, ascending: s.ascending, priority: 0)
            }
        }
        NSColor.white.withAlphaComponent(0.18).setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
        let shown = t.tableColumns.indices.filter { !t.tableColumns[$0].isHidden }
        for i in shown.dropLast() {                       // where one title ends and a drag resizes
            NSRect(x: headerRect(ofColumn: i).maxX - 0.5, y: 5, width: 1, height: bounds.height - 11).fill()
        }
    }
}

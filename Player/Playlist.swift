import AppKit
import CryptoKit
import UniformTypeIdentifiers

/// The videos a window plays through: dropped or opened files, with folders expanded (recursively, in
/// Finder's name order).
enum Playlist {
    /// Containers FFWD plays beyond what macOS declares as movies or audio (on a Mac without other players).
    static let extraExtensions: Set<String> = [
        "mkv", "mk3d", "mka", "webm", "wmv", "wma", "asf", "avi", "divx", "xvid", "vob", "mpg", "mpeg", "m1v", "m2v", "mpv",
        "ts", "m2t", "tp", "trp", "mts", "m2ts", "ogv", "ogg", "oga", "ogm", "opus", "spx", "flv", "f4v", "rm", "rmvb", "ra",
        "mxf", "nut", "ivf", "y4m", "wtv", "dv", "dif", "3gp", "3g2", "mjpg", "mjpeg", "h264", "264", "h265", "265", "hevc",
        "flac", "ape", "wv", "tta", "mpc", "tak", "dts", "dtshd", "ac3", "eac3", "thd", "mlp", "dsf", "w64", "voc", "amr",
        "shn", "xwma", "au", "snd", "caf", "aif", "aiff", "wav", "mp2", "mp3", "m4a", "aac"]

    /// Anything FFWD opens: video, and sound on its own.
    static func isVideo(_ url: URL) -> Bool {
        if extraExtensions.contains(url.pathExtension.lowercased()) { return true }
        guard let t = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType ?? UTType(filenameExtension: url.pathExtension) else { return false }
        return t.conforms(to: .audiovisualContent)
    }

    /// A regular file, or a symlink to one (resource values describe the link itself, so it is followed here;
    /// symlinked folders are still not entered, which keeps link loops out).
    private static func isFile(_ f: URL) -> Bool {
        guard let v = try? f.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
        if v.isRegularFile == true { return true }
        guard v.isSymbolicLink == true else { return false }
        return (try? f.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
    }

    /// Files as given (in the given order); each folder becomes its videos, sorted like Finder.
    /// The video after `u` in its own folder (not subfolders), in Finder's name order; nil at the last one.
    static func nextInFolder(after u: URL) -> URL? {
        guard u.isFileURL, let all = try? FileManager.default.contentsOfDirectory(at: u.deletingLastPathComponent(), includingPropertiesForKeys: [.isRegularFileKey],
                                                                                   options: [.skipsHiddenFiles]) else { return nil }
        let vids = all.filter { isFile($0) && (isVideo($0) || isVideo($0.resolvingSymlinksInPath())) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard let i = vids.firstIndex(where: { $0.standardizedFileURL.path == u.standardizedFileURL.path }), i + 1 < vids.count else { return nil }
        return vids[i + 1]
    }

    /// Of files and folders dropped or added: those worth trying to play. Subtitle files, pictures, text, PDFs, archives,
    /// Finder's custom-icon file ("Icon\r": no data, only a resource fork), hidden files and empty files are left out; a
    /// folder stays (it is read for its videos), and so does a file of an unknown kind. One rule for the player and the
    /// Library, asked while the drag is still over them so the pointer says whether a drop will do anything (HIG audit, 2026-12-13).
    static func droppable(_ urls: [URL]) -> [URL] {
        urls.filter { u in
            let ext = u.pathExtension.lowercased()
            let v = try? u.resourceValues(forKeys: [.isHiddenKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey])
            if u.lastPathComponent == "Icon\r" || u.lastPathComponent.hasPrefix(".") || v?.isHidden == true { return false }
            if v?.isDirectory == true { return true }             // a folder whatever its name ends in ("Scans.pdf")
            if CaptionParser.sidecarExtensions.contains(ext) { return false }
            if v?.isRegularFile == true, v?.fileSize == 0 { return false }
            if extraExtensions.contains(ext) { return true }
            guard let t = UTType(filenameExtension: ext) else { return true }
            return !(t.conforms(to: .image) || t.conforms(to: .text) || t.conforms(to: .pdf) || t.conforms(to: .archive))
        }
    }

    static func expand(_ urls: [URL]) -> [URL] {
        var out: [URL] = []
        for u in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
            if !isDir.boolValue { out.append(u); continue }
            guard let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentTypeKey],
                                                         options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            var found: [URL] = []
            for case let f as URL in e where isFile(f) && (isVideo(f) || isVideo(f.resolvingSymlinksInPath())) {
                found.append(f)
            }
            out += found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        }
        return out
    }
}

/// The list of videos (left side): one row each, the playing one selected. Clicking a row plays it; the
/// arrow keys stay with the player, so the list never takes keyboard focus.
final class PlaylistPanel: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let effect = NSVisualEffectView()
    private let header = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()
    private let table = PlaylistTable()
    private var items: [URL] = []
    private var durations: [URL: Double] = [:]
    private var loading: Task<Void, Never>?
    private(set) var current = 0
    var onPick: ((Int) -> Void)?
    /// A row dragged out of the window and let go there (row, screen point).
    /// A row out to a window of its own: where it was let go, or nil for Open in New Window (cascaded from this one).
    var onTearOff: ((Int, NSPoint?) -> Void)? { didSet { table.onTearOff = onTearOff } }
    /// The row of buttons along the bottom (owner 2026-12-20): repeat, shuffle, sort, add, remove, and the total time.
    var onRepeat: (() -> Void)?, onShuffle: (() -> Void)?, onAdd: (() -> Void)?, onRemove: (() -> Void)?
    /// A new order for the list (the playing video keeps playing).
    var onSort: (([URL]) -> Void)?
    private let repeatB = PlaylistPanel.button("repeat", L("Repeat")), shuffleB = PlaylistPanel.button("shuffle", L("Shuffle")),
                sortB = SortButton(image: NSImage(systemSymbolName: "arrow.up.arrow.down", accessibilityDescription: L("Sort"))!, target: nil, action: nil), addB = PlaylistPanel.button("plus", L("Add Videos…")),
                removeB = PlaylistPanel.button("minus", L("Remove from Playlist"))
    private let total = NSTextField(labelWithString: "")
    private static func button(_ symbol: String, _ tip: String) -> NSButton {
        let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: tip)!, target: nil, action: nil)
        b.isBordered = false; b.toolTip = tip; b.contentTintColor = .secondaryLabelColor
        b.symbolConfiguration = .init(pointSize: 11, weight: .medium)
        return b
    }
    /// Repeat: 0 off, 1 the whole list, 2 one video; Shuffle on or off. Lit in the accent when on.
    func setModes(repeat r: Int, shuffle: Bool) {
        repeatB.image = NSImage(systemSymbolName: r == 2 ? "repeat.1" : "repeat", accessibilityDescription: L("Repeat"))
        repeatB.contentTintColor = r == 0 ? .secondaryLabelColor : .controlAccentColor
        repeatB.toolTip = [L("Repeat: Off"), L("Repeat: All"), L("Repeat: One")][min(max(r, 0), 2)]
        shuffleB.contentTintColor = shuffle ? .controlAccentColor : .secondaryLabelColor
        shuffleB.toolTip = shuffle ? L("Shuffle On") : L("Shuffle Off")
    }
    @objc private func tapRepeat() { onRepeat?() }
    @objc private func tapShuffle() { onShuffle?() }
    @objc private func tapAdd() { onAdd?() }
    @objc private func tapRemove() { onRemove?() }
    /// Sort (owner 2026-12-20): a click sorts ascending, the next descending, and so on; a right-click chooses what by:
    /// the file name or the whole path (kept, key `playlistSortByPath`).
    private var ascending = true
    @objc private func tapSort(_ b: NSButton) {
        let byPath = UserDefaults.standard.bool(forKey: "playlistSortByPath")
        let key: (URL) -> String = { byPath ? $0.path : $0.deletingPathExtension().lastPathComponent }
        let up = items.sorted { key($0).localizedStandardCompare(key($1)) == .orderedAscending }
        onSort?(ascending ? up : up.reversed())
        sortB.image = NSImage(systemSymbolName: ascending ? "arrow.up" : "arrow.down", accessibilityDescription: L("Sort"))
        sortB.toolTip = (ascending ? L("Sorted A to Z") : L("Sorted Z to A")) + " · " + (byPath ? L("By Path") : L("By File Name"))
        ascending.toggle()
    }
    private func sortMenu() -> NSMenu {
        let m = NSMenu(), byPath = UserDefaults.standard.bool(forKey: "playlistSortByPath")
        for (t, tag) in [(L("By File Name"), 0), (L("By Path"), 1)] {
            let i = m.addItem(withTitle: t, action: #selector(sortKey(_:)), keyEquivalent: ""); i.target = self; i.tag = tag
            i.state = (tag == 1) == byPath ? .on : .off
        }
        return m
    }
    @objc private func sortKey(_ i: NSMenuItem) {
        UserDefaults.standard.set(i.tag == 1, forKey: "playlistSortByPath")
        ascending = true; tapSort(sortB)
    }
    /// Playing: what is left of this video and the ones after it in the list, at the speed playing (21:11 at 2.1×); paused:
    /// the whole list's length (owner 2026-12-20).
    private var at = 0.0, rate: Float = 1, playing = false
    func clock(at t: Double, rate r: Float, playing on: Bool) { at = t; rate = r; playing = on; updateTotal() }
    private func updateTotal() {
        let known = items.compactMap { durations[$0] }
        let more = known.count < items.count ? "+" : ""
        var text = known.isEmpty ? "" : ControlBar.fmt(known.reduce(0, +)) + more
        if playing, items.indices.contains(current), let d = durations[items[current]] {
            let rest = max(0, d - at) + items[(current + 1)...].compactMap { durations[$0] }.reduce(0, +)
            text = ControlBar.fmt(rest / Double(max(rate, 0.1))) + more + (rate != 1 ? String(format: " @ %g×", (rate * 100).rounded() / 100) : "")
            total.toolTip = L("Time left in the playlist at this speed")
        } else { total.toolTip = L("Length of the whole playlist") }
        guard text != total.stringValue else { return }
        total.stringValue = text
        total.setAccessibilityLabel(String(format: L("Total time %@"), total.stringValue))
    }

    static let width: CGFloat = 300

    /// Tall enough for every row, up to the space available.
    func fittingHeight(_ available: CGFloat) -> CGFloat {
        min(available, 36 + 28 + CGFloat(items.count) * (table.rowHeight + table.intercellSpacing.height) + 8)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)
        Glass.style(effect)
        addSubview(effect)
        header.font = .systemFont(ofSize: 11, weight: .semibold)
        header.textColor = .secondaryLabelColor
        addSubview(header)
        let col = NSTableColumn(identifier: .init("v"))
        table.addTableColumn(col)
        table.headerView = nil
        table.rowHeight = 24
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.backgroundColor = .clear
        table.style = .plain
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        table.onClick = { [weak self] r in self?.clicked(r) }
        table.setAccessibilityLabel(L("Playlist"))
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        addSubview(scroll)
        for (b, s) in [(repeatB, #selector(tapRepeat)), (shuffleB, #selector(tapShuffle)), (sortB, #selector(tapSort(_:))), (addB, #selector(tapAdd)), (removeB, #selector(tapRemove))] {
            b.target = self; b.action = s; addSubview(b)
        }
        total.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        total.textColor = .secondaryLabelColor
        total.alignment = .right
        addSubview(total)
        sortB.isBordered = false; sortB.contentTintColor = .secondaryLabelColor; sortB.symbolConfiguration = .init(pointSize: 11, weight: .medium)
        sortB.toolTip = L("Sort (right-click: by file name or path)")
        sortB.menuFor = { [weak self] in self?.sortMenu() }
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    deinit { loading?.cancel() }

    func set(_ urls: [URL], current i: Int) {
        if urls != items {
            items = urls
            table.reloadData()
            loadDurations()
            updateTotal()
        }
        select(i)
    }

    func select(_ i: Int) {
        guard items.indices.contains(i) else { return }
        current = i
        header.stringValue = String(format: L("%d of %d videos"), i + 1, items.count)
        table.selectRowIndexes([i], byExtendingSelection: false)
        table.scrollRowToVisible(i)
    }

    /// Durations fill in as they're read, one file at a time in list order.
    private func loadDurations() {
        loading?.cancel()
        let list = items
        loading = Task { @MainActor [weak self] in
            for u in list where self?.durations[u] == nil {
                if Task.isCancelled { return }
                guard let d = await MediaInfo.duration(u) else { continue }
                guard let self else { return }
                self.durations[u] = d
                if let r = self.items.firstIndex(of: u) { self.table.reloadData(forRowIndexes: [r], columnIndexes: [0]) }
                self.updateTotal()
            }
        }
    }

    private func clicked(_ r: Int) {
        guard r >= 0 else { return }
        if r == current { select(r) } else { onPick?(r) }
    }

    func numberOfRows(in t: NSTableView) -> Int { items.count }

    func tableView(_ t: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        let cell = (t.makeView(withIdentifier: .init("row"), owner: nil) as? PlaylistRow) ?? PlaylistRow()
        cell.identifier = .init("row")
        let u = items[row]
        cell.name.stringValue = u.deletingPathExtension().lastPathComponent
        cell.time.stringValue = durations[u].map(ControlBar.fmt) ?? ""
        cell.setAccessibilityLabel(u.lastPathComponent + (durations[u].map { ", " + ControlBar.fmt($0) } ?? ""))
        return cell
    }

    /// Dragged by its header (owner 2026-12-20): it follows the pointer and, let go, snaps to the side of the player it is
    /// nearer (Move Playlist to the Left/Right does the same).
    var onSide: ((Bool) -> Void)?
    private(set) var dragging = false
    // the frosted backing under the header moved the whole window on a press (owner 2026-12-20): the header is the panel's own
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ p: NSPoint) -> NSView? {
        guard !isHidden else { return nil }              // hidden, its header still took clicks and drags from the picture (2026-12-22)
        let q = convert(p, from: superview)
        if bounds.contains(q), q.y > bounds.height - 32 { return self }
        return super.hitTest(p)
    }
    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        guard p.y > bounds.height - 32, let w = window, let sv = superview else { super.mouseDown(with: e); return }
        let start = e.locationInWindow, f0 = frame
        var moved = false
        // a line in FFWD's colour 8 pt inside the edge it would snap to, as the Library's (owner 2026-12-20)
        let guide = NSView(); guide.wantsLayer = true; guide.layer?.backgroundColor = PlayerStyle.coral.cgColor; guide.layer?.cornerRadius = 2
        func showGuide() {
            let right = frame.midX > sv.bounds.midX
            guide.frame = NSRect(x: right ? sv.bounds.maxX - 10 : 8, y: frame.minY, width: 4, height: frame.height)
            if guide.superview == nil { sv.addSubview(guide, positioned: .below, relativeTo: self) }
        }
        dragging = true
        defer { dragging = false; guide.removeFromSuperview() }
        while let n = w.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            let dx = n.locationInWindow.x - start.x, dy = n.locationInWindow.y - start.y
            if !moved, hypot(dx, dy) < 4 { if n.type == .leftMouseUp { return }; continue }
            moved = true
            if n.type == .leftMouseUp { break }
            setFrameOrigin(NSPoint(x: min(max(f0.minX + dx, 0), sv.bounds.width - f0.width), y: f0.minY))
            showGuide(); sv.displayIfNeeded()
        }
        let right = frame.midX > sv.bounds.midX
        dragging = false
        NSAnimationContext.runAnimationGroup { c in
            c.duration = Motion.d(0.2); c.allowsImplicitAnimation = true
            onSide?(right); sv.layoutSubtreeIfNeeded()
        }
    }

    override func layout() {
        super.layout()
        effect.frame = bounds
        header.frame = NSRect(x: 14, y: bounds.height - 26, width: bounds.width - 28, height: 16)
        scroll.frame = NSRect(x: 6, y: 34, width: bounds.width - 12, height: bounds.height - 64)
        var x: CGFloat = 10
        for b in [repeatB, shuffleB, sortB, addB, removeB] { b.frame = NSRect(x: x, y: 6, width: 26, height: 22); x += b === sortB ? 34 : 28 }
        total.frame = NSRect(x: x + 4, y: 9, width: bounds.width - x - 18, height: 16)
        table.tableColumns.first?.width = scroll.contentSize.width
    }
}

/// Rows play on a single click, also in a window that isn't frontmost, and the table never takes the
/// keyboard (the arrows belong to the player).
final class PlaylistTable: NSTableView {   // NSTableView is already an NSDraggingSource
    var onClick: ((Int) -> Void)?
    /// A row dragged out of the window (owner, 2026-12-17): it becomes a player of its own where it is let go.
    var onTearOff: ((Int, NSPoint?) -> Void)?
    static let rowType = NSPasteboard.PasteboardType("com.amplifyinteractions.ffwd.playlist-row")
    private var dragged = -1
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    /// A press that moves more than 4 pt is a drag of the row; one that doesn't plays it when let go.
    override func mouseDown(with e: NSEvent) {
        let r = row(at: convert(e.locationInWindow, from: nil))
        guard r >= 0, onTearOff != nil, let w = window else { onClick?(r); return }
        let start = e.locationInWindow
        while let n = w.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if n.type == .leftMouseUp { onClick?(r); return }
            if hypot(n.locationInWindow.x - start.x, n.locationInWindow.y - start.y) > 4 { beginRowDrag(r, e); return }
        }
    }
    private func beginRowDrag(_ r: Int, _ e: NSEvent) {
        // a type only FFWD knows: no other app or window takes the drop, so it ends wherever it is let go
        let item = NSPasteboardItem(); item.setString(String(r), forType: Self.rowType)
        let d = NSDraggingItem(pasteboardWriter: item)
        let rect = rect(ofRow: r)
        let img = NSImage(size: rect.size)
        if let v = rowView(atRow: r, makeIfNecessary: false), let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep); img.addRepresentation(rep)
        }
        d.setDraggingFrame(rect, contents: img)
        dragged = r
        beginDraggingSession(with: [d], event: e, source: self).animatesToStartingPositionsOnCancelOrFail = false
    }
    /// Open in New Window: the drag-out for the keyboard, VoiceOver and anyone who can't drag (HIG audit 2026-12-17).
    override func menu(for e: NSEvent) -> NSMenu? {
        let r = row(at: convert(e.locationInWindow, from: nil))
        guard r >= 0, onTearOff != nil else { return nil }
        let m = NSMenu(), i = m.addItem(withTitle: L("Open in New Window"), action: #selector(openInNewWindow(_:)), keyEquivalent: "")
        i.target = self; i.tag = r
        return m
    }
    @objc private func openInNewWindow(_ i: NSMenuItem) { onTearOff?(i.tag, nil) }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard onTearOff != nil, selectedRow >= 0 else { return nil }
        let r = selectedRow
        return [NSAccessibilityCustomAction(name: L("Open in New Window")) { [weak self] in
            guard let self, let t = self.onTearOff else { return false }
            t(r, nil); return true }]
    }
    override func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { c == .outsideApplication ? [] : .move }
    override func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) {
        let r = dragged; dragged = -1
        guard r >= 0, operation == [], let w = window, !w.frame.contains(p) else { return }
        onTearOff?(r, p)
    }
}

/// One row: the file name (middle-truncated, so episode numbers at the end stay visible) and its length.
final class PlaylistRow: NSTableCellView {
    let name = NSTextField(labelWithString: "")
    let time = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        name.font = .systemFont(ofSize: 12)
        name.lineBreakMode = .byTruncatingMiddle
        name.cell?.truncatesLastVisibleLine = true
        time.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        time.textColor = .secondaryLabelColor
        time.alignment = .right
        addSubview(name); addSubview(time)
        textField = name
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let tw: CGFloat = 52
        time.frame = NSRect(x: bounds.width - tw - 8, y: (bounds.height - 15) / 2, width: tw, height: 15)
        name.frame = NSRect(x: 8, y: (bounds.height - 16) / 2, width: bounds.width - tw - 20, height: 16)
    }
}

/// Where each video was left, so it opens there again. Keyed by path and size (a replaced file starts
/// over); the oldest entries go past 2,000. FFWD › Clear Playback Cache forgets them all.
enum PlaybackMemory {
    private static let key = "positions"
    private static let limit = 2000

    /// A web address is stored as a hash of itself, never as the address: a link can carry a sign-in token in its query, and
    /// UserDefaults is a plain file. The same address gives the same hash, so the place is still found.
    /// Each file's key, worked out off the main thread as it opens (`prime`). A save while playing takes it from here and never
    /// touches the disk: on a stuck network share even `standardizedFileURL` waits for the server and froze the app (issue 28).
    private static var ids: [URL: String] = [:]
    private static func id(_ url: URL, fresh: Bool = true) -> String {
        if !url.isFileURL {
            return "web:" + SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        if !fresh, let k = ids[url] { return k }
        let k = fileID(url); ids[url] = k
        return k
    }
    /// Path and size: another file under the same name gets its own place.
    private static func fileID(_ url: URL) -> String {
        url.standardizedFileURL.path + "|\((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)"
    }
    @MainActor static func prime(_ url: URL) async {
        guard url.isFileURL else { return }
        let k = await Task.detached(priority: .userInitiated) { fileID(url) }.value
        ids[url] = k
    }

    /// The table as saved, without any entry still keyed by a full web address (earlier versions kept those; the entries only
    /// held a place in a stream, so they are dropped the first time the table is read).
    private static func table(_ name: String) -> [String: [Double]] {
        let ud = UserDefaults.standard
        var d = ud.dictionary(forKey: name) as? [String: [Double]] ?? [:]
        let old = d.keys.filter { $0.hasPrefix("http://") || $0.hasPrefix("https://") }
        if !old.isEmpty { old.forEach { d[$0] = nil }; ud.set(d, forKey: name) }
        return d
    }

    /// The positions are kept in memory (main thread only) and written to the defaults off the main thread: at most every 30 s while
    /// playing, and at once on pause, close and quit (`flush`). A crash can lose the last 30 s of places.
    private static var memo: [String: [Double]]?
    private static var dirty = false, lastFlush = 0.0
    private static let writer = DispatchQueue(label: "ffwd.positions", qos: .utility)

    /// Write the table out if it changed (`wait`: until it is on disk, for quitting).
    static func flush(wait: Bool = false) {
        if dirty, let snapshot = memo {
            dirty = false; lastFlush = CACurrentMediaTime()
            writer.async { UserDefaults.standard.set(snapshot, forKey: key) }
        }
        if wait { writer.sync {} }
    }
    /// Forget what is held in memory and read the defaults again (a harness changes them directly).
    static func reload() { memo = nil; dirty = false }

    /// A place worth going back to: past the first few seconds and not at the very end.
    static func position(for url: URL, duration: Double, fresh: Bool = true) -> Double? {
        if memo == nil { memo = table(key) }
        guard let t = memo?[id(url, fresh: fresh)]?.first, t > 3, duration <= 0 || t < duration - 5 else { return nil }
        return t
    }

    /// `now`: write it out at once (pause, close, quit); otherwise it waits for the next 30 s mark.
    /// Nothing is saved while "Resume where you left off" is off (owner, 2026-12-26).
    static func save(_ url: URL, at t: Double, duration: Double, now: Bool = true) {
        guard OpenPrefs.resume else { return }
        if memo == nil { memo = table(key) }
        let k = id(url, fresh: false)
        if t <= 3 || (duration > 0 && t >= duration - 5) { memo![k] = nil }       // finished, or barely started
        else { memo![k] = [t, Date().timeIntervalSince1970] }
        if memo!.count > limit {
            for (k, _) in memo!.sorted(by: { ($0.value.last ?? 0) < ($1.value.last ?? 0) }).prefix(memo!.count - limit) { memo![k] = nil }
        }
        dirty = true
        if now || CACurrentMediaTime() - lastFlush > 30 { flush() }
    }

    /// Audio and subtitle delay of a file (seconds), kept as long as the position is.
    private static var delayTable: [String: [Double]] {
        get { table("delays") }
        set { UserDefaults.standard.set(newValue, forKey: "delays") }
    }
    static func delays(for url: URL) -> (audio: Double, subtitle: Double) {
        let d = delayTable[id(url, fresh: false)] ?? []
        return (d.count > 0 ? d[0] : 0, d.count > 1 ? d[1] : 0)
    }
    static func saveDelays(_ url: URL, audio: Double, subtitle: Double) {
        var d = delayTable
        d[id(url, fresh: false)] = audio == 0 && subtitle == 0 ? nil : [audio, subtitle, Date().timeIntervalSince1970]
        if d.count > 500 { for (k, _) in d.sorted(by: { ($0.value.last ?? 0) < ($1.value.last ?? 0) }).prefix(d.count - 500) { d[k] = nil } }
        delayTable = d
    }

    static func forget(_ url: URL) {
        if memo == nil { memo = table(key) }
        memo![id(url, fresh: false)] = nil; dirty = true; flush()
    }
    static func clear() { memo = nil; dirty = false; writer.sync {}; UserDefaults.standard.removeObject(forKey: key); UserDefaults.standard.removeObject(forKey: "delays") }
}

/// The playlist's Sort button: its right-click menu chooses what to sort by.
final class SortButton: NSButton {
    var menuFor: (() -> NSMenu?)?
    override func menu(for e: NSEvent) -> NSMenu? { menuFor?() }
}

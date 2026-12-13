import AppKit
import AVFoundation
import CFFmpeg
import UniformTypeIdentifiers

/// Window › Library: a saved list of files that outlives the player windows (a window's own playlist goes when it closes).
/// Kept in `Application Support/FFWD/Library.json`; files only for now (web addresses may come later). Double-click plays
/// the file, or with Play All the list as shown from that row on; a file with a remembered place asks where to start first.
/// A file goes into the player window in front (or the one in Picture in Picture) as that window's only video, never as a
/// playlist: with Play All the Library itself hands the window the next file when one ends (`onLastFinished`).
/// The rest of FFWD barely knows the Library exists: files open through `PlayerWindowController.show` / `AppDelegate.open`
/// and start through `PlayerView.handoffStart`, as the browser extension does.
final class LibraryWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSSearchFieldDelegate {
    static let shared = LibraryWindowController()

    struct Item: Codable {
        var path: String
        var bookmark: Data?           // finds the file again after a move or rename
        var duration: Double?         // seconds; 0 = couldn't tell, nil = not looked at yet
        var added: Date
        var url: URL { URL(fileURLWithPath: path) }
    }

    private static let onTopKey = "libraryOnTop", playAllKey = "libraryPlayAll", startKey = "libraryStart", openKey = "libraryOpen"

    /// Where a file with a remembered place starts when played from the Library.
    enum Start: Int, CaseIterable {
        case ask, beginning, resume
        var symbol: String { ["questionmark.circle", "backward.end", "clock.arrow.circlepath"][rawValue] }
        var tip: String { [L("Start: ask each time"), L("Start: always from the beginning"), L("Start: always from the last position")][rawValue] }
    }
    private var start: Start {
        get { Start(rawValue: UserDefaults.standard.integer(forKey: Self.startKey)) ?? .ask }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Self.startKey); syncButtons() }
    }
    private var playsAll: Bool {
        get { UserDefaults.standard.bool(forKey: Self.playAllKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.playAllKey); syncButtons() }
    }
    private static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FFWD/Library.json")
    }

    private var items: [Item] = []
    private var shown: [Int] = []                    // indices into `items`: filtered by the search, in the table's sort order
    private var missing: Set<String> = []            // paths not on disk when last looked at (shown dimmed)
    private var probing = false
    private let table = LibraryTable()
    private let search = NSSearchField()
    private let mode = LibraryIconButton()            // Play One / Play All
    private let startButton = LibraryIconButton()    // ask / beginning / last position
    private let pin = LibraryIconButton()
    private static let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
    private static let symbols = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
    private lazy var panel: NSOpenPanel = {           // kept: a released panel makes the next one slow (see CLAUDE.md, "Keep every panel")
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true; p.canChooseDirectories = true; p.canChooseFiles = true
        p.allowedContentTypes = [.audiovisualContent] + Playlist.extraExtensions.sorted().compactMap { UTType(filenameExtension: $0) }
        p.prompt = L("Add")
        return p
    }()

    private static let columns: [(id: String, title: String, width: CGFloat, shown: Bool)] = [
        ("name", "Name", 240, true), ("path", "Path", 260, true), ("kind", "Kind", 110, true),
        ("duration", "Duration", 70, true), ("position", "Last Position", 90, false), ("added", "Date Added", 130, false)]

    private init() {
        // a utility panel: the small title bar and small controls of a palette; it stays up when FFWD is in the background
        let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 300), styleMask: [.titled, .closable, .resizable, .utilityWindow],
                        backing: .buffered, defer: false)
        w.title = L("Library")
        w.minSize = NSSize(width: 330, height: 150)
        w.isReleasedWhenClosed = false
        w.hidesOnDeactivate = false
        w.becomesKeyOnlyIfNeeded = false
        super.init(window: w)
        w.delegate = self
        build()
        w.center()
        w.setFrameAutosaveName("FFWDLibraryPanel")
        load()
        applyOnTop()
        for n in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(appActiveChanged(_:)), name: n, object: nil)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func show() {
        UserDefaults.standard.set(true, forKey: Self.openKey)
        reload(); table.sizeToFit()                    // columns within the window (a column wider than it put its text out of sight)
        window?.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ n: Notification) { UserDefaults.standard.set(false, forKey: Self.openKey) }   // quitting closes no window, so it stays true

    /// At launch: back on screen if it was open when FFWD quit (without taking the keys from the player window).
    static func reopenIfWasOpen() {
        guard Bundle.main.bundleIdentifier != nil, UserDefaults.standard.bool(forKey: openKey) else { return }
        shared.reload(); shared.table.sizeToFit(); shared.window?.orderFront(nil)
    }

    // MARK: - Window

    private func build() {
        guard let content = window?.contentView else { return }
        // every icon button alike: borderless, 13 pt symbols in a 22 × 20 pt frame
        func style(_ b: LibraryIconButton, _ sel: Selector) {
            b.title = ""; b.bezelStyle = .accessoryBarAction; b.isBordered = false; b.imagePosition = .imageOnly
            b.target = self; b.action = sel
            b.widthAnchor.constraint(equalToConstant: 22).isActive = true; b.heightAnchor.constraint(equalToConstant: 20).isActive = true
        }
        func icon(_ b: LibraryIconButton, _ symbol: String, _ tip: String) {
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?.withSymbolConfiguration(Self.symbols)
            b.tip = tip
        }
        let add = LibraryIconButton(), remove = LibraryIconButton()
        style(add, #selector(addFiles(_:))); icon(add, "plus", L("Add Files…"))
        style(remove, #selector(removeSelected(_:))); icon(remove, "minus", L("Remove"))
        search.placeholderString = L("Search by Name")
        search.sendsSearchStringImmediately = true
        search.delegate = self; search.target = self; search.action = #selector(searchChanged(_:))
        search.controlSize = .small; search.font = Self.font
        search.setContentHuggingPriority(.defaultLow, for: .horizontal)
        style(mode, #selector(modeChanged(_:))); style(startButton, #selector(startChanged(_:)))
        style(pin, #selector(pinChanged(_:)))
        pin.setButtonType(.pushOnPushOff); pin.isBordered = false     // on: the filled pin
        icon(pin, "pin", L("Keep on Top"))
        pin.alternateImage = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: L("Keep on Top"))?.withSymbolConfiguration(Self.symbols)
        pin.state = UserDefaults.standard.bool(forKey: Self.onTopKey) ? .on : .off
        let clear = NSButton(title: L("Clear All"), target: self, action: #selector(clearAll(_:)))
        clear.bezelStyle = .accessoryBarAction; clear.controlSize = .small; clear.font = Self.font
        syncButtons()

        let bar = NSStackView(views: [add, remove, search, mode, startButton, pin, clear])
        bar.orientation = .horizontal; bar.spacing = 4
        bar.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        bar.translatesAutoresizingMaskIntoConstraints = false

        for c in Self.columns {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(c.id))
            col.title = L(c.title); col.width = c.width; col.minWidth = 36; col.isHidden = !c.shown
            col.headerCell.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize - 1)
            col.sortDescriptorPrototype = NSSortDescriptor(key: c.id, ascending: true)
            table.addTableColumn(col)
        }
        table.rowHeight = 16
        table.intercellSpacing = NSSize(width: 6, height: 2)
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle   // the columns share the window's width, as in Finder
        table.style = .fullWidth
        table.dataSource = self; table.delegate = self
        table.target = self; table.doubleAction = #selector(playClicked(_:))
        table.onDelete = { [weak self] in self?.removeSelected(nil) }
        table.onReturn = { [weak self] in self?.playSelected(nil) }
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        let header = NSMenu(); header.delegate = self          // right-click a column title: which columns show, like Finder's list view
        table.headerView?.menu = header
        let rowMenu = NSMenu(); rowMenu.delegate = self
        table.menu = rowMenu
        table.autosaveName = "FFWDLibraryTable"                 // widths, order, hidden columns and sort, after the columns exist
        table.autosaveTableColumns = true

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true; scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(bar); content.addSubview(scroll)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: content.topAnchor), bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor), scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor), scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
    }

    private func syncButtons() {
        let all = playsAll, s = start
        let modeTip = all ? L("Play All: double-click plays the list as shown, from that file on") : L("Play One: double-click plays that file only")
        mode.image = NSImage(systemSymbolName: all ? "play.square.stack" : "play.square", accessibilityDescription: modeTip)?.withSymbolConfiguration(Self.symbols)
        mode.tip = modeTip
        startButton.image = NSImage(systemSymbolName: s.symbol, accessibilityDescription: s.tip)?.withSymbolConfiguration(Self.symbols)
        startButton.tip = s.tip
    }
    @objc private func modeChanged(_ s: Any?) { playsAll.toggle() }
    @objc private func startChanged(_ s: Any?) { start = Start(rawValue: (start.rawValue + 1) % Start.allCases.count) ?? .ask }

    /// Kept on top: above FFWD's own windows (and a full-screen player) while FFWD is the active app, a normal window otherwise;
    /// with a player in Picture in Picture it floats over every app and Space along with it.
    private func applyOnTop() {
        let pinned = pin.state == .on
        let pip = (NSApp.delegate as? AppDelegate)?.windows.contains(where: \.inPiP) == true
        window?.level = pinned && (NSApp.isActive || pip) ? .floating : .normal
        window?.collectionBehavior = !pinned ? [] : pip ? [.canJoinAllSpaces, .fullScreenAuxiliary] : [.fullScreenAuxiliary]
    }
    @objc private func pinChanged(_ s: Any?) { UserDefaults.standard.set(pin.state == .on, forKey: Self.onTopKey); applyOnTop() }
    @objc private func appActiveChanged(_ n: Notification) { applyOnTop() }
    @objc private func searchChanged(_ s: Any?) { reload() }

    func windowDidBecomeKey(_ n: Notification) { reload(); applyOnTop() }      // Last Position changes while videos play; PiP may have changed

    // MARK: - The list

    private func load() {
        guard let d = try? Data(contentsOf: Self.file), let saved = try? JSONDecoder().decode([Item].self, from: d) else { return }
        items = saved
        var moved = false
        for i in items.indices where !FileManager.default.fileExists(atPath: items[i].path) {   // moved or renamed since: follow the bookmark
            var stale = false
            if let b = items[i].bookmark, let u = try? URL(resolvingBookmarkData: b, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &stale),
               FileManager.default.fileExists(atPath: u.path) {
                items[i].path = u.standardizedFileURL.path
                if stale { items[i].bookmark = try? u.bookmarkData() }
                moved = true
            }
        }
        if moved { save() }
        probeDurations()
    }

    private func save() {
        let f = Self.file
        try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(items) { try? d.write(to: f, options: .atomic) }
    }

    /// Files (folders become their videos, as a drop on a player does), each once.
    func add(_ urls: [URL]) {
        var have = Set(items.map(\.path))
        for u in Playlist.expand(urls) where u.isFileURL {
            let p = u.standardizedFileURL.path
            guard have.insert(p).inserted else { continue }
            items.append(Item(path: p, bookmark: try? u.bookmarkData(), duration: nil, added: Date()))
        }
        save(); reload(); probeDurations()
    }

    /// Rebuild `shown` from the search and the sort, keeping the selection.
    private func reload() {
        let selected = Set(table.selectedRowIndexes.compactMap { shown.indices.contains($0) ? items[shown[$0]].path : nil })
        let q = search.stringValue.trimmingCharacters(in: .whitespaces)
        var idx = Array(items.indices)
        if !q.isEmpty { idx = idx.filter { items[$0].url.lastPathComponent.localizedCaseInsensitiveContains(q) } }
        if let s = table.sortDescriptors.first, let key = s.key {
            func less(_ a: Int, _ b: Int) -> Bool {
                let x = items[a], y = items[b]
                switch key {
                case "path": return x.path.localizedStandardCompare(y.path) == .orderedAscending
                case "kind": return kind(x).localizedStandardCompare(kind(y)) == .orderedAscending
                case "duration": return (x.duration ?? 0) < (y.duration ?? 0)
                case "position": return (position(x) ?? 0) < (position(y) ?? 0)
                case "added": return x.added < y.added
                default: return x.url.lastPathComponent.localizedStandardCompare(y.url.lastPathComponent) == .orderedAscending
                }
            }
            idx.sort { s.ascending ? less($0, $1) : less($1, $0) }
        }
        shown = idx
        missing = Set(idx.map { items[$0].path }.filter { !FileManager.default.fileExists(atPath: $0) })
        table.reloadData()
        table.selectRowIndexes(IndexSet(shown.indices.filter { selected.contains(items[shown[$0]].path) }), byExtendingSelection: false)
    }

    private func kind(_ i: Item) -> String {
        let ext = i.url.pathExtension
        return UTType(filenameExtension: ext)?.localizedDescription ?? ext.uppercased()
    }
    private func position(_ i: Item) -> Double? { PlaybackMemory.position(for: i.url, duration: i.duration ?? 0) }

    /// Each duration once, one file at a time in the background (AVFoundation where it plays the file, else libavformat).
    private func probeDurations() {
        guard !probing, let i = items.firstIndex(where: { $0.duration == nil }) else { return }
        probing = true
        let url = items[i].url, path = items[i].path
        Task { @MainActor [weak self] in
            let d = await Self.duration(of: url)
            guard let self else { return }
            self.probing = false
            if let j = self.items.firstIndex(where: { $0.path == path && $0.duration == nil }) {
                self.items[j].duration = d; self.save()
                if let r = self.shown.firstIndex(of: j) { self.table.reloadData(forRowIndexes: IndexSet(integer: r), columnIndexes: IndexSet(self.table.tableColumns.indices)) }
            }
            self.probeDurations()
        }
    }

    private static func duration(of url: URL) async -> Double {
        guard FileManager.default.fileExists(atPath: url.path) else { return 0 }
        let a = AVURLAsset(url: url)
        if (try? await a.load(.isPlayable)) == true, let d = try? await a.load(.duration), d.seconds.isFinite, d.seconds > 0 { return d.seconds }
        return await Task.detached {
            var c: UnsafeMutablePointer<AVFormatContext>?
            guard avformat_open_input(&c, url.path, nil, nil) >= 0, let ctx = c else { return 0.0 }
            defer { avformat_close_input(&c) }
            if ctx.pointee.duration <= 0 { avformat_find_stream_info(ctx, nil) }       // header first; probing only when it has none
            return ctx.pointee.duration > 0 ? Double(ctx.pointee.duration) / Double(AV_TIME_BASE) : 0.0
        }.value
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let col = tableColumn, shown.indices.contains(row) else { return nil }
        let it = items[shown[row]]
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
        let t: String
        switch col.identifier.rawValue {
        case "path": t = (it.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        case "kind": t = kind(it)
        case "duration": t = it.duration.map { $0 > 0 ? ControlBar.fmt($0) : "—" } ?? "…"
        case "position": t = position(it).map(ControlBar.fmt) ?? ""
        case "added": t = DateFormatter.localizedString(from: it.added, dateStyle: .medium, timeStyle: .short)
        default: t = it.url.lastPathComponent
        }
        cell.textField?.stringValue = t
        cell.textField?.alignment = ["duration", "position"].contains(col.identifier.rawValue) ? .right : .natural
        cell.textField?.font = ["duration", "position"].contains(col.identifier.rawValue) ? .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular) : Self.font
        cell.textField?.textColor = missing.contains(it.path) ? .tertiaryLabelColor : .labelColor
        cell.toolTip = missing.contains(it.path) ? L("File not found") : nil
        return cell
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) { reload() }

    // dragging files in from Finder, and rows out to other apps
    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        guard info.draggingSource as? NSTableView !== table else { return [] }
        tableView.setDropRow(-1, dropOperation: .on)                                   // the whole list: new files go at the end
        return .copy
    }
    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        add(urls); return true
    }
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        shown.indices.contains(row) ? items[shown[row]].url as NSURL : nil
    }

    // MARK: - Menus (column titles, and rows)

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu === table.headerView?.menu {
            for col in table.tableColumns where col.identifier.rawValue != "name" {          // the name always shows
                let m = menu.addItem(withTitle: col.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
                m.target = self; m.representedObject = col; m.state = col.isHidden ? .off : .on
            }
            return
        }
        let rows = clickedRows()
        guard !rows.isEmpty else {
            menu.addItem(withTitle: L("Add Files…"), action: #selector(addFiles(_:)), keyEquivalent: "").target = self
            return
        }
        menu.addItem(withTitle: L("Play"), action: #selector(playSelected(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: L("Show in Finder"), action: #selector(reveal(_:)), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: L("Remove from Library"), action: #selector(removeSelected(_:)), keyEquivalent: "").target = self
    }
    @objc private func toggleColumn(_ m: NSMenuItem) {
        guard let col = m.representedObject as? NSTableColumn else { return }
        col.isHidden.toggle()
        if !col.isHidden, let c = Self.columns.first(where: { $0.id == col.identifier.rawValue }) { col.width = c.width }   // back at its own width
        table.sizeToFit(); reload()
    }

    /// The rows a menu or command acts on: the clicked row (with the selection if it is part of it), else the selection.
    private func clickedRows() -> IndexSet {
        let c = table.clickedRow
        if c >= 0 { return table.selectedRowIndexes.contains(c) ? table.selectedRowIndexes : IndexSet(integer: c) }
        return table.selectedRowIndexes
    }

    @objc private func reveal(_ s: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting(clickedRows().map { items[shown[$0]].url }.filter { !missing.contains($0.path) })
    }

    // MARK: - Commands

    @objc func addFiles(_ s: Any?) {
        guard let w = window else { return }
        panel.beginSheetModal(for: w) { [weak self] r in if r == .OK { self?.add(self?.panel.urls ?? []) } }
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
        guard !items.isEmpty, let w = window else { return }
        let a = NSAlert()
        a.messageText = L("Remove all files from the Library?")
        a.informativeText = L("The files themselves are not deleted.")
        a.addButton(withTitle: L("Clear All")); a.addButton(withTitle: L("Cancel"))
        a.beginSheetModal(for: w) { [weak self] r in
            guard r == .alertFirstButtonReturn, let self else { return }
            self.items = []; self.save(); self.reload()
        }
    }

    @objc private func playClicked(_ s: Any?) { if table.clickedRow >= 0 { play(row: table.clickedRow) } }
    @objc private func playSelected(_ s: Any?) { if let r = clickedRows().first { play(row: r) } }

    /// The player window a Library file goes into: the one in Picture in Picture, else the front one (a blank one included).
    private func playerWindow() -> PlayerWindowController? {
        (NSApp.delegate as? AppDelegate)?.windows.first(where: \.inPiP)
            ?? NSApp.orderedWindows.lazy.compactMap { $0.windowController as? PlayerWindowController }.first
    }
    private func shows(_ w: PlayerWindowController, _ path: String) -> Bool { w.url?.isFileURL == true && w.url?.standardizedFileURL.path == path }

    /// `url` as the only video of `target` (a window in PiP stays in PiP), or of a new window when no player is open; `t` is
    /// where it starts (nil: as File › Open would). When it ends, the Library says what comes next.
    private func start(_ url: URL, in target: PlayerWindowController?, at t: Double?) {
        guard let app = NSApp.delegate as? AppDelegate else { return }
        if let t { PlayerView.handoffStart[url] = t }
        let wc: PlayerWindowController
        if let target {
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
            target.show([url])                         // its playlist, if it had one, goes: one video
            target.window?.orderFront(nil)
            wc = target
        } else {
            app.open(url)
            guard let w = app.windows.last else { return }
            wc = w
        }
        let path = url.standardizedFileURL.path
        wc.onLastFinished = { [weak self, weak wc] in
            guard let self, let wc, self.shows(wc, path) else { return false }   // something else opened in the window since
            self.next(after: path, in: wc)
            return true
        }
    }

    /// Play All: the next row as shown (skipping missing files), started as Settings › Resume says; Play One: nothing.
    private func next(after path: String, in wc: PlayerWindowController) {
        guard playsAll, let i = shown.firstIndex(where: { items[$0].path == path }),
              let r = shown.indices.dropFirst(i + 1).first(where: { FileManager.default.fileExists(atPath: items[shown[$0]].path) }) else { return }
        table.selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false); table.scrollRowToVisible(r)
        start(items[shown[r]].url, in: wc, at: nil)
    }

    /// Plays the row's file in the front player window (or the one in Picture in Picture), in place of what it showed; with
    /// Play All the rows after it follow, one at a time. Only the file clicked starts as the start button says (asking by
    /// default); the rest follow Settings › Resume.
    private func play(row: Int) {
        guard shown.indices.contains(row), let app = NSApp.delegate as? AppDelegate else { return }
        let it = items[shown[row]], url = it.url
        guard FileManager.default.fileExists(atPath: it.path) else { missing.insert(it.path); table.reloadData(); NSSound.beep(); return }
        app.windows.filter { shows($0, it.path) }.forEach { $0.view.savePosition() }  // its place as of now, not the last 30 s save
        let target = playerWindow()
        func go(at t: Double?) { start(url, in: target, at: t) }
        guard let t = position(it) else { go(at: nil); return }
        switch start {
        case .beginning: go(at: 0); return
        case .resume: go(at: t); return
        case .ask: break
        }
        guard let w = window else { go(at: t); return }
        let a = NSAlert()
        a.messageText = String(format: L("Resume “%@”?"), url.lastPathComponent)
        a.informativeText = String(format: L("You stopped at %@."), ControlBar.fmt(t))
        a.addButton(withTitle: String(format: L("Resume at %@"), ControlBar.fmt(t)))
        a.addButton(withTitle: L("Start from Beginning"))
        a.addButton(withTitle: L("Cancel"))
        a.showsSuppressionButton = true                // unticked each time; ticked, it sets the start button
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

/// An icon button whose tip comes up after a quarter second (the system's tooltips wait about two), and changes in place
/// when a click changes it.
final class LibraryIconButton: NSButton {
    var tip = "" { didSet { setAccessibilityLabel(tip); if QuickTip.shared.owner === self { QuickTip.shared.show(tip, under: self) } } }
    private var area: NSTrackingArea?
    private var due = 0                               // which hover the pending tip belongs to
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }      // only ours: the button keeps its own for the hover bezel
        let a = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(a); area = a
    }
    override func mouseEntered(with e: NSEvent) {
        super.mouseEntered(with: e)
        due += 1; let n = due
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.due == n, self.window?.isVisible == true else { return }
            QuickTip.shared.show(self.tip, under: self)
        }
    }
    override func mouseExited(with e: NSEvent) { super.mouseExited(with: e); due += 1; QuickTip.shared.hide(self) }
    override func viewWillMove(toWindow w: NSWindow?) { if w == nil { due += 1; QuickTip.shared.hide(self) } }
}

/// The small tip under a `LibraryIconButton`: one borderless panel, moved from button to button.
final class QuickTip {
    static let shared = QuickTip()
    private(set) weak var owner: NSView?
    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let label = NSTextField(labelWithString: "")
    private init() {
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.level = .popUpMenu; panel.ignoresMouseEvents = true; panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let box = NSVisualEffectView()
        box.material = .toolTip; box.state = .active; box.wantsLayer = true; box.layer?.cornerRadius = 4
        label.font = .toolTipsFont(ofSize: NSFont.smallSystemFontSize)
        box.addSubview(label)
        panel.contentView = box
    }
    func show(_ text: String, under v: NSView) {
        guard let w = v.window, !text.isEmpty else { return }
        owner = v; label.stringValue = text
        let s = label.intrinsicContentSize
        let size = NSSize(width: ceil(s.width) + 12, height: ceil(s.height) + 6)
        label.frame = NSRect(x: 6, y: 3, width: ceil(s.width), height: ceil(s.height))
        let r = w.convertToScreen(v.convert(v.bounds, to: nil))
        var o = NSPoint(x: r.minX, y: r.minY - size.height - 4)
        if let vis = w.screen?.visibleFrame {                   // on screen: left or right edge, or above when there is no room below
            o.x = min(max(o.x, vis.minX), vis.maxX - size.width)
            if o.y < vis.minY { o.y = r.maxY + 4 }
        }
        panel.setFrame(NSRect(origin: o, size: size), display: true)
        panel.orderFront(nil)
    }
    func hide(_ v: NSView) { guard owner === v else { return }; owner = nil; panel.orderOut(nil) }
}

/// Delete removes the selected rows and Return plays the first, as in Finder.
final class LibraryTable: NSTableView {
    var onDelete: (() -> Void)?
    var onReturn: (() -> Void)?
    override func keyDown(with e: NSEvent) {
        switch e.charactersIgnoringModifiers?.unicodeScalars.first.map({ Int($0.value) }) {
        case NSDeleteCharacter, NSDeleteFunctionKey: onDelete?()
        case NSCarriageReturnCharacter, NSEnterCharacter: onReturn?()
        default: super.keyDown(with: e)
        }
    }
}

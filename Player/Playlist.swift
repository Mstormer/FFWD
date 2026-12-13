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

    static let width: CGFloat = 300

    /// Tall enough for every row, up to the space available.
    func fittingHeight(_ available: CGFloat) -> CGFloat {
        min(available, 36 + CGFloat(items.count) * (table.rowHeight + table.intercellSpacing.height) + 8)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)
        effect.material = .hudWindow
        effect.blendingMode = .withinWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 10
        effect.layer?.masksToBounds = true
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
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    deinit { loading?.cancel() }

    func set(_ urls: [URL], current i: Int) {
        if urls != items {
            items = urls
            table.reloadData()
            loadDurations()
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

    override func layout() {
        super.layout()
        effect.frame = bounds
        header.frame = NSRect(x: 14, y: bounds.height - 26, width: bounds.width - 28, height: 16)
        scroll.frame = NSRect(x: 6, y: 6, width: bounds.width - 12, height: bounds.height - 36)
        table.tableColumns.first?.width = scroll.contentSize.width
    }
}

/// Rows play on a single click, also in a window that isn't frontmost, and the table never takes the
/// keyboard (the arrows belong to the player).
final class PlaylistTable: NSTableView {
    var onClick: ((Int) -> Void)?
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) { onClick?(row(at: convert(e.locationInWindow, from: nil))) }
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
/// over); the oldest entries go past 2,000. Playback › Clear Playback Cache forgets them all.
enum PlaybackMemory {
    private static let key = "positions"
    private static let limit = 2000

    /// A web address is stored as a hash of itself, never as the address: a link can carry a sign-in token in its query, and
    /// UserDefaults is a plain file. The same address gives the same hash, so the place is still found.
    private static var sizes: [String: Int] = [:]          // file sizes seen at open, so a save while playing needn't look at the disk
    private static func id(_ url: URL, fresh: Bool = true) -> String {
        if !url.isFileURL {
            return "web:" + SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        let path = url.standardizedFileURL.path
        if !fresh, let size = sizes[path] { return path + "|\(size)" }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        sizes[path] = size
        return path + "|\(size)"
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
    static func position(for url: URL, duration: Double) -> Double? {
        if memo == nil { memo = table(key) }
        guard let t = memo?[id(url)]?.first, t > 3, duration <= 0 || t < duration - 5 else { return nil }
        return t
    }

    /// `now`: write it out at once (pause, close, quit); otherwise it waits for the next 30 s mark.
    static func save(_ url: URL, at t: Double, duration: Double, now: Bool = true) {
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
        let d = delayTable[id(url)] ?? []
        return (d.count > 0 ? d[0] : 0, d.count > 1 ? d[1] : 0)
    }
    static func saveDelays(_ url: URL, audio: Double, subtitle: Double) {
        var d = delayTable
        d[id(url)] = audio == 0 && subtitle == 0 ? nil : [audio, subtitle, Date().timeIntervalSince1970]
        if d.count > 500 { for (k, _) in d.sorted(by: { ($0.value.last ?? 0) < ($1.value.last ?? 0) }).prefix(d.count - 500) { d[k] = nil } }
        delayTable = d
    }

    static func forget(_ url: URL) {
        if memo == nil { memo = table(key) }
        memo![id(url)] = nil; dirty = true; flush()
    }
    static func clear() { memo = nil; dirty = false; writer.sync {}; UserDefaults.standard.removeObject(forKey: key); UserDefaults.standard.removeObject(forKey: "delays") }
}

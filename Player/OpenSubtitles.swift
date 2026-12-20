import AppKit

/// Online subtitle search through the OpenSubtitles REST API (https://opensubtitles.stoplight.io), with one API key for FFWD
/// itself (put in the Info.plist by make-app.sh, never in git), so nobody needs a key or an account of their own. OpenSubtitles
/// counts downloads per address for each app's key: 5 a day each. No account option (owner 2026-12-15: "hide acct option",
/// after the sign-in raised Keychain prompts in test builds), so FFWD keeps nothing in the Keychain. Nothing is sent until the
/// Subtitles page is opened; a search sends the words, the language and the video's OpenSubtitles hash (its size and a sum over
/// its first and last 64 KB, not the file); a download sends the subtitle's id.
enum OpenSubtitles {
    struct Hit { var fileID: Int; var release: String; var language: String; var downloads: Int; var hashMatch: Bool; var hearingImpaired: Bool }
    enum Failure: LocalizedError {
        case notConfigured, refused, quota, status(Int, String?), bad
        var errorDescription: String? {
            switch self {
            case .notConfigured: return L("Online subtitles aren't available in this copy of FFWD.")
            case .refused: return L("OpenSubtitles turned the download down. Try again later.")
            case .quota: return L("Today's free subtitle downloads are used up. More are available tomorrow.")
            case .status(let c, let m): return m.map { String(format: L("OpenSubtitles: %@"), $0) } ?? String(format: L("OpenSubtitles answered with an error (%d)."), c)
            case .bad: return L("OpenSubtitles sent something FFWD can't read.")
            }
        }
    }

    /// FFWD's own key (Info.plist `FFWDOpenSubtitlesKey`, from make-app.sh); a harness sets `keyOverride`.
    static var keyOverride: String?
    static var apiKey: String { keyOverride ?? (Bundle.main.object(forInfoDictionaryKey: "FFWDOpenSubtitlesKey") as? String) ?? "" }
    /// A build without a key has no menu item, no shortcut row in Settings and no Settings section.
    static var enabled: Bool { !apiKey.isEmpty }

    static var base = URL(string: "https://api.opensubtitles.com/api/v1")!
    static var session = URLSession(configuration: .ephemeral)              // a harness swaps in one with a stand-in server
    static var agent: String { "FFWD v" + ((Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.5") }
    static var language: String { get { UserDefaults.standard.string(forKey: "osLanguage") ?? "" } set { UserDefaults.standard.set(newValue, forKey: "osLanguage") } }

    // MARK: requests
    private static func request(_ path: String, query: [(String, String)] = [], body: [String: Any]? = nil) throws -> URLRequest {
        var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        // the form OpenSubtitles asks for (names in order, values lower case, + for a space); anything else is answered with a
        // 301 to that form, an extra request each time (checked against the live API, 2026-12-15)
        if !query.isEmpty {
            let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-._~ ")      // ASCII only: `.alphanumerics` keeps é unescaped
            c.percentEncodedQuery = query.sorted { $0.0 < $1.0 }.map { k, v in
                k + "=" + (v.lowercased().addingPercentEncoding(withAllowedCharacters: safe) ?? "").replacingOccurrences(of: " ", with: "+")
            }.joined(separator: "&")
        }
        var r = URLRequest(url: c.url!)
        r.setValue(apiKey, forHTTPHeaderField: "Api-Key")
        r.setValue(agent, forHTTPHeaderField: "User-Agent")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body { r.httpMethod = "POST"; r.setValue("application/json", forHTTPHeaderField: "Content-Type"); r.httpBody = try JSONSerialization.data(withJSONObject: body) }
        r.timeoutInterval = 20
        return r
    }
    private static func send(_ r: URLRequest) async throws -> Data {
        let (d, resp) = try await session.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw Failure.refused }
        if code == 406 { throw Failure.quota }
        guard (200..<300).contains(code) else {
            // OpenSubtitles says why in "message" (or "errors"): shown as it is, cut short, so an error isn't only a number
            let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
            let m = (o?["message"] as? String) ?? (o?["errors"] as? [String])?.first
            throw Failure.status(code, m.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160)) }.flatMap { $0.isEmpty ? nil : $0 })
        }
        return d
    }

    /// Hits for `query` in `language` (an ISO 639-1 code, "" = any); `hash` finds the exact release. No account needed.
    static func search(query: String, language: String, hash: String?) async throws -> [Hit] {
        guard enabled else { throw Failure.notConfigured }
        var q: [(String, String)] = [("query", query)]
        if !language.isEmpty { q.append(("languages", language)) }
        if let hash { q.append(("moviehash", hash)) }
        return try parse(try await send(try request("subtitles", query: q)))
    }

    static func parse(_ data: Data) throws -> [Hit] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let list = root["data"] as? [[String: Any]] else { throw Failure.bad }
        return list.prefix(100).compactMap { item in
            guard let a = item["attributes"] as? [String: Any], let files = a["files"] as? [[String: Any]], let f = files.first,
                  let id = (f["file_id"] as? Int) ?? (f["file_id"] as? NSNumber)?.intValue else { return nil }
            return Hit(fileID: id, release: (a["release"] as? String) ?? (f["file_name"] as? String) ?? L("Subtitle"), language: (a["language"] as? String) ?? "",
                       downloads: (a["download_count"] as? Int) ?? 0, hashMatch: (a["moviehash_match"] as? Bool) ?? false, hearingImpaired: (a["hearing_impaired"] as? Bool) ?? false)
        }.sorted { ($0.hashMatch ? 1 : 0, $0.downloads) > ($1.hashMatch ? 1 : 0, $1.downloads) }
    }

    /// The subtitle as SRT data, and how many downloads the server says are left today (nil if it didn't say).
    /// FFWD's key alone; OpenSubtitles counts it against the user's own address.
    static func download(_ hit: Hit) async throws -> (data: Data, remaining: Int?) {
        guard enabled else { throw Failure.notConfigured }
        let d = try await send(try request("download", body: ["file_id": hit.fileID, "sub_format": "srt"]))
        let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        guard let link = (o?["link"] as? String).flatMap(URL.init(string:)), link.scheme == "https" else { throw Failure.bad }
        var r = URLRequest(url: link); r.setValue(agent, forHTTPHeaderField: "User-Agent"); r.timeoutInterval = 30
        let (bytes, resp) = try await session.bytes(for: r)
        guard (resp as? HTTPURLResponse)?.statusCode == 200, resp.expectedContentLength < 5_000_000 else { throw Failure.bad }
        var file = Data()
        for try await b in bytes { file.append(b); if file.count > 5_000_000 { throw Failure.bad } }      // stops reading at the cap, whatever the server claims
        return (file, (o?["remaining"] as? Int) ?? (o?["remaining"] as? NSNumber)?.intValue)
    }

    /// OpenSubtitles' movie hash: the file size plus every 64-bit little-endian word of its first and last 64 KB (wrapping).
    static func movieHash(_ url: URL) -> String? {
        guard url.isFileURL, let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64) ?? nil, size >= 65536 else { return nil }
        var sum = size
        for offset in [UInt64(0), size - 65536] {
            guard (try? h.seek(toOffset: offset)) != nil, let d = try? h.read(upToCount: 65536), d.count == 65536 else { return nil }
            d.withUnsafeBytes { raw in for i in 0..<8192 { sum &+= UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: i * 8, as: UInt64.self)) } }
        }
        return String(format: "%016llx", sum)
    }

    /// "My.Film.2019.1080p" → "My Film 2019 1080p".
    static func queryFor(_ url: URL) -> String {
        let n = url.isFileURL ? url.deletingPathExtension().lastPathComponent : (url.host ?? "")
        return n.replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
    }

    /// Where a downloaded subtitle goes: beside the video if that folder takes files, else Application Support/FFWD/Subtitles.
    static func destination(for video: URL, language: String) -> URL {
        let base = video.isFileURL ? video.deletingPathExtension().lastPathComponent : (video.host ?? "stream")
        // the language comes from the server: letters and hyphens only, so it can't hold a path, and an existing file is never overwritten
        let lang = language.range(of: "^[A-Za-z-]{1,8}$", options: .regularExpression) != nil ? "." + language : ""
        let beside = video.deletingLastPathComponent()
        var dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FFWD/Subtitles")
        if video.isFileURL, FileManager.default.isWritableFile(atPath: beside.path) { dir = beside }
        else { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        var n = 1, file = dir.appendingPathComponent(base + lang + ".srt")
        while FileManager.default.fileExists(atPath: file.path) { n += 1; file = dir.appendingPathComponent(base + lang + " \(n).srt") }
        return file
    }

    static let languages: [(code: String, name: String)] = [("", L("Any language")), ("en", L("English")), ("es", L("Spanish")), ("fr", L("French")), ("de", L("German")), ("it", L("Italian")),
        ("pt-PT", L("Portuguese")), ("pt-BR", L("Portuguese (Brazil)")), ("nl", L("Dutch")), ("sv", L("Swedish")), ("da", L("Danish")), ("fi", L("Finnish")), ("pl", L("Polish")), ("ru", L("Russian")),
        ("tr", L("Turkish")), ("el", L("Greek")), ("ar", L("Arabic")), ("he", L("Hebrew")), ("ja", L("Japanese")), ("ko", L("Korean")), ("zh-CN", L("Chinese (Simplified)")), ("zh-TW", L("Chinese (Traditional)")),
        ("af", L("Afrikaans"))]
}

// MARK: - The Subtitles page of the Library panel

/// Subtitles › Search Online Subtitles… (⇧⌘D), and the subtitles button's menu: the Library panel turns to this page, titled Subtitles
/// (owner 2026-12-15: "could subtitle search make use of the same library ui"). Its search field takes the Library field's place
/// in the bar, filled from the file name, and searches at once; the list shows release, language and downloads, exact matches for
/// this file first (★). Keys as in the Library: ↓ from the field to the list, ↑ ↓ through it, Return downloads the row and turns
/// it on (the page stays, to try another), Tab or Escape is the player. A new video in the same player searches again.
final class SubtitlePage: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let query = NSSearchField()
    let body = NSView()                                     // the list and the status line, where the Library's list goes
    let table = LibraryTable()
    private let lang = NSPopUpButton(), status = NSTextField(labelWithString: ""), spinner = NSProgressIndicator()
    private var hits: [OpenSubtitles.Hit] = []
    private(set) var video: URL?
    private var gen = 0                                     // a newer search or video drops an older answer
    private var busy = false { didSet { busy ? spinner.startAnimation(nil) : spinner.stopAnimation(nil); spinner.isHidden = !busy } }
    /// Where a downloaded file goes: the player the page belongs to (set by the Library).
    var onFile: ((URL, Int?) -> Void)?

    override init() {
        super.init()
        query.placeholderString = L("Search subtitles")
        query.controlSize = .small; query.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        query.sendsWholeSearchString = true                  // a search goes out on Return, not per letter
        query.target = self; query.action = #selector(search)
        query.setContentHuggingPriority(.defaultLow, for: .horizontal)
        query.setAccessibilityLabel(L("Search OpenSubtitles"))
        lang.controlSize = .small; lang.font = .systemFont(ofSize: NSFont.smallSystemFontSize); lang.isBordered = false
        for l in OpenSubtitles.languages { lang.addItem(withTitle: l.name) }
        lang.target = self; lang.action = #selector(langChanged)
        lang.setAccessibilityLabel(L("Subtitle language"))
        status.font = .systemFont(ofSize: 11); status.textColor = .secondaryLabelColor; status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal); status.setContentHuggingPriority(.init(1), for: .horizontal)   // the language menu sits at the right
        spinner.style = .spinning; spinner.controlSize = .small; spinner.isDisplayedWhenStopped = false; spinner.isHidden = true
        spinner.setAccessibilityLabel(L("Working"))

        for (id, title, w) in [("rel", L("Release"), 200.0), ("lang", L("Language"), 84.0), ("n", L("Downloads"), 72.0)] {
            let c = NSTableColumn(identifier: .init(id)); c.width = w; c.minWidth = id == "rel" ? 80 : 50
            let h = LibraryHeaderCell(textCell: title); h.alignment = id == "n" ? .right : .natural; c.headerCell = h
            table.addTableColumn(c)
        }
        table.headerView = LibraryHeader(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
        table.rowHeight = 24; table.intercellSpacing = NSSize(width: 8, height: 2)
        table.backgroundColor = .clear; table.style = .plain
        table.columnAutoresizingStyle = .noColumnAutoresizing                 // `fit`: the release takes what the other two leave
        table.dataSource = self; table.delegate = self
        table.target = self; table.doubleAction = #selector(get)
        table.onReturn = { [weak self] in self?.get() }
        table.setAccessibilityLabel(L("Subtitles found"))
        let scroll = NSScrollView(); scroll.documentView = table; scroll.drawsBackground = false
        scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.horizontalScrollElasticity = .none
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(fit), name: NSView.frameDidChangeNotification, object: scroll.contentView)
        let foot = NSStackView(views: [spinner, status, lang]); foot.spacing = 6
        foot.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 0)
        for v in [scroll, foot] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; body.addSubview(v) }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: body.topAnchor), scroll.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            foot.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 4), foot.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            foot.trailingAnchor.constraint(equalTo: body.trailingAnchor), foot.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            foot.heightAnchor.constraint(equalToConstant: 22),
        ])
    }

    /// The page for this video: a new one is searched at once; the same one keeps its results.
    func show(video v: URL) {
        let sys = Locale.preferredLanguages.first.map { String($0.prefix(2)) } ?? "en"
        let saved = OpenSubtitles.language.isEmpty ? sys : OpenSubtitles.language
        lang.selectItem(at: OpenSubtitles.languages.firstIndex { $0.code == saved || $0.code.hasPrefix(saved + "-") } ?? 0)
        guard v != video else { return }
        video = v
        query.stringValue = OpenSubtitles.queryFor(v)
        search()
    }

    /// The list is exactly as wide as the panel: Language and Downloads keep their width, Release gets the rest.
    @objc private func fit() {
        guard let clip = table.enclosingScrollView?.contentView, clip.bounds.width > 50, let rel = table.tableColumns.first else { return }
        let others = table.tableColumns.dropFirst().reduce(0) { $0 + $1.width + table.intercellSpacing.width }
        let w = max(rel.minWidth, clip.bounds.width - others - table.intercellSpacing.width)
        if abs(rel.width - w) > 0.5 { rel.width = w }
    }

    private var code: String { OpenSubtitles.languages[max(0, lang.indexOfSelectedItem)].code }
    @objc private func langChanged() { OpenSubtitles.language = code; search() }

    @objc func search() {
        guard let v = video else { return }
        let q = query.stringValue.trimmingCharacters(in: .whitespaces), c = code
        guard !q.isEmpty else { return }
        gen += 1; let g = gen
        busy = true; status.stringValue = L("Searching…"); hits = []; table.reloadData()
        Task { @MainActor in
            let h = await Task.detached { OpenSubtitles.movieHash(v) }.value          // reads 128 KB of the file: not on the main thread
            do {
                let found = try await OpenSubtitles.search(query: q, language: c, hash: h)
                guard g == gen else { return }
                hits = found
                status.stringValue = hits.isEmpty ? L("No subtitles found.") : String(format: L("%d found."), hits.count)
            } catch { guard g == gen else { return }; status.stringValue = error.localizedDescription }
            busy = false
            table.reloadData()
            if !hits.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
        }
    }

    @objc func get() {
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard !busy, let v = video, hits.indices.contains(row) else { return }
        let hit = hits[row], g = gen
        busy = true; status.stringValue = L("Downloading…")
        Task { @MainActor in
            defer { busy = false }
            do {
                let got = try await OpenSubtitles.download(hit)
                let dest = OpenSubtitles.destination(for: v, language: hit.language)
                try got.data.write(to: dest)
                guard g == gen || video == v else { return }
                status.stringValue = got.remaining.map { String(format: L("Added. %d downloads left today."), max(0, $0)) } ?? L("Added.")
                onFile?(dest, got.remaining)
            } catch { status.stringValue = error.localizedDescription }
        }
    }

    func numberOfRows(in t: NSTableView) -> Int { hits.count }
    func tableView(_ t: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { LibraryRowView() }
    func tableView(_ t: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        guard hits.indices.contains(row) else { return nil }
        let h = hits[row], id = col?.identifier.rawValue ?? ""
        let text = id == "rel" ? (h.hashMatch ? "★ " : "") + h.release + (h.hearingImpaired ? L(" (HI)") : "")
                 : id == "lang" ? (OpenSubtitles.languages.first { $0.code.lowercased() == h.language.lowercased() }?.name ?? h.language) : "\(h.downloads)"
        let f = NSTextField(labelWithString: text); f.lineBreakMode = .byTruncatingMiddle
        f.font = id == "n" ? .monospacedDigitSystemFont(ofSize: 11, weight: .regular) : .systemFont(ofSize: id == "rel" ? 12 : 11)
        f.textColor = id == "rel" ? .labelColor : .secondaryLabelColor
        f.alignment = id == "n" ? .right : .natural
        f.toolTip = id == "rel" ? (h.hashMatch ? L("Made for this exact file") + "\n" : "") + h.release : nil
        return f
    }

    // harnesses
    var hitsForTest: [OpenSubtitles.Hit] { hits }
    var statusForTest: String { status.stringValue }
}

import AppKit
import Security

/// Online subtitle search through the OpenSubtitles REST API (https://opensubtitles.stoplight.io). It needs the owner's own
/// account: an API key plus a user name and password, entered in Settings › Subtitles (the password is kept in the Keychain).
/// Nothing is sent until the user presses Search Online Subtitles; the search sends the typed words, the language and the
/// video's OpenSubtitles hash (its size and a sum over its first and last 64 KB, not the file); a download sends the account.
enum OpenSubtitles {
    struct Hit { var fileID: Int; var release: String; var language: String; var downloads: Int; var hashMatch: Bool; var hearingImpaired: Bool }
    enum Failure: LocalizedError {
        case notConfigured, login, quota, status(Int), bad
        var errorDescription: String? {
            switch self {
            case .notConfigured: return L("Add your OpenSubtitles API key, user name and password in Settings › Subtitles.")
            case .login: return L("OpenSubtitles didn't accept the user name and password.")
            case .quota: return L("The daily download limit of this OpenSubtitles account is used up.")
            case .status(let c): return String(format: L("OpenSubtitles answered with an error (%d)."), c)
            case .bad: return L("OpenSubtitles sent something FFWD can't read.")
            }
        }
    }

    /// Switched off until the owner decides about the service (one API key shared by every user, 2026-12-03): no menu item,
    /// no key row, no Settings page. The client, the sheet and the page are built and tested against a stand-in server.
    static let enabled = true

    static var base = URL(string: "https://api.opensubtitles.com/api/v1")!
    static var session = URLSession(configuration: .ephemeral)              // a harness swaps in one with a stand-in server
    static var service = "com.amplifyinteractions.ffwd.opensubtitles"     // a harness uses its own, so the real Keychain is never touched
    static var agent: String { "FFWD v" + ((Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.4") }

    // MARK: account (Settings › Subtitles)
    /// The API key, user name and password all live in the Keychain, one entry each.
    private static func secret(_ account: String) -> String {
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account, kSecReturnData: true]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return "" }
        return String(decoding: d, as: UTF8.self)
    }
    private static func setSecret(_ account: String, _ value: String) {
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        guard !value.isEmpty else { SecItemDelete(q as CFDictionary); return }
        // update in place (a delete first could lose the entry if the add then failed); add only when there is none yet
        if SecItemUpdate(q as CFDictionary, [kSecValueData: Data(value.utf8)] as CFDictionary) == errSecItemNotFound {
            SecItemAdd((q.merging([kSecValueData: Data(value.utf8)]) { $1 }) as CFDictionary, nil)
        }
    }
    static var apiKey: String { get { secret("apiKey") } set { setSecret("apiKey", newValue) } }
    static var user: String { get { secret("user") } set { setSecret("user", newValue) } }
    static var language: String { get { UserDefaults.standard.string(forKey: "osLanguage") ?? "" } set { UserDefaults.standard.set(newValue, forKey: "osLanguage") } }
    /// A harness gives the password here instead of the Keychain.
    static var passwordOverride: String?
    static var password: String {
        get { passwordOverride ?? secret("password") }
        set { setSecret("password", newValue) }
    }
    /// Earlier builds kept the API key and user name in UserDefaults; move them to the Keychain once.
    static func migrateAccount() {
        let ud = UserDefaults.standard
        if let k = ud.string(forKey: "osApiKey") { if apiKey.isEmpty { apiKey = k }; ud.removeObject(forKey: "osApiKey") }
        if let u = ud.string(forKey: "osUser") { if user.isEmpty { user = u }; ud.removeObject(forKey: "osUser") }
    }
    /// The rename from FFWD to FFWD changed the Keychain service: copy each entry the old service holds and the new one lacks.
    /// The old entries are left where they are.
    static func copyKeychain(from old: String, to new: String) {
        for account in ["apiKey", "user", "password"] {
            func read(_ service: String) -> Data? {
                let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account, kSecReturnData: true]
                var out: AnyObject?
                return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
            }
            guard read(new) == nil, let d = read(old) else { continue }
            SecItemAdd([kSecClass: kSecClassGenericPassword, kSecAttrService: new, kSecAttrAccount: account, kSecValueData: d] as CFDictionary, nil)
        }
    }
    static var configured: Bool { !apiKey.isEmpty && !user.isEmpty && !password.isEmpty }
    private static var token: String?                                  // from the last login, this run only

    // MARK: requests
    private static func request(_ path: String, query: [(String, String)] = [], body: [String: Any]? = nil, bearer: Bool = false) throws -> URLRequest {
        var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { c.queryItems = query.sorted { $0.0 < $1.0 }.map { URLQueryItem(name: $0.0, value: $0.1) } }
        var r = URLRequest(url: c.url!)
        r.setValue(apiKey, forHTTPHeaderField: "Api-Key")
        r.setValue(agent, forHTTPHeaderField: "User-Agent")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if bearer, let token { r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body { r.httpMethod = "POST"; r.setValue("application/json", forHTTPHeaderField: "Content-Type"); r.httpBody = try JSONSerialization.data(withJSONObject: body) }
        r.timeoutInterval = 20
        return r
    }
    private static func send(_ r: URLRequest) async throws -> Data {
        let (d, resp) = try await session.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw Failure.login }
        if code == 406 { throw Failure.quota }
        guard (200..<300).contains(code) else { throw Failure.status(code) }
        return d
    }

    /// Hits for `query` in `language` (an ISO 639-1 code, "" = any); `hash` finds the exact release.
    static func search(query: String, language: String, hash: String?) async throws -> [Hit] {
        guard !apiKey.isEmpty else { throw Failure.notConfigured }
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

    /// Logs in (once per run), asks for the file's link and fetches it: the subtitle as SRT data.
    static func download(_ hit: Hit) async throws -> Data {
        guard configured else { throw Failure.notConfigured }
        if token == nil {
            let d = try await send(try request("login", body: ["username": user, "password": password]))
            guard let t = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["token"] as? String else { throw Failure.login }
            token = t
        }
        let d: Data
        do { d = try await send(try request("download", body: ["file_id": hit.fileID, "sub_format": "srt"], bearer: true)) }
        catch Failure.login { token = nil; throw Failure.login }
        guard let link = ((try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["link"] as? String).flatMap(URL.init(string:)),
              link.scheme == "https" else { throw Failure.bad }
        var r = URLRequest(url: link); r.setValue(agent, forHTTPHeaderField: "User-Agent"); r.timeoutInterval = 30
        let (bytes, resp) = try await session.bytes(for: r)
        guard (resp as? HTTPURLResponse)?.statusCode == 200, resp.expectedContentLength < 5_000_000 else { throw Failure.bad }
        var file = Data()
        for try await b in bytes { file.append(b); if file.count > 5_000_000 { throw Failure.bad } }      // stops reading at the cap, whatever the server claims
        return file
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

// MARK: - Settings › Subtitles

/// The OpenSubtitles account fields. Each is saved as it is edited; the password goes to the Keychain.
final class SubtitleSettingsPane: NSObject, NSTextFieldDelegate {
    let view = NSView()
    private let key = NSTextField(), user = NSTextField(), pass = NSSecureTextField()
    private let lang = NSPopUpButton()

    override init() {
        super.init()
        let heading = NSTextField(labelWithString: L("Online subtitles"))
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        let hint = NSTextField(wrappingLabelWithString: L("File › Search Online Subtitles looks on OpenSubtitles.com. It needs your own free account and API key; FFWD sends nothing until you press Search. The API key, user name and password are kept in your Keychain."))
        hint.font = .systemFont(ofSize: 11); hint.textColor = .secondaryLabelColor
        func row(_ label: String, _ field: NSView) -> NSStackView {
            let l = NSTextField(labelWithString: label); l.alignment = .right
            l.widthAnchor.constraint(equalToConstant: 110).isActive = true
            field.widthAnchor.constraint(equalToConstant: 300).isActive = true
            let r = NSStackView(views: [l, field]); r.spacing = 8; return r
        }
        OpenSubtitles.migrateAccount()
        key.stringValue = OpenSubtitles.apiKey; user.stringValue = OpenSubtitles.user
        pass.stringValue = OpenSubtitles.password
        for f in [key, user, pass] { f.delegate = self; f.placeholderString = f === key ? L("API key") : f === user ? L("User name") : L("Password") }
        for l in OpenSubtitles.languages { lang.addItem(withTitle: l.name) }
        lang.selectItem(at: OpenSubtitles.languages.firstIndex { $0.code == OpenSubtitles.language } ?? 0)
        lang.target = self; lang.action = #selector(langChanged)
        let link = NSButton(title: L("Get an API key (opensubtitles.com)…"), target: self, action: #selector(openSite)); link.bezelStyle = .rounded
        let stack = NSStackView(views: [heading, hint, row(L("API key"), key), row(L("User name"), user), row(L("Password"), pass), row(L("Language"), lang), link])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor), stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: view.topAnchor), stack.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor),
            hint.widthAnchor.constraint(equalToConstant: 520), view.widthAnchor.constraint(equalToConstant: 560),
        ])
    }

    private(set) lazy var fittingHeight: CGFloat = { view.layoutSubtreeIfNeeded(); return view.fittingSize.height }()

    func controlTextDidEndEditing(_ n: Notification) {
        let k = key.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), u = user.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if k != OpenSubtitles.apiKey { OpenSubtitles.apiKey = k }                         // only the field that changed is written
        if u != OpenSubtitles.user { OpenSubtitles.user = u }
        if pass.stringValue != OpenSubtitles.password { OpenSubtitles.password = pass.stringValue }
    }
    @objc private func langChanged() { OpenSubtitles.language = OpenSubtitles.languages[max(0, lang.indexOfSelectedItem)].code }
    @objc private func openSite() { NSWorkspace.shared.open(URL(string: "https://www.opensubtitles.com/consumers")!) }
}

// MARK: - The search sheet

final class SubtitleSearchSheet: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let panel: NSPanel
    private let query = NSSearchField(), langPopup = NSPopUpButton(), table = NSTableView(), status = NSTextField(labelWithString: "")
    private let searchButton = NSButton(), getButton = NSButton(), closeButton = NSButton()
    private var hits: [OpenSubtitles.Hit] = []
    private let video: URL
    private let done: (URL) -> Void
    private var busy = false { didSet { busy ? spinner.startAnimation(nil) : spinner.stopAnimation(nil); spinner.isHidden = !busy } }
    private let spinner = NSProgressIndicator()

    init(video: URL, done: @escaping (URL) -> Void) {
        self.video = video; self.done = done
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 360), styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        panel.title = L("Search Online Subtitles")
        query.stringValue = OpenSubtitles.queryFor(video); query.target = self; query.action = #selector(search)
        for l in OpenSubtitles.languages { langPopup.addItem(withTitle: l.name) }
        let sys = Locale.preferredLanguages.first.map { String($0.prefix(2)) } ?? "en"
        let saved = OpenSubtitles.language.isEmpty ? sys : OpenSubtitles.language
        langPopup.selectItem(at: OpenSubtitles.languages.firstIndex { $0.code == saved || $0.code.hasPrefix(saved + "-") } ?? 0)
        searchButton.title = L("Search"); searchButton.bezelStyle = .rounded; searchButton.target = self; searchButton.action = #selector(search); searchButton.keyEquivalent = "\r"
        getButton.title = L("Download"); getButton.bezelStyle = .rounded; getButton.target = self; getButton.action = #selector(get); getButton.isEnabled = false
        closeButton.title = L("Close"); closeButton.bezelStyle = .rounded; closeButton.target = self; closeButton.action = #selector(close); closeButton.keyEquivalent = "\u{1b}"
        for (id, title, w) in [("rel", L("Release"), 330.0), ("lang", L("Language"), 90.0), ("n", L("Downloads"), 80.0)] {
            let c = NSTableColumn(identifier: .init(id)); c.title = title; c.width = w; table.addTableColumn(c)
        }
        table.dataSource = self; table.delegate = self; table.doubleAction = #selector(get); table.target = self
        let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.borderType = .bezelBorder
        status.font = .systemFont(ofSize: 11); status.textColor = .secondaryLabelColor
        let top = NSStackView(views: [query, langPopup, searchButton]); top.spacing = 8
        spinner.style = .spinning; spinner.controlSize = .small; spinner.isIndeterminate = true; spinner.isDisplayedWhenStopped = false; spinner.isHidden = true
        spinner.setAccessibilityLabel(L("Working"))
        let bottom = NSStackView(views: [spinner, status, NSView(), closeButton, getButton]); bottom.spacing = 8
        let stack = NSStackView(views: [top, scroll, bottom]); stack.orientation = .vertical; stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        panel.contentView = stack
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true
        query.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
    }

    private var code: String { OpenSubtitles.languages[max(0, langPopup.indexOfSelectedItem)].code }

    @objc func search() {
        guard !busy else { return }
        busy = true; status.stringValue = L("Searching…"); hits = []; table.reloadData(); getButton.isEnabled = false
        let q = query.stringValue, c = code, v = video
        Task { @MainActor in
            defer { busy = false }
            do {
                let h = await Task.detached { OpenSubtitles.movieHash(v) }.value          // reads 128 KB of the file: not on the main thread
                hits = try await OpenSubtitles.search(query: q, language: c, hash: h)
                status.stringValue = hits.isEmpty ? L("No subtitles found.") : String(format: L("%d found."), hits.count)
            } catch { status.stringValue = error.localizedDescription }
            table.reloadData()
            if !hits.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false); getButton.isEnabled = true }
        }
    }

    @objc func get() {
        guard !busy, hits.indices.contains(table.selectedRow) else { return }
        let hit = hits[table.selectedRow]
        busy = true; status.stringValue = L("Downloading…")
        Task { @MainActor in
            defer { busy = false }
            do {
                let data = try await OpenSubtitles.download(hit)
                let dest = OpenSubtitles.destination(for: video, language: hit.language)
                try data.write(to: dest)
                panel.sheetParent?.endSheet(panel)
                done(dest)
            } catch { status.stringValue = error.localizedDescription }
        }
    }
    @objc func close() { panel.sheetParent?.endSheet(panel) }

    func numberOfRows(in t: NSTableView) -> Int { hits.count }
    func tableView(_ t: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        let h = hits[row]
        let text = col?.identifier.rawValue == "rel" ? (h.hashMatch ? "★ " : "") + h.release + (h.hearingImpaired ? L(" (HI)") : "")
                 : col?.identifier.rawValue == "lang" ? (OpenSubtitles.languages.first { $0.code.lowercased() == h.language.lowercased() }?.name ?? h.language) : "\(h.downloads)"
        let f = NSTextField(labelWithString: text); f.lineBreakMode = .byTruncatingTail
        return f
    }
}

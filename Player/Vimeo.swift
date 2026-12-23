import Foundation

/// A pasted Vimeo address. yt-dlp can no longer read Vimeo without a login, but Vimeo's own embeddable player page names the
/// stream of a public video, so FFWD asks that page, as itself and with no login. A copy-protected video, a private one or a
/// page Vimeo won't give out stays unplayable here.
enum Vimeo {
    /// The player page for a video's address (vimeo.com/123, vimeo.com/123/hash, a channel's or group's, player.vimeo.com/video/123).
    static func player(for u: URL) -> URL? {
        guard let host = u.host?.lowercased(), ["vimeo.com", "www.vimeo.com", "player.vimeo.com"].contains(host) else { return nil }
        let parts = u.pathComponents.filter { $0 != "/" }
        let number = { (s: String) in !s.isEmpty && s.count < 16 && s.allSatisfy(\.isNumber) }
        guard let i = parts.lastIndex(where: number) else { return nil }
        // an unlisted video's address carries a key, after the number or as ?h=
        var key = i + 1 < parts.count ? parts[i + 1] : URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "h" }?.value
        if let k = key, k.isEmpty || k.count > 40 || !k.allSatisfy({ $0.isHexDigit }) { key = nil }
        return URL(string: "https://player.vimeo.com/video/" + parts[i] + (key.map { "?h=" + $0 } ?? ""))
    }

    static func resolve(_ page: URL) async -> (url: URL, title: String)? {
        guard let p = player(for: page) else { return nil }
        var r = URLRequest(url: p, timeoutInterval: 20)
        r.setValue("FFWD", forHTTPHeaderField: "User-Agent")
        r.httpShouldHandleCookies = false
        guard let (data, response) = try? await URLSession.shared.data(for: r), (response as? HTTPURLResponse)?.statusCode == 200,
              data.count < 8 << 20 else { return nil }
        return parse(String(decoding: data, as: UTF8.self), page: page)
    }

    /// The HLS address and title in a player page's own settings (`window.playerConfig = {…}`).
    static func parse(_ html: String, page: URL) -> (url: URL, title: String)? {
        guard let a = html.range(of: "window.playerConfig"), let open = html[a.upperBound...].firstIndex(of: "{") else { return nil }
        var depth = 0, quoted = false, escaped = false, close: String.Index?
        for i in html[open...].indices {
            let c = html[i]
            if quoted { if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { quoted = false }; continue }
            if c == "\"" { quoted = true } else if c == "{" { depth += 1 } else if c == "}" { depth -= 1; if depth == 0 { close = i; break } }
        }
        guard let close, let json = try? JSONSerialization.jsonObject(with: Data(html[open...close].utf8)) as? [String: Any],
              let files = (json["request"] as? [String: Any])?["files"] as? [String: Any], let hls = files["hls"] as? [String: Any],
              let cdns = hls["cdns"] as? [String: Any], let name = hls["default_cdn"] as? String ?? cdns.keys.sorted().first,
              let address = (cdns[name] as? [String: Any])?["url"] as? String, let url = AppDelegate.webURL(address),
              url.scheme?.lowercased() == "https", !url.path.contains("/drm/")      // copy protection: Vimeo's player only
        else { return nil }
        let title = ((json["video"] as? [String: Any])?["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (url, title.isEmpty ? page.shownName : String(title.prefix(300)))
    }
}

import Foundation

/// What the browser extension's "Open in FFWD" asks for, as the address FFWD is opened with. The helper was a Python script until
/// 0.6.8; a Mac without Apple's command line tools has no Python, so the hand-off failed there (owner, 2026-12-24).
enum Bridge {
    /// http or https with a host and no user name; no spaces, control characters or backslashes.
    static func web(_ value: Any?) -> String? {
        guard let u = value as? String, !u.unicodeScalars.contains(where: { $0.value < 33 }), !u.contains("\\"),
              let sep = u.range(of: "://"), ["http", "https"].contains(u[..<sep.lowerBound].lowercased()) else { return nil }
        var host = u[sep.upperBound...].prefix { !"/?#".contains($0) }
        if host.contains("@") || host.contains("[") != host.contains("]") { return nil }
        if host.hasPrefix("[") { host = host.dropFirst().prefix { $0 != "]" } } else { host = host.prefix { $0 != ":" } }
        return host.isEmpty ? nil : u
    }

    /// The browser's JSON. A page title with half a character in it (a lone surrogate) makes Foundation refuse the whole
    /// message, so those halves are dropped first, as the Python script did.
    static func message(_ body: Data) -> [String: Any]? {
        if let m = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] { return m }
        guard let s = String(data: body, encoding: .utf8) else { return nil }
        let lone = #"(\\u[dD][89abAB][0-9a-fA-F]{2}\\u[dD][c-fC-F][0-9a-fA-F]{2}|\\\\)|\\u[dD][89a-fA-F][0-9a-fA-F]{2}"#
        let clean = s.replacingOccurrences(of: lone, with: "$1", options: .regularExpression)     // whole pairs and \\ are kept
        return (try? JSONSerialization.jsonObject(with: Data(clean.utf8))) as? [String: Any]
    }

    /// The message's address, carrying where the browser stopped, its speed, the page's title and the page itself; nil if refused.
    static func target(_ msg: [String: Any]) -> String? {
        guard let url = web(msg["url"]) else { return nil }
        func num(_ v: Any?, _ limit: Double) -> Double? {
            guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
            let d = n.doubleValue
            return d > 0 && d < limit ? d : nil
        }
        var q = [("url", url)]
        if let t = num(msg["time"], 1e7) { q.append(("t", String(format: "%.3f", t))) }      // FFWD continues from where the browser paused
        if let r = num(msg["rate"], 17) { q.append(("r", String(format: "%g", r))) }         // at the browser's speed, 1x too
        if let n = (msg["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty {
            var s = String.UnicodeScalarView(); s.append(contentsOf: n.unicodeScalars.prefix(300).filter { $0.value >= 32 })
            q.append(("title", String(s)))
        }
        if let p = web(msg["page"]) { q.append(("page", p)) }     // url is a stream that expires; this is the page it came from
        if q.count == 1 { return url }
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.-~")
        return "ffwd://open?" + q.map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: plain) ?? "")" }.joined(separator: "&")
    }
}

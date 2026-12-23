import AVFoundation

/// A stream whose playlist address carries a signature (Loom, and others behind CloudFront) that every part of it needs too.
/// The playlists name their parts without it, and Apple's player asks for them as named: refused. So FFWD hands the player
/// the playlists with the signature written onto each part. The parts themselves are fetched by the player as ever.
/// (A TV can't ask FFWD for these, so such a stream plays on the Mac only.)
final class SignedHLS: NSObject, AVAssetResourceLoaderDelegate {
    private static let scheme = "ffwd-signed"
    private static var held: UInt8 = 0

    static func isSigned(_ u: URL) -> Bool {
        let names = Set((URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems ?? []).map(\.name))
        return u.scheme?.lowercased() == "https" && u.pathExtension.lowercased() == "m3u8" && names.isSuperset(of: ["Signature", "Key-Pair-Id"])
    }

    /// An asset for `url`: the plain one, or one reading signed playlists through here.
    static func asset(_ url: URL) -> AVURLAsset {
        guard isSigned(url), let own = swap(url, to: scheme) else { return AVURLAsset(url: url) }
        let a = AVURLAsset(url: own), d = SignedHLS()
        a.resourceLoader.setDelegate(d, queue: DispatchQueue(label: "ffwd.signed-hls"))
        objc_setAssociatedObject(a, &held, d, .OBJC_ASSOCIATION_RETAIN)          // the loader holds it weakly
        return a
    }

    private static func swap(_ u: URL, to scheme: String) -> URL? {
        var c = URLComponents(url: u, resolvingAgainstBaseURL: true); c?.scheme = scheme; return c?.url
    }

    /// The playlist with every address whole and signed; other playlists come back through here.
    static func rewrite(_ text: String, from url: URL) -> String {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery ?? ""
        func signed(_ name: String) -> String {
            guard let u = URL(string: name, relativeTo: url)?.absoluteURL, var c = URLComponents(url: u, resolvingAgainstBaseURL: false),
                  c.scheme?.lowercased() == "https" else { return name }
            // the signature goes only to the server that gave it
            if c.percentEncodedQuery == nil, c.host?.lowercased() == url.host?.lowercased() { c.percentEncodedQuery = query }
            if c.path.lowercased().hasSuffix(".m3u8"), c.host?.lowercased() == url.host?.lowercased() { c.scheme = scheme }
            return c.string ?? name
        }
        return text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { line -> String in
            let l = String(line)
            if l.isEmpty { return l }
            if !l.hasPrefix("#") { return signed(l) }
            guard let a = l.range(of: "URI=\""), let b = l.range(of: "\"", range: a.upperBound..<l.endIndex) else { return l }
            return String(l[..<a.upperBound]) + signed(String(l[a.upperBound..<b.lowerBound])) + String(l[b.lowerBound...])
        }.joined(separator: "\n")
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard let own = request.request.url, own.scheme == Self.scheme, let url = Self.swap(own, to: "https") else { return false }
        URLSession.shared.dataTask(with: URLRequest(url: url, timeoutInterval: 30)) { data, response, error in
            guard let data, (response as? HTTPURLResponse)?.statusCode == 200, data.count < 8 << 20 else {
                request.finishLoading(with: error ?? URLError(.noPermissionsToReadFile)); return
            }
            let out = Data(Self.rewrite(String(decoding: data, as: UTF8.self), from: url).utf8)
            request.contentInformationRequest?.contentType = "public.m3u-playlist"
            request.contentInformationRequest?.contentLength = Int64(out.count)
            request.contentInformationRequest?.isByteRangeAccessSupported = false
            request.dataRequest?.respond(with: out)
            request.finishLoading()
        }.resume()
        return true
    }
}

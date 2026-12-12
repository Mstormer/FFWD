import CryptoKit
import Foundation

/// YouTube and other video pages: not video files, so AVFoundation can't play them. Where the user has yt-dlp installed
/// (Homebrew, pipx…) FFWD asks it for the direct stream address and plays that. Nothing is bundled and nothing runs unless
/// an address AVFoundation can't play is opened.
enum YTDLP {
    /// A harness points this at a stand-in script.
    static var executableOverride: String?
    /// The one-time note about where the address goes has been shown (UserDefaults, so once per Mac).
    static var noticeShown: Bool {
        get { UserDefaults.standard.bool(forKey: "ytdlpNoticeShown") }
        set { UserDefaults.standard.set(newValue, forKey: "ytdlpNoticeShown") }
    }
    /// Where Settings › Add-ons puts the official standalone build when there is no Homebrew (it updates itself with -U).
    static var downloaded: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FFWD/bin/yt-dlp")
    }
    /// Downloads yt-dlp's own macOS build from its GitHub releases and checks it against the SHA-256 list published beside it.
    static func download() async throws {
        let base = "https://github.com/yt-dlp/yt-dlp/releases/latest/download/"
        func fail(_ s: String) -> NSError { NSError(domain: "FFWD", code: 4, userInfo: [NSLocalizedDescriptionKey: s]) }
        let (sums, _) = try await URLSession.shared.data(from: URL(string: base + "SHA2-256SUMS")!)
        guard let line = String(decoding: sums, as: UTF8.self).split(separator: "\n").first(where: { $0.hasSuffix(" yt-dlp_macos") }),
              let want = line.split(separator: " ").first.map(String.init) else { throw fail(L("Couldn't read yt-dlp's checksum list.")) }
        let (tmp, resp) = try await URLSession.shared.download(from: URL(string: base + "yt-dlp_macos")!)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw fail(L("Couldn't download yt-dlp.")) }
        let data = try Data(contentsOf: tmp, options: .mappedIfSafe)
        let got = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard got == want.lowercased() else { throw fail(L("The downloaded yt-dlp didn't match its published checksum, so it wasn't installed.")) }
        let fm = FileManager.default, dst = downloaded
        try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }      // our own earlier copy
        try fm.moveItem(at: tmp, to: dst)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dst.path)
    }
    static var executable: String? {
        if let o = executableOverride { return FileManager.default.isExecutableFile(atPath: o) ? o : nil }
        let home = NSHomeDirectory()
        return ["/opt/homebrew/bin/yt-dlp", "/usr/local/bin/yt-dlp", home + "/.local/bin/yt-dlp", "/usr/bin/yt-dlp", downloaded.path].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// The playable stream address and the title of a page, or nil (no yt-dlp, no video there, or no answer within 40 s).
    /// yt-dlp runs as a child process and its end resumes this call, so no thread waits for it.
    static func resolve(_ page: URL) async -> (url: URL, title: String)? {
        guard let exe = executable else { return nil }
        return await withCheckedContinuation { (cont: CheckedContinuation<(url: URL, title: String)?, Never>) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            // the HLS master playlist where there is one (sound and picture at every size, AVPlayer adapts; YouTube answers 403 to its
            // single-file MP4 since late 2026), else one file with sound and picture that macOS can play; "--" so the address can never be taken for an option.
            // The address is printed first: a title is free text (it may be empty or hold a line break), the address is one line.
            p.arguments = ["--no-playlist", "--no-warnings", "-f", "bv*[protocol^=m3u8]/best[ext=mp4][vcodec^=avc1]/best[ext=mp4]/best",
                           "--print", "%(manifest_url,url)s", "--print", "%(title)s", "--", page.absoluteString]
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
            p.environment = env
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            let timedOut = Locked(false)
            p.terminationHandler = { proc in
                let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                cont.resume(returning: timedOut.value ? nil : parse(text, status: proc.terminationStatus, page: page))
            }
            guard (try? p.run()) != nil else { cont.resume(returning: nil); return }
            DispatchQueue.global().asyncAfter(deadline: .now() + 40) { if p.isRunning { timedOut.value = true; p.terminate() } }
        }
    }

    /// The first line is the stream address; whatever follows is the title (empty: the page's own name).
    static func parse(_ text: String, status: Int32, page: URL) -> (url: URL, title: String)? {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        guard status == 0, let first = lines.first, let u = AppDelegate.webURL(first) else { return nil }
        let title = lines.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return (u, title.isEmpty ? page.shownName : title)
    }
}

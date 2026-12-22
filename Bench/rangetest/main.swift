import AppKit
// Web videos whose server ignores Range (200 with the whole file, as Cloudflare's static assets and python's http.server do):
// FFWD downloads them and plays the file instead of failing after AVFoundation's ~19 s stall. Needs three servers on 127.0.0.1
// serving one folder (clip.mp4, clip.bin = the same bytes, hls/index.m3u8, page.html, big.mp4 = a 1.2 GB sparse file):
//   NR  python3 -m http.server NR --bind 127.0.0.1          (ignores Range)
//   R   Bench/rangeserver.py R dir                          (answers Range)
//   SL  Bench/rangetest/norange_slow.py SL dir 300000       (ignores Range, ~300 KB/s: progress and closing mid-download)
//   CFFIXED_USER_HOME=… Bench/rangetest/rangetest NR R SL cache-dir Bench/rangetest/ytdlp-same
// The servers and files: Bench/rangetest/setup.sh dir (makes the files, starts the three servers, prints their ports).
// One real address instead: Bench/rangetest/rangetest https://… cache-dir [yt-dlp path; none if left out]
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
let a = CommandLine.arguments
if a[1].hasPrefix("http") {
    WebCache.rootOverride = URL(fileURLWithPath: a[2]); YTDLP.executableOverride = a.count > 3 ? a[3] : "/nonexistent"; YTDLP.noticeShown = true
    let wc = PlayerWindowController(url: URL(string: a[1])!); _ = adopt(wc.window!)
    let t0 = CACurrentMediaTime(); var seen = [String]()
    while CACurrentMediaTime() - t0 < 60, wc.view.backend == nil, !wc.view.openFailed {
        spin(0.05); let st = wc.view.statusTextForTest; if !st.isEmpty, seen.last != st { seen.append(st) }
    }
    spin(1.5)
    let ok = wc.view.backend != nil && !wc.view.openFailed && wc.view.duration > 0
    print(String(format: "%.1f s, %@, duration %.1f s, statuses %@", CACurrentMediaTime() - t0, wc.view.backend.map { "\(type(of: $0))" } ?? "none", wc.view.duration, "\(seen)"))
    print(ok ? "PASS" : "FAIL"); wc.window!.orderOut(nil); wc.view.teardown(); exit(ok ? 0 : 1)
}
let nr = "http://127.0.0.1:\(a[1])/", rg = "http://127.0.0.1:\(a[2])/", sl = "http://127.0.0.1:\(a[3])/"
WebCache.rootOverride = URL(fileURLWithPath: a[4])
try? FileManager.default.removeItem(at: WebCache.root)
let standIn = a[5]
YTDLP.executableOverride = "/nonexistent"                      // no yt-dlp unless a case sets it
YTDLP.noticeShown = true
WebCache.limitGB = 1
var fails = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "  ok  " : "  FAIL", what); if !ok { fails += 1 } }
func cacheFiles() -> [String] {
    ((FileManager.default.enumerator(at: WebCache.root, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? []).map(\.lastPathComponent).filter { $0 != "info.json" }
}
/// Opens an address and waits until it plays, fails, or `limit` passes; returns the window, the seconds taken and the statuses seen.
func open(_ s: String, limit: Double = 15, until: ((PlayerWindowController) -> Bool)? = nil) -> (PlayerWindowController, Double, [String]) {
    let wc = PlayerWindowController(url: URL(string: s)!); _ = adopt(wc.window!)
    let t0 = CACurrentMediaTime(); var seen = [String]()
    while CACurrentMediaTime() - t0 < limit {
        spin(0.05)
        let st = wc.view.statusTextForTest; if !st.isEmpty, seen.last != st { seen.append(st) }
        if let until { if until(wc) { break } } else if wc.view.backend != nil || wc.view.openFailed { break }
    }
    return (wc, CACurrentMediaTime() - t0, seen)
}
func close(_ wc: PlayerWindowController) { wc.window!.orderOut(nil); if let p = wc.view.webPage { WebCache.windowClosed(p) }; wc.view.teardown(); spin(0.3) }
func backendName(_ wc: PlayerWindowController) -> String { wc.view.backend.map { "\(type(of: $0))" } ?? "none" }

print("1. MP4 on a server that ignores Range, no yt-dlp: downloaded and played from disk")
var (wc, t, seen) = open(nr + "clip.mp4")
print("   \(String(format: "%.1f", t)) s, \(backendName(wc)), statuses \(seen)")
check(wc.view.backend != nil && !wc.view.openFailed, "plays")
check(t < 8, "well under AVFoundation's 19 s stall")
check(backendName(wc) != "AVPlayerPlayback", "through FFWD's own player (a local file)")
check(seen.contains { $0.hasPrefix("This site doesn't allow streaming") }, "said it is downloading")
check(cacheFiles().contains("video.mp4"), "kept in the web cache")
close(wc)

print("2. The same address again: plays from the cache at once, no download")
(wc, t, seen) = open(nr + "clip.mp4")
print("   \(String(format: "%.1f", t)) s, statuses \(seen)")
check(wc.view.backend != nil && t < 3 && !seen.contains { $0.hasPrefix("This site") }, "from the cache")
close(wc)
try? FileManager.default.removeItem(at: WebCache.root)

print("3. Web cache switched off: still downloads (the only way to play), and the file goes when the window closes")
WebCache.enabled = false
(wc, t, seen) = open(nr + "clip.mp4")
check(wc.view.backend != nil && !wc.view.openFailed, "plays (\(String(format: "%.1f", t)) s)")
close(wc); spin(0.3)
check(!cacheFiles().contains("video.mp4"), "nothing left after closing (\(cacheFiles()))")
WebCache.enabled = true

print("4. MP4 on a server that answers Range: streamed as before, nothing downloaded")
(wc, t, seen) = open(rg + "clip.mp4")
print("   \(String(format: "%.1f", t)) s, \(backendName(wc)), statuses \(seen)")
check(backendName(wc) == "AVPlayerPlayback", "streams through AVPlayer")
check(!seen.contains { $0.hasPrefix("This site") } && cacheFiles().isEmpty, "no download")
close(wc)

print("5. HLS on the server that ignores Range: still streamed")
(wc, t, seen) = open(nr + "hls/index.m3u8")
print("   \(String(format: "%.1f", t)) s, \(backendName(wc)), statuses \(seen)")
check(backendName(wc) == "AVPlayerPlayback" && cacheFiles().isEmpty, "streams, nothing downloaded")
close(wc)

print("6. An HTML page there: not downloaded, goes the yt-dlp way (none here)")
(wc, t, seen) = open(nr + "page.html")
print("   \(String(format: "%.1f", t)) s, statuses \(seen)")
check(wc.view.openFailed && seen.contains { $0.contains("yt-dlp") } && cacheFiles().isEmpty, "asks for yt-dlp, nothing downloaded")
close(wc)

print("7. Too big for the limit (1.2 GB, limit 1 GB): refused at once with a reason")
(wc, t, seen) = open(nr + "big.mp4")
print("   \(String(format: "%.1f", t)) s, statuses \(seen)")
check(wc.view.openFailed && seen.contains { $0.hasPrefix("This video is too big") } && t < 3, "refused")
check(cacheFiles().isEmpty, "nothing on disk")
close(wc)

print("8. A file yt-dlp hands back unchanged (clip.bin: not recognisable as MP4 up front): downloaded without a second AVFoundation wait")
YTDLP.executableOverride = standIn
(wc, t, seen) = open(nr + "clip.bin", limit: 40)
print("   \(String(format: "%.1f", t)) s, \(backendName(wc)), title \(wc.view.title), statuses \(seen)")
check(wc.view.backend != nil && cacheFiles().contains("video.mp4"), "plays from disk")
close(wc); YTDLP.executableOverride = "/nonexistent"
try? FileManager.default.removeItem(at: WebCache.root)

print("9. Slow server: progress shown; closing the window mid-download stops it and leaves nothing")
(wc, t, seen) = open(sl + "clip.mp4", limit: 2.5, until: { _ in false })
print("   statuses \(seen)")
check(seen.contains { $0.range(of: #"\d+ %$"#, options: .regularExpression) != nil }, "a percentage")
close(wc); spin(1.5)
check(cacheFiles().isEmpty, "nothing left (\(cacheFiles()))")

print("10. Slow server to the end: plays")
(wc, t, seen) = open(sl + "clip.mp4", limit: 15)
print("   \(String(format: "%.1f", t)) s, statuses \(seen.count) (last \(seen.last ?? "-"))")
check(wc.view.backend != nil, "plays after the download")
close(wc)

// Browser handoffs (Chrome, Edge, Firefox and Safari all send these two forms): the bare address at time 0 (case 1), and
// ffwd://open?url=…&t=… above 0, whose time must hold across the download as it does for a stream.
for (name, base) in [("ignores Range, downloaded", nr), ("answers Range, streamed", rg)] {
    print("11. ffwd://open?url=…&t=7.5 on the server that \(name): starts at 7.5 s")
    try? FileManager.default.removeItem(at: WebCache.root)
    var c = URLComponents(string: "ffwd://open")!; c.queryItems = [URLQueryItem(name: "url", value: base + "clip.mp4?x=1&y=2"), URLQueryItem(name: "t", value: "7.5"), URLQueryItem(name: "r", value: "1.5")]
    guard let w = AppDelegate.handoff(c.url!) else { check(false, "handoff parsed"); continue }
    check(w.absoluteString == base + "clip.mp4?x=1&y=2" && PlayerView.handoffStart[w] == 7.5, "handoff parsed (\(w.absoluteString))")
    (wc, t, seen) = open(w.absoluteString)
    spin(0.8)
    let at = wc.view.reopenState.at
    print("   \(String(format: "%.1f", t)) s, \(backendName(wc)), at \(String(format: "%.2f", at)) s, statuses \(seen)")
    check(wc.view.backend != nil && at >= 7.4 && at < 9.5, "plays from 7.5 s")
    check(PlayerView.handoffStart[w] == nil, "handoff time taken")
    check(PlayerView.handoffRate[w] == nil && UserDefaults.standard.float(forKey: "rate") == 1.5, "plays at the browser's speed, 1.5×")
    UserDefaults.standard.removeObject(forKey: "rate")
    close(wc)
}

print("away from the mouse's screen: \(cameOnScreen == 0)")
print(fails == 0 ? "PASS" : "FAIL \(fails)"); exit(fails == 0 ? 0 : 1)

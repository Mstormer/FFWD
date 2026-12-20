import Foundation
import AppKit
// remotethumbtest http://…/file.mkv cache-dir : hover pictures from what a stream fetched (loaded time yes, far time no),
// then the Web videos settings: a partly played stream is kept as partial, a whole one becomes a saved video that
// WebCache.hit plays from disk, and "While the window is open" (keepDays 0) leaves nothing.
let url = URL(string: CommandLine.arguments[1])!
WebCache.rootOverride = URL(fileURLWithPath: CommandLine.arguments[2])
try? FileManager.default.removeItem(at: WebCache.rootOverride!)
WebCache.enabled = true; WebCache.keepDays = 7; WebCache.limitGB = 10
var fails = 0
func check(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "FAIL ") + what); if !ok { fails += 1 } }
func pump(_ s: Double) { RunLoop.main.run(until: Date() + s) }

func play(upTo secs: Double) {
    autoreleasepool {
        guard let v = FFVideo(url: url) else { check(false, "open"); return }
        while let (_, pts, _) = v.next(), pts < v.demux.startSeconds + secs {}
        if secs < 10 {
            let th = FFThumbnailer(url: FFOpen.cachedOnly(url))
            func ask(_ t: Double) -> Bool {
                var got = false
                th.request(seconds: t) { _, _ in got = true }
                let end = Date() + 5
                while Date() < end, !got { pump(0.05) }
                return got
            }
            check(ask(1.5), "hover picture where loaded")
            check(!ask(v.demux.duration - 1), "no hover picture where nothing was fetched")
            pump(5)                                   // the thumbnailer lets its reader go when idle
        }
    }
    pump(0.5)
}
play(upTo: 4)
var e = WebCache.entry(WebCache.folder(url))
check(e?.partial == true && (e?.bytes ?? 0) > 0, "partly played stream kept as partial (\(e?.bytes ?? 0) bytes)")
check(WebCache.hit(url) == nil, "a partial stream is not played from disk")
play(upTo: 1e9)
e = WebCache.entry(WebCache.folder(url))
check(e?.partial != true && e?.file?.hasPrefix("video.") == true, "whole stream became a saved video (\(e?.file ?? "-"))")
check(WebCache.hit(url) != nil, "the saved video opens from disk")
try? FileManager.default.removeItem(at: WebCache.rootOverride!)
WebCache.keepDays = 0
play(upTo: 4)
check(!FileManager.default.fileExists(atPath: WebCache.folder(url).path), "While the window is open: nothing left after close")
print(fails == 0 ? "ALL OK" : "failures: \(fails)"); exit(fails == 0 ? 0 : 1)

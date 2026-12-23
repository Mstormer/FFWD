// pagetest base-url: a browser hands over a stream with the page it came from. The stream plays; the video is known by its page.
import AppKit
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true; PlayerView.noSystemUI = true
let base = CommandLine.arguments[1], page = URL(string: base + "page-7")!, stream = URL(string: base + "clip.mp4?expires=1")!
var failed = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { failed += 1 } }
var c = URLComponents(string: "ffwd://open")!
c.queryItems = [URLQueryItem(name: "url", value: stream.absoluteString), URLQueryItem(name: "t", value: "7.5"), URLQueryItem(name: "page", value: page.absoluteString), URLQueryItem(name: "title", value: "My video")]
let w = AppDelegate.handoff(c.url!)
check(w == page, "the video is the page")
let wc = PlayerWindowController(url: w!), observers = adopt(wc.window!)
var waited = 0.0
while wc.view.backend == nil && !wc.view.openFailed && waited < 20 { spin(0.1); waited += 0.1 }
spin(2.5)
check(wc.view.backend != nil && !wc.view.openFailed, "it plays")
check(wc.view.mediaURL == stream, "from the stream, under the page's address")
check(abs((wc.view.backend?.currentSeconds ?? 0) - 10) < 2, "from where the browser was: \(wc.view.backend?.currentSeconds ?? -1)")
check(wc.window!.title == "My video", "title \(wc.window!.title)")
c.queryItems?.removeAll { $0.name == "page" }
check(AppDelegate.handoff(c.url!) == stream, "without a page, as before")
for (i, typed) in CommandLine.arguments.dropFirst(2).enumerated() {             // pasted addresses, over the network
    let c = PlayerWindowController(url: URL(string: typed)!), o = adopt(c.window!)
    var w = 0.0
    while c.view.backend == nil && !c.view.openFailed && w < 45 { spin(0.1); w += 0.1 }
    spin(4)
    print("     link \(i): \(c.view.backend != nil && !c.view.openFailed ? "plays, at \(String(format: "%.1f", c.view.backend!.currentSeconds)) of \(Int(c.view.duration)) s" : "does not open"), title \(c.window!.title.prefix(40))")
    print("     link \(i) detail: backend \(c.view.backend.map { String(describing: type(of: $0)) } ?? "none"), failed \(c.view.openFailed), media \(c.view.mediaURL?.host ?? "-"), said \(c.view.statusTextForTest)")
    c.view.teardown(); o.forEach { NotificationCenter.default.removeObserver($0) }
}
wc.view.teardown(); observers.forEach { NotificationCenter.default.removeObserver($0) }
print("failures:", failed); exit(failed > 0 ? 1 : 0)

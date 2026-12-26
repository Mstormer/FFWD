import AppKit
import Quartz
// Finder's own panel (QLPreviewPanel), parked unseen, stepped forward and back through the files as the arrow keys do.
// Unlike QLPreviewView (Bench/qltest) it prepares neighbours ahead and keeps earlier previews. Build with Bench/build-harness.sh
// qlpanel; set testMuted in com.amplifyinteractions.ffwd.preview first (and delete it after) so nothing is heard. Which preview
// plays shows in the extension's log, and in its process's state.
final class Source: NSObject, QLPreviewPanelDataSource {
    let urls: [URL] = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! { urls[index] as NSURL }
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let src = Source(), p = QLPreviewPanel.shared()!
p.hidesOnDeactivate = false
p.alphaValue = 0
p.dataSource = src
p.setFrame(NSRect(x: 0, y: 0, width: 480, height: 300), display: false)
testWindow = p
p.setFrameOrigin(parkOrigin(p))
p.orderBack(nil)
p.reloadData()
for i in (src.urls.count > 2 ? [0, 1, 2, 1, 0] : Array(src.urls.indices)) {
    p.currentPreviewItemIndex = i
    NSLog("STEP %d visible=%d", i, p.isVisible ? 1 : 0)
    let end = Date().addingTimeInterval(5)
    while Date() < end { p.alphaValue = 0; spin(0.05) }
}
// QL_RESIZE: the panel resized and moved while the last file plays, which must not pause it.
if ProcessInfo.processInfo.environment["QL_RESIZE"] != nil {
    for r in [NSRect(x: 0, y: 0, width: 700, height: 460), NSRect(x: 40, y: 30, width: 700, height: 460), NSRect(x: 40, y: 30, width: 400, height: 280), NSRect(x: 0, y: 0, width: 480, height: 300)] {
        p.setFrame(NSRect(origin: p.frame.origin, size: r.size), display: true); p.setFrameOrigin(parkOrigin(p))
        NSLog("RESIZE %@", NSStringFromRect(p.frame))
        let end = Date().addingTimeInterval(3)
        while Date() < end { p.alphaValue = 0; spin(0.05) }
    }
}
NSLog("CLOSE")
p.close()
spin(2)

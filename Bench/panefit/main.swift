import AppKit
import ScreenCaptureKit
// Settings pages must be as tall as their content: prints each page's scrolling height against where its last control ends,
// and saves a picture of each page (and of its bottom when it scrolls).   Bench/build-harness.sh panefit && Bench/panefit/panefit out-dir
NSApplication.shared.setActivationPolicy(.prohibited)
let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
func save(_ w: NSWindow, _ name: String) {
    // PANEFIT_DRAW: the window draws itself (screen capture can hang when macOS doesn't answer)
    if ProcessInfo.processInfo.environment["PANEFIT_DRAW"] != nil, let v = w.contentView, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
        v.cacheDisplay(in: v.bounds, to: r); try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(out)/\(name).png")); return
    }
    let cfg = SCStreamConfiguration(); cfg.width = Int(w.frame.width * 2); cfg.height = Int(w.frame.height * 2)
    guard let img = capture(w, cfg) else { print("FAIL no capture \(name)"); return }
    try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(out)/\(name).png"))
}
func scrolls(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap(scrolls) }
/// The lowest edge of anything drawn in the page (labels, buttons, boxes' own rows), in the document's coordinates.
func lowest(_ v: NSView, in doc: NSView) -> CGFloat {
    var m: CGFloat = 0
    for s in v.subviews where !s.isHidden {
        if s is NSControl || s is NSImageView { m = max(m, doc.convert(s.bounds, from: s).maxY) }
        // a box that draws its own picture (the subtitle preview's frame of film) ends where the box ends, not at the text inside it
        if s.layer?.sublayers?.contains(where: { $0 is CAGradientLayer }) == true { m = max(m, doc.convert(s.bounds, from: s).maxY) }
        m = max(m, lowest(s, in: doc))
    }
    return m
}
if ProcessInfo.processInfo.environment["PANEFIT_OS"] != nil { OpenSubtitles.keyOverride = "panefit" }   // shows Settings › Subtitles › Online subtitles
let sw = SettingsWindowController.shared
sw.window!.appearance = NSAppearance(named: ProcessInfo.processInfo.environment["PANEFIT_LIGHT"] == nil ? .darkAqua : .aqua)
_ = adopt(sw.window!)
sw.showWindow(nil); spin(0.5)
var bad = 0
for (t, n) in [(0, "general"), (2, "subtitles"), (3, "addons"), (4, "appearance")] {
    sw.select(tab: t); spin(0.8)
    guard let sv = scrolls(sw.window!.contentView!).first(where: { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor && $0.documentView is FlippedView }), let doc = sv.documentView else { print("\(n): no page"); continue }
    let h = doc.frame.height, end = lowest(doc, in: doc), view = sv.contentSize.height
    let ok = h - end <= 40 && h - end >= 0
    if !ok { bad += 1 }
    print("\(n): page \(Int(h)) pt, last control ends at \(Int(end)), visible \(Int(view)), scrolls \(h > view + 1) \(ok ? "ok" : "FAIL: \(Int(h - end)) pt empty")")
    save(sw.window!, n)
    if h > view * 2 { doc.scroll(NSPoint(x: 0, y: view * 0.6)); spin(0.4); save(sw.window!, n + "-mid"); doc.scroll(.zero) }
    if h > view + 1 { doc.scroll(NSPoint(x: 0, y: h - view)); spin(0.4); save(sw.window!, n + "-bottom"); doc.scroll(.zero) }
}
// ← and → switch pages when nothing in the page takes them, and stop at the ends; a text field keeps its arrows
func arrow(_ right: Bool) {
    let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: sw.window!.windowNumber, context: nil,
                             characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: right ? 124 : 123)!
    sw.window!.sendEvent(e); spin(0.3)
}
sw.select(tab: 0); spin(0.3); sw.window!.makeFirstResponder(nil)
arrow(false); let atStart = sw.pageForTest
var seen = [Int](); for _ in 0..<5 { arrow(true); seen.append(sw.pageForTest) }
arrow(false); let back = sw.pageForTest
sw.select(tab: 1); spin(0.5)
func findField(_ v: NSView) -> NSSearchField? { (v as? NSSearchField) ?? v.subviews.lazy.compactMap(findField).first }
let field = sw.window!.contentView!.superview.flatMap(findField) ?? (sw.window!.toolbar?.items ?? []).lazy.compactMap { ($0 as? NSSearchToolbarItem)?.searchField ?? $0.view.flatMap(findField) }.first
var inField = -1
if let field { sw.window!.makeFirstResponder(field); arrow(true); inField = sw.pageForTest }
let okArrows = atStart == 0 && seen == [1, 2, 3, 4, 4] && back == 3 && (field == nil || inField == 1)
print("arrow keys: ← at the first page stays \(atStart == 0), → five times \(seen), ← then \(back), in the search field stays on Shortcuts \(field == nil ? "no field found" : String(inField == 1))  \(okArrows && field != nil ? "ok" : "FAIL")")
if !(okArrows && field != nil) { bad += 1 }
sw.window!.makeFirstResponder(nil)
// ↑ ↓ (and Page Up/Down, Home, End) scroll the page shown and stop at its ends; in the Shortcuts search field ↑ ↓ scroll the list
func press(_ code: UInt16, _ wait: Double = 0.35) {
    let chars = code == 125 ? "\u{F701}" : code == 126 ? "\u{F700}" : ""          // the text system reads the character, not the code
    sw.window!.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: sw.window!.windowNumber, context: nil,
                                          characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!); spin(wait)
}
for t in [0, 1] {
    sw.select(tab: t); spin(1.5); sw.window!.makeFirstResponder(nil); press(115)
    let top = sw.scrollYForTest; press(126); let stays = sw.scrollYForTest
    press(125); let one = sw.scrollYForTest
    press(125, 0.02); press(125, 0.02); press(125); let held = sw.scrollYForTest       // quick repeats add up
    press(126); let up = sw.scrollYForTest
    press(119); let end = sw.scrollYForTest; press(125); let past = sw.scrollYForTest
    press(116); let pageUp = sw.scrollYForTest; press(115); let home = sw.scrollYForTest
    var viaField = true
    if t == 1, let field { sw.window!.makeFirstResponder(field); press(125); viaField = sw.scrollYForTest > home; sw.window!.makeFirstResponder(nil); press(115) }
    let ok = top == stays && one == top + 48 && held == top + 192 && up == top + 144 && end > held && past == end && pageUp < end && home == top && sw.pageForTest == t && viaField
    print("up/down keys on page \(t): top \(top), one \(one), held \(held), up \(up), end \(end), past \(past), page up \(pageUp), home \(home), search field \(viaField)  \(ok ? "ok" : "FAIL")")
    if !ok { bad += 1 }
}
// the cache limit: a typed size is listed and chosen, out-of-range sizes are pulled in, and the old limit is put back
WebCache.rootOverride = FileManager.default.temporaryDirectory.appendingPathComponent("ffwd-panefit-cache")
let g = GeneralPane(); _ = g.view
let was = WebCache.limitGB
g.setLimit(25); let a = g.limitTitlesForTest, okA = WebCache.limitGB == 25 && a.contains("25 GB") && a.last == L("Other…")
g.setLimit(5000); let okB = WebCache.limitGB == 1000
g.setLimit(2); let okC = !g.limitTitlesForTest.contains("25 GB") && WebCache.limitGB == 2
WebCache.limitGB = was
print("cache limit: typed size listed \(okA), capped at 1000 \(okB), preset again \(okC)  \(a)")
if !(okA && okB && okC) { bad += 1 }
// Save Video As…: a saved web video moves out of the cache; one a window still plays stays until that window closes
let fm = FileManager.default, page = URL(string: "https://www.youtube.com/watch?v=panefit1")!, dir = WebCache.folder(page)
try? fm.removeItem(at: WebCache.root)
try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
try! Data(repeating: 7, count: 5000).write(to: dir.appendingPathComponent("video.mp4"))
try! JSONEncoder().encode(WebCache.Entry(page: page.absoluteString, title: "A/B: test.", bytes: 5000, added: Date(), used: Date())).write(to: dir.appendingPathComponent("info.json"))
let outDir = fm.temporaryDirectory.appendingPathComponent("ffwd-panefit-out"); try? fm.removeItem(at: outDir); try! fm.createDirectory(at: outDir, withIntermediateDirectories: true)
let name = WebCache.fileName(WebCache.saved(page)?.title ?? ""), dest = outDir.appendingPathComponent(name + ".mp4")
try! Data(repeating: 1, count: 3).write(to: dest)                        // an older file the Save panel agreed to replace
let s1: Bool = MainActor.assumeIsolated { (try? WebCache.moveOut(page, to: dest, playing: true)) != nil }
let kept = fm.fileExists(atPath: dir.appendingPathComponent("video.mp4").path), size1 = (try? Data(contentsOf: dest).count) ?? 0
WebCache.windowClosed(page); spin(0.2)
let goneAfterClose = !fm.fileExists(atPath: dir.path)
let s2: Bool = MainActor.assumeIsolated { (try? WebCache.moveOut(page, to: dest, playing: false)) != nil }   // nothing left to save: must fail and leave dest alone
let leftovers = ((try? fm.contentsOfDirectory(atPath: outDir.path)) ?? []).filter { $0.hasPrefix(".ffwd-") }
let okSave = name == "A B  test" && s1 && kept && size1 == 5000 && goneAfterClose && !s2 && (try? Data(contentsOf: dest).count) == 5000 && leftovers.isEmpty
print("save video: name \"\(name)\", saved \(s1) (\(size1) bytes), cache kept while playing \(kept), gone after close \(goneAfterClose), second save refused \(!s2), no leftovers \(leftovers.isEmpty)  \(okSave ? "ok" : "FAIL")")
if !okSave { bad += 1 }
exit(bad == 0 ? 0 : 1)

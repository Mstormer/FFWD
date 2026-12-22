import AppKit
// The info panel: a click on a row shows only that row, on a heading only that section, the same click again everything;
// unpin (the info hidden) shows everything; a pinned Frame row keeps updating. Clicks are mouse-down events handed straight
// to the panel's text (nothing goes through the real mouse). The window is never shown.
//   Bench/build-harness.sh infoclicktest && CFFIXED_USER_HOME=<scratch> Bench/infoclicktest/infoclicktest out-dir [clip]
NSApplication.shared.setActivationPolicy(.prohibited)
let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : NSTemporaryDirectory() + "infoclicktest")
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
var failed = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok   " : "FAIL ", what); if !ok { failed += 1 } }
func pause(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

for k in ["infoShown", "infoPinned", "infoRow"] { UserDefaults.standard.removeObject(forKey: k) }   // every run starts from a fresh panel
var info = MediaInfo()
info.sections = [MediaInfo.Section(title: "File", rows: [("Name", "Night Ferry 2019 1080p.mkv"), ("Size", "4.21 GB"), ("Duration", "1:42:07")]),
                 MediaInfo.Section(title: "Video", rows: [("Codec", "HEVC Main 10"), ("Size", "1920 × 1080"), ("Frame rate", "23.976 fps")]),
                 MediaInfo.Section(title: "Audio", rows: [("Codec", "AAC LC"), ("Channels", "5.1")])]
let w = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 400, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
w.appearance = NSAppearance(named: .darkAqua)
let host = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 400)); w.contentView = host
let p = InfoPanel(frame: .zero); host.addSubview(p)
p.isHidden = false
func place() { p.frame = NSRect(x: 20, y: 380 - min(p.fittingHeight, 360), width: InfoPanel.width, height: min(p.fittingHeight, 360)); p.layoutSubtreeIfNeeded() }
func render(_ name: String) {
    place(); host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
    let r = host.bitmapImageRepForCachingDisplay(in: host.bounds)!; host.cacheDisplay(in: host.bounds, to: r)
    try? r.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(name + ".png"))
}
let tv = p.textForTest as! NSTextView
var shown: String { tv.string }
/// A mouse-down on the `nth` occurrence of `s` in the drawn text, at that text's middle.
func click(_ s: String, nth: Int = 0) {
    while p.slidingForTest { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    place()
    let ns = shown as NSString
    var r = ns.range(of: s); for _ in 0..<nth { r = ns.range(of: s, range: NSRange(location: r.location + 1, length: ns.length - r.location - 1)) }
    guard r.location != NSNotFound, let lm = tv.layoutManager, let tc = tv.textContainer else { check(false, "\"\(s)\" is on the panel to click"); return }
    let g = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: r, actualCharacterRange: nil), in: tc)
    let at = tv.convert(NSPoint(x: g.midX, y: g.midY), to: nil)
    let e = NSEvent.mouseEvent(with: .leftMouseDown, location: at, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    check(host.hitTest(host.convert(at, from: nil)) === tv, "a click on \"\(s)\" lands on the text")
    tv.mouseDown(with: e)
}

p.show(info); render("1-all")
let fullH = p.fittingHeight
check(shown.contains("File") && shown.contains("Audio") && shown.contains("Frame rate"), "everything shows at first")

click("Frame rate"); render("2-frame-rate")
check(shown == "Frame rate\t23.976 fps", "a row click shows only that row, no heading (\(shown.debugDescription))")
check(p.fittingHeight < fullH / 2, "and the panel gets shorter (\(Int(p.fittingHeight)) of \(Int(fullH)) pt)")
check(p.pinnedForTest?.section == "Video" && p.pinnedForTest?.key == "Frame rate", "Video › Frame rate is pinned")

check(p.fittingWidth < 200, "and narrows to its text, no empty column (\(Int(p.fittingWidth)) pt)")
click("Frame rate"); render("3-again")
check(shown.contains("File") && shown.contains("Channels") && p.pinnedForTest == nil, "the same click again shows everything")

click("Codec", nth: 1)                                       // Audio › Codec, not Video › Codec
check(shown == "Codec\tAAC LC" && p.pinnedForTest?.section == "Audio", "the same name in another section pins that one (\(shown.debugDescription))")
click("Codec")                                               // back to everything
click("Audio"); render("4-audio-section")
check(shown == "Audio\nCodec\tAAC LC\nChannels\t5.1", "a heading click shows that whole section (\(shown.debugDescription))")
click("Audio")
check(p.pinnedForTest == nil && shown.contains("File"), "the heading again shows everything")

p.setFrame("Frame 1 234 of 146 900")
click("Frame 1 234"); render("5-frame")
check(shown == "Frame\tFrame 1 234 of 146 900", "the Frame row can be pinned, with its label (\(shown.debugDescription))")
p.setFrame("Frame 1 235 of 146 900")
check(shown == "Frame\tFrame 1 235 of 146 900", "and keeps updating while pinned")

click("Frame 1 235"); click("Size")                          // File › Size pinned
var other = info; other.sections.removeFirst()              // a file without a File section
p.show(other)
check(p.pinnedForTest == nil && shown.contains("Video"), "a pin the shown info doesn't have shows everything")

p.show(info); click("Name"); render("7-name")
check(shown == "Night Ferry 2019 1080p.mkv", "the file name shows alone (\(shown.debugDescription))")
click("Night Ferry")
click("Channels"); p.unpin(); render("6-unpinned")
check(p.pinnedForTest == nil && shown.contains("Video") && shown.contains("Channels"), "unpin() shows everything")
// remembered (owner 2026-12-21): the row a click picks is what the next panel starts with; clicking it again forgets it
p.show(info); click("Channels")
do { let q = InfoPanel(frame: .zero); check(q.pinnedForTest?.key == "Channels" && InfoMemory.row?.section == "Audio", "a new panel (next video, next launch) starts on the picked row") }
click("Channels")
do { let q = InfoPanel(frame: .zero); check(q.pinnedForTest == nil && InfoMemory.row == nil, "clicking the row again: the next panel shows everything") }
check(tv.isSelectable == false && tv.isEditable == false, "the text can't be selected, so no field editor swaps in on a click")
// in a real, parked, muted player: the pinned panel in the corner, as far from the top as from the right
if CommandLine.arguments.count > 2 {
    PlayerView.startMuted = true
    let wc = PlayerWindowController(url: URL(fileURLWithPath: CommandLine.arguments[2])); let pw = wc.window!
    let obs = adopt(pw)
    var waited = 0.0; while wc.view.backend == nil && waited < 20 { spin(0.1); waited += 0.1 }
    wc.view.togglePlay(); wc.view.toggleInfo(nil)
    let ip = wc.view.infoPanelForTest
    waited = 0; while !(ip.textForTest as! NSTextView).string.contains("Name") && waited < 10 { spin(0.1); waited += 0.1 }
    let full = ip.frame
    ip.clickForTest(line: CommandLine.arguments[2].split(separator: "/").last.map(String.init) ?? "")
    spin(0.6)
    let b = wc.view.bounds, f = ip.frame
    let right = b.maxX - f.maxX, top = b.maxY - f.maxY
    check((ip.textForTest as! NSTextView).string == (CommandLine.arguments[2] as NSString).lastPathComponent, "the player's panel shows the file name alone")
    check(ip.compact && f.height == 24 && right == 0 && top == 0, "a 24 pt pill flush in the corner (no window buttons here): \(f.height) tall, \(right) pt from the right, \(top) pt from the top (was \(b.maxY - full.maxY) from the top)")
    check(f.width < full.width, "and narrower (\(Int(f.width)) of \(Int(full.width)) pt)")
    for (v, name) in [(wc.view as NSView, "8-player-pinned")] {
        let r = v.bitmapImageRepForCachingDisplay(in: v.bounds)!; v.cacheDisplay(in: v.bounds, to: r)
        try? r.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(name + ".png"))
    }
    ip.clickForTest(line: (CommandLine.arguments[2] as NSString).lastPathComponent); spin(0.6)
    check(abs(ip.frame.maxY - full.maxY) < 0.5 && ip.frame.width == full.width, "clicked again: back where and as it was")
    // every row in turn, as a user clicks down the list: scrolled down first, as a long list can be
    let rows = (ip.textForTest as! NSTextView).string.split(separator: "\n").compactMap { l -> String? in let p = l.split(separator: "\t"); return p.count == 2 ? String(p[0]) : nil }
    var bad: [String] = []
    for r in rows {
        let tv = ip.textForTest as! NSTextView
        if let sv = tv.enclosingScrollView { sv.contentView.scroll(to: NSPoint(x: 0, y: 40)) }
        guard let at = tv.string.range(of: r + "\t") else { continue }
        ip.clickForTest(line: String(tv.string[at]))
        spin(0.5)
        let st = ip.scrollForTest, shown = tv.string
        if st.offset != 0 || st.scroller || !(shown.hasPrefix(r) || r == "Name") || ip.frame.height != 24 { bad.append("\(r): offset \(st.offset), scroller \(st.scroller), height \(ip.frame.height), \(shown.debugDescription)") }
        let rep = wc.view.bitmapImageRepForCachingDisplay(in: wc.view.bounds)!; wc.view.cacheDisplay(in: wc.view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("9-\(r.replacingOccurrences(of: "/", with: "-")).png"))
        ip.clickForTest(line: String(tv.string.prefix(min(tv.string.count, 6)))); spin(0.5)
    }
    check(bad.isEmpty && !rows.isEmpty, "each of \(rows.count) rows pinned shows whole in a 24 pt pill, with no scroller\(bad.isEmpty ? "" : ": " + bad.joined(separator: "; "))")

    // clicks routed as AppKit routes them (hit test, then that view's mouseDown), in the margins and on the text:
    // each pins or unpins and none pauses the video (owner, 2026-12-15: "occasionally clicking it pauses the video")
    if !wc.view.isPlayingNow { wc.view.togglePlay(); spin(0.3) }
    func press(_ p: NSPoint) {
        let w = wc.view.window!, at = ip.convert(p, to: nil)
        guard let hit = w.contentView?.hitTest(at) else { return }
        for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let e = NSEvent.mouseEvent(with: t, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            if t == .leftMouseDown { hit.mouseDown(with: e) } else { hit.mouseUp(with: e) }
        }
    }
    var paused = 0, pinned = 0
    for p in [NSPoint(x: 3, y: ip.bounds.height - 3), NSPoint(x: ip.bounds.width - 4, y: ip.bounds.midY), NSPoint(x: ip.bounds.midX, y: 4), NSPoint(x: 40, y: ip.bounds.height - 30)] {
        let before = ip.pinnedForTest != nil
        press(p); spin(NSEvent.doubleClickInterval + 0.4)
        if !wc.view.isPlayingNow { paused += 1; wc.view.togglePlay(); spin(0.3) }
        if (ip.pinnedForTest != nil) != before { pinned += 1 } else { print("      press at \(p) in \(ip.bounds.size) (hit \(type(of: wc.view.window!.contentView!.hitTest(ip.convert(p, to: nil))!))) changed nothing") }
        if ip.pinnedForTest != nil { ip.unpin(); wc.view.needsLayout = true; spin(0.5) }
    }
    check(paused == 0 && pinned == 4, "clicks in the margins and on the text pin, and never pause the video (\(pinned) of 4 pinned, \(paused) paused)")
    // the slide: sampled every 8 ms, the frame moves in small steps one way, and the backing always fills the panel
    let rows2 = (ip.textForTest as! NSTextView).string
    if let r = rows2.range(of: "Codec\t") {
        ip.clickForTest(line: String(rows2[r]))
        var frames: [NSRect] = [], fills = true
        let t0 = Date()
        while Date().timeIntervalSince(t0) < 0.5 { frames.append(ip.frame); if let e = ip.subviews.first, e.frame != ip.bounds { fills = false }; RunLoop.main.run(until: Date().addingTimeInterval(0.008)) }
        let steps = zip(frames, frames.dropFirst()).map { max(abs($1.minX - $0.minX), abs($1.maxY - $0.maxY), abs($1.width - $0.width), abs($1.height - $0.height)) }
        let moving = steps.filter { $0 > 0 }.count, big = steps.max() ?? 0
        let ys = frames.map(\.maxY), ws = frames.map(\.width)
        let oneWay = zip(ys, ys.dropFirst()).allSatisfy { $1 >= $0 } && zip(ws, ws.dropFirst()).allSatisfy { $1 <= $0 }
        check(moving >= 8 && big < 100 && oneWay && fills && !ip.slidingForTest, "the slide runs in \(moving) steps, at most \(Int(big)) pt each, one way, the backing filling the panel (\(fills)), and ends (\(!ip.slidingForTest))")
        ip.unpin(); spin(0.5)
    }
    // ⌥-clicks pick several rows; letting ⌥ go shows just those, compact (owner 2026-12-21)
    do {
        let tv = ip.textForTest as! NSTextView
        InfoPanel.testingOption = true; InfoPanel.testing = true
        for k in ["Codec\t", "Duration\t"] { if let r = tv.string.range(of: k) { ip.clickForTest(line: String(tv.string[r])) } }
        let still = !ip.isPinnedRow && tv.string.contains("\n\n")
        InfoPanel.testingOption = false; ip.optionUpForTest(); spin(0.6)
        let lines = tv.string.components(separatedBy: "\n")
        let f = ip.convert(ip.bounds, to: wc.view), vb = wc.view.bounds
        check(still && ip.isPinnedRow && ip.compact && lines.count == 2 && abs(vb.maxX - f.maxX) < 0.5 && abs(vb.maxY - f.maxY) < 0.5 && f.height < 50,
              "⌥-picked rows: the list stays while ⌥ is down (\(still)), then the two rows show compact in the corner (\(lines), \(f))")
        if let v = pw.contentView { let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!; v.cacheDisplay(in: v.bounds, to: rep); try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("picked.png")) }
        ip.unpin(); InfoPanel.testing = false; wc.view.needsLayout = true; spin(0.5)
    }
    // Picture in Picture is the player as usual (owner 2026-12-21): only the touch button is added; a pinned row sits where it
    // does in any window, 12 pt from the top and right
    PlayerWindowController.pipPlace = { w, r in NSRect(origin: w.frame.origin, size: r.size) }
    wc.togglePiP(); spin(1.0)
    if let c = wc.pipButtons {
        let b = c.lockButton.frame, cb = c.bounds
        check(b.size == NSSize(width: 24, height: 24) && b.minX == 8 && cb.maxY - b.maxY == 8, "PiP: the touch button, 24 pt, 8 pt in at the top left of a window without buttons (\(b))")
        let tv = ip.textForTest as! NSTextView
        if let r = tv.string.range(of: "Container\t") { ip.clickForTest(line: String(tv.string[r])); spin(0.6) }
        let f = ip.convert(ip.bounds, to: wc.view), vb = wc.view.bounds
        check(ip.compact && abs(vb.maxX - f.maxX) < 0.5 && abs(vb.maxY - f.maxY) < 0.5, "PiP: a pinned row is the same pill as in any window, 8 pt from the top and right (\(vb.maxX - f.maxX) / \(vb.maxY - f.maxY))")
        if let v = pw.contentView { let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!; v.cacheDisplay(in: v.bounds, to: rep); try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("pip.png")) }
        ip.unpin(); wc.view.needsLayout = true; spin(0.5)
        // a pinned section in PiP: its heading 12 pt below the panel's top, no more (owner 2026-12-21: too much space above Position)
        pw.setContentSize(NSSize(width: 290, height: 163)); spin(0.6)
        if let r = tv.string.range(of: "Position\n") { ip.clickForTest(line: String(tv.string[r])); spin(0.6) }
        let tf = tv.convert(tv.bounds, to: ip), pf = ip.convert(ip.bounds, to: wc.view)
        check(ip.bounds.maxY - tf.maxY <= 7 && tf.minY >= 0, "PiP: a pinned section starts 6 pt into the panel (text top \(ip.bounds.maxY - tf.maxY), panel \(pf), text \(tf), string \(tv.string.debugDescription))")
        if let v = pw.contentView { let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!; v.cacheDisplay(in: v.bounds, to: rep); try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("pip-section.png")) }
        ip.unpin(); wc.view.needsLayout = true; spin(0.5)
    } else { check(false, "PiP chrome present") }
    wc.togglePiP(); spin(0.6); PlayerWindowController.pipPlace = nil
    // remembered across windows (a quit and relaunch opens a new window from the same defaults): shown, pinned, row
    InfoMemory.row = nil; ip.clickForTest(line: "Duration"); wc.view.togglePinInfo(); spin(0.3)
    check(InfoMemory.shown && InfoMemory.pinned && InfoMemory.row?.key != nil, "shown, pinned and the row are saved")
    let wc2 = PlayerWindowController(url: URL(fileURLWithPath: CommandLine.arguments[2])); let obs2 = adopt(wc2.window!)
    waited = 0; while (wc2.view.backend == nil || !(wc2.view.infoPanelForTest.textForTest as! NSTextView).string.contains(":") ) && waited < 20 { spin(0.1); waited += 0.1 }
    spin(0.5)
    let ip2 = wc2.view.infoPanelForTest, s2 = (ip2.textForTest as! NSTextView).string
    check(!ip2.isHidden && ip2.isPinnedRow && !s2.contains("Video") && wc2.view.infoPinned, "a new window opens with the info shown, pinned, on that row (\(s2.debugDescription))")
    wc2.view.toggleInfo(nil); wc2.view.toggleInfo(nil); spin(0.5)
    check(ip2.isPinnedRow && !wc2.view.infoPinned, "hidden and shown again: still that row, no longer pinned")
    wc2.view.toggleInfo(nil); check(!InfoMemory.shown, "hidden: saved as hidden")
    wc2.window?.orderOut(nil); wc2.view.teardown(); obs2.forEach(NotificationCenter.default.removeObserver)
    pw.orderOut(nil); wc.view.teardown(); obs.forEach(NotificationCenter.default.removeObserver)
}
print(failed == 0 ? "ALL OK" : "\(failed) FAILED"); exit(failed == 0 ? 0 : 1)

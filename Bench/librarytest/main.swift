import AppKit
import ScreenCaptureKit
// Pictures of the Library panel (View › Library) docked at each edge of a parked, muted, paused player window, and in
// its own window (kept transparent; drawn into a bitmap). No focus, no sound, nothing on the mouse's screen.
//   librarytest out-dir media-dir clip        run with CFFIXED_USER_HOME=<scratch> so Library.json is not the user's
guard let fakeHome = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"], !fakeHome.isEmpty else {     // it adds files and rewrites Library.json
    print("librarytest: refusing to run without CFFIXED_USER_HOME=<scratch folder>: it would write the real Library.json"); exit(2)
}
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
let out = URL(fileURLWithPath: CommandLine.arguments[1]), media = URL(fileURLWithPath: CommandLine.arguments[2])
let clip = URL(fileURLWithPath: CommandLine.arguments[3])
print("library file home:", FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].path)
func all<T: NSView>(_ t: T.Type, in v: NSView) -> [T] { ((v as? T).map { [$0] } ?? []) + v.subviews.flatMap { all(t, in: $0) } }
func png(_ img: CGImage, _ name: String) {
    try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(name + ".png"))
    print("wrote", name, img.width, img.height)
}
var floatingWindow: NSWindow?
Library.windowHook = { w in w.alphaValue = 0; w.ignoresMouseEvents = true; floatingWindow = w }
var drawerWindow: NSWindow?
Library.drawerHook = { w in w.alphaValue = 0; w.ignoresMouseEvents = true; drawerWindow = w }   // beside a parked window it could reach the screen
Library.alwaysFits = true

PlayerSize.width = 1100
UserDefaults.standard.set(false, forKey: "autoplayOnOpen")      // opens paused on its first picture
let wc = PlayerWindowController(url: clip)
let win = wc.window!
let obs = adopt(win)
var waited = 0.0
while wc.view.backend == nil && waited < 20 { spin(0.1); waited += 0.1 }
spin(1.0)
if wc.view.isPlayingNow { wc.view.togglePlay() }
spin(0.5)
func shot(_ name: String) {       // the drawer is a window of its own beside the parked player: drawn into a bitmap, its place printed
    spin(0.6)
    guard let d = drawerWindow, d.isVisible, let v = d.contentView else { print("no drawer for", name); return }
    let f = win.frame, g = d.frame
    print(name, "drawer", Int(g.width), "x", Int(g.height), "left of window edge:", Int(f.minX - g.minX), "right past:", Int(g.maxX - f.maxX), "below:", Int(f.minY - g.minY), "child:", d.parent === win)
    v.layoutSubtreeIfNeeded()
    if let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) { v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(name + ".png")); print("wrote", name) }
}
let lib = Library.shared
let files = (try? FileManager.default.contentsOfDirectory(at: media, includingPropertiesForKeys: nil))?.sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
lib.move(to: .left, in: wc); spin(0.6)
shot("1-left-empty")
lib.add(files); spin(2.0)
if let a = files.first(where: { $0.lastPathComponent.hasPrefix("Lecture 01") }) { PlaybackMemory.save(a, at: 7, duration: 0) }
if let b = files.first(where: { $0.lastPathComponent.hasPrefix("Family") }) { PlaybackMemory.save(b, at: 5, duration: 0) }
let gone = files.first { $0.lastPathComponent.hasPrefix("Moved Away") }
if let gone { try? FileManager.default.moveItem(at: gone, to: out.appendingPathComponent("moved-away.tmp")) }
lib.refresh(); spin(0.8)
let table = all(NSTableView.self, in: lib.panel).first!
table.selectRowIndexes([2], byExtendingSelection: false)
table.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]; spin(0.3)
shot("2-left")
print("sheets at the edge hang from the player window:", lib.sheetHost === win)
// where the keys go: ⌘L's caret, Tab and ↓ from the search field, ↑ ↓ Tab in the list, Tab in the player
func key(_ code: UInt16, _ ch: String) -> NSEvent { NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: ch, charactersIgnoringModifiers: ch, isARepeat: false, keyCode: code)! }
let dw = lib.panel.window!, field = all(NSSearchField.self, in: lib.panel).first!
func inSearch() -> Bool { (dw.firstResponder as? NSView)?.isDescendant(of: field) == true }
print("focus: Tab in the player goes to the search field:", Library.tabIn() && inSearch())
lib.focusSearch(); print("probe: first responder in search:", type(of: dw.firstResponder as Any), "delegate set:", field.delegate === lib)
(dw.firstResponder as? NSTextView)?.keyDown(with: key(125, String(UnicodeScalar(NSDownArrowFunctionKey)!)))
print("probe: a real ↓ through the field editor reaches the list:", dw.firstResponder === table, "row", table.selectedRow)
dw.makeFirstResponder(nil); table.deselectAll(nil); lib.focusSearch()
dw.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: 0, windowNumber: dw.windowNumber, context: nil, characters: String(UnicodeScalar(NSDownArrowFunctionKey)!), charactersIgnoringModifiers: String(UnicodeScalar(NSDownArrowFunctionKey)!), isARepeat: false, keyCode: 125)!)
print("probe: a ↓ sent to the window reaches the list:", dw.firstResponder === table, "row", table.selectedRow)
dw.makeFirstResponder(nil); table.deselectAll(nil); lib.focusSearch()
print("focus: ↓ in the search field goes to the first row:", lib.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.moveDown(_:))) && dw.firstResponder === table && table.selectedRow == 0)
table.keyDown(with: key(125, String(UnicodeScalar(NSDownArrowFunctionKey)!)))
print("focus: ↓ in the list moves down a row:", table.selectedRow == 1, "and the video's time stayed:", wc.view.isPlayingNow == false)
table.keyDown(with: key(126, String(UnicodeScalar(NSUpArrowFunctionKey)!))); table.keyDown(with: key(126, String(UnicodeScalar(NSUpArrowFunctionKey)!)))
print("focus: ↑ at the top row comes round to the last:", table.selectedRow == table.numberOfRows - 1 && dw.firstResponder === table)
table.keyDown(with: key(125, String(UnicodeScalar(NSDownArrowFunctionKey)!)))
print("focus: ↓ at the last row comes round to the first:", table.selectedRow == 0)
lib.focusSearch()
Library.alwaysFits = false; lib.move(to: .left, in: wc); spin(0.8)      // no room beside a parked window: it lies inside the player
lib.focusSearch(); print("focus: inside the player the search field holds the keys from the menu bar:", lib.panel.window === win && Library.focused(in: win))
lib.focusList(); print("focus: and so does the list:", Library.focused(in: win))
lib.focusPlayer(); print("focus: and the player has them back:", !Library.focused(in: win))
Library.alwaysFits = true; lib.move(to: .left, in: wc); spin(0.8); lib.focusSearch()
print("resize: back in the drawer the panel fills it:", lib.panel.superview === lib.panel.window?.contentView && lib.panel.frame == (lib.panel.superview?.bounds ?? .zero))
_ = lib.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertTab(_:)))
print("focus: Tab in the search field hands the keys to the player:", win.firstResponder === wc.view && !inSearch())
lib.focusList(); table.keyDown(with: key(48, "\t"))
print("focus: Tab in the list hands the keys to the player:", win.firstResponder === wc.view && dw.firstResponder !== table)
table.selectRowIndexes([2], byExtendingSelection: false)
lib.move(to: .right, in: wc); spin(0.8)
shot("3-right")
lib.move(to: .bottom, in: wc); spin(0.8)
table.tableColumns.forEach { $0.isHidden = false }; table.sizeToFit(); lib.refresh(); spin(0.5)
shot("4-bottom-all-columns")
let search = all(NSSearchField.self, in: lib.panel).first!
search.stringValue = "lecture"; search.sendAction(search.action, to: search.target); spin(0.3)
shot("5-bottom-search")
search.stringValue = ""; search.sendAction(search.action, to: search.target)
// its own window: transparent on screen, drawn into a bitmap
lib.move(to: .window, in: wc); spin(0.8)
print("sheets of the separate window hang from it:", lib.sheetHost === floatingWindow)
if let w = floatingWindow, let f = w.contentView?.superview {
    w.alphaValue = 0
    f.layoutSubtreeIfNeeded(); spin(0.3)
    if let rep = f.bitmapImageRepForCachingDisplay(in: f.bounds) {
        f.cacheDisplay(in: f.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("6-separate-window.png"))
        print("wrote 6-separate-window", rep.pixelsWide, rep.pixelsHigh)
    }
} else { print("no separate window") }
let m = NSMenu(); lib.fill(m)
print("options:", m.items.map { $0.isSeparatorItem ? "—" : ($0.state == .on ? "✓ " : "") + $0.title })
if let gone { try? FileManager.default.moveItem(at: out.appendingPathComponent("moved-away.tmp"), to: gone) }
// a small window (owner 2026-12-21: the Library lay over the traffic lights): inside, its top is 32 pt down or more (9 pt below the lights) and its sides 9 pt in; too small for
// that and it hangs outside as a drawer
Library.alwaysFits = false
let keepFrame = win.frame
for (size, inside) in [(NSSize(width: 640, height: 260), true), (NSSize(width: 344, height: 200), false)] {
    win.setContentSize(size); spin(0.5); lib.move(to: .bottom, in: wc); spin(0.8)
    let inPlayer = lib.panel.window === win
    let f = inPlayer ? lib.panel.convert(lib.panel.bounds, to: wc.window!.contentView) : .zero, h = wc.window!.contentView!.bounds.height
    print("small window \(Int(size.width))×\(Int(size.height)):", inPlayer == inside && (!inPlayer || (h - f.maxY >= 32 && f.minY >= 50 && f.height >= 120 && f.minX == 9 && wc.window!.contentView!.bounds.width - f.maxX == 9)) ? "ok" : "FAIL",
          inPlayer ? "inside, top \(h - f.maxY) pt down, sides \(f.minX) and \(wc.window!.contentView!.bounds.width - f.maxX), bottom \(f.minY), height \(f.height)" : "outside, in \(lib.panel.window.map { "\(type(of: $0))" } ?? "nothing")")
}
win.setFrame(keepFrame, display: false); Library.alwaysFits = true; lib.move(to: .bottom, in: wc); spin(0.8)
print("came on the mouse's screen:", cameOnScreen)
lib.close()
obs.forEach { NotificationCenter.default.removeObserver($0) }
wc.view.teardown(); wc.close()
exit(0)

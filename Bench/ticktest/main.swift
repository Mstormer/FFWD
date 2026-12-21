import AppKit
// View › Lock Window Aspect Ratio shows a checkmark while locked, with a player in front and with none.
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
var fails = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { fails += 1 } }
let saved = WindowAspect.locked
let app = AppDelegate(); NSApp.delegate = app
NSApp.mainMenu = MainMenu.build(app)
func item() -> NSMenuItem? {
    func walk(_ m: NSMenu) -> NSMenuItem? { for i in m.items { if (i.representedObject as? Command)?.action == .lockAspect { return i }; if let s = i.submenu, let f = walk(s) { return f } }; return nil }
    return NSApp.mainMenu.flatMap(walk)
}
func ticked() -> Bool { guard let i = item(), let t = i.target as? AppDelegate else { print("  no target"); return false }; print("  target:", type(of: t)); _ = t.validateMenuItem(i); return i.state == .on }
check(item() != nil, "item in the menu")
if let i = item() { WindowAspect.locked = true; print("direct validate:", app.validateMenuItem(i), i.state.rawValue, "action", i.action as Any, "target", i.target as Any, "autoenables", i.menu!.autoenablesItems) }
WindowAspect.locked = true; check(ticked(), "no player: ticked while locked")
WindowAspect.locked = false; check(!ticked(), "no player: unticked while free")
let wc = PlayerWindowController(url: URL(fileURLWithPath: CommandLine.arguments[1])); let obs = adopt(wc.window!)
var t = 0.0; while wc.view.backend == nil && t < 8 { spin(0.1); t += 0.1 }
wc.window!.makeKey(); wc.window!.makeFirstResponder(wc.view); spin(0.3)
WindowAspect.locked = true; check(ticked(), "player in front: ticked while locked")
WindowAspect.locked = false; check(!ticked(), "player in front: unticked while free")
WindowAspect.locked = saved
print(fails == 0 ? "PASS" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)

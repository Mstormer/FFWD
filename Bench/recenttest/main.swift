import AppKit

NSApplication.shared.setActivationPolicy(.prohibited)
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : NSTemporaryDirectory()
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
var failures = 0
func check(_ ok: Bool, _ what: String) { if !ok { failures += 1 }; print(ok ? "OK   " : "FAIL ", what) }
func save(_ w: NSWindow, _ name: String) {
    guard let v = w.contentView?.superview ?? w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { print("FAIL no capture \(name)"); failures += 1; return }
    v.cacheDisplay(in: v.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(out)/\(name).png"))
}
func button(_ v: NSView, _ title: String) -> NSButton? {
    if let b = v as? NSButton, b.title == title { return b }
    return v.subviews.lazy.compactMap { button($0, title) }.first
}

let file = URL(fileURLWithPath: CommandLine.arguments[0]), web = URL(string: "https://example.com/watch?v=1")!
RecentOpens.remembers = true
RecentOpens.note(file); RecentOpens.note(web)
check(RecentOpens.list().map(RecentOpens.key).contains(RecentOpens.key(file)) && RecentOpens.list().contains(web), "on: files and web videos are remembered")
RecentOpens.remembers = false
check(RecentOpens.list().isEmpty && NSDocumentController.shared.recentDocumentURLs.isEmpty, "off: the list is cleared at once")
check(UserDefaults.standard.object(forKey: "recentOpens") == nil, "off: no web addresses stay in the defaults")
RecentOpens.note(file); RecentOpens.note(web)
check(RecentOpens.list().isEmpty && NSDocumentController.shared.recentDocumentURLs.isEmpty, "off: newly opened videos are not added")
RecentOpens.remembers = true
RecentOpens.note(file)
check(RecentOpens.list().count == 1, "on again: new videos are remembered")

let sw = SettingsWindowController.shared
sw.window!.appearance = NSAppearance(named: .aqua)
_ = adopt(sw.window!)
sw.showWindow(nil); spin(0.5)
sw.select(tab: 0); spin(0.8)
guard let toggle = button(sw.window!.contentView!, L("Remember recently opened videos")) else { print("FAIL no switch"); exit(1) }
if let doc = toggle.enclosingScrollView?.documentView { doc.scroll(NSPoint(x: 0, y: max(0, doc.convert(toggle.bounds, from: toggle).minY - 260))); spin(0.4) }
check(toggle.state == .on, "switch shows on")
save(sw.window!, "recent-settings")

toggle.performClick(nil); spin(0.6)
guard let sheet = sw.window!.attachedSheet else { print("FAIL no warning"); exit(1) }
save(sheet, "recent-alert")
button(sheet.contentView!, L("Cancel"))?.performClick(nil); spin(0.6)
check(RecentOpens.remembers && toggle.state == .on && RecentOpens.list().count == 1, "Cancel keeps the setting and the list")

toggle.performClick(nil); spin(0.6)
if let s = sw.window!.attachedSheet { button(s.contentView!, L("Turn Off"))?.performClick(nil); spin(0.6) }
check(!RecentOpens.remembers && toggle.state == .off && RecentOpens.list().isEmpty, "Turn Off clears the list and stays off")

toggle.performClick(nil); spin(0.3)
check(RecentOpens.remembers && sw.window!.attachedSheet == nil, "turning it on needs no warning")

print(failures == 0 ? "all passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)

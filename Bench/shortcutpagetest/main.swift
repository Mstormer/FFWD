import AppKit
import ScreenCaptureKit
// Settings › Shortcuts (owner, 2026-12-17): every command listed once under its category, searchable; no Add Shortcut and no − buttons;
// a number field only on commands that take a number; a table missing a command gets it back keyless; the list stays in view.
// Bench/build-harness.sh shortcutpagetest && Bench/shortcutpagetest/shortcutpagetest out-dir   (run with CFFIXED_USER_HOME)
NSApplication.shared.setActivationPolicy(.prohibited)
let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
// a saved table from before: Play/pause removed by its − button
var old = Shortcuts.defaults.filter { $0.action != .playPause }
UserDefaults.standard.set(try! JSONEncoder().encode(old), forKey: "shortcuts"); UserDefaults.standard.set(19, forKey: "shortcutsVersion")
var fails = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { fails += 1 } }
let items = Shortcuts.shared.items
check(items.contains { $0.action == .playPause && $0.key.isEmpty }, "a command removed before comes back with no key")
check(ShortcutAction.allCases.allSatisfy { a in items.contains { $0.action == a } }, "every command has a row")
func save(_ w: NSWindow, _ name: String) {
    let cfg = SCStreamConfiguration(); cfg.width = Int(w.frame.width * 2); cfg.height = Int(w.frame.height * 2)
    guard let img = capture(w, cfg) else { print("FAIL no capture \(name)"); return }
    try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(out)/\(name).png"))
}
func all<T>(_ v: NSView, _ t: T.Type) -> [T] { ((v as? T).map { [$0] } ?? []) + v.subviews.flatMap { all($0, t) } }
let sw = SettingsWindowController.shared
sw.window!.appearance = NSAppearance(named: .darkAqua)
_ = adopt(sw.window!)
sw.showWindow(nil); spin(0.5)
sw.select(tab: 1); spin(4)
let root = sw.window!.contentView!
guard let sv = all(root, NSScrollView.self).first(where: { !$0.isHiddenOrHasHiddenAncestor && $0.documentView is NSStackView }), let list = sv.documentView as? NSStackView,
      let search = all(root, NSSearchField.self).first else { print("FAIL: no list"); exit(1) }
let buttons = all(root, NSButton.self).map(\.title)
check(!buttons.contains("Add Shortcut") && !all(list, NSButton.self).contains { $0.image != nil && $0.title.isEmpty && !$0.isBordered }, "no Add Shortcut and no − buttons")
let views = list.arrangedSubviews
let heads = views.compactMap { v -> String? in (v as? NSTextField).map(\.stringValue) }
check(heads == ShortcutAction.categories.map(ShortcutAction.heading), "headings in order: \(heads)")
let rows = views.filter { !($0 is NSTextField) }
check(rows.count == Shortcuts.shared.items.count, "one row per table row (\(rows.count) of \(Shortcuts.shared.items.count))")
// under each heading only that category's commands, and number fields only where a number is taken
var cat = "", okCat = true, okNum = true
for v in views {
    if let h = v as? NSTextField { cat = h.stringValue; continue }
    let labels = all(v, NSTextField.self).filter { !$0.isEditable }
    let name = labels.first?.stringValue ?? ""
    guard let a = ShortcutAction.allCases.first(where: { $0.title == name }) else { print("  unknown row \(name)"); okCat = false; continue }
    if ShortcutAction.heading(a.category) != cat { print("  \(name) under \(cat)"); okCat = false }
    let field = all(v, NSTextField.self).first { $0.isEditable }
    if (field?.isHidden == false) != a.takesValue { print("  \(name): number field \(field?.isHidden == false)"); okNum = false }
}
check(okCat, "each command under its own heading")
check(okNum, "a number field only on commands that take a number")
check(sv.contentView.bounds.minY == 0 && list.frame.minY == 0, "the list starts in view at the top")
save(sw.window!, "top")
sv.contentView.scroll(to: NSPoint(x: 0, y: list.frame.height - sv.contentSize.height)); sv.reflectScrolledClipView(sv.contentView); spin(0.3); save(sw.window!, "bottom")
search.stringValue = "subtitle"; _ = search.target?.perform(search.action, with: search); spin(0.5)
let shownHeads = list.arrangedSubviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }.map(\.stringValue)
let shownRows = list.arrangedSubviews.filter { !($0 is NSTextField) && !$0.isHidden }.count
check(shownHeads.contains(ShortcutAction.heading("Subtitles")) && !shownHeads.contains(ShortcutAction.heading("Speed")) && shownRows > 3, "search \"subtitle\": \(shownRows) rows under \(shownHeads)")
save(sw.window!, "search")
search.stringValue = ""; _ = search.target?.perform(search.action, with: search); spin(0.3)
sw.window!.close()
UserDefaults.standard.removeObject(forKey: "shortcuts"); UserDefaults.standard.removeObject(forKey: "shortcutsVersion")
print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
exit(fails == 0 ? 0 : 1)

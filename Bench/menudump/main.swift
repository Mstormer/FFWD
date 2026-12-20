import AppKit
// Prints the menu bar as built (titles, keys, separators, submenus), for menu audits.
NSApplication.shared.setActivationPolicy(.prohibited)
let app = AppDelegate(); NSApp.mainMenu = MainMenu.build(app)
func dump(_ m: NSMenu, _ d: Int) {
    for i in m.items {
        let pad = String(repeating: "  ", count: d)
        if i.isSeparatorItem { print(pad + "—"); continue }
        if i.isHidden { continue }
        let k = i.keyEquivalent.isEmpty ? "" : "  [\(i.keyEquivalentModifierMask.contains(.command) ? "⌘" : "")\(i.keyEquivalentModifierMask.contains(.shift) ? "⇧" : "")\(i.keyEquivalentModifierMask.contains(.option) ? "⌥" : "")\(i.keyEquivalentModifierMask.contains(.control) ? "⌃" : "")\(i.keyEquivalent)]"
        print(pad + i.title + k)
        if let s = i.submenu { s.delegate?.menuNeedsUpdate?(s); dump(s, d + 1) }
    }
}
dump(NSApp.mainMenu!, 0)

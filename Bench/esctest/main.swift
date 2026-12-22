// Esc closes Settings from every page, but first leaves what is being typed or recorded. Off screen, never key for the user.
import AppKit
NSApplication.shared.setActivationPolicy(.prohibited)
let sw = SettingsWindowController.shared, w = sw.window!; var fails = 0
func check(_ ok: Bool, _ t: String) { print(ok ? "ok  " : "FAIL", t); if !ok { fails += 1 } }
func show(_ page: Int) { w.alphaValue = 0; w.setFrameOrigin(NSPoint(x: -20000, y: -20000)); w.orderBack(nil); sw.select(tab: page); spin(0.3) }
func esc(_ f: NSEvent.ModifierFlags = []) {
    w.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: f, timestamp: 0, windowNumber: w.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!); spin(0.1)
}
func all<T: NSView>(_ v: NSView, _ t: T.Type) -> [T] { ((v as? T).map { [$0] } ?? []) + v.subviews.flatMap { all($0, t) } }
for p in 0..<5 { show(p); w.makeFirstResponder(nil); esc(); check(!w.isVisible, "page \(p): Esc closes Settings") }
show(0); esc(.option); check(w.isVisible, "⌥Esc doesn't")
show(1)
let f = all(w.contentView!, NSSearchField.self).first!
w.makeFirstResponder(f); f.currentEditor()!.insertText("mute"); spin(0.1)
check(f.stringValue == "mute", "typed in the search"); esc()
check(w.isVisible && f.stringValue.isEmpty, "Esc clears the search first"); esc(); check(!w.isVisible, "and closes on the second")
for p in [0, 2, 4] {
    show(p)
    guard let t = all(w.contentView!, NSTextField.self).first(where: { $0.isEditable && !($0 is NSSearchField) && !$0.isHiddenOrHasHiddenAncestor }) else { print("     page \(p) has no text field"); continue }
    w.makeFirstResponder(t); let was = t.stringValue; t.currentEditor()?.insertText("7"); esc()
    check(w.isVisible && t.currentEditor() == nil && t.stringValue == was, "page \(p): Esc leaves the field unchanged"); esc(); check(!w.isVisible, "page \(p): then closes")
}
print(fails == 0 ? "ALL PASS" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)

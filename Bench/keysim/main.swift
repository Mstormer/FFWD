// Settings kept across updates (owner 2026-12-21): a saved shortcut table with an unreadable row keeps its other rows,
// D moved to Reset Audio Delay survives every migration step, and Export/Import round-trips the user's choices.
//   Bench/build-harness.sh keysim && Bench/keysim/keysim     (writes its own defaults domain "keysim", cleared at the end)
import AppKit
let ud = UserDefaults.standard
var failed = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok   " : "FAIL ", what); if !ok { failed += 1 } }
let dom = ProcessInfo.processInfo.processName
ud.removePersistentDomain(forName: dom)
var t = Shortcuts.defaults
for i in t.indices where t[i].action == .resetSpeed { t[i].key = "" }
for i in t.indices where t[i].action == .resetAudioDelay { t[i].key = "d"; t[i].modifiers = 0 }
// one row from another version: an action this build doesn't know
var raw = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(t)) as! [Any]
raw.append(["action": "someFutureCommand", "key": "z", "modifiers": 0, "value": 0])
ud.set(try! JSONSerialization.data(withJSONObject: raw), forKey: "shortcuts"); ud.set(20, forKey: "shortcutsVersion")
let items = Shortcuts.shared.items
check(items.first { $0.action == .resetAudioDelay }?.key == "d", "D stays on Reset Audio Delay through the migrations")
check(items.first { $0.action == .resetSpeed }?.key == "", "Reset Speed stays keyless")
check(items.count >= t.count, "an unreadable row costs no other row (\(items.count) rows)")
check(ud.data(forKey: "shortcutsUnread") != nil, "the table as it was is kept once")
// presets with one element from another version
ud.set(try! JSONSerialization.data(withJSONObject: [["name": "Mine", "gains": [1,2,3,4,5,6,7,8,9,10]], ["bogus": true]]), forKey: "eqPresets")
check(AudioEQ.saved.contains { $0.name == "Mine" }, "an equalizer preset survives an unreadable neighbour")
// export / import
ud.set(true, forKey: "spatialAudio"); ud.set(1.4, forKey: "subtitleScale"); ud.set(["/x"], forKey: "recentOpens")
let file = try! SettingsTransfer.data()
let p = try! PropertyListSerialization.propertyList(from: file, format: nil) as! [String: Any], s = p["settings"] as! [String: Any]
check(s["spatialAudio"] as? Bool == true && s["shortcuts"] != nil, "export carries settings and the shortcut table")
check(s["recentOpens"] == nil && s["positions"] == nil, "export leaves out recent files and places")
ud.set(false, forKey: "spatialAudio"); ud.set(1.0, forKey: "subtitleScale"); ud.set(true, forKey: "loop")
let n = (try? SettingsTransfer.apply(file)) ?? -1
check(ud.bool(forKey: "spatialAudio") && ud.double(forKey: "subtitleScale") == 1.4, "import puts them back (\(n) keys)")
check(ud.bool(forKey: "loop"), "a setting the file lacks stays as it is")
check((try? SettingsTransfer.apply(Data("<plist><dict/></plist>".utf8))) == nil, "a file that isn't FFWD settings is refused")
ud.removePersistentDomain(forName: dom)
print(failed == 0 ? "ALL OK" : "\(failed) FAILED"); exit(failed == 0 ? 0 : 1)

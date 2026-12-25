// What launch does to a browser set up earlier. Run with a throwaway home:
//   CFFIXED_USER_HOME=$(mktemp -d) Bench/bridgesetuptest/bridgesetuptest path/to/ffwd-bridge
import Foundation

let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] ?? ""
guard !home.isEmpty else { print("set CFFIXED_USER_HOME"); exit(2) }
let fm = FileManager.default, support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
guard support.path.hasPrefix(home) || support.resolvingSymlinksInPath().path.hasPrefix(URL(fileURLWithPath: home).resolvingSymlinksInPath().path) else { print("not the throwaway home"); exit(2) }
let source = URL(fileURLWithPath: CommandLine.arguments[1])
var fails = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { fails += 1 } }
let firefox = support.appendingPathComponent("Mozilla/NativeMessagingHosts/com.amplifyinteractions.ffwd.json")
let chrome = support.appendingPathComponent("Google/Chrome/NativeMessagingHosts/com.amplifyinteractions.ffwd.json")
func put(_ json: [String: Any], _ m: URL) {
    try! fm.createDirectory(at: m.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! JSONSerialization.data(withJSONObject: json).write(to: m)
}
func get(_ m: URL) -> [String: Any] { (try? JSONSerialization.jsonObject(with: Data(contentsOf: m))) as? [String: Any] ?? [:] }

BrowserBridge.refresh(from: source)
check(!fm.fileExists(atPath: firefox.path) && !fm.fileExists(atPath: BrowserBridge.helper.path), "a browser never set up is left alone")
let script = support.appendingPathComponent("FFWD Browser Bridge/host.py").path
put(["name": "x", "path": script, "allowed_extensions": ["vsc-feeds@ericlouw.local"]], firefox)
put(["name": "x", "path": "/somewhere/own.sh", "allowed_origins": ["chrome-extension://mine/"]], chrome)
BrowserBridge.refresh(from: source)
check(get(firefox)["path"] as? String == BrowserBridge.helper.path, "Firefox moved from the script to the helper")
check(get(firefox)["allowed_extensions"] as? [String] == ["vsc-feeds@ericlouw.local"], "Firefox IDs unchanged")
check(fm.isExecutableFile(atPath: BrowserBridge.helper.path) && fm.contentsEqual(atPath: source.path, andPath: BrowserBridge.helper.path), "helper copied and executable")
check(get(chrome)["path"] as? String == "/somewhere/own.sh" && get(chrome)["allowed_origins"] as? [String] == ["chrome-extension://mine/"], "someone's own helper is left alone")
put(["name": "x", "path": script, "allowed_origins": ["chrome-extension://icfbghdedlfaeogfbjflhgoibpfninje/"]], chrome)
BrowserBridge.refresh(from: source)
check(get(chrome)["path"] as? String == BrowserBridge.helper.path, "Chrome moved to the helper")
check((get(chrome)["allowed_origins"] as? [String])?.count == 2, "Chrome gains the store ID")
let other = fm.temporaryDirectory.appendingPathComponent("ffwd-bridge-new-\(getpid())")
try! Data("#!/bin/sh\n".utf8).write(to: other)
BrowserBridge.refresh(from: other)
check(fm.contentsEqual(atPath: other.path, andPath: BrowserBridge.helper.path), "a newer helper replaces the copy")
try? fm.removeItem(at: other)
check(try! fm.contentsOfDirectory(atPath: BrowserBridge.helper.deletingLastPathComponent().path) == ["ffwd-bridge"], "no leftovers")
print(fails == 0 ? "all passed" : "\(fails) failed"); exit(fails == 0 ? 0 : 1)

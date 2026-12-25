// The built-in browser helper's address building, checked against the old host.py:
//   swiftc Bridge/Bridge.swift Bench/bridgetest/main.swift -o Bench/bridgetest/bridgetest && Bench/bridgetest/bridgetest ../FFWD-Browser-Extension/native
import Foundation

let v = "https://vimeo.com/1?a=b&c=%20d#e"
var cases: [[String: Any]] = [
    ["url": v], ["url": v, "time": 12.5, "rate": 1], ["url": v, "time": 0, "rate": 1.25, "title": "  Héllo & ? = / + 100% 😀\u{1}\n x  "],
    ["url": v, "time": 1e7, "rate": 17], ["url": v, "time": true, "rate": "2"], ["url": v, "time": -1, "title": "   "],
    ["url": v, "time": 9999999.9999, "rate": 0.0625, "page": "https://example.com/p?q=é"], ["url": v, "page": "ftp://x"],
    ["url": v, "title": String(repeating: "ab😀", count: 200)], ["url": "HTTP://Example.com"], ["url": "http://[::1]:80/a"],
    ["url": "http://host:8080/a@b"], ["url": "https://example.com/ü"],
]
for bad in ["file:///etc/hosts", "ftp://a.com", "http://", "http:///x", "http://:80/", "https://u@a.com", "https://u:p@a.com",
            "https://a.com/x y", "https://a.com\\x", "https://a.com/\n", "https://[::1", "javascript:alert(1)", "ffwd://open?url=x", ""] { cases.append(["url": bad]) }
cases.append(["url": 5])
let json = try! JSONSerialization.data(withJSONObject: cases)
let p = Process(), input = Pipe(), output = Pipe()
p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
p.arguments = ["-c", """
import json,sys,types
sys.path.insert(0,sys.argv[1]); sys.dont_write_bytecode=True
import host
out=[]
for m in json.load(sys.stdin):
    got=[None]
    def run(a,**k):
        got[0]=a[-1]; return types.SimpleNamespace(returncode=0)
    host.dispatch(m,run)
    out.append(got[0])
print(json.dumps(out))
""", CommandLine.arguments[1]]
p.standardInput = input; p.standardOutput = output
try! p.run()
input.fileHandleForWriting.write(json); try! input.fileHandleForWriting.close()
let old = try! JSONSerialization.jsonObject(with: output.fileHandleForReading.readDataToEndOfFile()) as! [Any]
var fails = old.count == cases.count ? 0 : 1
for (m, o) in zip(cases, old) {
    let new = Bridge.target(m), was = o as? String
    if new != was { fails += 1; print("FAIL \(m)\n  python \(was ?? "refused")\n  swift  \(new ?? "refused")") }
}
for (raw, want) in [(#"{"t":"a\ud800b"}"#, "ab"), (#"{"t":"a\udc00b\ud83d\ude00"}"#, "ab😀"), (#"{"t":"\\ud800 \ud800"}"#, "\\ud800 ")] {
    let got = Bridge.message(Data(raw.utf8))?["t"] as? String
    if got != want { fails += 1; print("FAIL \(raw): \(got ?? "refused")") }
}
print("\(cases.count) messages, \(old.filter { $0 is String }.count) accepted by host.py, \(fails) differences")
exit(fails == 0 ? 0 : 1)

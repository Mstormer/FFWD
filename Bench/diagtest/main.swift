import Foundation
// Checks Diagnostics: a sample of this process lands in ~/Library/Logs/FFWD, and the report gathers it.
let t0 = Date(); Diagnostics.sample("hang", why: "diagtest")
print(String(format: "sample took %.1f s", Date().timeIntervalSince(t0)))
guard let r = Diagnostics.makeReport(), let s = try? String(contentsOf: r, encoding: .utf8) else { print("FAIL no report"); exit(1) }
let ok = s.contains("diagtest") && s.contains("Call graph")
print(ok ? "OK" : "FAIL", r.path, s.count, "chars")
exit(ok ? 0 : 1)

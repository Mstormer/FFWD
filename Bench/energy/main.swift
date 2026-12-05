import AppKit
import Darwin
NSApplication.shared.setActivationPolicy(.prohibited)
func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
func sh(_ c: String) -> String { let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/zsh"); p.arguments = ["-c", c]; let o = Pipe(); p.standardOutput = o; try? p.run(); p.waitUntilExit(); return String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) }
func usage(_ pid: Int32) -> (cpu: Double, j: Double, wake: UInt64) {
    var info = rusage_info_v6()
    let r = withUnsafeMutablePointer(to: &info) { p in p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) } }
    guard r == 0 else { return (0, 0, 0) }
    var tb = mach_timebase_info(); mach_timebase_info(&tb)
    return (Double(info.ri_user_time + info.ri_system_time) * Double(tb.numer) / Double(tb.denom) / 1e9, Double(info.ri_energy_nj) / 1e9, info.ri_pkg_idle_wkups + info.ri_interrupt_wkups)
}
if let r = ProcessInfo.processInfo.environment["RATE"].flatMap(Float.init) { UserDefaults.standard.set(r, forKey: "rate") }
func mb(_ pid: Int32) -> Int { Int(sh("footprint -p \(pid) 2>/dev/null | awk '/Footprint:/ {v=$(NF-5); u=$(NF-4); if (u==\"GB\") v*=1024; if (u==\"KB\") v/=1024; print int(v); exit}'").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0 }
let vtBefore = sh("pgrep -f VTDecoderXPCService").split(separator: "\n").compactMap { Int32($0) }.map(mb).reduce(0, +)
let wc = PlayerWindowController(url: URL(fileURLWithPath: CommandLine.arguments[1]))
let w = wc.window!; w.setFrame(NSRect(x: -20000, y: -20000, width: 1600, height: 900), display: false); w.orderFrontRegardless()
spin(3)
wc.view.backend?.isMuted = true
if ProcessInfo.processInfo.environment["CAPTION"] != nil { wc.view.testSelectCaption(0); spin(1) }       // CAPTION=1: a subtitle choice on (the clip needs a sidecar .srt)
if ProcessInfo.processInfo.environment["PHASES"] != nil {      // PHASES=1: wakeups per second in the 2 s after pause (before the 3 s trim), 3.5-5.5 s (after it) and 9-11 s (controls hidden)
    func wk(_ t: Double) -> Double { let x = usage(getpid()).wake; spin(t); return Double(usage(getpid()).wake - x) / t }
    wc.view.togglePlay(); spin(0.3)
    let p1 = wk(2); spin(1.2); let p2 = wk(2); spin(3.5); let p3 = wk(2)
    print(String(format: "phases/s: just paused %.0f, after trim %.0f, controls hidden %.0f (%@)", p1, p2, p3, wc.view.backend.map { String(describing: type(of: $0)) } ?? "none")); exit(0)
}
if ProcessInfo.processInfo.environment["PAUSED"] != nil { wc.view.togglePlay(); spin(5) }        // PAUSED=1: measure a paused window (controls have faded by then)
let vts = sh("pgrep -f VTDecoderXPCService").split(separator: "\n").compactMap { Int32($0) }
let me = getpid()
/// CPU time per thread by name (proc_pidinfo): a thread that wakes often uses a little each time, so the busiest names point at the waker
func threadTimes() -> [UInt64: (String, UInt64)] {
    var ids = [UInt64](repeating: 0, count: 256)
    let n = Int(proc_pidinfo(me, 28, 0, &ids, Int32(ids.count * 8))) / 8
    var out: [UInt64: (String, UInt64)] = [:]
    for id in ids.prefix(max(0, n)) {
        var ti = proc_threadinfo()
        guard proc_pidinfo(me, 15, id, &ti, Int32(MemoryLayout<proc_threadinfo>.size)) > 0 else { continue }
        let name = withUnsafePointer(to: &ti.pth_name) { $0.withMemoryRebound(to: CChar.self, capacity: 64) { String(cString: $0) } }
        out[id] = (name, ti.pth_user_time + ti.pth_system_time)
    }
    return out
}
var mainWakes = 0                                          // main run loop wakeups in the window (a paused window should have almost none)
let obs = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, 0) { _, _ in mainWakes += 1 }
CFRunLoopAddObserver(CFRunLoopGetMain(), obs, .commonModes)
let a0 = usage(me), v0 = vts.map(usage)
let th0 = threadTimes()
spin(10)
let a1 = usage(me), v1 = vts.map(usage)
if ProcessInfo.processInfo.environment["THREADS"] != nil {
    var tb = mach_timebase_info(); mach_timebase_info(&tb)
    for (id, (name, t)) in threadTimes().sorted(by: { $0.value.1 > $1.value.1 }).prefix(8) { let d = t - (th0[id]?.1 ?? 0); print(String(format: "  thread %llu %@: %.1f ms", id, name.isEmpty ? "(unnamed)" : name, Double(d) * Double(tb.numer) / Double(tb.denom) / 1e6)) }
}
print("backend: \(wc.view.backend.map { String(describing: type(of: $0)) } ?? "none")")
print("main run loop wakeups: \(mainWakes)")
let vtNow = sh("pgrep -f VTDecoderXPCService").split(separator: "\n").compactMap { Int32($0) }.map(mb).reduce(0, +)
print("memory while playing: app \(mb(me)) MB, decoder services \(vtNow) MB (\(vtNow - vtBefore) MB more than before opening)")
let vcpu = zip(v0, v1).map { $1.cpu - $0.cpu }.reduce(0, +), vj = zip(v0, v1).map { $1.j - $0.j }.reduce(0, +)
print(String(format: "%@ | 10 s playing: app CPU %.2f s, %.2f J, %llu wakeups | decoder services CPU %.2f s, %.2f J | total CPU %.1f%%",
             ProcessInfo.processInfo.environment["LABEL"] ?? "", a1.cpu - a0.cpu, a1.j - a0.j, a1.wake - a0.wake, vcpu, vj, (a1.cpu - a0.cpu + vcpu) * 10))
w.orderOut(nil); wc.view.teardown()

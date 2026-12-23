// aircost file.mkv copy|convert: what one film costs over AirPlay. Every piece is fetched from the app's own server, one after another.
import AppKit
AirPlaySession.loopbackOnly = true
let url = URL(fileURLWithPath: CommandLine.arguments[1]), convert = CommandLine.arguments[2] == "convert"
func cpu() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u)
    return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6 }
func helpers() -> Double {                 // the system's video decoder and encoder processes, seconds of processor so far
    let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: "/bin/ps"); p.arguments = ["-axo", "time=,comm="]; p.standardOutput = o; try! p.run()
    let text = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    return text.split(separator: "\n").filter { $0.contains("VTDecoder") || $0.contains("VTEncoder") }.reduce(0) { sum, line in
        let t = line.split(separator: " ")[0].split(separator: ":").compactMap { Double($0) }
        return sum + t.reduce(0) { $0 * 60 + $1 } }
}
var peak = 0.0
let watch = DispatchSource.makeTimerSource(queue: .global())
watch.schedule(deadline: .now(), repeating: 0.05)
watch.setEventHandler {
    var i = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
    _ = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
    peak = max(peak, Double(i.phys_footprint) / 1_048_576)
}
watch.resume()
func get(_ u: URL) -> Data {
    let done = DispatchSemaphore(value: 0); var d = Data()
    URLSession.shared.dataTask(with: URLRequest(url: u, timeoutInterval: 120)) { x, _, _ in d = x ?? Data(); done.signal() }.resume()
    while done.wait(timeout: .now()) == .timedOut { spin(0.005) }
    return d
}
spin(0.3); let base = peak, h0 = helpers(), c0 = cpu(), t0 = Date()
var made: Result<AirPlaySession, AirPlaySession.Failure>?
Task { @MainActor in made = await AirPlaySession.make(url, AirOptions(convert: convert), stop: Locked(false)) }
while made == nil { spin(0.01) }
guard case .success(let s) = made! else { print("no session: \(made!)"); exit(1) }
let root = s.master.deletingLastPathComponent()
let names = String(decoding: get(s.master), as: UTF8.self).split(whereSeparator: { $0 == "\n" || $0 == "\"" }).map(String.init).filter { $0.hasSuffix(".m3u8") }
var bytes = 0, pieces = 0, first = 0.0
for list in names {
    for line in String(decoding: get(root.appendingPathComponent(list)), as: UTF8.self).split(separator: "\n") where line.hasSuffix(".m4s") {
        let d = get(root.appendingPathComponent(String(line))); bytes += d.count; pieces += 1
        if first == 0 { first = Date().timeIntervalSince(t0) }
    }
}
let wall = Date().timeIntervalSince(t0), c = cpu() - c0, h = helpers() - h0
print(String(format: "%@ %@: first piece %.2f s, all %.1f s, processor %.1f s (FFWD) + %.1f s (video services), memory +%.0f MB, sent %.0f MB in %d pieces",
             url.deletingPathExtension().lastPathComponent, convert ? "convert" : "copy", first, wall, c, h, peak - base, Double(bytes) / 1e6, pieces))
s.end(); exit(0)

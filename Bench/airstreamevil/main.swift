import AppKit
import AVFoundation
// Damaged and hostile Matroska files through AirStream: opens each one named, asks for every playlist and a sample of pieces.
// Run it one file at a time with a time limit: a trap or a hang is the finding. airstreamevil FILE [seed count]: seeded byte damage instead.
NSApplication.shared.setActivationPolicy(.prohibited)
func footprint() -> Double {
    var i = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
    _ = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
    return Double(i.phys_footprint) / 1e6
}
// a hard cap: this machine has other work
Thread.detachNewThread { while true { if footprint() > 6000 { print("FAIL  over 6 GB of memory"); fflush(stdout); _exit(9) }; usleep(20_000) } }
setvbuf(stdout, nil, _IONBF, 0)
/// The body whole, however it is made.
extension AirStream {
    func respond(to path: String) -> (type: String, data: Data)? {
        guard let a = respond(AirRequest(path: path, fromHere: true, stop: Locked(false))) else { return nil }
        switch a.body {
        case .whole(let d): return (a.type, d)
        case .live(let make): var d = Data(); return make({ d.append($0) }) ? (a.type, d) : nil
        }
    }
}
func go(_ url: URL, _ what: String) {
    let a = CACurrentMediaTime()
    // Matroska copied, anything else as the app opens it
    guard let s = AirStream(url: url, audio: nil) ?? (try? AirPlaySession.stream(url, AirOptions(), stop: Locked(false)).get()) else { print(what, "refused"); return }
    let master = String(decoding: s.respond(to: "master.m3u8")!.data, as: UTF8.self)
    var names = ["v"] + master.components(separatedBy: "URI=\"").dropFirst().map { String($0.prefix { $0 != "." }) }; names = Array(Set(names)).sorted()
    print(what, String(format: "opened in %.2f s, %.0f s long, %.0f MB", CACurrentMediaTime() - a, s.duration, footprint()))
    for r in names {
        let l = String(decoding: s.respond(to: r + ".m3u8")!.data, as: UTF8.self).split(separator: "\n").filter { $0.hasPrefix("#EXTINF:") }.map { Double($0.dropFirst(8).dropLast())! }
        _ = s.respond(to: r + ".mp4")
        var most = 0, worst = 0.0
        for n in (l.count > 24 ? Array(0..<12) + Array(l.count - 12..<l.count) : Array(l.indices)) {
            let b = CACurrentMediaTime(), d = autoreleasepool { s.respond(to: r == "v" ? "v\(n).m4s" : "\(r)-\(n).m4s")?.data.count ?? -1 }
            most = max(most, d); worst = max(worst, CACurrentMediaTime() - b)
        }
        print("  ", r, l.count, "pieces, longest", l.max() ?? 0, "s, largest", most, "bytes, slowest", String(format: "%.2f s", worst), l.contains { $0 <= 0 } ? "EMPTY PIECE LENGTH" : "")
    }
}
let args = CommandLine.arguments, file = URL(fileURLWithPath: args[1])
if args.count > 3 {
    let whole = try! Data(contentsOf: file); let seed = Int(args[2])!, to = URL(fileURLWithPath: NSTemporaryDirectory() + "airstreamevil-\(getpid()).\(file.pathExtension)")
    for k in seed..<seed + Int(args[3])! {
        var d = whole; srand48(k)
        for _ in 0..<(1 + Int(drand48() * 12)) { d[Int(drand48() * drand48() * Double(k % 2 == 0 ? 1200 : min(d.count, 400_000)))] = [0, 0xFF, 0x7F, 0x80, UInt8(drand48() * 255)][Int(drand48() * 5)] }
        try! d.write(to: to); print("seed", k); go(to, "  ")
    }
    try? FileManager.default.trashItem(at: to, resultingItemURL: nil)
} else { go(file, file.lastPathComponent) }

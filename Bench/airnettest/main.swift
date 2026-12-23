import AppKit
import AVFoundation
// What the AirPlay stream does when the network or the file goes wrong. ORIGIN is Bench/airnettest/server.py PORT FOLDER on 127.0.0.1.
//   zsh Bench/airstream/build.sh OUT Bench/airnettest/main.swift
//   OUT leaks FILE…        sessions made, half used and ended at bad moments: objects, descriptors, threads left
//   OUT storm FILE|URL [ORIGIN]  abandoned seeks, then how long the wanted sound and picture take
//   OUT drop URL ORIGIN    the network goes for a while in the middle: is the sound of those pieces there afterwards?
//   OUT stall URL ORIGIN   the network stops while the session is made; stopping it: how long until it is over
//   OUT long FILE          every piece in turn: memory
//   OUT cut FILE           the file gets shorter while it is served (a copy)
NSApplication.shared.setActivationPolicy(.prohibited)
setvbuf(stdout, nil, _IONBF, 0)
PlayerView.startMuted = true; PlayerView.noSystemUI = true; AirPlaySession.loopbackOnly = true
Library.testFile = FileManager.default.temporaryDirectory.appendingPathComponent("libtest-\(getpid()).json")
func footprint() -> Double {
    var i = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
    _ = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
    return Double(i.phys_footprint) / 1e6
}
Thread.detachNewThread { while true { if footprint() > 6000 { print("FAIL over 6 GB"); _exit(9) }; usleep(20_000) } }
func threads() -> Int { var l: thread_act_array_t?, n: mach_msg_type_number_t = 0; task_threads(mach_task_self_, &l, &n); if let l { for i in 0..<Int(n) { mach_port_deallocate(mach_task_self_, l[i]) }; vm_deallocate(mach_task_self_, vm_address_t(bitPattern: l), vm_size_t(Int(n) * MemoryLayout<thread_act_t>.stride)) }; return Int(n) }
func fds() -> Int { (0..<2048).filter { fcntl(Int32($0), F_GETFD) >= 0 }.count }
func now() -> Double { CACurrentMediaTime() }
func hit(_ o: String, _ p: String) { _ = try? Data(contentsOf: URL(string: o + "/" + p)!) }
func make(_ u: URL, _ o: AirOptions = AirOptions(), stop: Locked<Bool> = Locked(false)) -> Result<AirPlaySession, AirPlaySession.Failure> {
    let r = Locked<Result<AirPlaySession, AirPlaySession.Failure>?>(nil), done = DispatchSemaphore(value: 0)
    Task.detached { let x = await AirPlaySession.make(u, o, stop: stop); r.value = x; done.signal() }
    done.wait(); defer { r.value = nil }
    return r.value!
}
extension AirStream {
    func body(_ p: String, _ stop: Locked<Bool> = Locked(false)) -> Data? {
        guard let a = respond(AirRequest(path: p, fromHere: true, stop: stop)) else { return nil }
        switch a.body { case .whole(let d): return d; case .live(let m): var d = Data(); return m({ d.append($0) }) ? d : nil }
    }
}
let args = CommandLine.arguments, mode = args[1], u = args[2].hasPrefix("http") ? URL(string: args[2])! : URL(fileURLWithPath: args[2])
let quiet: [UInt8] = [0x21, 0x00, 0x49, 0x90, 0x02, 0x19, 0x00, 0x23, 0x80]
func silent(_ d: Data) -> Int { var n = 0, r = d.startIndex..<d.endIndex; while let x = d.range(of: Data(quiet), in: r) { n += 1; r = x.upperBound..<d.endIndex }; return n }
switch mode {
case "leaks":
    for f in args.dropFirst(2) {
        let u = f.hasPrefix("http") ? URL(string: f)! : URL(fileURLWithPath: f)
        autoreleasepool { if case .success(let s) = make(u) { _ = s.stream.body("v0.m4s"); s.end() } }
        Thread.sleep(forTimeInterval: 1.5)
        let a = (fds(), threads(), footprint())
        var weak: [() -> AnyObject?] = [], late = 0.0
        for k in 0..<12 { autoreleasepool {
            if k % 3 == 2 { let st = Locked(false); DispatchQueue.global().asyncAfter(deadline: .now() + Double(k) * 0.03) { st.value = true }; let t = now(); if case .success(let s) = make(u, stop: st) { s.end() }; late = max(late, now() - t - Double(k) * 0.03); return }
            guard case .success(let s) = make(u, AirOptions(from: 5)) else { print("refused", f); return }
            weak.append({ [weak x = s.stream] in x }); weak.append({ [weak x = s.stream.source as AnyObject] in x })
            let base = s.master.deletingLastPathComponent().absoluteString
            for n in 0..<6 { for p in ["v\(n * 3).m4s", "a0-\(n * 3).m4s"] { URLSession.shared.dataTask(with: URL(string: base + p)!).resume() } }
            Thread.sleep(forTimeInterval: Double(k) * 0.05); s.end()
        } }
        let t = now(); while weak.contains(where: { $0() != nil }), now() - t < 20 { Thread.sleep(forTimeInterval: 0.05) }
        let gone = now() - t; Thread.sleep(forTimeInterval: 2)
        print(u.lastPathComponent, "alive", weak.filter { $0() != nil }.count, String(format: "gone after %.2f s, cancelled within %.2f s", gone, late), "fds", a.0, "->", fds(), "threads", a.1, "->", threads(), String(format: "%.0f -> %.0f MB", a.2, footprint()), "sessions", AirPlaySession.live.value)
    }
case "storm":
    guard case .success(let s) = make(u) else { print("refused"); exit(1) }
    let st = s.stream, n = st.starts.count - 1; print("open,", n, "pieces,", Int(st.duration), "s")
    if args.count > 3 { hit(args[3], "rate/" + (args.count > 4 ? args[4] : "4000000")) }
    func time(_ p: String) -> Double { let t = now(); let d = st.body(p); return d == nil ? -1 : now() - t }
    print(String(format: "a seek alone: picture %.2f s, sound %.2f s", time("v\(n / 2).m4s"), time("a0-\(n / 2).m4s")))
    let running = Locked(0)
    for k in 0..<20 {                                     // scrubbing: each place is left after a fifth of a second
        let stop = Locked(false), p = (k * 7 + 3) % (n - 3)
        for q in ["v\(p).m4s", "a0-\(p).m4s"] { running.mutate { $0 += 1 }; Thread.detachNewThread { _ = st.body(q, stop); running.mutate { $0 -= 1 } } }
        Thread.sleep(forTimeInterval: 0.2); stop.value = true
    }
    Thread.sleep(forTimeInterval: 0.3); print("abandoned requests still running after 0.3 s:", running.value)
    let g = DispatchGroup(), want = n - 2
    for q in ["v", "a0-"] { DispatchQueue.global().async(group: g) { print("   ", q, String(format: "the wanted one: %.2f s", time("\(q)\(want).m4s"))) } }
    g.wait(); s.end()
case "drop":
    RemoteSource.patience = 5; let o = args[3]
    guard case .success(let s) = make(u) else { print("refused"); exit(1) }
    let st = s.stream, n = st.starts.count / 2; hit(o, "rate/3000000")
    print("piece", n, "of", st.starts.count - 1)
    DispatchQueue.global().asyncAfter(deadline: .now() + (args.count > 4 ? Double(args[4])! : 0.6)) { hit(o, "down"); print("  network down") }
    let t = now(), a = st.body("a0-\(n).m4s"); print(String(format: "sound while the network goes: %@ bytes, %d silent frames, %.1f s", a.map { "\($0.count)" } ?? "none", a.map(silent) ?? 0, now() - t))
    let v = st.body("v\(n).m4s"); print("picture:", v?.count ?? -1)
    hit(o, "up"); hit(o, "rate/0"); Thread.sleep(forTimeInterval: 1)
    let b = st.body("a0-\(n).m4s"); print("sound with the network back:", b?.count ?? -1, "bytes,", b.map(silent) ?? 0, "silent frames")
    s.end()
    guard case .success(let f) = make(u) else { exit(1) }
    let c = f.stream.body("a0-\(n).m4s"); print("the same piece from a new stream:", c?.count ?? -1, "bytes,", c.map(silent) ?? 0, "silent frames"); f.end()
case "stall":
    let o = args[3]
    for d in args.dropFirst(4).map({ Double($0)! }) {
        hit(o, "go"); let stop = Locked(false), t = now()
        hit(o, "rate/1500000")
        DispatchQueue.global().asyncAfter(deadline: .now() + d) { hit(o, "stall") }
        DispatchQueue.global().asyncAfter(deadline: .now() + d + 1) { stop.value = true }
        let r = Locked<String?>(nil); Task.detached { let x = await AirPlaySession.make(u, AirOptions(), stop: stop); if case .success(let s) = x { s.end(); r.value = "made" } else { r.value = "\(x)" } }
        while r.value == nil, now() - t < d + 41 { Thread.sleep(forTimeInterval: 0.02) }
        print(String(format: "stalled at %.2f s, stopped 1 s later: over %.2f s after that", d, now() - t - d - 1), r.value ?? "NOT YET")
        hit(o, "go"); while r.value == nil { Thread.sleep(forTimeInterval: 0.05) }
    }
case "long":
    guard case .success(let s) = make(u) else { print("refused"); exit(1) }
    let n = s.stream.starts.count - 1, t = now(); print(n, "pieces,", Int(s.stream.duration), "s", String(format: "%.0f MB", footprint())); var top = 0.0
    for k in 0..<n where now() - t < 60 { autoreleasepool { _ = s.stream.body("v\(k).m4s"); _ = s.stream.body("a0-\(k).m4s") }; top = max(top, footprint()); if k % max(1, n / 8) == 0 { print("  ", k, String(format: "%.0f MB", footprint()), "threads", threads(), "fds", fds()) } }
    print(String(format: "most %.0f MB, end %.0f MB", top, footprint())); s.end(); Thread.sleep(forTimeInterval: 1); print(String(format: "closed %.0f MB", footprint()))
case "cut":
    let to = FileManager.default.temporaryDirectory.appendingPathComponent("cut-\(getpid())." + u.pathExtension)
    try! FileManager.default.copyItem(at: u, to: to)
    guard case .success(let s) = make(to) else { print("refused"); exit(1) }
    let n = s.stream.starts.count - 1; print(n, "pieces; the file loses its second half")
    truncate(to.path, off_t((try! FileManager.default.attributesOfItem(atPath: to.path)[.size] as! Int) / 2))
    for p in ["v0.m4s", "a0-0.m4s", "v\(n - 1).m4s", "a0-\(n - 1).m4s"] { print("  ", p, s.stream.body(p)?.count ?? -1) }
    s.end(); try? FileManager.default.trashItem(at: to, resultingItemURL: nil)
default: print("?")
}

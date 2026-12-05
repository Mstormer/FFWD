import AVFoundation
// How long does creating (and releasing) a scrub decoder session take? lanetest file…  (read in place, nothing written)
setvbuf(stdout, nil, _IONBF, 0)
if CommandLine.arguments.count > 2, CommandLine.arguments[1] == "drag" {
    // a drag across the clip at 60 Hz with hover thumbnails requested beside it, at different spacings: pictures the main scrub shows per second
    let url = URL(fileURLWithPath: CommandLine.arguments[2]).resolvingSymlinksInPath()
    let sema = DispatchSemaphore(value: 0)
    Task {
        guard let i = await MediaIndex(asset: AVURLAsset(url: url)), let eng = ScrubEngine(index: i) else { print("index failed"); exit(1) }
        let th = Thumbnailer(index: i)
        var shown = 0, distinct = Set<Int>()
        let lock = NSLock()
        eng.onFrame = { _, d, _ in lock.lock(); shown += 1; distinct.insert(d); lock.unlock() }
        var results: [String: [Double]] = [:]
        for round in 0..<3 {
            for spacing in [0.08, 0.2, 0.4, -1.0] {
                eng.setIdle(false); eng.settle()
                eng.seek(frame: 0); try? await Task.sleep(nanoseconds: 800_000_000)
                lock.lock(); shown = 0; distinct = []; lock.unlock()
                th.spacing = max(0, spacing)
                let secs = 4.0, t0 = CACurrentMediaTime()
                while CACurrentMediaTime() - t0 < secs {
                    let f = (CACurrentMediaTime() - t0) / secs * (i.duration - 2)
                    eng.seek(frame: i.frame(at: f))
                    if spacing > 0 { th.request(seconds: f) { _, _ in } }
                    try? await Task.sleep(nanoseconds: 16_000_000)
                }
                lock.lock(); results[String(spacing), default: []].append(Double(distinct.count) / secs); lock.unlock()
                _ = round
            }
        }
        for sp in ["0.08", "0.2", "0.4", "-1.0"] {
            let r = results[sp] ?? []
            print(String(format: "%@ thumbnail spacing %@: distinct pictures per second over 3 drags: %@  (mean %.1f)", url.lastPathComponent, sp == "-1.0" ? "none" : sp, r.map { String(format: "%.1f", $0) }.joined(separator: ", "), r.reduce(0, +) / Double(max(1, r.count))))
        }
        exit(0)
    }
    while true { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
}
for p in CommandLine.arguments.dropFirst() {
    let url = URL(fileURLWithPath: p).resolvingSymlinksInPath()
    let sema = DispatchSemaphore(value: 0)
    Task {
        guard let i = await MediaIndex(asset: AVURLAsset(url: url)) else { print(url.lastPathComponent, "index failed"); sema.signal(); return }
        var ms: [Double] = [], inv: [Double] = []
        for _ in 0..<12 {
            let t = CACurrentMediaTime()
            guard let s = i.makeSession(realTime: false) else { print("no session"); break }
            ms.append((CACurrentMediaTime() - t) * 1000)
            let u = CACurrentMediaTime(); VTDecompressionSessionWaitForAsynchronousFrames(s); VTDecompressionSessionInvalidate(s); inv.append((CACurrentMediaTime() - u) * 1000)
            Thread.sleep(forTimeInterval: 0.3)
        }
        // click-to-picture after the decoder has been idle (its sessions released): cold, and warmed 0.3 s before as a pointer arriving would
        if let eng = ScrubEngine(index: i) {
            let done = DispatchSemaphore(value: 0); var want = -1
            eng.onFrame = { _, d, exact in if exact && d == want { done.signal() } }
            var cold: [Double] = [], warm: [Double] = []
            func trial(_ target: Int, warmed: Bool) async -> Double {
                eng.setIdle(false)                                          // empties the frame cache
                want = i.frame(at: 0.5); eng.seek(frame: want); done.wait()   // somewhere else first
                try? await Task.sleep(nanoseconds: 2_300_000_000)           // sessions are released after 1.5 s idle
                if warmed { eng.warm(); try? await Task.sleep(nanoseconds: 300_000_000) }
                want = target
                let t = CACurrentMediaTime(); eng.seek(frame: want); done.wait()
                return (CACurrentMediaTime() - t) * 1000
            }
            for k in 0..<10 {                                               // pairs on the same frame, order alternating
                let f = i.frame(at: Double.random(in: 2..<i.duration - 1))
                if k % 2 == 0 { cold.append(await trial(f, warmed: false)); warm.append(await trial(f, warmed: true)) }
                else { warm.append(await trial(f, warmed: true)); cold.append(await trial(f, warmed: false)) }
            }
            eng.stop()
            func med(_ a: [Double]) -> String { let s = a.sorted(); return String(format: "median %.1f (min %.1f, max %.1f)", s[s.count / 2], s.first!, s.last!) }
            print("  click to exact picture after idle, ms: cold \(med(cold)) | warmed \(med(warm)) | mean paired difference \(String(format: "%.1f", zip(cold, warm).map { $0 - $1 }.reduce(0, +) / Double(cold.count))) ms")
        }
        let first = ms.first ?? 0, rest = ms.dropFirst().sorted()
        print(String(format: "%@ create: first %.1f ms, later median %.1f ms (min %.1f, max %.1f); release median %.1f ms", url.lastPathComponent, first, rest[rest.count / 2], rest.first ?? 0, rest.last ?? 0, inv.sorted()[inv.count / 2]))
        sema.signal()
    }
    while sema.wait(timeout: .now()) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
}

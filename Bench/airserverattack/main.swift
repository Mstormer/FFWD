import Foundation
// AirPlayServer on loopback only: HTTP rules, hostile requests, many clients, stop, memory, the trace, and the choice of address
// (as a pure function). Build: zsh Bench/airstream/build.sh OUT Bench/airservertest/main.swift Bench/airstream/AirPlayServer.swift

signal(SIGPIPE, SIG_IGN)
let traceFile = NSTemporaryDirectory() + "ffwd-airserver-\(getpid()).log"
setenv("FFWD_TRACE", traceFile, 1)
DispatchQueue.global().asyncAfter(deadline: .now() + 170) { print("FAIL watchdog: the harness hung"); exit(2) }

var failed = 0, passed = 0
func check(_ ok: Bool, _ what: String) { if ok { passed += 1; print("ok   \(what)") } else { failed += 1; print("FAIL \(what)") } }
func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }
func wait(_ s: Double = 3, _ until: () -> Bool) -> Bool {
    let end = now() + s
    while !until() { if now() > end { return false }; usleep(5000) }
    return true
}

final class Count { private let l = NSLock(); private var n = 0, seen: [String] = []
    func add(_ p: String) { l.lock(); n += 1; if seen.count < 100 { seen.append(p) }; l.unlock() }
    var value: Int { l.lock(); defer { l.unlock() }; return n }
    var last: String? { l.lock(); defer { l.unlock() }; return seen.last }
    func forget() { l.lock(); seen = []; l.unlock() }
}

let small = Data((0..<1000).map { UInt8($0 % 251) })
let big = Data(count: 100 << 20)
let medium = Data(repeating: 7, count: 200_000)
let calls = Count()
func answers(_ path: String) -> (type: String, data: Data)? {
    calls.add(path)
    switch path {
    case "a.bin": return ("video/mp4", small)
    case "master.m3u8": return ("application/vnd.apple.mpegurl", Data("#EXTM3U\n".utf8))
    case "big": return ("video/mp4", big)
    case "medium": return ("video/mp4", medium)
    case "slow": usleep(50_000); return ("video/mp4", small)
    case "empty": return ("video/mp4", Data())
    default: return nil
    }
}

// MARK: a raw client

struct Response { var status = 0; var headers: [String: String] = [:]; var body = Data() }
final class Sock {
    let fd: Int32
    var buf = Data()
    var connected = false
    init(_ port: Int, receiveBuffer: Int32? = nil) {
        fd = socket(AF_INET, SOCK_STREAM, 0)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4)
        var tv = timeval(tv_sec: 8, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        if var r = receiveBuffer { setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &r, 4) }
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); a.sin_family = sa_family_t(AF_INET)
        a.sin_port = UInt16(port).bigEndian; a.sin_addr.s_addr = inet_addr("127.0.0.1")
        connected = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0
    }
    deinit { Darwin.close(fd) }
    @discardableResult func send(_ s: String) -> Bool { send(Data(s.utf8)) }
    @discardableResult func send(_ d: Data) -> Bool {
        d.withUnsafeBytes { b in
            var at = 0
            while at < b.count { let n = Darwin.send(fd, b.baseAddress! + at, b.count - at, 0); if n <= 0 { return false }; at += n }
            return true
        }
    }
    /// > 0 bytes read; 0 the server closed; -1 reset or nothing within the timeout.
    func more() -> Int {
        var b = [UInt8](repeating: 0, count: 65536)
        let n = recv(fd, &b, b.count, 0)
        if n > 0 { buf.append(contentsOf: b[0..<n]) }
        return n
    }
    func response(head: Bool = false) -> Response? {
        var end: Range<Data.Index>?
        while true { end = buf.range(of: Data("\r\n\r\n".utf8)); if end != nil { break }; if more() <= 0 { return nil } }
        let lines = String(decoding: buf[buf.startIndex..<end!.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        var r = Response()
        r.status = Int(lines[0].split(separator: " ")[1]) ?? 0
        for l in lines.dropFirst() { let p = l.split(separator: ":", maxSplits: 1); if p.count == 2 { r.headers[p[0].lowercased()] = p[1].trimmingCharacters(in: .whitespaces) } }
        buf = Data(buf[end!.upperBound...])
        let n = head ? 0 : Int(r.headers["content-length"] ?? "0")!
        while buf.count < n { if more() <= 0 { return nil } }
        r.body = Data(buf.prefix(n)); buf = Data(buf.dropFirst(n))
        return r
    }
    /// True when the server ends the connection within `s` seconds (whatever it still sends first is kept).
    func closes(within s: Double = 3) -> Bool {
        let start = now()
        while now() - start < s {
            let n = more()
            if n == 0 { return true }
            if n < 0 { return errno == ECONNRESET }
        }
        return false
    }
}

struct Box { let server: AirPlayServer; let port: Int; let token: String
    init(idle: Double = 60, max: Int = 32, respond: @escaping (String) -> (type: String, data: Data)? = answers) {
        guard let s = AirPlayServer(loopbackOnly: true, idleTimeout: idle, maxConnections: max, respond: { r in respond(r.path).map { AirAnswer(type: $0.type, body: .whole($0.data)) } }) else { print("FAIL no server"); exit(1) }
        server = s; port = s.address.port!; token = s.address.pathComponents[1]
    }
    func req(_ path: String, _ method: String = "GET", _ extra: String = "", version: String = "HTTP/1.1") -> String {
        "\(method) /\(token)/\(path) \(version)\r\nHost: x\r\n\(extra)\r\n"
    }
    func get(_ raw: String, head: Bool = false) -> Response? { let s = Sock(port); s.send(raw); return s.response(head: head) }
}

func run(_ tool: String, _ args: [String]) -> (Int32, String) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
    let out = Pipe(); p.standardOutput = out; p.standardError = out
    do { try p.run() } catch { return (-1, "\(error)") }
    let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return (p.terminationStatus, String(decoding: d, as: UTF8.self))
}

// MARK: the address
import AVFoundation
// Strangers (no token) against a client with one, slow readers, dead waiters, and what an AVPlayer failure would log.
func timed(_ b: Box) -> (Double, Int?) { let t = now(); let s = Sock(b.port); s.send(b.req("a.bin")); let r = s.response(); return (now() - t, r?.status) }
func strangers() {
    for n in [31, 32, 96, 150] {
        let b = Box()
        let s = (0..<n).map { _ in Sock(b.port) }; usleep(300_000)
        let r = timed(b)
        print("NOTE \(n) silent strangers: client with the token got \(r.1.map(String.init) ?? "nothing") after \(String(format: "%.2f", r.0)) s (gives up at 8 s); live \(b.server.connectionCounts.live), connected \(s.filter(\.connected).count)")
        withExtendedLifetime(s) {}; b.server.stop()
    }
    let b = Box()      // strangers busy guessing: refused, yet kept alive
    let s = (0..<32).map { _ in Sock(b.port) }
    var stop = false
    var guesses = 0
    let g = DispatchGroup(); DispatchQueue.global().async(group: g) { while !stop { for x in s { x.send("GET /x HTTP/1.1\r\n\r\n") }; for x in s { if x.response() != nil { guesses += 1 } }; usleep(200_000) } }
    usleep(500_000); let r = timed(b); stop = true; g.wait()
    print("NOTE 32 guessing strangers: client got \(r.1.map(String.init) ?? "nothing") after \(String(format: "%.2f", r.0)) s, \(guesses) refusals"); b.server.stop()
}
func slowClose() {
    for (path, size) in [("medium", medium.count), ("big", big.count)] {
        let b = Box()
        let s = Sock(b.port, receiveBuffer: 8192); s.send(b.req(path, "GET", "Connection: close\r\n"))
        // a slow link: about 60 KB a second for the last pieces
        if path == "big" { while s.buf.count < size - 600_000 { if s.more() <= 0 { break } } }
        var n = 1
        while true { var x = [UInt8](repeating: 0, count: 12_000); usleep(200_000); n = recv(s.fd, &x, x.count, 0); if n <= 0 { break }; s.buf.append(contentsOf: x[0..<n]) }
        let head = s.buf.range(of: Data("\r\n\r\n".utf8))!.upperBound
        check(s.buf.count - head == size, "slow reader with Connection: close gets all of \(path): \(s.buf.count - head)/\(size), last recv \(n) errno \(errno)")
        b.server.stop()
    }
}
func deadWaiters() {
    let b = Box(idle: 2, max: 4)
    var hold = (0..<4).map { _ in Sock(b.port) }
    for _ in 0..<8 { _ = Sock(b.port) }      // wait, then vanish
    usleep(200_000); hold = []
    let r = timed(b); check(r.1 == 200, "dead waiters make way (\(String(format: "%.2f", r.0)) s)"); b.server.stop()
}
func fds() {
    func open() -> Int { (0..<4096).filter { fcntl(Int32($0), F_GETFD) != -1 }.count }
    let a = open(), f = { Int(run("/bin/ps", ["-o", "rss=", "-p", "\(getpid())"]).1.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0 }
    let m = f()
    let b = Box(); for _ in 0..<3000 { let s = Sock(b.port); s.send("GET /x HTTP/1.1\r\n\r\n"); _ = s.response() }
    let ok = timed(b).1 == 200; usleep(500_000)
    check(ok && open() - a < 10, "3000 quick strangers: descriptors +\(open() - a), rss +\(f() - m) KB")
    b.server.stop()
}
func stops() {
    var bad = 0, worst = 0.0
    for i in 0..<150 {
        let b = Box(); let s = Sock(b.port, receiveBuffer: 8192); s.send(b.req("big"))
        while s.buf.count < (i % 5) << 18 { if s.more() <= 0 { break } }
        if i % 3 == 0 { usleep(20_000) }
        let t = now(); b.server.stop(); let e = s.closes(within: 3); worst = max(worst, now() - t); if !e || s.buf.count >= big.count { bad += 1 }
        let q = Sock(b.port); if q.connected && !q.closes(within: 1) { bad += 1 }
    }
    check(bad == 0, "150 stops in mid answer: \(bad) bad, slowest \(String(format: "%.3f", worst)) s")
    let l = run("/usr/sbin/lsof", ["-nP", "-a", "-p", "\(getpid())", "-iTCP"]).1
    check(wait(5) { !run("/usr/sbin/lsof", ["-nP", "-a", "-p", "\(getpid())", "-iTCP"]).1.contains("LISTEN") }, "nothing listening after stop; sockets then:\n\(l.prefix(600))")
}
func playerError() {
    for mode in ["404 master", "junk master", "404 pieces", "server gone"] {
        let b = Box(respond: { p in
            if mode == "junk master" { return ("application/vnd.apple.mpegurl", Data("nonsense".utf8)) }
            if mode == "404 pieces" && p == "master.m3u8" { return ("application/vnd.apple.mpegurl", Data("#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4,\nx.ts\n#EXT-X-ENDLIST\n".utf8)) }
            return nil })
        let url = b.server.address.appendingPathComponent("master.m3u8")
        if mode == "server gone" { b.server.stop() }
        let i = AVPlayerItem(url: url), p = AVPlayer(playerItem: i); p.isMuted = true; p.play()
        let end = now() + 12
        while i.status != .failed && i.error == nil && now() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
        let e = i.error.map { ($0 as NSError).description } ?? "?"
        let c = i.errorLog()?.events.suffix(3).map { "\($0.errorStatusCode) \($0.errorComment ?? "")" } ?? []
        check(!e.contains(b.token) && !"\(c)".contains(b.token), "player failure (\(mode), status \(i.status.rawValue)) carries no token: \((e + "\(c)").replacingOccurrences(of: b.token, with: "<TOKEN>").prefix(700))")
        p.replaceCurrentItem(with: nil); b.server.stop()
    }
}
/// A stop in mid answer, and what both ends of the connection look like when the client is not told. `full`: its window is shut by then.
func why() {
    for (name, prep) in [("window full", { (s: Sock) in usleep(100_000) }), ("reading on", { s in while s.buf.count < 3 << 20 { if s.more() <= 0 { break } } }),
                         ("read 256 KB, then 20 ms still", { s in while s.buf.count < 1 << 18 { if s.more() <= 0 { break } }; usleep(20_000) })] as [(String, (Sock) -> Void)] {
        for buffer in [8192, 65536, 0] as [Int32] {
            var hung = 0, worst = 0.0, shown = ""
            for _ in 0..<12 {
                let b = Box(); let s = Sock(b.port, receiveBuffer: buffer == 0 ? nil : buffer)
                var tv = timeval(tv_sec: 1, tv_usec: 0); setsockopt(s.fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                s.send(b.req("big")); prep(s)
                let t = now(); b.server.stop(); var e = false
                while now() - t < 1.9 { let n = s.more(); if n == 0 || n < 0 && errno == ECONNRESET { e = true; break }; if n < 0 { break } }
                if !e {
                    hung += 1
                    if shown.isEmpty { shown = run("/bin/sh", ["-c", "netstat -anp tcp | grep '[.]\(b.port) '"]).1 }
                    while !e && now() - t < 6 { let n = s.more(); e = n == 0 || n < 0 && errno == ECONNRESET }
                    if !e { shown += "     still nothing after 6 s\n" }
                } 
                worst = max(worst, now() - t)
            }
            print("NOTE stop, client \(name), receive buffer \(buffer): \(hung)/12 not told within 1 s, slowest \(String(format: "%.2f", worst)) s\n\(shown)")
        }
    }
}
func leak() {
    let b = Box()
    for k in 0..<5 { for _ in 0..<2000 { autoreleasepool { let s = Sock(b.port); s.send("GET /x HTTP/1.1\r\n\r\n"); _ = s.response() } }; usleep(500_000); print("NOTE after \((k + 1) * 2000) strangers: footprint \(footprintNow() >> 10) KB, live \(b.server.connectionCounts.live)") }
}
func footprintNow() -> Int {
    var info = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
    _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
    return Int(info.phys_footprint)
}
/// A client that connects just as the server stops.
func race() {
    for (name, gap) in [("at once", 0), ("0.2 ms", 200), ("1 ms", 1000), ("5 ms", 5000)] as [(String, UInt32)] {
        var hung = 0, gone = 0, shown = ""
        for _ in 0..<40 {
            let b = Box(); let s = Sock(b.port); s.send(b.req("big")); if gap > 0 { usleep(gap) }
            var tv = timeval(tv_sec: 1, tv_usec: 0); setsockopt(s.fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            let live = b.server.connectionCounts.live
            b.server.stop()
            var e = false; let t = now()
            while now() - t < 1 { let n = s.more(); if n == 0 || n < 0 && errno == ECONNRESET { e = true; break }; if n < 0 { break } }
            if e { gone += 1 } else { hung += 1; if shown.isEmpty { shown = "     served at stop: \(live), got \(s.buf.count) bytes, connected \(s.connected), errno \(errno)\n" + run("/bin/sh", ["-c", "netstat -anp tcp | grep '[.]\(b.port) '"]).1 } }
        }
        print("NOTE connect, ask, stop after \(name): \(gone) told, \(hung) left hanging\n\(shown)")
    }
}
func hold() {
    let b = Box(); for _ in 0..<3000 { autoreleasepool { let s = Sock(b.port); s.send("GET /x HTTP/1.1\r\n\r\n"); _ = s.response() } }
    usleep(1_000_000); print("live \(b.server.connectionCounts.live)")
    print(run("/usr/bin/heap", ["-s", "\(getpid())"]).1.split(separator: "\n").prefix(45).joined(separator: "\n"))
}
switch CommandLine.arguments.last! { case "race": race(); case "hold": hold(); case "why": why(); case "leak": leak(); case "a": strangers(); case "b": slowClose(); deadWaiters(); playerError(); default: fds(); stops() }
print("\(passed) passed, \(failed) failed")

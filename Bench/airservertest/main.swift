import Foundation
// AirPlayServer on loopback only: HTTP rules, hostile requests, many clients, stop, memory, the trace, and the choice of address
// (as a pure function). Build: zsh Bench/airstream/build.sh OUT Bench/airservertest/main.swift Bench/airstream/AirPlayServer.swift

signal(SIGPIPE, SIG_IGN)
let traceFile = NSTemporaryDirectory() + "ffwd-airserver-\(getpid()).log"
setenv("FFWD_TRACE", traceFile, 1)
DispatchQueue.global().asyncAfter(deadline: .now() + 150) { print("FAIL watchdog: the harness hung"); exit(2) }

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
    /// A chunked body, read to its last chunk; `whole` false: the connection ended before it.
    func chunks() -> (head: String, body: Data, whole: Bool)? {
        while buf.range(of: Data("\r\n\r\n".utf8)) == nil { if more() <= 0 { return nil } }
        let e = buf.range(of: Data("\r\n\r\n".utf8))!, head = String(decoding: buf[buf.startIndex..<e.lowerBound], as: UTF8.self)
        buf = Data(buf[e.upperBound...])
        var body = Data()
        while true {
            while buf.range(of: Data("\r\n".utf8)) == nil { if more() <= 0 { return (head, body, false) } }
            let l = buf.range(of: Data("\r\n".utf8))!
            guard let n = Int(String(decoding: buf[buf.startIndex..<l.lowerBound], as: UTF8.self), radix: 16) else { return (head, body, false) }
            buf = Data(buf[l.upperBound...])
            while buf.count < n + 2 { if more() <= 0 { return (head, body, false) } }
            body.append(buf.prefix(n)); buf = Data(buf.dropFirst(n + 2))
            if n == 0 { return (head, body, true) }
        }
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

func addresses() {
    typealias I = AirPlayServer.Interface
    func i(_ n: String, _ a: String, _ up: Bool = true) -> I { I(name: n, ipv4: [a], up: up) }
    func pick(_ l: [I], _ p: String?) -> String? { AirPlayServer.lanAddress(l, primary: p) }
    check(pick([i("en0", "192.168.1.2"), i("en1", "10.0.0.5")], "en1") == "10.0.0.5", "the default-route interface wins")
    check(pick([i("utun3", "10.8.0.2"), i("en0", "192.168.1.2")], "utun3") == "192.168.1.2", "default route on a VPN: en0, never utun")
    check(pick([i("en0", "203.0.113.9"), i("en1", "172.16.4.4")], "en0") == "172.16.4.4", "public address on the default route is not used")
    check(pick([i("awdl0", "192.168.9.1"), i("llw0", "192.168.9.2"), i("bridge100", "192.168.64.1"), i("utun0", "10.0.0.1"), i("lo0", "127.0.0.1")], "bridge100") == nil, "awdl, llw, bridge, utun, lo: none")
    check(pick([i("en0", "169.254.3.3")], "en0") == "169.254.3.3", "link-local when there is nothing else")
    check(pick([i("en0", "169.254.3.3"), i("en5", "192.168.2.2")], "en0") == "192.168.2.2", "private before link-local")
    check(pick([i("en0", "100.64.1.1"), i("en1", "172.32.0.1"), i("en2", "192.169.0.1")], "en0") == nil, "100.64/10 and near misses are not private")
    check(pick([i("en0", "192.168.1.2", false), i("en1", "192.168.1.3")], "en0") == "192.168.1.3", "an interface that is down is skipped")
    check(pick([i("en10", "10.0.0.10"), i("en2", "10.0.0.2")], nil) == "10.0.0.2", "no default route: the lowest en number")
    check(pick([], nil) == nil, "no interfaces: none")
}

// MARK: HTTP

func basics() {
    let b = Box()
    check(b.server.address.absoluteString == "http://127.0.0.1:\(b.port)/\(b.token)/" && b.token.count == 32 && b.token.allSatisfy(\.isHexDigit), "address and 128-bit token")
    check(Box().token != b.token, "a new token each time")
    let lsof = run("/usr/sbin/lsof", ["-nP", "-a", "-p", "\(getpid())", "-iTCP", "-sTCP:LISTEN"]).1
    check(lsof.contains("127.0.0.1:\(b.port)") && !lsof.contains("*:"), "listens on loopback only")

    let g = b.get(b.req("a.bin"))
    check(g?.status == 200 && g?.body == small && g?.headers["content-type"] == "video/mp4" && g?.headers["content-length"] == "1000"
          && g?.headers["cache-control"] == "no-store" && g?.headers["accept-ranges"] == "bytes", "GET 200 with headers")
    let s = Sock(b.port); s.send(b.req("a.bin", "HEAD"))
    let h = s.response(head: true); s.send(b.req("master.m3u8"))
    let after = s.response()
    check(h?.status == 200 && h?.headers["content-length"] == "1000" && after?.headers["content-type"] == "application/vnd.apple.mpegurl" && after?.body.count == 8, "HEAD has no body; the next request reads cleanly")
    check(b.get(b.req("nothing"))?.status == 404, "nil from respond is 404")
    check(b.get(b.req("empty"))?.status == 200, "an empty answer is 200")

    let before = calls.value
    let other = String(repeating: "0", count: 32)
    let wrong = ["GET /\(other)/a.bin", "GET /a.bin", "GET /", "GET /\(b.token)", "GET //\(b.token)/a.bin", "GET /\(b.token)x/a.bin", "GET /\(b.token.dropLast())/a.bin",
                 "GET /x/../\(b.token)/a.bin", "GET /\(b.token.uppercased())/a.bin", "GET http://127.0.0.1/\(b.token)/a.bin", "POST /\(other)/a.bin", "GET *"]
    let bad = wrong.map { b.get("\($0) HTTP/1.1\r\n\r\n") }
    check(bad.allSatisfy { $0?.status == 404 && $0?.body.isEmpty == true && $0?.headers["content-type"] == nil && $0?.headers["allow"] == nil } && calls.value == before, "wrong token in \(wrong.count) forms: bare 404, respond not asked")

    for p in ["../etc/passwd", "../../../../etc/passwd", "%2e%2e/%2e%2e/etc/passwd", "a/../../b?x=1", "/etc/passwd"] {
        calls.forget()
        let r = b.get(b.req(p))
        check(r?.status == 404 && calls.last == p, "traversal \(p): respond gets exactly that, 404")
    }
    let m = calls.value
    for method in ["POST", "PUT", "DELETE", "OPTIONS", "get"] {
        let r = b.get(b.req("a.bin", method))
        check(r?.status == 405 && r?.headers["allow"] == "GET, HEAD", "\(method) is 405")
    }
    check(calls.value == m, "405 never asks respond")

    func ranged(_ r: String, _ path: String = "a.bin") -> Response? { b.get(b.req(path, "GET", "Range: \(r)\r\n")) }
    func is206(_ r: String, _ a: Int, _ z: Int) {
        let x = ranged(r)
        check(x?.status == 206 && x?.headers["content-range"] == "bytes \(a)-\(z)/1000" && x?.body == small.subdata(in: a..<z + 1), "range \(r) is 206 \(a)-\(z)")
    }
    is206("bytes=0-1", 0, 1); is206("bytes=10-19", 10, 19); is206("bytes=990-", 990, 999); is206("bytes=-5", 995, 999)
    is206("bytes=-5000", 0, 999); is206("bytes=500-99999999999999999999999", 500, 999); is206("bytes=999-999", 999, 999)
    for r in ["bytes=1000-", "bytes=2000-3000", "bytes=-0", "bytes=99999999999999999999-"] {
        let x = ranged(r)
        check(x?.status == 416 && x?.headers["content-range"] == "bytes */1000" && x?.body.isEmpty == true, "range \(r) is 416")
    }
    check(ranged("bytes=0-", "empty")?.status == 416, "a range of nothing is 416")
    for r in ["bytes=9-3", "bytes=0-1,5-6", "bytes=a-b", "bytes=-", "bytes=+1-2", "bytes=1--2", "chunks=0-1", "bytes"] {
        let x = ranged(r)
        check(x?.status == 200 && x?.body.count == 1000, "range \(r) is ignored")
    }
    check(b.get(b.req("a.bin", "HEAD", "Range: bytes=0-1\r\n"), head: true)?.status == 200, "Range on HEAD is ignored")

    let k = Sock(b.port)
    var ok = true
    for _ in 0..<20 { k.send(b.req("a.bin")); ok = ok && k.response()?.body == small }
    check(ok, "20 requests on one connection")
    let p = Sock(b.port)
    p.send(b.req("a.bin") + b.req("master.m3u8") + b.req("nothing") + "\r\n" + b.req("medium") + b.req("a.bin", "GET", "Range: bytes=1-2\r\n"))
    let r = (0..<5).compactMap { _ in p.response() }
    check(r.map(\.status) == [200, 200, 404, 200, 206] && r.map(\.body.count) == [1000, 8, 0, 200_000, 2], "five pipelined requests, in order")
    let d = Sock(b.port)
    for byte in b.req("a.bin").utf8 { d.send(Data([byte])); usleep(500) }
    check(d.response()?.body == small, "a request sent a byte at a time")
    let half = Sock(b.port); half.send(b.req("a.bin") + b.req("master.m3u8")); shutdown(half.fd, SHUT_WR)
    check(half.response()?.body == small && half.response()?.body.count == 8 && half.closes(), "client half-closes: both answered, then closed")

    func oneThenClose(_ raw: String, _ status: Int, _ what: String) {
        let s = Sock(b.port); s.send(raw)
        let x = s.response()
        check(x?.status == status && x?.headers["connection"] == "close" && s.closes(), what)
    }
    oneThenClose(b.req("a.bin", "GET", "Connection: close\r\n"), 200, "Connection: close is honoured")
    oneThenClose(b.req("a.bin", version: "HTTP/1.0"), 200, "HTTP/1.0 closes")
    oneThenClose(b.req("a.bin", "POST", "Content-Length: 5\r\n") + "hello", 405, "a body closes the connection")
    oneThenClose(b.req("a.bin", "GET", "Transfer-Encoding: chunked\r\n") + "0\r\n\r\n", 200, "chunked closes the connection")
    oneThenClose(b.req("a.bin", "GET", "Content-Length: 40\r\n") + b.req("a.bin"), 200, "a body is not read as the next request")
    let m2 = calls.value
    oneThenClose("garbage\r\n\r\n", 400, "nonsense is 400")
    oneThenClose("GET /x\r\n\r\n", 400, "no version is 400")
    oneThenClose("GET /x HTTP/2.0\r\n\r\n", 400, "other version is 400")
    oneThenClose("GET  /x HTTP/1.1\r\n\r\n", 400, "two spaces is 400")
    oneThenClose(b.req("a.bin", "GET", "no colon here\r\n"), 400, "a header without a colon is 400")
    oneThenClose(b.req("a.bin", "GET", "X: \(String(repeating: "a", count: 17_000))\r\n"), 431, "17 KB of header is 431")
    oneThenClose(String(repeating: "a", count: 40_000), 431, "endless line is 431")
    check(calls.value == m2, "none of those reached respond")
    check(b.get(b.req("a.bin", "GET", "X: \(String(repeating: "a", count: 15_000))\r\n"))?.status == 200, "15 KB of header is fine")
    var junk = Data((0..<4000).map { _ in UInt8.random(in: 0...255) }); junk.append(Data("\r\n\r\n".utf8))
    let j = Sock(b.port); j.send(junk); shutdown(j.fd, SHUT_WR)
    check(j.closes(), "binary junk: closed")
    usleep(200_000)
    let open = b.server.connectionCounts.live
    for _ in 0..<20 { Sock(b.port).send("GET /\(b.token)/a.b") }
    check(wait { b.server.connectionCounts.live <= open } && b.get(b.req("a.bin"))?.status == 200, "20 clients that vanish mid-request are forgotten")

    // curl
    let base = b.server.address.absoluteString
    let c1 = run("/usr/bin/curl", ["-sS", "-i", "--max-time", "5", base + "master.m3u8"])
    check(c1.0 == 0 && c1.1.contains("200 OK") && c1.1.contains("#EXTM3U"), "curl GET")
    let c2 = run("/usr/bin/curl", ["-sS", "-D", "-", "-o", "/dev/null", "--max-time", "5", "-r", "0-99", base + "a.bin"])
    check(c2.1.contains("206") && c2.1.contains("bytes 0-99/1000"), "curl range")
    let c3 = run("/usr/bin/curl", ["-sS", "-I", "--max-time", "5", base + "big"])
    check(c3.1.contains("Content-Length: \(big.count)"), "curl HEAD")
    let c4 = run("/usr/bin/curl", ["-sS", "-v", "--max-time", "5", "-o", "/dev/null", "-o", "/dev/null", base + "a.bin", base + "medium"])
    check(c4.0 == 0 && c4.1.lowercased().contains("re-using"), "curl re-uses the connection")
    calls.forget()
    let c5 = run("/usr/bin/curl", ["-sS", "-i", "--path-as-is", "--max-time", "5", base + "../../etc/passwd"])
    check(c5.1.contains("404") && calls.last == "../../etc/passwd", "curl --path-as-is traversal is 404")
    let c6 = run("/usr/bin/curl", ["-sS", "--max-time", "8", "-o", "/dev/null", "-w", "%{http_code} %{size_download}", base + "big"])
    check(c6.1 == "200 \(big.count)", "curl gets all 100 MB")
    b.server.stop()
}

// MARK: limits

func limits() {
    let b = Box(idle: 1)
    var t = now()
    let h = Sock(b.port); h.send("GET /\(b.token)/a.bin HTTP/1.1\r\n")
    check(h.closes() && now() - t > 0.7, "half a request is closed after the idle time")
    let q = Sock(b.port); t = now()
    check(q.closes() && now() - t > 0.7, "a silent connection is closed after the idle time")
    let drip = Sock(b.port); t = now()
    while now() - t < 4 { if !drip.send("a") { break }; usleep(200_000) }
    check(now() - t < 2.5, "a request dribbled in is dropped too (\(String(format: "%.1f", now() - t)) s)")
    let stuck = Sock(b.port, receiveBuffer: 4096); stuck.send(b.req("big"))
    check(wait { b.server.connectionCounts.live > 0 } && wait(6) { b.server.connectionCounts.live == 0 }, "a client that stops reading is dropped")
    let kept = Sock(b.port); kept.send(b.req("a.bin"))
    check(kept.response()?.status == 200 && kept.closes(), "an idle kept-alive connection is closed")
    b.server.stop()

    let few = Box(max: 2)
    let a = Sock(few.port), c = Sock(few.port)
    a.send(few.req("a.bin")); c.send(few.req("a.bin"))
    let both = a.response()?.status == 200 && c.response()?.status == 200
    t = now()
    let third = few.get(few.req("a.bin"))
    check(both && third?.status == 200 && now() - t < 3, "full of idle connections: a new one is let in (\(String(format: "%.1f", now() - t)) s)")
    check(few.server.connectionCounts.peak == 2, "never more than the limit")
    few.server.stop()
}

func parallel() {
    for (name, rounds) in [("40 clients at once", 1), ("40 clients, 5 requests each", 5)] {
        let b = Box()
        let ok = Count()
        let group = DispatchGroup()
        for _ in 0..<40 {
            group.enter()
            Thread.detachNewThread {
                var s = Sock(b.port)
                let started = now()
                for _ in 0..<rounds {
                    s.send(b.req("slow"))
                    guard let r = s.response(), r.body == small else { print("     client: connected=\(s.connected) got \(s.buf.count) bytes errno \(errno) after \(now() - started) s"); break }
                    ok.add("")
                    if r.headers["connection"] == "close" { s = Sock(b.port) }
                }
                group.leave()
            }
        }
        let done = group.wait(timeout: .now() + 20) == .success
        let peak = b.server.connectionCounts.peak
        check(done && ok.value == 40 * rounds && peak <= 32, "\(name): \(ok.value)/\(40 * rounds), peak \(peak)")
        b.server.stop()
    }
    let b = Box()
    let many = (0..<120).map { _ in Sock(b.port) }
    usleep(300_000)
    check(b.server.connectionCounts.live <= 32, "120 silent connections: \(b.server.connectionCounts.live) served, the rest wait or are refused")
    b.server.stop()
    check(many.allSatisfy { !$0.connected || $0.closes(within: 2) }, "stop ends all 120")
    for n in [32, 96, 200] {       // strangers holding every place, and coming back
        let b = Box()
        var held = (0..<n).map { _ in Sock(b.port) }
        usleep(400_000)
        let t = now(), r = b.get(b.req("a.bin"))
        check(r?.status == 200 && now() - t < 2.5, "\(n) silent strangers don't shut the TV out (\(String(format: "%.2f", now() - t)) s)")
        held.removeAll(); b.server.stop()
    }
}

// MARK: stop

final class Held {}
func stopping() {
    weak var weakServer: AirPlayServer?
    weak var weakHeld: Held?
    var port = 0
    do {
        let held = Held(); weakHeld = held
        let b = Box(respond: { [held] in _ = held; return answers($0) })
        weakServer = b.server; port = b.port
        let s = Sock(b.port, receiveBuffer: 8192); s.send(b.req("big"))
        while s.buf.count < 1 << 20 { if s.more() <= 0 { break } }
        let second = Sock(b.port); second.send(b.req("a.bin")); _ = second.response()
        let t = now()
        b.server.stop()
        let ended = s.closes(within: 5)
        check(ended && s.buf.count < big.count && now() - t < 1, "stop during 100 MB: ends at once after \(s.buf.count >> 20) MB (ended \(ended), \(String(format: "%.2f", now() - t)) s, errno \(errno))")
        check(second.closes(within: 1), "stop ends an idle connection too")
        check(b.server.connectionCounts.live == 0, "no connections left")
        b.server.stop()
        check(true, "stop twice")
    }
    check(wait { weakServer == nil && weakHeld == nil }, "server and what respond captured are released")
    check(wait { !Sock(port).connected }, "the port is closed")

    do {      // deinit alone
        let held = Held(); weakHeld = held
        var b: Box? = Box(respond: { [held] in _ = held; return answers($0) })
        weakServer = b!.server; port = b!.port
        let s = Sock(port); s.send(b!.req("a.bin")); _ = s.response()
        b = nil
        check(s.closes(within: 1), "deinit ends connections")
    }
    check(wait { weakServer == nil && weakHeld == nil && !Sock(port).connected }, "deinit closes the port and releases everything")

    let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
    let asked = Count()
    let b = Box(respond: { asked.add($0); entered.signal(); _ = release.wait(timeout: .now() + 5); return ("video/mp4", small) })
    let s = Sock(b.port); s.send(b.req("one") + b.req("two"))
    _ = entered.wait(timeout: .now() + 3)
    let t = now(); b.server.stop()
    check(now() - t < 0.5, "stop doesn't wait for a running respond")
    check(s.closes(within: 1) && s.buf.isEmpty, "the connection ends while respond is still running, nothing sent")
    release.signal(); usleep(200_000)
    check(asked.value == 1, "respond is not called again after stop")

    var inner: AirPlayServer?
    let n = Box(respond: { _ in inner?.stop(); return ("video/mp4", small) })
    inner = n.server
    let ns = Sock(n.port); ns.send(n.req("x"))
    check(ns.closes(within: 2) && ns.buf.isEmpty, "stop from inside respond")
    inner = nil

    var hung = 0           // stopped in the instant a client connects: it is told, not left waiting
    for _ in 0..<40 { let r = Box(), s = Sock(r.port); s.send(r.req("a.bin")); r.server.stop(); if !s.closes(within: 1) { hung += 1 } }
    check(hung == 0, "stop right after a connection: \(hung) of 40 left waiting")

    for _ in 0..<30 {      // stop racing with requests and other stops
        let r = Box()
        let g = DispatchGroup()
        for _ in 0..<6 { DispatchQueue.global().async(group: g) { let s = Sock(r.port); s.send(r.req("medium")); _ = s.response() } }
        for _ in 0..<3 { DispatchQueue.global().async(group: g) { usleep(UInt32.random(in: 0...3000)); r.server.stop() } }
        if g.wait(timeout: .now() + 10) != .success { check(false, "stop race hung"); return }
    }
    check(true, "30 rounds of stops racing requests")
}

// MARK: answers made while they are sent

func live() {
    let stopped = Locked(0.0), ended = Locked(0), begun = DispatchSemaphore(value: 0), made = Locked(0)
    /// Waits as a maker does between its fragments, and notes when it was told to stop.
    func pause(_ s: Double, _ stop: Locked<Bool>) -> Bool {
        let until = now() + s
        while now() < until { if stop.value { stopped.value = now(); return false }; usleep(2000) }
        return true
    }
    let s = AirPlayServer(loopbackOnly: true, idleTimeout: 2, respond: { r in
        func body(_ f: @escaping ((Data) -> Void) -> Bool) -> AirAnswer { AirAnswer(type: "video/mp4", body: .live({ out in made.mutate { $0 += 1 }; begun.signal(); defer { ended.mutate { $0 += 1 } }; return f(out) })) }
        switch r.path {
        case "three": return body { out in for _ in 0..<3 { guard pause(0.1, r.stop) else { return false }; out(small) }; return true }
        case "large": return body { out in out(medium + medium); out(Data()); out(small); return true }
        case "none": return body { _ in true }
        case "fails": return body { _ in false }
        case "breaks": return body { out in out(small); return false }
        case "long": return body { out in out(small); guard pause(6, r.stop) else { return false }; out(small); return true }
        case "waits": return body { out in guard pause(6, r.stop) else { return false }; out(small); return true }
        case "endless": return body { out in while !r.stop.value { out(medium) }; stopped.value = now(); return false }
        case "whole": begun.signal(); _ = pause(6, r.stop); ended.mutate { $0 += 1 }; return AirAnswer(type: "video/mp4", body: .whole(small))
        default: return nil
        }
    })!
    let port = s.address.port!, token = s.address.pathComponents[1]
    func req(_ p: String, _ m: String = "GET", _ x: String = "", _ v: String = "HTTP/1.1") -> String { "\(m) /\(token)/\(p) \(v)\r\nHost: x\r\n\(x)\r\n" }
    let c = Sock(port); c.send(req("three") + req("large") + req("none") + req("fails") + req("three"))
    let a = c.chunks(), b = c.chunks(), n = c.chunks(), f = c.response(), again = c.chunks()
    check(a?.whole == true && a?.body == small + small + small && a!.head.contains("200 OK") && a!.head.contains("Transfer-Encoding: chunked") && !a!.head.contains("Content-Length"), "live: three parts, chunked")
    check(b?.whole == true && b?.body == medium + medium + small, "live: a part larger than a chunk, and an empty one")
    check(n?.whole == true && n?.body.isEmpty == true && f?.status == 404 && again?.whole == true, "live: nothing at all is an empty 200, failing before the first byte is 404; five on one connection")
    let k = Sock(port); k.send(req("breaks")); let broken = k.chunks()
    check(broken?.whole == false && broken?.body == small, "live: failing later ends the connection without the last chunk")
    let was = made.value, h = Sock(port); h.send(req("three", "HEAD") + req("three", "GET", "Range: bytes=500-1499\r\n"))
    let hr = h.response(head: true); check(hr?.status == 200 && hr?.headers["transfer-encoding"] == "chunked", "live: HEAD answers without making it")
    let part = h.response(); check(part?.status == 206 && part?.headers["content-range"] == "bytes 500-1499/3000" && part?.body == small[500...] + small[..<500] && made.value == was + 1, "live: a range is taken from the whole")
    let old = Sock(port); old.send(req("three", "GET", "", "HTTP/1.0")); let o = old.response()
    check(o?.status == 200 && o?.headers["content-length"] == "3000" && o?.headers["transfer-encoding"] == nil && old.closes(), "live: HTTP/1.0 gets it whole")
    let bye = Sock(port); bye.send(req("three", "GET", "Connection: close\r\n")); let by = bye.chunks()
    check(by?.whole == true && by!.head.contains("Connection: close") && bye.closes(), "live: Connection: close is honoured")
    let half = Sock(port); half.send(req("three")); shutdown(half.fd, SHUT_WR)
    check(half.chunks()?.whole == true && half.closes(), "live: a client that only half-closes gets it all")
    let u = run("/usr/bin/curl", ["-sS", "--max-time", "5", "-o", "/dev/null", "-w", "%{http_code} %{size_download}", s.address.absoluteString + "three"]); check(u.1 == "200 3000", "live: curl")

    while begun.wait(timeout: .now()) == .success {}
    for (path, what) in [("long", "after the first part"), ("waits", "before any"), ("whole", "a whole answer")] {
        for reset in [false, true] {
            stopped.value = 0
            var g: Sock? = Sock(port); g!.send(req(path)); _ = begun.wait(timeout: .now() + 2); usleep(150_000)
            if reset { var l = linger(l_onoff: 1, l_linger: 0); setsockopt(g!.fd, SOL_SOCKET, SO_LINGER, &l, socklen_t(MemoryLayout<linger>.size)) }
            let t = now(); g = nil
            check(wait(1) { stopped.value > 0 } && stopped.value - t < 0.1, "live: \(reset ? "reset" : "hung up") \(what): told to stop after \(String(format: "%.0f", (stopped.value - t) * 1000)) ms")
        }
    }
    stopped.value = 0
    let slow = Sock(port, receiveBuffer: 4096), t = now(); slow.send(req("endless"))
    check(wait(5) { stopped.value > 0 } && stopped.value - t < 4, "live: a client that stops reading is dropped, and the making ends")
    stopped.value = 0; while begun.wait(timeout: .now()) == .success {}
    let last = Sock(port); last.send(req("waits")); _ = begun.wait(timeout: .now() + 2); let q = now(); s.stop()
    check(wait(1) { stopped.value > 0 } && stopped.value - q < 0.1 && last.closes(within: 1), "live: stopping the server ends the making")
    check(wait { ended.value >= made.value }, "live: every making has ended (\(made.value))")
}

// MARK: memory

func footprint() -> Int {
    var info = task_vm_info_data_t()
    var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
    _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
    return Int(info.phys_footprint)
}
func memory() {
    let b = Box()
    func round(_ count: Int) -> Bool {
        var ok = true
        var s = Sock(b.port)
        for i in 0..<count {
            autoreleasepool {
                if i % 10 == 0 { s = Sock(b.port) }
                let path = i % 4 == 0 ? "medium" : "a.bin"
                if i % 3 == 0 { s.send(b.req(path, "GET", "Range: bytes=10-\r\n")) } else { s.send(b.req(path)) }
                ok = ok && s.response() != nil
            }
        }
        return ok
    }
    _ = round(500); usleep(500_000)
    let before = footprint()
    let ok = round(2000); usleep(500_000)
    let grown = footprint() - before
    check(ok && grown < 8 << 20, "2000 requests: all answered, footprint \(before >> 20) MB, grew \(grown / 1024) KB")
    check(wait { b.server.connectionCounts.live == 0 } || b.server.connectionCounts.live <= 1, "connections don't pile up (\(b.server.connectionCounts.live) left)")
    b.server.stop()
}

// MARK: trace

func trace() {
    let b = Box()
    _ = b.get(b.req("a.bin", "GET", "Range: bytes=0-9\r\n"))
    _ = b.get("GET /secretguess/a.bin HTTP/1.1\r\n\r\n")
    let s = Sock(b.port, receiveBuffer: 8192); s.send(b.req("big")); while s.buf.count < 100_000 { if s.more() <= 0 { break } }
    b.server.stop(); usleep(300_000)
    Trace.q.sync {}
    let log = (try? String(contentsOfFile: traceFile, encoding: .utf8)) ?? ""
    let lines = log.split(separator: "\n")
    check(lines.contains { $0.contains("127.0.0.1:") && $0.contains("GET /a.bin range=bytes=0-9 206 bytes=10/10 ms=") }, "trace: peer, method, path, range, status, bytes, ms")
    check(lines.contains { $0.contains("/big ") && $0.hasSuffix(" aborted") }, "trace: a response cut short says so")
    check(!log.contains(b.token) && !log.contains("secretguess"), "trace: no token, no path for a wrong one")
    if let l = lines.first(where: { $0.contains("range=bytes=0-9") }) { print("     e.g. \(l)") }
}

if CommandLine.arguments.contains("parallel") { for _ in 0..<15 { parallel() } } else { addresses(); basics(); limits(); live(); parallel(); stopping(); memory(); trace() }
try? FileManager.default.trashItem(at: URL(fileURLWithPath: traceFile), resultingItemURL: nil)
print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)

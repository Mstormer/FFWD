import Foundation
import Network
import SystemConfiguration

/// A tiny HTTP/1.1 server for one stream: the TV (or AVPlayer) fetches the live-made HLS pieces from it. Every address starts with a
/// random token, so nobody else on the network can read the film. GET and HEAD only, and it never touches a file itself.
final class AirPlayServer {
    /// http://<host>:<port>/<token>/ (append "master.m3u8").
    let address: URL
    private let core: Core

    /// `respond` blocks; it is called on background queues, several at once. `idleTimeout` and `maxConnections` are for harnesses.
    /// The address is chosen once: if the Mac changes networks the TV loses the stream anyway, and AirPlay has to be started again.
    init?(loopbackOnly: Bool, idleTimeout: Double = 60, maxConnections: Int = 32,
          respond: @escaping (AirRequest) -> AirAnswer?) {
        guard let host = loopbackOnly ? "127.0.0.1" : Self.lanAddress(Self.interfaces(), primary: Self.primaryInterface()),
              let ip = IPv4Address(host) else { return nil }
        var random = SystemRandomNumberGenerator()
        let token = (0..<2).map { _ in String(format: "%016llx", random.next() as UInt64) }.joined()
        let core = Core(token: token, idleTimeout: idleTimeout, maxConnections: maxConnections, respond: respond)
        guard let port = core.listen(on: ip), let url = URL(string: "http://\(host):\(port)/\(token)/") else { core.stop(); return nil }
        self.core = core; address = url
    }

    deinit { core.stop() }

    /// Closes the listener and every connection at once. Safe from any thread and safe twice. It does not wait: a `respond` already
    /// running finishes and its answer is thrown away; none is started afterwards.
    func stop() { core.stop() }

    /// Connections being served now, and the most there have been.
    var connectionCounts: (live: Int, peak: Int) { core.counts }

    // MARK: which address

    struct Interface { var name: String; var ipv4: [String]; var up: Bool }

    /// The address the TV can reach: only Ethernet or Wi-Fi (en*), so never a VPN, AirDrop or bridge interface. The interface with the
    /// default route wins when it has a private address; else the first with a private one, else the first link-local one.
    static func lanAddress(_ list: [Interface], primary: String?) -> String? {
        func number(_ n: String) -> Int? { n.hasPrefix("en") ? Int(n.dropFirst(2)) : nil }
        let en = list.filter { $0.up && number($0.name) != nil }.sorted { number($0.name)! < number($1.name)! }
        func octets(_ s: String) -> [Int] { s.split(separator: ".").compactMap { Int($0) } }
        func isPrivate(_ s: String) -> Bool {
            let o = octets(s)
            return o.count == 4 && (o[0] == 10 || (o[0] == 172 && (16...31).contains(o[1])) || (o[0] == 192 && o[1] == 168))
        }
        func isLinkLocal(_ s: String) -> Bool { let o = octets(s); return o.count == 4 && o[0] == 169 && o[1] == 254 }
        if let p = en.first(where: { $0.name == primary }), let a = p.ipv4.first(where: isPrivate) { return a }
        let all = en.flatMap(\.ipv4)
        return all.first(where: isPrivate) ?? all.first(where: isLinkLocal)
    }

    private static func interfaces() -> [Interface] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return [] }
        defer { freeifaddrs(head) }
        var out: [Interface] = []
        for p in sequence(first: head, next: { $0?.pointee.ifa_next }) {
            guard let i = p?.pointee, let sa = i.ifa_addr, sa.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let up = i.ifa_flags & UInt32(IFF_UP) != 0 && i.ifa_flags & UInt32(IFF_RUNNING) != 0
            out.append(Interface(name: String(cString: i.ifa_name), ipv4: [String(cString: text)], up: up))
        }
        return out
    }

    private static func primaryInterface() -> String? {
        let v = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        return v?["PrimaryInterface"] as? String
    }

    // MARK: listener and connection table

    private final class Core {
        let token: [UInt8]
        let idleTimeout: Double
        private let maxConnections: Int
        private let lock = NSLock()
        private var respond: ((AirRequest) -> AirAnswer?)?
        private var here: IPv4Address?             // the address listened on
        private var listener: NWListener?
        private var live: [ObjectIdentifier: Client] = [:]
        private var leaving: [ObjectIdentifier: Client] = [:]      // answered and saying goodbye: holds a socket, not a place
        private var waiting: [NWConnection] = []      // over the limit: accepted, not read until a place is free
        private var peak = 0
        private var stopped = false, sweeping = false
        private let queue = DispatchQueue(label: "airplay.listener", qos: .userInitiated)

        init(token: String, idleTimeout: Double, maxConnections: Int, respond: @escaping (AirRequest) -> AirAnswer?) {
            self.token = Array(token.utf8); self.idleTimeout = idleTimeout
            self.maxConnections = max(1, maxConnections); self.respond = respond
        }

        func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
        var counts: (live: Int, peak: Int) { locked { (live.count, peak) } }
        var isStopped: Bool { locked { stopped } }
        var isCrowded: Bool { locked { !waiting.isEmpty } }

        /// The port the system chose; nil when the address can't be listened on.
        func listen(on ip: IPv4Address) -> UInt16? {
            let tcp = NWProtocolTCP.Options(); tcp.noDelay = true
            let p = NWParameters(tls: nil, tcp: tcp)
            p.requiredLocalEndpoint = .hostPort(host: .ipv4(ip), port: .any)
            guard let l = try? NWListener(using: p) else { return nil }
            let ready = DispatchSemaphore(value: 0)
            l.stateUpdateHandler = { state in
                switch state {
                case .ready, .cancelled: ready.signal()
                case .failed(let e): Trace.log("air: listener failed \(e)"); ready.signal()
                default: break
                }
            }
            l.newConnectionHandler = { [weak self] c in if let self { self.accept(c) } else { c.cancel() } }
            locked { listener = l; here = ip }
            l.start(queue: queue)
            guard ready.wait(timeout: .now() + 5) == .success, case .ready = l.state, let port = l.port?.rawValue, port != 0 else { return nil }
            Trace.log("air: listening on \(ip):\(port)")
            return port
        }

        private func accept(_ c: NWConnection) {
            lock.lock()
            if stopped { lock.unlock(); c.cancel(); return }
            if live.count < maxConnections { start(c); lock.unlock(); return }
            // the oldest goes, not the newcomer: a stranger's silent connections must not shut the TV out
            let over = waiting.count >= 2 * maxConnections ? waiting.removeFirst() : nil
            waiting.append(c)
            let first = !sweeping
            sweeping = true
            lock.unlock()
            over?.cancel()
            if first { sweep() }
        }

        /// While someone waits: makes room, now and every quarter of a second.
        private func sweep() {
            makeRoom()
            if locked({ sweeping = !stopped && !waiting.isEmpty; return sweeping }) { queue.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.sweep() } }
        }

        /// Call with the lock held.
        private func start(_ c: NWConnection) {
            let client = Client(c, self)
            live[ObjectIdentifier(client)] = client
            peak = max(peak, live.count)
            client.start()
        }

        /// First to go: connections that haven't shown the token in their first quarter of a second (a TV's request comes with the
        /// connection), as many as wait. Then a kept-alive one that has had nothing to say for a while.
        private func makeRoom() {
            let now = DispatchTime.now().uptimeNanoseconds
            let out: [Client] = locked {
                guard !waiting.isEmpty else { return [] }
                let strangers = live.values.filter { !$0.trusted && $0.born < now &- 250_000_000 }.sorted { $0.born < $1.born }
                if !strangers.isEmpty { return Array(strangers.prefix(waiting.count)) }
                return live.values.filter { ($0.idleSince ?? .max) < now &- 1_000_000_000 }.min { $0.idleSince! < $1.idleSince! }.map { [$0] } ?? []
            }
            out.forEach { $0.close() }
        }

        /// The client's last answer is out: its place goes to the next one while it says goodbye. False when too many are at that.
        func leave(_ client: Client) -> Bool {
            locked {
                guard leaving.count < maxConnections, live.removeValue(forKey: ObjectIdentifier(client)) != nil else { return false }
                leaving[ObjectIdentifier(client)] = client
                if !waiting.isEmpty { start(waiting.removeFirst()) }
                return true
            }
        }

        func closed(_ client: Client) {
            locked {
                leaving[ObjectIdentifier(client)] = nil
                guard live.removeValue(forKey: ObjectIdentifier(client)) != nil else { return }
                if !stopped, !waiting.isEmpty { start(waiting.removeFirst()) }
            }
        }

        func answer(_ r: AirRequest) -> AirAnswer? { locked { respond }?(r) }

        /// The peer is this Mac: it came from loopback, or from the very address listened on.
        func isHere(_ e: NWEndpoint) -> Bool {
            guard case .hostPort(.ipv4(let a), _) = e else { return false }
            return a.isLoopback || a.rawValue == locked { here }?.rawValue
        }

        /// Connections are closed with `cancel`, never `forceCancel`: its reset can be lost when the client's window is full, and the
        /// client would then wait forever.
        func stop() {
            lock.lock()
            if stopped { lock.unlock(); return }
            stopped = true
            let l = listener, clients = Array(live.values) + Array(leaving.values), rest = waiting, held = respond
            listener = nil; live = [:]; leaving = [:]; waiting = []; respond = nil
            lock.unlock()
            // its handler stays: a connection accepted just now still arrives there and is cancelled (without it, that client waited for nothing)
            l?.cancel()
            rest.forEach { $0.cancel() }
            clients.forEach { $0.stop.value = true; $0.connection.cancel() }
            withExtendedLifetime(held) {}      // whatever `respond` captured is released here, outside the lock
        }
    }

    // MARK: one connection

    /// Everything but `idleSince` and `trusted` (under the core's lock) lives on the connection's own queue. One response at a time: until it
    /// has been sent only a few KB more are read, so a slow or greedy client can't make memory pile up. The answer itself is made on `work`,
    /// so that the connection's queue is free to notice the client hanging up meanwhile: then `stop` is set and the making can end.
    private final class Client {
        private static let headerLimit = 16 * 1024, chunk = 256 * 1024
        let connection: NWConnection
        private unowned let core: Core      // every callback that outlives the table holds the core through `keep`
        private let keep: AnyObject
        private let queue = DispatchQueue(label: "airplay.client", qos: .userInitiated)
        private let work = DispatchQueue(label: "airplay.make", qos: .userInitiated)
        private enum Phase { case reading(served: Bool), answering(since: DispatchTime), leaving(allowance: Int) }
        private var phase = Phase.reading(served: false)
        private var receiving = false       // one read at a time, whatever the phase it was started in
        private var buffer = Data()
        private var peerClosed = false
        private var deadline = DispatchTime.distantFuture
        private var timer: DispatchSourceTimer?
        private let peer: String
        let stop = Locked(false)            // the connection is gone: what is being made for it can end
        var idleSince: UInt64?
        var trusted = false                 // it has shown the token
        let born = DispatchTime.now().uptimeNanoseconds

        init(_ c: NWConnection, _ core: Core) {
            connection = c; self.core = core; keep = core
            if case .hostPort(let h, let p) = c.endpoint { peer = "\(h):\(p)" } else { peer = "?" }
        }

        func start() {
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .failed, .cancelled: self?.close()
                default: break
                }
            }
            queue.async { [self] in
                guard !core.isStopped else { return }
                let t = DispatchSource.makeTimerSource(queue: queue)
                let every = max(0.05, min(1, core.idleTimeout / 4))
                t.schedule(deadline: .now() + every, repeating: every)
                t.setEventHandler { [weak self] in
                    guard let self, DispatchTime.now() >= self.deadline else { return }
                    self.close()
                }
                timer = t; t.resume()
                expect(served: false)
                connection.start(queue: queue)
                next(served: false)
            }
        }

        /// The whole request must arrive within the idle time, however slowly it dribbles in.
        private func expect(served: Bool) {
            deadline = .now() + (core.locked { trusted } ? core.idleTimeout : min(5, core.idleTimeout))      // a stranger gets no minute
            if served && buffer.isEmpty { core.locked { idleSince = DispatchTime.now().uptimeNanoseconds } }
        }

        func close() {
            stop.value = true
            connection.stateUpdateHandler = nil
            connection.cancel()
            core.closed(self)
            queue.async { [self] in timer?.cancel(); timer = nil; buffer = Data() }
        }

        /// Closes after the last response: say goodbye and read off what the client still sends, so it gets the answer, not a reset.
        private func finish() {
            deadline = .now() + 2
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
            if peerClosed || !core.leave(self) { close() } else { phase = .leaving(allowance: 1 << 20); read() }
        }

        /// The connection's only reader. What arrives while an answer is on its way is the next request (kept, a little of it) or the end.
        private func read() {
            guard !receiving else { return }
            receiving = true
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8 * 1024) { [weak self] data, _, done, error in
                guard let self else { return }
                receiving = false
                if done { peerClosed = true }
                if error != nil { return close() }
                if case .leaving(let allowance) = phase {
                    let left = allowance - (data?.count ?? 0)
                    if done || left <= 0 { close() } else { phase = .leaving(allowance: left); read() }
                    return
                }
                if let data, !data.isEmpty { buffer.append(data); core.locked { self.idleSince = nil } }
                switch phase {
                case .reading(let served): next(served: served)
                case .answering(let since):
                    // An end that comes with the request is a client that has only finished asking; a later one has hung up.
                    if done { if DispatchTime.now() > since + 0.05 { stop.value = true } } else if buffer.count <= Self.headerLimit { read() }
                case .leaving: break
                }
            }
        }

        private func next(served: Bool) {
            if core.isStopped { return }
            phase = .reading(served: served)
            // blank lines before a request line are allowed
            while buffer.starts(with: [13, 10]) { buffer.removeFirst(2) }
            let end = buffer.range(of: Data([13, 10, 13, 10]))
            if let end, end.upperBound - buffer.startIndex <= Self.headerLimit {
                let head = String(data: buffer[buffer.startIndex..<end.lowerBound], encoding: .isoLatin1) ?? ""
                buffer = Data(buffer[end.upperBound...])
                core.locked { idleSince = nil }
                handle(head)
            } else if end != nil || buffer.count > Self.headerLimit {
                phase = .answering(since: .now())
                send(Reply(status: "431 Request Header Fields Too Large", close: true), method: "-", path: "-")
            } else if peerClosed {
                close()
            } else {
                read()
            }
        }

        private struct Reply {
            var status: String
            var headers = ""
            var body = Data()
            var close: Bool
            var range = "-"
            var chunked = false             // no length known: made as it is sent
        }

        private func handle(_ head: String) {
            let started = DispatchTime.now().uptimeNanoseconds
            deadline = .distantFuture      // making the piece is our time, not the client's
            phase = .answering(since: .now())
            var lines = head.components(separatedBy: "\r\n")
            let first = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false).map(String.init)
            guard first.count == 3, !first[0].isEmpty, first[2] == "HTTP/1.1" || first[2] == "HTTP/1.0" else {
                return send(Reply(status: "400 Bad Request", close: true), method: "-", path: "-", started: started)
            }
            var fields: [String: String] = [:]
            for l in lines {
                guard let colon = l.firstIndex(of: ":") else {
                    return send(Reply(status: "400 Bad Request", close: true), method: "-", path: "-", started: started)
                }
                let name = l[..<colon].lowercased(), value = l[l.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                fields[name] = fields[name].map { $0 + "," + value } ?? value
            }
            let method = first[0]
            // a request body is never read, so the connection can't be used again after one
            let closing = first[2] == "HTTP/1.0" || fields["transfer-encoding"] != nil || (fields["content-length"] ?? "0") != "0"
                || (fields["connection"]?.lowercased().contains("close") ?? false)
            var reply = Reply(status: "404 Not Found", close: closing)
            // the token first: without it, nothing tells one refusal from another
            guard let path = path(in: first[1]) else { return send(reply, method: method, path: "-", started: started) }
            core.locked { trusted = true }
            if method != "GET" && method != "HEAD" {
                reply.status = "405 Method Not Allowed"; reply.headers = "Allow: GET, HEAD\r\n"
                return send(reply, method: method, path: path, started: started)
            }
            if !peerClosed { read() }
            let asked = method == "GET" ? fields["range"] : nil, old = first[2] == "HTTP/1.0", request = AirRequest(path: path, fromHere: core.isHere(connection.endpoint), stop: stop)
            work.async { [self] in
                let answer = core.answer(request)
                var body: Data?
                switch answer?.body {
                case .whole(let d)?: body = d
                case .live(let make)?:
                    if method == "HEAD" {
                        reply.status = "200 OK"; reply.headers = "Content-Type: \(answer!.type)\r\n"; reply.chunked = true
                    } else if asked == nil, !old {
                        return live(make, answer!.type, closing: closing, path: path, started: started)
                    } else {                // a part of it, or a client that knows no chunks: made to the end first
                        var d = Data()
                        if make({ d.append($0) }) { body = d }
                    }
                case nil: break
                }
                if let body {
                    let count = body.count
                    reply.status = "200 OK"
                    reply.headers = "Content-Type: \(answer!.type)\r\nAccept-Ranges: bytes\r\n"
                    reply.body = body
                    if let asked {
                        reply.range = asked
                        switch Self.range(asked, count) {
                        case .whole: break
                        case .part(let r):
                            reply.status = "206 Partial Content"
                            reply.headers += "Content-Range: bytes \(r.lowerBound)-\(r.upperBound - 1)/\(count)\r\n"
                            reply.body = body.subdata(in: body.startIndex + r.lowerBound..<body.startIndex + r.upperBound)
                        case .outside:
                            reply.status = "416 Range Not Satisfiable"
                            reply.headers = "Content-Range: bytes */\(count)\r\n"
                            reply.body = Data()
                        }
                    }
                }
                let ready = reply
                queue.async { [self] in send(ready, method: method, path: path, started: started) }
            }
        }

        /// An answer sent as it is made, in chunks: AVPlayer gives up on a piece after about 4 s without a byte. On `work`; each chunk
        /// waits until the connection has taken it, so a slow client slows the making instead of filling memory. The header goes out with
        /// the first bytes, so what fails before any is an ordinary 404; after that the connection ends without the last chunk, which
        /// tells the client that the piece is incomplete.
        private func live(_ make: (_ out: (Data) -> Void) -> Bool, _ type: String, closing: Bool, path: String, started: UInt64) {
            var sent = 0, begun = false, close = closing
            func push(_ d: Data) -> Bool {
                let taken = DispatchSemaphore(value: 0), ok = Locked(false)
                queue.async { [self] in
                    deadline = .now() + core.idleTimeout          // a client that stops reading is dropped too
                    connection.send(content: d, completion: .contentProcessed { [self] error in
                        deadline = .distantFuture
                        ok.value = error == nil && !core.isStopped
                        taken.signal()
                    })
                }
                taken.wait()
                if !ok.value { stop.value = true }
                return ok.value
            }
            func head() -> Data {
                begun = true
                if core.isCrowded { close = true }
                return Data("HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nTransfer-Encoding: chunked\r\nCache-Control: no-store\r\n\(close ? "Connection: close\r\n" : "")\r\n".utf8)
            }
            let made = make { d in
                var at = d.startIndex
                while at < d.endIndex, !stop.value {
                    let end = min(at + Self.chunk, d.endIndex)
                    var b = begun ? Data() : head()
                    b.append(contentsOf: "\(String(end - at, radix: 16))\r\n".utf8); b.append(d[at..<end]); b.append(contentsOf: "\r\n".utf8)
                    guard push(b) else { return }
                    sent += end - at; at = end
                }
            }
            let whole = made && !stop.value && push((begun ? Data() : head()) + Data("0\r\n\r\n".utf8))
            queue.async { [self] in
                if !whole, !begun, !stop.value { return send(Reply(status: "404 Not Found", close: closing), method: "GET", path: path, started: started) }
                Trace.log("\(line("GET", path, "-", "200")) bytes=\(sent) live ms=\((DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)\(whole ? "" : " aborted")")
                if !whole { self.close() } else if close { finish() } else { expect(served: true); next(served: true) }
            }
        }

        /// A line of the log; what came from the network is cleaned before it goes in.
        private func line(_ method: String, _ path: String, _ range: String, _ status: String) -> String {
            func clean(_ s: String) -> String { String(String.UnicodeScalarView(s.unicodeScalars.prefix(200).map { $0.value > 32 && $0.value < 127 ? $0 : "?" })) }
            return "air: \(peer) \(clean(method)) /\(clean(path)) range=\(clean(range)) \(status)"
        }

        /// What follows /<token>/, exactly as asked; nil when the token is wrong. The comparison takes the same time however much matches.
        private func path(in target: String) -> String? {
            let t = Array(target.utf8), n = core.token.count
            guard t.count >= n + 2, t[0] == UInt8(ascii: "/"), t[n + 1] == UInt8(ascii: "/") else { return nil }
            var differ: UInt8 = 0
            for i in 0..<n { differ |= t[i + 1] ^ core.token[i] }
            return differ == 0 ? String(decoding: t[(n + 2)...], as: UTF8.self) : nil
        }

        private enum Span { case whole, part(Range<Int>), outside }

        /// One range: a-b, a- or -n. Anything else (several ranges, nonsense) is ignored, as HTTP allows.
        private static func range(_ header: String, _ count: Int) -> Span {
            guard header.hasPrefix("bytes=") else { return .whole }
            let parts = header.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 2, parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return .whole }
            func number(_ s: Substring) -> Int? { s.isEmpty ? nil : Int(s) ?? Int.max }
            switch (number(parts[0]), number(parts[1])) {
            case (nil, nil): return .whole
            case (nil, let n?): return n == 0 || count == 0 ? .outside : .part(count - min(n, count)..<count)
            case (let a?, let b):
                if let b, b < a { return .whole }
                return a >= count ? .outside : .part(a..<min(b ?? Int.max, count - 1) + 1)
            }
        }

        private func send(_ reply: Reply, method: String, path: String, started: UInt64 = DispatchTime.now().uptimeNanoseconds) {
            var reply = reply
            if core.isCrowded { reply.close = true }      // someone is waiting for a place
            let body = method == "HEAD" ? Data() : reply.body
            let header = "HTTP/1.1 \(reply.status)\r\n\(reply.headers)\(reply.chunked ? "Transfer-Encoding: chunked" : "Content-Length: \(reply.body.count)")\r\n"
                + "Cache-Control: no-store\r\n\(reply.close ? "Connection: close\r\n" : "")\r\n"
            let line = line(method, path, reply.range, String(reply.status.prefix(3)))
            func log(_ sent: Int, _ how: String) {
                Trace.log("\(line) bytes=\(sent)/\(body.count) ms=\((DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)\(how)")
            }
            if core.isStopped { return log(0, " aborted") }

            // `self` is held by the completion: every send completes, if only with the cancellation, so the log gets its line
            func part(_ data: Data, from offset: Int, sent: Int) {
                deadline = .now() + core.idleTimeout      // a client that stops reading is dropped too
                connection.send(content: data, completion: .contentProcessed { [self] error in
                    let total = sent + (offset < 0 ? 0 : data.count)
                    if error != nil || core.isStopped { log(total, " aborted"); return close() }
                    let at = max(0, offset) + (offset < 0 ? 0 : data.count)
                    if at < body.count {
                        let from = body.startIndex + at
                        part(body[from..<min(from + Self.chunk, body.endIndex)], from: at, sent: total)
                    } else {
                        log(total, "")
                        if reply.close { finish() } else { expect(served: true); next(served: true) }
                    }
                })
            }
            part(Data(header.utf8), from: -1, sent: 0)
        }
    }
}

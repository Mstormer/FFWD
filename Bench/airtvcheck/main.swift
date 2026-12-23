// See run.sh. Stands alone: none of FFWD's own code, so a TV's answers are about the stream and not about FFWD.
import AppKit
import AVFoundation
import AVKit
import Network
setvbuf(stdout, nil, _IOLBF, 0)
guard CommandLine.arguments.count > 1 else { print("run Bench/airtvcheck/run.sh"); exit(2) }
let dir = URL(fileURLWithPath: CommandLine.arguments[1]), tv = CommandLine.arguments.contains("--tv")
let app = NSApplication.shared
app.setActivationPolicy(tv ? .regular : .prohibited)

// MARK: the log
let t0 = CACurrentMediaTime(), lock = NSLock()
var lines: [String] = []
func say(_ s: String) { let l = String(format: "%8.3f ", CACurrentMediaTime() - t0) + s; lock.withLock { lines.append(l) }; print(l) }
@Sendable func save() { try? Data((lock.withLock { lines }.joined(separator: "\n") + "\n").utf8).write(to: dir.appendingPathComponent("results.txt")) }

// MARK: the streams
/// What the server makes of the texts, changed as the check goes.
struct Look { var tag = "v0", delay = 0.0, set = "", top = false }
var look = Look(), slow: Set<String> = []                 // pieces let out over 7 s
var asked: [(at: Double, who: String, path: String)] = [], closed: [(at: Double, path: String)] = []       // guarded by `lock`
let names = ["A": "First", "B": "Second", "X": "Scripts"]
func stamp(_ t: Double) -> String { let m = Int((max(0, t) * 1000).rounded()); return String(format: "%02d:%02d:%02d.%03d", m / 3_600_000, m / 60_000 % 60, m / 1000 % 60, m % 1000) }
func vtt(_ r: String, _ n: Int) -> String {
    let l = lock.withLock { look }, a = Double(n) * 60, b = a + 60
    var s = "WEBVTT\nX-TIMESTAMP-MAP=MPEGTS:\(shift),LOCAL:00:00:00.000\n\n"
    for i in 0..<120 {
        let x = Double(i) * 2 + l.delay, y = x + 1.8
        guard y > a, x < b else { continue }
        let text = r == "X" ? ["שלום, עולם! (abc) 12", "مرحبا، كيف حالك؟", "日本語の字幕です。\n二行目"][i % 3] : "\(r) \(l.tag) \(i * 2)"
        s += "\(stamp(x)) --> \(stamp(y))\(l.set)\n\(text)\n\n"
        if l.top { s += "\(stamp(x)) --> \(stamp(y)) line:5%\nTOP \(i * 2)\n\n" }
    }
    return s
}
/// The times inside `main`'s pieces start at 1 s (run.sh), as FFWD's do: the text says so, and a TV that ignores it shows it a second off.
let shift = 90000
func answer(_ p: String) -> (String, Data)? {
    let hls = "application/vnd.apple.mpegurl", part = p.split(separator: "/").map(String.init)
    guard part.count == 2, let stream = ["main", "open", "pq"].first(where: { $0 == part[0] }), !part[1].hasPrefix(".") else { return nil }
    let f = part[1]
    if f == "master.m3u8" {
        var m = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-INDEPENDENT-SEGMENTS\n"
        for (r, l) in [("A", "en"), ("B", "de"), ("X", "he")] where stream == "main" { m += "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"subs\",NAME=\"\(names[r]!)\",LANGUAGE=\"\(l)\",DEFAULT=NO,AUTOSELECT=NO,FORCED=NO,URI=\"t\(r).m3u8\"\n" }
        m += "#EXT-X-STREAM-INF:BANDWIDTH=8000000,CODECS=\"\(stream == "pq" ? "hvc1.2.4.L93.90" : "avc1.64001F"),mp4a.40.2\",RESOLUTION=1280x720,FRAME-RATE=30.000,VIDEO-RANGE=\(stream == "pq" ? "PQ" : "SDR")\(stream == "main" ? ",SUBTITLES=\"subs\"" : "")\nv.m3u8\n"
        return (hls, Data(m.utf8))
    }
    if stream == "main", f.first == "t", f.count > 1 {
        let r = String(f.dropFirst().prefix(1)); guard names[r] != nil else { return nil }
        if f.hasSuffix(".m3u8") { return (hls, Data(("#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:60\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n" + (0..<4).map { "#EXTINF:60.0,\nt\(r)-\($0).vtt\n" }.joined() + "#EXT-X-ENDLIST\n").utf8)) }
        guard let n = Int(f.dropFirst(3).prefix { $0.isNumber }), n < 4 else { return nil }
        return ("text/plain", Data(vtt(r, n).utf8))
    }
    guard let d = try? Data(contentsOf: dir.appendingPathComponent(stream).appendingPathComponent(f)) else { return nil }
    return (f.hasSuffix("m3u8") ? hls : "video/mp4", d)
}

// MARK: the server
let token = (0..<4).map { _ in String(UInt32.random(in: .min ... .max), radix: 36) }.joined()
let par = NWParameters.tcp; if !tv { par.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any) }
let listener = try! NWListener(using: par), queue = DispatchQueue(label: "server", attributes: .concurrent)
var machines: [String] = []
/// "Mac" or "TV 1": addresses aren't written down.
func who(_ c: NWConnection) -> String {
    guard case .hostPort(let h, _) = c.endpoint else { return "?" }
    let a = "\(h)".split(separator: "%")[0].replacingOccurrences(of: "::ffff:", with: "")
    if a == "127.0.0.1" || a == host { return "Mac" }
    return lock.withLock { if !machines.contains(a) { machines.append(a) }; return "TV \(machines.firstIndex(of: a)! + 1)" }
}
func serve(_ c: NWConnection, _ had: Data) {
    c.receive(minimumIncompleteLength: 1, maximumLength: 16384) { d, _, done, e in
        var b = had; if let d { b.append(d) }
        guard let r = b.range(of: Data("\r\n\r\n".utf8)) else { if done || e != nil || b.count > 32768 { c.cancel() } else { serve(c, b) }; return }
        let head = String(decoding: b[..<r.lowerBound], as: UTF8.self).components(separatedBy: "\r\n"), rest = Data(b[r.upperBound...]), word = head[0].split(separator: " ")
        let range = head.first { $0.lowercased().hasPrefix("range:") }, w = who(c), path = word.count > 1 ? String(word[1]) : ""
        guard path.hasPrefix("/\(token)/"), case let p = String(path.dropFirst(token.count + 2)), let (type, whole) = answer(p) else {
            c.send(content: Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n".utf8), completion: .contentProcessed { _ in serve(c, rest) }); return }
        say("  \(w) \(word[0]) \(p)\(range.map { " " + $0 } ?? "")")
        lock.withLock { asked.append((CACurrentMediaTime(), w, p)) }
        var body = whole, status = "200 OK", extra = ""
        if let v = range?.lowercased().components(separatedBy: "bytes=").last?.split(separator: "-", omittingEmptySubsequences: false), v.count == 2, let x = Int(v[0]), x < whole.count {
            let y = min(whole.count - 1, Int(v[1]) ?? whole.count - 1)
            if y >= x { body = whole[whole.startIndex + x ... whole.startIndex + y]; status = "206 Partial Content"; extra = "Content-Range: bytes \(x)-\(y)/\(whole.count)\r\n" }
        }
        let top = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nCache-Control: no-store\r\n\(extra)"
        if word[0] == "HEAD" { c.send(content: Data((top + "Content-Length: \(body.count)\r\n\r\n").utf8), completion: .contentProcessed { _ in serve(c, rest) }); return }
        guard range == nil, lock.withLock({ slow.contains(p) }) else {
            c.send(content: Data((top + "Content-Length: \(body.count)\r\n\r\n").utf8) + body, completion: .contentProcessed { e in if e == nil { serve(c, rest) } }); return }
        // as a converter would: chunked, a piece of it every half second, while the connection is watched
        say("  \(w) gets \(p) over 7 s")
        let gone = Flag(); watch(c, p, w, gone)
        c.send(content: Data((top + "Transfer-Encoding: chunked\r\n\r\n").utf8), completion: .idempotent)
        let bytes = Data(body), n = 14, size = (bytes.count + n - 1) / n
        for i in 0..<n { queue.asyncAfter(deadline: .now() + Double(i) * 0.5) {
            guard !gone.on else { return }
            let k = bytes[min(bytes.count, i * size)..<min(bytes.count, (i + 1) * size)]
            var out = k.isEmpty ? Data() : Data((String(k.count, radix: 16) + "\r\n").utf8) + k + Data("\r\n".utf8)
            if i == n - 1 { out += Data("0\r\n\r\n".utf8) }
            c.send(content: out, completion: .contentProcessed { _ in if i == n - 1 { say("  \(w) has all of \(p)"); gone.on = true } })
        } }
    }
}
final class Flag: @unchecked Sendable { private let l = NSLock(); private var v = false; var on: Bool { get { l.withLock { v } } set { l.withLock { v = newValue } } } }
/// Reads on while a slow piece goes out: the end of the connection is how a player says it has gone elsewhere.
func watch(_ c: NWConnection, _ p: String, _ w: String, _ gone: Flag) {
    c.receive(minimumIncompleteLength: 1, maximumLength: 16384) { d, _, done, e in
        if done || e != nil {
            if !gone.on { gone.on = true; say("  \(w) CLOSED \(p) before its end"); lock.withLock { closed.append((CACurrentMediaTime(), p)) } }
            c.cancel(); return }
        if gone.on { serve(c, d ?? Data()) } else { watch(c, p, w, gone) }
    }
}
listener.newConnectionHandler = { c in c.start(queue: queue); serve(c, Data()) }
/// This Mac's address on the network the TV is on.
func lan() -> String? {
    var list: UnsafeMutablePointer<ifaddrs>?; guard getifaddrs(&list) == 0 else { return nil }; defer { freeifaddrs(list) }
    var found: [String: String] = [:], i = list
    while let a = i?.pointee { i = a.ifa_next
        guard let s = a.ifa_addr, s.pointee.sa_family == UInt8(AF_INET), a.ifa_flags & UInt32(IFF_UP | IFF_LOOPBACK) == UInt32(IFF_UP) else { continue }
        var h = [CChar](repeating: 0, count: Int(NI_MAXHOST)); if getnameinfo(s, socklen_t(s.pointee.sa_len), &h, socklen_t(h.count), nil, 0, NI_NUMERICHOST) == 0 { found[String(cString: a.ifa_name)] = String(cString: h) } }
    return found.filter { $0.key.hasPrefix("en") && !$0.value.hasPrefix("169.254.") }.min { $0.key < $1.key }?.value
}
let host: String = tv ? lan() ?? { print("This Mac is on no network"); exit(1) }() : "127.0.0.1"
let up = DispatchSemaphore(value: 0); listener.stateUpdateHandler = { if case .ready = $0 { up.signal() } }; listener.start(queue: queue)
guard up.wait(timeout: .now() + 5) == .success, let port = listener.port else { print("can't serve"); exit(1) }

// MARK: the player and the questions
final class Sink: NSObject, AVPlayerItemLegibleOutputPushDelegate {
    var last = "", off = 0.0
    func legibleOutput(_ o: AVPlayerItemLegibleOutput, didOutputAttributedStrings s: [NSAttributedString], nativeSampleBuffers: [Any], forItemTime t: CMTime) { last = s.map(\.string).joined(separator: " | ")
        if let w = s.first?.string.split(separator: " "), w.count == 3, let n = Double(w[2]), w[1] == "v0" { off = max(off, abs(t.seconds - n)) } } }
let sink = Sink(), player = AVPlayer(); if !tv { player.isMuted = true }
var group: AVMediaSelectionGroup?, fails = 0, answers: [String] = []
final class Panel: NSObject {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 560), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    let text = NSTextField(wrappingLabelWithString: "Click the AirPlay symbol at the lower right and choose the TV.\nThe check starts by itself."), picker = AVRoutePickerView(), picture = NSView()
    var buttons: [NSButton] = [], then: ((String) -> Void)?
    func open() {
        let v = window.contentView!; picture.wantsLayer = true; picture.frame = NSRect(x: 20, y: 160, width: 720, height: 380); v.addSubview(picture)
        let l = AVPlayerLayer(player: player); l.frame = picture.bounds; l.backgroundColor = .black; picture.layer!.addSublayer(l)
        text.font = .systemFont(ofSize: 15); text.frame = NSRect(x: 20, y: 66, width: 720, height: 80); v.addSubview(text)
        for (i, t) in ["Yes", "No", "Can't tell"].enumerated() { let b = NSButton(title: t, target: self, action: #selector(tap(_:))); b.frame = NSRect(x: 20 + i * 110, y: 20, width: 100, height: 32); b.isEnabled = false; v.addSubview(b); buttons.append(b) }
        picker.player = player; picker.frame = NSRect(x: 690, y: 16, width: 44, height: 40); v.addSubview(picker)
        window.title = "AirPlay check"; window.center(); window.makeKeyAndOrderFront(nil); app.activate()
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in finish() }
    }
    @objc func tap(_ b: NSButton) { buttons.forEach { $0.isEnabled = false }; text.stringValue = "…"; let t = then; then = nil; t?(b.title) }
}
let panel = Panel()
func finish() -> Never { say("---- answers"); answers.forEach(say); if !tv { say(fails == 0 ? "ALL PASS" : "\(fails) FAILED") }; save(); print("written to", dir.appendingPathComponent("results.txt").path); exit(fails == 0 ? 0 : 1) }
@MainActor func nap(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
@MainActor func note(_ ok: Bool, _ s: String) { answers.append("\(ok ? "yes" : "NO ") \(s)"); say("\(ok ? "yes" : "NO ") \(s)"); if !ok { fails += 1 }; save() }
/// With a TV the owner says what he sees; without one `here` checks what this Mac's player shows.
@MainActor func ask(_ q: String, _ here: (() -> Bool)? = nil) async {
    if tv {
        let a: String = await withCheckedContinuation { c in panel.text.stringValue = q; panel.buttons.forEach { $0.isEnabled = true }; panel.then = { c.resume(returning: $0) } }
        answers.append("[\(a)] \(q)"); say("ANSWER [\(a)] \(q)"); save(); return
    }
    guard let here else { return }                         // only eyes can tell
    for _ in 0..<60 where !here() { await nap(0.1) }
    note(here(), "\(q)   (\(sink.last.replacingOccurrences(of: "\n", with: "/")))")
}
@MainActor func open(_ s: String, at: Double = 0, text: String? = nil) async {
    let a = AVURLAsset(url: URL(string: "http://\(host):\(port.rawValue)/\(token)/\(s)/master.m3u8")!), i = AVPlayerItem(asset: a), t = CACurrentMediaTime()
    group = try? await a.loadMediaSelectionGroup(for: .legible)
    if !tv { let o = AVPlayerItemLegibleOutput(); o.setDelegate(sink, queue: .main); o.suppressesPlayerRendering = true; i.add(o) }
    if let group { i.select(option(text), in: group) }
    player.replaceCurrentItem(with: i)
    for _ in 0..<1500 where i.status == .unknown { await nap(0.01) }
    if at > 0 { _ = await i.seek(to: CMTime(seconds: at, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
    player.play()
    for _ in 0..<1500 where player.timeControlStatus != .playing { await nap(0.01) }
    note(i.status == .readyToPlay && player.timeControlStatus == .playing, String(format: "%@ plays %.2f s after it was opened", s, CACurrentMediaTime() - t))
    if let e = i.error as NSError? { say("  error \(e.domain) \(e.code)") }
}
func option(_ r: String?) -> AVMediaSelectionOption? { r.flatMap { r in ["A", "B", "X"].firstIndex(of: r) }.flatMap { n in group.flatMap { $0.options.indices.contains(n) ? $0.options[n] : nil } } }
@MainActor func select(_ r: String?) { guard let group, let i = player.currentItem else { return }; say("select \(r ?? "off")"); i.select(nil, in: group); if let r { i.select(option(r), in: group) } }
/// Whether text was asked for after `t` by the one that shows it.
@MainActor func fetched(_ r: String, since t: Double) async -> Bool {
    for _ in 0..<50 { if lock.withLock({ asked.contains { $0.at > t && $0.path.hasPrefix("main/t\(r)-") && (!tv || $0.who != "Mac") } }) { return true }; await nap(0.1) }; return false }
@MainActor func seek(_ t: Double) async -> Bool { say("seek \(t)"); return await player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
/// The clock gets to `from` and well past it. (On a TV it can move in steps.)
@MainActor func moves(_ from: Double, _ most: Double) async -> Double? {
    let t = CACurrentMediaTime()
    while CACurrentMediaTime() - t < most { await nap(0.1); let n = player.currentTime().seconds; if n >= from + 1.5, n < from + 15 { return CACurrentMediaTime() - t - 1.5 } }
    return nil
}

Task { @MainActor in
    if tv { panel.open() }
    await open("main")
    if tv {
        while !player.isExternalPlaybackActive { await nap(0.2) }
        say("ON THE TV"); await nap(4)
        await ask("Does the TV show a test picture whose number counts up?")
    }
    // 1. a text on, off, another
    var t = CACurrentMediaTime(); select("A"); note(await fetched("A", since: t), "the text is asked for when it is turned on"); await nap(3)
    await ask("Is there a subtitle on the TV like \"A v0 12\", and does its number match the one in the picture at the moment it appears?") { sink.last.hasPrefix("A v0") }
    if !tv { note(sink.off < 0.05, String(format: "the text is in time: %.3f s off", sink.off)) }
    if !tv { sink.last = "" }; select(nil); await nap(3); await ask("Is the subtitle gone?") { sink.last.isEmpty }
    select("B"); await nap(3); await ask("Is there a subtitle that starts with B?") { sink.last.hasPrefix("B v0") }
    // 2. the text changes while it plays, as a new delay does
    select("A"); await nap(3); lock.withLock { look.tag = "v1"; look.delay = 0.5 }; t = CACurrentMediaTime(); select("A")
    let again = await fetched("A", since: t); if tv { answers.append("\(again ? "yes" : "NO ") a reselect makes the TV ask again") } else { note(again, "a reselect asks again") }; await nap(3)
    await ask("Does the subtitle now say \"A v1\"?") { sink.last.hasPrefix("A v1") }
    // 3. the same while paused
    player.pause(); await nap(1); lock.withLock { look.tag = "v2" }; t = CACurrentMediaTime(); select("A"); _ = await seek(player.currentTime().seconds); say("asked again while paused: \(await fetched("A", since: t))"); await nap(1)
    await ask("The picture stands still. Does the subtitle say \"A v2\"? (If there is none at this moment: Can't tell)") 
    player.play(); await nap(3); await ask("It plays again. Does it say \"A v2\" now?") { sink.last.hasPrefix("A v2") }
    // 4. a fresh item at the same place
    lock.withLock { look.tag = "v3" }; t = CACurrentMediaTime(); await open("main", at: player.currentTime().seconds, text: "A"); say(String(format: "a fresh item took %.2f s", CACurrentMediaTime() - t)); await nap(3)
    await ask("Does it say \"A v3\", and was the interruption short?") { sink.last.hasPrefix("A v3") }
    // 5. places
    lock.withLock { look = Look(tag: "v4", top: true) }; await open("main", at: 20, text: "A"); await nap(3); await ask("Is there a second line, TOP, at the top of the picture, and A at the bottom?") { sink.last.contains("TOP") && sink.last.contains("A v4") }
    lock.withLock { look = Look(tag: "v5", set: " line:70%") }; await open("main", at: 20, text: "A"); await nap(3); await ask("Does \"A v5\" sit clearly higher than usual, about a third up from the bottom?") { sink.last.hasPrefix("A v5") }
    lock.withLock { look = Look(tag: "v6 a line long enough to need all the width of the picture there is and then some more of it", set: " size:40%") }; await open("main", at: 20, text: "A"); await nap(3); await ask("Is the long subtitle \"A v6\" kept to about the middle 40 % of the width?") { sink.last.hasPrefix("A v6") }
    lock.withLock { look = Look() }; await open("main", at: 20, text: "X"); await nap(5); await ask("Are the Hebrew, Arabic and Japanese lines drawn properly (right to left, letters joined, two lines)?") { sink.last.unicodeScalars.contains { $0.value > 0x500 } }
    if tv { await ask("With the TV's remote, open the player's subtitles menu. Does it list First, Second and Scripts, and Off?"); say("the TV's menu left: \(group.flatMap { player.currentItem?.currentMediaSelection.selectedMediaOption(in: $0)?.displayName } ?? "off")") }
    // 6. a piece let out over 7 s, and leaving one
    lock.withLock { slow = ["main/p30.m4s"] }; await open("main", at: 20); _ = Task { await seek(121) }; let m = await moves(121, 20); note(m != nil, String(format: "a piece that comes over 7 s is waited for: played after %.1f s", m ?? -1))
    await ask("Did the picture go on by itself after a wait?")
    lock.withLock { slow = ["main/p45.m4s"]; closed = [] }; await open("main", at: 20); t = CACurrentMediaTime(); _ = Task { await seek(181) }; await nap(2); _ = Task { await seek(61) }; let k = await moves(61, 20)
    note(k != nil, String(format: "leaving a slow piece: plays elsewhere after %.1f s", k ?? -1)); await nap(3)
    say("a seek closes the connection: \(lock.withLock { closed.first.map { String(format: "yes, %.2f s after leaving", $0.at - t - 2) } } ?? "NO")"); answers.append("     connection closed by a seek: \(lock.withLock { !closed.isEmpty })")
    lock.withLock { slow = [] }
    // 7. other pictures
    await open("open"); let e = await moves(0, 5); await nap(14); note(e != nil && player.currentTime().seconds > 12, "open GOPs play on"); await ask("Did this one run smoothly, without a flash or a jump every 4 seconds?")
    await open("pq"); await nap(6); note(player.currentTime().seconds > 3, "HDR (PQ) plays on"); await ask("Is the picture there, and did the TV switch to HDR?")
    player.replaceCurrentItem(with: nil)
    finish()
}
app.run()

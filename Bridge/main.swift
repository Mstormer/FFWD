import Foundation

// The browsers' native-messaging helper: one message on stdin (a 4-byte length, then JSON), one reply, then exit.
func dispatch() -> Bool {
    let input = FileHandle.standardInput
    func read(_ n: Int) -> Data? {
        var d = Data()
        while d.count < n { guard let c = try? input.read(upToCount: n - d.count), !c.isEmpty else { return nil }; d += c }
        return d
    }
    guard let head = read(4) else { return false }
    let size = Int(head.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
    guard size > 0, size <= 131072, let body = read(size),
          let msg = Bridge.message(body), let target = Bridge.target(msg) else { return false }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    p.arguments = ["-b", "com.amplifyinteractions.ffwd", target]
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice    // stdout is the browser's channel
    let done = DispatchSemaphore(value: 0)
    p.terminationHandler = { _ in done.signal() }
    guard (try? p.run()) != nil else { return false }
    if done.wait(timeout: .now() + 10) == .timedOut { p.terminate(); return false }
    return p.terminationStatus == 0
}
let reply = Data((dispatch() ? "{\"ok\":true}" : "{\"ok\":false}").utf8)
var length = UInt32(reply.count)
FileHandle.standardOutput.write(Data(bytes: &length, count: 4) + reply)

import CoreMedia
import Foundation
// AirBits alone, under the address sanitizer: made-up units, then random, cut and damaged bytes. DIR holds clips.sh's clips.
//   swiftc -O -sanitize=address -swift-version 5 -target arm64-apple-macos14.2 -o OUT Player/AirBits.swift Bench/airsourcetest/nal/main.swift && OUT DIR
enum AirLimit { static let film = 48.0 * 3600, piece = 600.0, bytes = 512 << 20 }
setvbuf(stdout, nil, _IOLBF, 0)
var failures = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok   " : "FAIL ", what); if !ok { failures += 1 } }
func clean(_ b: [UInt8], _ hevc: Bool = false) -> Bool { b.withUnsafeBytes { AirNAL.isClean($0, lengthSize: 0, hevc: hevc) } }
let sc: [UInt8] = [0, 0, 1], slice: [UInt8] = sc + [0x41, 0x9A, 1, 2], idr: [UInt8] = sc + [0x65, 0x88, 1]
// recovery point: type 6, size 1; ue(0) = 1, then 0 0 00 and the stop bit; ue(24) = 0000 1100 1
let ready: [UInt8] = [6, 1, 0b1000_0100], later: [UInt8] = [6, 2, 0b0000_1100, 0b1001_0000], other: [UInt8] = [5, 3, 9, 9, 9]
check(clean(idr), "an IDR"); check(!clean(slice), "an ordinary slice")
check(clean(sc + [6] + ready + [0x80] + slice), "a recovery point of 0")
check(clean(sc + [6] + other + ready + [0x80] + slice), "the second message of one SEI")
check(!clean(sc + [6] + other + later + [0x80] + slice), "a recovery point of 24 pictures")
check(clean(sc + [6, 5, 4, 0, 0, 3, 1, 7] + ready + [0x80] + slice), "an escaped byte in the message before")
check(!clean(sc + [6] + ready + [0x80]), "no slice yet"); check(!clean(slice + sc + [6] + ready + [0x80]), "a recovery point after the slice")
check([16, 19, 21, 23].allSatisfy { clean(sc + [UInt8($0 << 1), 1, 1], true) } && ![0, 1, 8, 9, 15].contains { clean(sc + [UInt8($0 << 1), 1, 1], true) }, "HEVC's kinds")
check([UInt8]([0, 0, 1, 9, 0, 0, 0, 1, 0x65, 5, 0, 0, 1, 0x41]).withUnsafeBytes { AirNAL.units($0, lengthSize: 0) } == [3..<4, 8..<10, 13..<14], "zeros between units belong to none")
check(AirTiming.unwrap(5, start: (1 << 33) - 10) == (1 << 33) + 5 && AirTiming.unwrap((1 << 33) - 9, start: (1 << 33) - 10) == (1 << 33) - 9 && AirTiming.unwrap(100, start: 200) == 100 && AirTiming.unwrap(-5, start: -10) == -5 && AirTiming.unwrap((1 << 33) - 5, start: -10) == -5, "the 33-bit wrap")
check(AirTiming.presentation(dts: [0, 1, 2, 3], order: [0, 6, 2, 4], idr: [true, false, false, false])! == [0, 3, 1, 2] && AirTiming.presentation(dts: [0, 1, 2], order: [0, 2, 2], idr: [true, false, false]) == nil && AirTiming.presentation(dts: [0, 1, 2, 3], order: [0, 2, 0, 2], idr: [true, false, true, false])! == [0, 1, 2, 3], "order numbers")
check(AirTiming.decodeTimes(pts: [4, 1, 1, 3], delay: 1) == [0, 1, 2, 3] && AirTiming.begin([5, 3, 4, 8, 1]) == 3, "decode times")
var g = SystemRandomNumberGenerator(), used = 0
let t0 = Date()
func feed(_ b: [UInt8]) {
    for hevc in [false, true] {
        b.withUnsafeBytes { p in
            for l in [0, 1, 2, 3, 4, 7] {
                _ = AirNAL.isClean(p, lengthSize: l, hevc: hevc); _ = AirNAL.picture(p, lengthSize: l, hevc: hevc)
                let s = AirNAL.parameterSets(p, lengthSize: l, hevc: hevc); used += AirNAL.lengthPrefixed(p, lengthSize: l, hevc: hevc) { t, u in AirNAL.ppsNumber(u, hevc: hevc) != 3 }.count
                if !s.isEmpty { _ = AirNAL.format(s, hevc: hevc, extensions: [:]) }
            }
        }
        if let r = AirNAL.record(Data(b), hevc: hevc) { _ = AirNAL.format(r.sets, hevc: hevc, extensions: [:]) }
    }
}
while Date().timeIntervalSince(t0) < 15 {
    var b = (0..<Int.random(in: 0...300)).map { _ in [0, 0, 1, 3, 0xFF, 6, 0x67, 0x68, 0x42, 0x44, UInt8.random(in: 0...255, using: &g)].randomElement()! }
    feed(b)
    if b.count > 23 { b[0] = 1; b[5] = 0xE1; b[22] = 3; feed(b) }
}
print("      random bytes for 15 s")
let dir = URL(fileURLWithPath: CommandLine.arguments[1]), tmp = FileManager.default.temporaryDirectory.appendingPathComponent("nal-\(getpid()).ts")
func scan(_ d: Data, _ hevc: Bool, _ start: Int64) -> String {
    try! d.write(to: tmp)
    guard let c = TSCuts(url: tmp, pid: 256, hevc: hevc, start: start) else { return "no stream" }
    switch c.cuts(duration: 24, every: 6, longest: 12, stop: { false }) { case .success(let h): return "\(h.count) cuts"; case .failure(let f): return "\(f)" }
}
for (name, hevc) in [("og", false), ("ogh", true), ("ir", false)] {
    let d = try! Data(contentsOf: dir.appendingPathComponent(name + ".ts")); var said: [String: Int] = [:]
    let whole = scan(d, hevc, 133200)
    for k in 0..<150 {
        var e = d
        if k % 3 == 0 { e = Data(d.prefix(Int.random(in: 0...d.count))) } else if k % 3 == 1 { for _ in 0..<2000 { e[Int.random(in: 0..<e.count)] = UInt8.random(in: 0...255) } } else { let a = Int.random(in: 0..<d.count), b = Int.random(in: 0..<d.count); e.removeSubrange(min(a, b)..<max(a, b)) }
        said[scan(e, hevc, k % 7 == 0 ? Int64.random(in: -(1 << 41)...1 << 41) : 133200), default: 0] += 1
    }
    print("     ", name, "whole:", whole, "| damaged:", said.sorted { $0.key < $1.key }.map { "\($0.key) ×\($0.value)" }.joined(separator: ", "))
}
try? FileManager.default.trashItem(at: tmp, resultingItemURL: nil)
print(failures == 0 ? "ALL OK" : "\(failures) FAILED"); exit(failures == 0 ? 0 : 1)

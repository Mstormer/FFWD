import AVFoundation
// Offline: the tap filters and the engine unit boost the band asked for and leave others alone. Nothing is played.
UserDefaults.standard.set(true, forKey: "eqOn")
var fails = 0
func check(_ ok: Bool, _ s: String) { print(ok ? "ok  " : "FAIL", s); if !ok { fails += 1 } }
func sine(_ f: Double, _ n: Int, _ fs: Double) -> [Float] { (0..<n).map { Float(0.1 * sin(2 * .pi * f * Double($0) / fs)) } }
func peak(_ a: ArraySlice<Float>) -> Float { var s: Float = 0; for v in a { s += v * v }; return (s / Float(a.count)).squareRoot() * Float(2).squareRoot() }
let fs = 48000.0, n = 48000
for (band, f) in [(1, 62.5), (5, 1000.0), (9, 16000.0)] {
    var g = [Float](repeating: 0, count: 10); g[band] = 12
    // tap path
    let e = EQFilters(); e.prepare(rate: fs); e.set(g)
    for probe in [f, band == 5 ? 62.5 : 1000] {
        var x = sine(probe, n, fs)
        x.withUnsafeMutableBufferPointer { p in
            var abl = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(n * 4), mData: p.baseAddress))
            e.process(UnsafeMutableAudioBufferListPointer(&abl), frames: n)
        }
        let db = 20 * log10(peak(x[24000...]) / 0.1)
        check(probe == f ? abs(db - 12) < 1 : abs(db) < 1.5, String(format: "tap  band %g Hz +12, tone %g Hz: %+.1f dB", f, probe, db))
    }
    // engine path
    UserDefaults.standard.set(g.map { Double($0) }, forKey: "eqGains")
    let eng = AVAudioEngine(), node = AVAudioPlayerNode(), eq = AudioEQ.makeUnit()
    let fmt = AVAudioFormat(standardFormatWithSampleRate: fs, channels: 1)!
    eng.attach(node); eng.attach(eq); eng.connect(node, to: eq, format: fmt); eng.connect(eq, to: eng.mainMixerNode, format: fmt)
    try! eng.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: 4096)
    try! eng.start()
    let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n))!; b.frameLength = AVAudioFrameCount(n)
    let s = sine(f, n, fs); for i in 0..<n { b.floatChannelData![0][i] = s[i] }
    node.scheduleBuffer(b); node.play()
    var out: [Float] = []
    let ob = AVAudioPCMBuffer(pcmFormat: eng.manualRenderingFormat, frameCapacity: 4096)!
    while out.count < n { _ = try! eng.renderOffline(4096, to: ob); out += UnsafeBufferPointer(start: ob.floatChannelData![0], count: Int(ob.frameLength)) }
    let db = 20 * log10(peak(out[24000..<n]) / 0.1)
    check(abs(db - 12) < 1.5, String(format: "unit band %g Hz +12: %+.1f dB", f, db))
}
UserDefaults.standard.set(false, forKey: "eqOn")
check(AudioEQ.active == nil, "off → nothing applied")
print(fails == 0 ? "ALL PASS" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)

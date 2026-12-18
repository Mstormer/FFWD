import AVFoundation
// Offline: FFWD's spatial chain (mixer bed → AVAudioEnvironmentNode, ambience bed, auto) renders stereo and 5.1 to two
// channels, keeps sound, and keeps a left-only signal on the left. Nothing is played.
var fails = 0
func check(_ ok: Bool, _ s: String) { print(ok ? "ok  " : "FAIL", s); if !ok { fails += 1 } }
let fs = 48000.0, n = 48000
func render(_ inFmt: AVAudioFormat, fill: (Int, Int) -> Float) -> (l: Float, r: Float) {
    let eng = AVAudioEngine(), node = AVAudioPlayerNode(), bed = AVAudioMixerNode(), env = SpatialAudio.makeNode()
    for x in [node, bed, env] as [AVAudioNode] { eng.attach(x) }
    let out = AVAudioFormat(standardFormatWithSampleRate: fs, channels: 2)!
    eng.connect(node, to: bed, format: inFmt); eng.connect(bed, to: env, format: inFmt)
    if let b = bed.destination(forMixer: env, bus: 0) { SpatialAudio.prepare(input: b) }
    eng.connect(env, to: eng.mainMixerNode, format: out)
    try! eng.enableManualRenderingMode(.offline, format: out, maximumFrameCount: 4096)
    try! eng.start()
    let b = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: AVAudioFrameCount(n))!; b.frameLength = AVAudioFrameCount(n)
    for c in 0..<Int(inFmt.channelCount) { for i in 0..<n { b.floatChannelData![c][i] = fill(c, i) } }
    node.scheduleBuffer(b); node.play()
    let ob = AVAudioPCMBuffer(pcmFormat: eng.manualRenderingFormat, frameCapacity: 4096)!
    var l: Float = 0, r: Float = 0, got = 0
    while got < n { _ = try! eng.renderOffline(4096, to: ob); let k = Int(ob.frameLength); if got > 4096 { for i in 0..<k { l += ob.floatChannelData![0][i] * ob.floatChannelData![0][i]; r += ob.floatChannelData![1][i] * ob.floatChannelData![1][i] } }; got += k }
    return (l.squareRoot(), r.squareRoot())
}
let tone: (Int) -> Float = { Float(0.2 * sin(2 * .pi * 440 * Double($0) / fs)) }
let st = AVAudioFormat(standardFormatWithSampleRate: fs, channels: 2)!
let both = render(st) { _, i in tone(i) }
check(both.l > 1 && both.r > 1, String(format: "stereo: sound out (L %.1f, R %.1f)", both.l, both.r))
let left = render(st) { c, i in c == 0 ? tone(i) : 0 }
check(left.l > left.r * 1.5, String(format: "stereo left-only stays left (L %.1f, R %.1f)", left.l, left.r))
let l51 = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_MPEG_5_1_A)!
let f51 = AVAudioFormat(standardFormatWithSampleRate: fs, channelLayout: l51)
let sur = render(f51) { c, i in tone(i) }
check(sur.l > 1 && sur.r > 1, String(format: "5.1: sound out (L %.1f, R %.1f)", sur.l, sur.r))
let rs = render(f51) { c, i in c == 5 ? tone(i) : 0 }      // MPEG 5.1 A: L R C LFE Ls Rs → Rs
check(rs.r > rs.l * 1.2, String(format: "5.1 right surround stays right (L %.1f, R %.1f)", rs.l, rs.r))
print(fails == 0 ? "ALL PASS" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)

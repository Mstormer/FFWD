import AppKit
import CoreAudio
// Playback › Sound Output with several outputs: plays each file muted in a parked player and reports, per chosen device,
// whether Core Audio says it is running (nothing is heard: the player is muted).
//   Bench/build-harness.sh soundouttest && Bench/soundouttest/soundouttest "name part" "name part" file…
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true; PlayerView.noSystemUI = true; OpenPrefs.resume = false
let args = Array(CommandLine.arguments.dropFirst())
let outs = SoundOutput.outputs().filter { d in args.prefix(2).contains { d.name.contains($0) } }
print("outputs:", outs.map(\.name))
let live = ProcessInfo.processInfo.environment["LIVE"] != nil      // start on the first output, tick the second while playing
UserDefaults.standard.set(live ? [outs[0].uid] : outs.map(\.uid), forKey: SoundOutput.key)
func running(_ id: AudioObjectID) -> Bool {
    var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
    var v: UInt32 = 0, sz = UInt32(4); AudioObjectGetPropertyData(id, &a, 0, nil, &sz, &v)
    var b = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioObjectPropertyScopeOutput, mElement: 0); var vol: Float32 = -1; sz = 4
    AudioObjectGetPropertyData(id, &b, 0, nil, &sz, &vol); print("  device \(id) volume \(vol)")
    return v != 0
}
for f in args.dropFirst(2) {
    let wc = PlayerWindowController(url: URL(fileURLWithPath: f)); _ = adopt(wc.window!)
    var w = 0.0; while wc.view.backend == nil && w < 20 { spin(0.1); w += 0.1 }
    if ProcessInfo.processInfo.environment["AV"] != nil { wc.reopenAV(.airPlay); w = 0; while !(wc.view.backend is AVPlayerPlayback) && w < 15 { spin(0.1); w += 0.1 } }
    spin(2.5)
    if live { print("one ticked:", outs.map { "\($0.name): \(running($0.id) ? "running" : "idle")" }); SoundOutput.toggle(outs[1].uid); spin(2.5) }
    print(URL(fileURLWithPath: f).lastPathComponent, String(describing: type(of: wc.view.backend!)), outs.map { "\($0.name): \(running($0.id) ? "running" : "idle")" })
    wc.close(); spin(1)
}
UserDefaults.standard.removeObject(forKey: SoundOutput.key); SoundOutput.tearDown()
exit(0)

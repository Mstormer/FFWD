import AVFoundation
import AudioToolbox
import MediaToolbox

/// Volume past 100% (up to 200%, +6 dB) is FFWD's own gain, never the Mac's volume. Behind a peak limiter, so the extra
/// level can't clip. Below 100% nothing here is in the signal path (the units are bypassed; AVPlayer has no tap).
enum Boost {
    static let maxVolume: Float = 2
    static func decibels(_ v: Float) -> Float { v > 1 ? 20 * log10(min(v, maxVolume)) : 0 }

    /// Apple's peak limiter as an engine unit (pre-gain set by `apply`), bypassed until the volume goes past 100%.
    static func makeLimiter() -> AVAudioUnitEffect {
        let d = AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_PeakLimiter,
                                          componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        let u = AVAudioUnitEffect(audioComponentDescription: d)
        u.bypass = true
        return u
    }
    static func apply(_ v: Float, to u: AVAudioUnitEffect) {
        let db = decibels(v)
        u.bypass = db == 0
        guard db != 0 else { return }
        AudioUnitSetParameter(u.audioUnit, kLimiterParam_PreGain, kAudioUnitScope_Global, 0, db, 0)
        // 1 ms attack (its look-ahead is added latency: a long one would put the sound behind the picture), slow release:
        // loud sound at 200% comes out near full scale rather than pumped down by a quick release
        AudioUnitSetParameter(u.audioUnit, kLimiterParam_AttackTime, kAudioUnitScope_Global, 0, 0.001, 0)
        AudioUnitSetParameter(u.audioUnit, kLimiterParam_DecayTime, kAudioUnitScope_Global, 0, 0.06, 0)
    }

    /// Gain with a soft knee above 0.9 (never past ±1), for the AVPlayer tap; also what the harness checks.
    @inline(__always) static func soft(_ x: Float, gain: Float) -> Float {
        let y = x * gain, a = abs(y)
        return a <= 0.9 ? y : (y < 0 ? -1 : 1) * (0.9 + 0.1 * tanhf((a - 0.9) / 0.1))
    }
}

/// An audio tap that runs the equalizer and multiplies AVPlayer's sound by `gain` (past 100%). Installed on the first volume
/// past 100% or when the equalizer is on.
final class BoostTap {
    final class Storage {
        var gain: Float = 1
        var peakIn: Float = 0, peakOut: Float = 0            // for the harness
        var isFloat = false
        let eq = EQFilters()                                 // the equalizer, when on (AudioEQ)
    }
    let storage = Storage()
    private var tap: MTAudioProcessingTap?

    /// An audio mix for `asset`'s tracks carrying this tap (nil if the asset has no audio track).
    func mix(for asset: AVAsset) async -> AVAudioMix? {
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty else { return nil }
        if tap == nil {
            var cb = MTAudioProcessingTapCallbacks(
                version: kMTAudioProcessingTapCallbacksVersion_0, clientInfo: Unmanaged.passRetained(storage).toOpaque(),   // the tap can outlive us (the item holds it): it owns a reference
                init: { _, info, out in out.pointee = info },
                finalize: { t in Unmanaged<Storage>.fromOpaque(MTAudioProcessingTapGetStorage(t)).release() },
                prepare: { t, _, fmt in
                    let s = Unmanaged<Storage>.fromOpaque(MTAudioProcessingTapGetStorage(t)).takeUnretainedValue()
                    s.isFloat = fmt.pointee.mFormatFlags & kAudioFormatFlagIsFloat != 0 && fmt.pointee.mBitsPerChannel == 32
                    s.eq.prepare(rate: fmt.pointee.mSampleRate)
                },
                unprepare: { _ in },
                process: { t, frames, _, list, outFrames, flags in
                    guard MTAudioProcessingTapGetSourceAudio(t, frames, list, flags, nil, outFrames) == noErr else { return }
                    let s = Unmanaged<Storage>.fromOpaque(MTAudioProcessingTapGetStorage(t)).takeUnretainedValue()
                    guard s.isFloat else { return }
                    s.eq.process(UnsafeMutableAudioBufferListPointer(list), frames: Int(outFrames.pointee))
                    let g = s.gain
                    var pin: Float = 0, pout: Float = 0                  // peaks are kept per buffer and stored once
                    for b in UnsafeMutableAudioBufferListPointer(list) {
                        guard let p = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
                        for i in 0..<Int(b.mDataByteSize) / 4 {
                            pin = max(pin, abs(p[i]))
                            if g != 1 { p[i] = Boost.soft(p[i], gain: g) }
                            pout = max(pout, abs(p[i]))
                        }
                    }
                    s.peakIn = max(s.peakIn, pin); s.peakOut = max(s.peakOut, pout)
                })
            var t: MTAudioProcessingTap?
            guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &cb, kMTAudioProcessingTapCreationFlag_PostEffects, &t) == noErr else {
                Unmanaged<Storage>.fromOpaque(cb.clientInfo!).release(); return nil
            }
            tap = t
        }
        let m = AVMutableAudioMix()
        m.inputParameters = tracks.map { tr in
            let p = AVMutableAudioMixInputParameters(track: tr)
            p.audioTapProcessor = tap
            return p
        }
        return m
    }
}

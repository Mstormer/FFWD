import AVFoundation
import CoreAudio

// Audio through AVAudioEngine instead of AVSampleBufferAudioRenderer. The renderer re-primes on every rate
// change and holds the render clock for 40-140 ms (AVPlayer does the same); a time-pitch unit changes rate
// between two render cycles. So: decode here, play through player node → time pitch → output, and let the
// video clock follow what is being heard.

/// An AudioSource's buffers (compressed or PCM) as PCM in one fixed format, starting exactly at the time
/// asked for. Used on one queue only.
final class AudioDecoder {
    let output: AVAudioFormat
    private let source: AudioSource
    private let input: AVAudioFormat
    private let converter: AVAudioConverter
    private var pending: CMSampleBuffer?
    private var next: Double?                       // media time of the next frame out
    private var skip = 0                            // frames still to drop to land on the target
    private var target = 0.0
    private(set) var ended = false

    init?(_ source: AudioSource) {
        let input = AVAudioFormat(cmAudioFormatDescription: source.format)
        let sr = input.sampleRate
        let ch = input.channelCount
        guard sr > 0, ch > 0 else { return nil }
        let out: AVAudioFormat?
        if ch > 2, let layout = input.channelLayout {
            out = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sr, interleaved: false, channelLayout: layout)
        } else {
            out = AVAudioFormat(standardFormatWithSampleRate: sr, channels: ch)
        }
        guard let out, let conv = AVAudioConverter(from: input, to: out) else { return nil }
        conv.primeMethod = .normal                 // no codec latency added: output lines up with its input
        self.source = source
        self.input = input
        output = out
        converter = conv
    }

    func reset(at seconds: Double) {
        converter.reset()
        source.reset(at: max(0, seconds - 0.1))
        pending = nil
        next = nil
        target = seconds
        skip = 0
        ended = false
    }

    /// Up to `frames` of audio from the target on, or nil at the end.
    func read(_ frames: AVAudioFrameCount) -> AVAudioPCMBuffer? {
        while !ended {
            guard let out = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: frames) else { return nil }
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { [self] _, outStatus in
                // after the first source buffer the converter is fed again until the output buffer is full
                guard let sb = pending ?? source.next() else { outStatus.pointee = .endOfStream; return nil }
                pending = nil
                guard let buf = Self.buffer(sb, input) else { outStatus.pointee = .noDataNow; return nil }
                if next == nil {
                    // a broken timestamp is taken as the target: Int() of NaN or infinity would trap
                    let t = CMSampleBufferGetPresentationTimeStamp(sb).seconds - source.codecDelay
                    next = t.isFinite ? t : target
                    skip = Int(min(1e9, max(0, ((target - next!) * output.sampleRate).rounded())))
                }
                outStatus.pointee = .haveData
                return buf
            }
            if status == .endOfStream || status == .error { ended = true }
            guard out.frameLength > 0 else { if status == .endOfStream || status == .error { return nil }; continue }
            if skip > 0 {
                let drop = min(skip, Int(out.frameLength))
                skip -= drop
                next = next.map { $0 + Double(drop) / output.sampleRate }
                if drop == Int(out.frameLength) { continue }
                Self.dropFront(out, drop)
            }
            next = next.map { $0 + Double(out.frameLength) / output.sampleRate }
            return out
        }
        return nil
    }

    private static func dropFront(_ b: AVAudioPCMBuffer, _ n: Int) {
        guard let d = b.floatChannelData else { return }
        let left = Int(b.frameLength) - n
        for c in 0..<Int(b.format.channelCount) { memmove(d[c], d[c] + n, left * MemoryLayout<Float>.size) }
        b.frameLength = AVAudioFrameCount(left)
    }

    /// A CMSampleBuffer as the converter's input: PCM copied into a PCM buffer, anything else as packets.
    private static func buffer(_ sb: CMSampleBuffer, _ f: AVAudioFormat) -> AVAudioBuffer? {
        let n = CMSampleBufferGetNumSamples(sb)
        guard n > 0 else { return nil }
        if f.streamDescription.pointee.mFormatID == kAudioFormatLinearPCM {   // also 24-bit, 8-bit and big-endian PCM (commonFormat .otherFormat)
            guard let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(n)) else { return nil }
            b.frameLength = AVAudioFrameCount(n)
            guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sb, at: 0, frameCount: Int32(n), into: b.mutableAudioBufferList) == noErr else { return nil }
            return b
        }
        guard let block = CMSampleBufferGetDataBuffer(sb) else { return nil }
        let bytes = CMBlockBufferGetDataLength(block)
        var count = 0
        var descs: UnsafePointer<AudioStreamPacketDescription>?
        CMSampleBufferGetAudioStreamPacketDescriptionsPtr(sb, packetDescriptionsPointerOut: &descs, sizeOut: &count)
        let packets = descs != nil ? count / MemoryLayout<AudioStreamPacketDescription>.size : n
        let b = AVAudioCompressedBuffer(format: f, packetCapacity: AVAudioPacketCount(packets), maximumPacketSize: bytes)
        CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: b.data)
        b.byteLength = UInt32(bytes)
        b.packetCount = AVAudioPacketCount(packets)
        if let descs, let out = b.packetDescriptions { out.update(from: descs, count: packets) }
        else if let out = b.packetDescriptions, packets == 1 { out.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(bytes)) }
        return b
    }
}

/// Plays an AudioDecoder through player node → time pitch → main mixer, keeping about half a second
/// scheduled. Rate, volume and mute change without a gap. Used on its owner's queue, except where noted.
final class AudioOut {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let pitch = AVAudioUnitTimePitch()
    private let limiter = Boost.makeLimiter()                 // volume past 100%: gain behind a peak limiter (bypassed below)
    private let eq = AudioEQ.makeUnit()                       // Settings › Audio/Visual › Equalizer (bypassed when off or flat)
    private var eqObserver: NSObjectProtocol?
    private let spatial = SpatialAudio.makeNode()           // Settings › Audio/Visual › Spatial audio (wired in only while on)
    private let bed = AVAudioMixerNode()                    // carries the spatial settings for its bus into `spatial` (an effect can't)
    private var spatialObserver: NSObjectProtocol?
    private let decoder: AudioDecoder
    private let q: DispatchQueue
    private var gen = 0
    private var start = 0.0                         // media time of node sample 0 since the last reset
    private var paused = false                      // the output dropped what it held; start again from the pictures
    private var scheduled = 0.0                     // seconds scheduled since the last reset
    private let pos = Locked((start: 0.0, scheduled: 0.0))   // start and scheduled as one pair, for `heard` on other threads
    private var observer: NSObjectProtocol?
    /// Rate, volume and mute (any thread); plus when playing started and each rate change since, in host
    /// seconds, to know how much audio is still on its way to the speakers.
    private let state = Locked((rate: Float(1), volume: Float(1), muted: false, playing: false, since: 0.0, history: [(Double, Double)]()))
    private let edit = NSLock()                     // held across each read-change-write of `state` (main and aq both write it)
    private func change(_ f: (inout (rate: Float, volume: Float, muted: Bool, playing: Bool, since: Double, history: [(Double, Double)])) -> Void) {
        edit.withLock { var s = state.value; f(&s); state.value = s }
    }
    /// Asked for the current video time when the output device changes (the engine restarts there).
    var resumeTime: (() -> Double)?
    /// The sound to read now to be in step with the pictures when it is heard, after it ran dry.
    var rejoinTime: (() -> Double)?
    private let over = Locked(false)                // hush(): nothing starts again

    init?(source: AudioSource, queue: DispatchQueue) {
        guard let d = AudioDecoder(source) else { return nil }
        let began = CACurrentMediaTime()
        decoder = d
        q = queue
        engine.attach(node)
        engine.attach(pitch)
        engine.attach(limiter)
        engine.attach(eq)
        engine.connect(node, to: pitch, format: d.output)
        engine.connect(pitch, to: eq, format: d.output)
        engine.connect(eq, to: limiter, format: d.output)
        engine.attach(spatial); engine.attach(bed)
        wireOut()
        if let probe = Self.probe { limiter.installTap(onBus: 0, bufferSize: 1024, format: d.output) { b, _ in probe(b) } }
        if let dev = SoundOutput.deviceID { try? engine.outputNode.auAudioUnit.setDeviceID(dev) }   // Audio › Sound Output
        engine.prepare()
        guard (try? engine.start()) != nil else { return nil }
        engine.pause()                              // runs only while playing
        Trace.log(String(format: "audio engine made in %.1f ms%@", (CACurrentMediaTime() - began) * 1000, Thread.isMainThread ? " (main thread)" : ""))
        // headphones in or out, another output picked: the engine stops; pick up where the picture is
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            self?.q.async {
                guard let self else { return }
                let was = self.state.value.playing
                self.reset(at: self.resumeTime?() ?? self.start)
                if was { self.play() }
            }
        }
        watchOutput()
        spatialObserver = NotificationCenter.default.addObserver(forName: SpatialAudio.changed, object: nil, queue: nil) { [weak self] _ in
            self?.q.async {
                guard let self else { return }
                let was = self.state.value.playing
                self.engine.stop()
                self.wireOut()
                self.engine.prepare()
                if (try? self.engine.start()) != nil { self.engine.pause() }
                self.reset(at: self.resumeTime?() ?? self.start)
                if was { self.play() }
            }
        }
        eqObserver = NotificationCenter.default.addObserver(forName: AudioEQ.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            AudioEQ.apply(to: self.eq)
        }
    }

    /// The limiter's output: straight to the main mixer, or through the spatial mixer while Spatial audio is on. A layout the
    /// spatial mixer can't take (no channel layout for more than two channels) goes straight out.
    private func wireOut() {
        engine.disconnectNodeOutput(limiter); engine.disconnectNodeOutput(bed); engine.disconnectNodeOutput(spatial)
        let f = decoder.output
        if SpatialAudio.on, f.channelCount <= 2 || f.channelLayout != nil {
            engine.connect(limiter, to: bed, format: f)
            engine.connect(bed, to: spatial, format: f)
            if let bus = bed.destination(forMixer: spatial, bus: 0) { SpatialAudio.prepare(input: bus) }
            engine.connect(spatial, to: engine.mainMixerNode, format: AVAudioFormat(standardFormatWithSampleRate: f.sampleRate, channels: 2))
        } else {
            engine.connect(limiter, to: engine.mainMixerNode, format: f)
        }
    }

    private var outputObserver: NSObjectProtocol?
    /// Another output chosen in Audio › Sound Output: the engine moves there and picks up where the picture is.
    private func watchOutput() {
        outputObserver = NotificationCenter.default.addObserver(forName: SoundOutput.changed, object: nil, queue: nil) { [weak self] _ in
            let dev = SoundOutput.deviceID ?? Self.systemOutput()
            self?.q.async {
                guard let self, let dev else { return }
                let was = self.state.value.playing
                self.engine.stop()
                try? self.engine.outputNode.auAudioUnit.setDeviceID(dev)
                self.engine.prepare()
                if (try? self.engine.start()) != nil { self.engine.pause() }
                self.reset(at: self.resumeTime?() ?? self.start)
                if was { self.play() }
            }
        }
    }
    static func systemOutput() -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id: AudioDeviceID = 0, size = UInt32(MemoryLayout<AudioDeviceID>.size)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr ? id : nil
    }

    deinit {
        if let o = outputObserver { NotificationCenter.default.removeObserver(o) }
        if let o = eqObserver { NotificationCenter.default.removeObserver(o) }
        if let o = spatialObserver { NotificationCenter.default.removeObserver(o) }
        if let o = observer { NotificationCenter.default.removeObserver(o) }
        node.stop()
        engine.stop()
    }

    /// Test harnesses only: handed the sound on its way out, before the volume and mute (so a muted test still sees it).
    static var probe: ((AVAudioPCMBuffer) -> Void)?

    static func now() -> Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

    /// From when audio is pulled to when it's heard: the time-pitch unit's buffer plus the output's.
    /// Every unit in the chain counts (owner 2026-12-18: sound half a second behind the picture after resuming): the equalizer,
    /// the limiter and, when on, the spatial renderer add their own delay, which only the time-pitch's was counted before.
    var latency: Double {
        var l = engine.outputNode.presentationLatency + pitch.auAudioUnit.latency + eq.auAudioUnit.latency + limiter.auAudioUnit.latency
        if SpatialAudio.on { l += spatial.auAudioUnit.latency + bed.auAudioUnit.latency }
        return l
    }

    /// From any thread.
    var rate: Float {
        get { state.value.rate }
        set {
            change { s in
                s.rate = newValue
                s.history.append((Self.now(), Double(newValue)))
                if s.history.count > 16 { s.history.removeFirst(s.history.count - 16) }
            }
            pitch.rate = newValue
        }
    }
    var volume: Float {
        get { state.value.volume }
        set { change { $0.volume = newValue }; applyVolume() }
    }
    var isMuted: Bool {
        get { state.value.muted }
        set { change { $0.muted = newValue }; applyVolume() }
    }
    private func applyVolume() {
        let s = state.value
        engine.mainMixerNode.outputVolume = s.muted || over.value ? 0 : min(1, s.volume)
        Boost.apply(s.volume, to: limiter)
    }

    /// Drop everything and get ready to play from `seconds` (media time). Before the start of the sound (a negative time: the
    /// sound is delayed and the picture is near its beginning) that long a silence plays first, so the sound is late and not early.
    func reset(at seconds: Double) {
        guard !over.value else { return }
        gen &+= 1
        paused = false
        node.stop()
        pitch.reset(); eq.reset(); limiter.reset()              // or what the time-pitch unit still held from before (85 ms) comes out first: a stutter of the old place (issue 11)
        let tr0 = Self.now()
        decoder.reset(at: max(0, seconds))
        let tr1 = Self.now()
        start = seconds
        scheduled = 0
        let g = gen
        if seconds < 0, let quiet = Self.silence(-seconds, decoder.output) {
            schedule(quiet, g)
        }
        fill(gen)
        if Self.seekTrace { FileHandle.standardError.write(String(format: "SEEKTRACE reset %.1f ms, fill %.1f ms (%.2f s queued, first buffer %.1f ms)\n", (tr1 - tr0) * 1000, (Self.now() - tr1) * 1000, scheduled, (firstAt - tr1) * 1000).data(using: .utf8)!) }
    }
    static let seekTrace = ProcessInfo.processInfo.environment["FFWD_SEEKTRACE"] != nil
    private var firstAt = 0.0

    private static func silence(_ seconds: Double, _ format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(min(seconds, 60) * format.sampleRate)
        guard frames > 0, let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        b.frameLength = frames
        for buf in UnsafeMutableAudioBufferListPointer(b.mutableAudioBufferList) { if let d = buf.mData { memset(d, 0, Int(buf.mDataByteSize)) } }
        return b
    }

    func play() {
        guard !over.value else { return }
        idleGen &+= 1
        if paused { reset(at: resumeTime?() ?? start) }
        if !engine.isRunning { try? engine.start() }
        node.play()
        change { s in
            s.playing = true
            s.since = Self.now()
            s.history = [(s.since, Double(s.rate))]
        }
    }

    /// The output keeps running (silent) for a while after a pause: stopping it lets Bluetooth headphones drop their link, and
    /// waking it again took about half a second on AirPods, so the sound came that late after the picture (owner 2026-12-18).
    private var idleGen = 0
    func pause() {
        change { $0.playing = false }
        paused = true
        node.pause()
        idleGen &+= 1; let g = idleGen
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, self.idleGen == g, self.paused else { return }
            self.engine.pause()
        }
    }

    /// Silent from now on and nothing new is read (any thread, never waits); `stop` follows on the queue when it is free.
    func hush() { over.value = true; applyVolume() }

    func stop() {
        over.value = true
        gen &+= 1
        change { $0.playing = false }
        node.stop()
        engine.stop()
    }

    /// Top up the scheduled audio on the owner's queue (after a rate change).
    func topUp() { q.async { [self] in fill(gen) } }

    /// Keep about half a second (at the current rate) scheduled; each consumed buffer asks for more. (Buffers are 4096 frames, so this is about a dozen calls a second.)
    private func fill(_ g: Int) {
        guard g == gen else { return }
        let ahead = 0.5 * Double(max(1, rate))
        while !over.value, scheduled - played < ahead {
            guard let b = decoder.read(4096) else { break }
            // the read waited (a slow network) until what was queued had played out: queued now it would come that much late for the
            // rest of the film, with the node's own clock run past it. Start again where the pictures are.
            if scheduled > 0, played > scheduled + 0.05, state.value.playing, !paused, let t = rejoinTime?(), t.isFinite {
                Trace.log(String(format: "sound ran dry for %.2f s", played - scheduled))
                reset(at: t); play()
                return
            }
            schedule(b, g)
        }
        pos.value = (start, scheduled)
    }

    /// Queue `b` on the node and count it in `scheduled`; once consumed it asks for more.
    private func schedule(_ b: AVAudioPCMBuffer, _ g: Int) {
        if scheduled == 0 { firstAt = Self.now() }
        scheduled += Double(b.frameLength) / decoder.output.sampleRate
        node.scheduleBuffer(b, completionCallbackType: .dataConsumed) { [weak self] _ in self?.q.async { self?.fill(g) } }
    }

    /// Sound is queued for the place last reset to (on the queue).
    var hasQueued: Bool { scheduled > 0 }

    /// Seconds of audio the node has handed on since the last reset.
    private var played: Double {
        guard let t = node.lastRenderTime, let p = node.playerTime(forNodeTime: t) else { return 0 }
        return Double(p.sampleTime) / p.sampleRate
    }

    /// The media time being heard now (any thread): what the node has handed on, less what is still in the
    /// time-pitch unit and the output, which went in at the rates of the last `latency` seconds. Nil until
    /// the first audio reaches the speakers, and after the end.
    var heard: Double? {
        let s = state.value, (start, scheduled) = pos.value
        let now = Self.now(), l = latency
        guard s.playing, now - s.since > l, let t = node.lastRenderTime, t.isSampleTimeValid,
              let p = node.playerTime(forNodeTime: t), p.sampleTime > 0 else { return nil }
        let pulled = Double(p.sampleTime) / p.sampleRate
        guard pulled < scheduled else { return nil }          // ran out (end of the track)
        // media seconds pulled during the last `l` seconds = the integral of the rate over that window
        var inFlight = 0.0, until = now
        for (h, r) in s.history.reversed() {
            let from = max(h, now - l)
            if until > from { inFlight += (until - from) * r }
            until = min(until, h)
            if h <= now - l { break }
        }
        return start + pulled - inFlight
    }
}

/// AudioOut for a player whose pictures run on a render synchronizer: audio calls go through their own
/// queue in the order made, and the picture clock starts and changes speed when the sound does (the
/// output is up to a quarter second behind), then `steer` keeps it there.
final class SyncedAudio {
    private let out: AudioOut
    private let aq = DispatchQueue(label: "ffwd.audio", qos: .userInitiated)
    private let sync: AVSampleBufferRenderSynchronizer
    private let calm = Locked(0.0)                  // host time before which steering waits (just started/changed)

    init?(source: AudioSource, sync: AVSampleBufferRenderSynchronizer) {
        guard let o = AudioOut(source: source, queue: aq) else { return nil }
        out = o
        self.sync = sync
        o.resumeTime = { [delay] in sync.currentTime().seconds - delay.value }       // the sound runs `delay` behind the picture
        o.rejoinTime = { [delay, weak o] in sync.currentTime().seconds - delay.value + (o?.latency ?? 0) * Double(sync.rate) }
    }

    /// Audio delay in seconds (positive: the sound comes later than its picture). The sound is read from `delay`
    /// earlier than the picture's time, and steering holds the picture clock that far ahead of what is heard.
    private let delay = Locked(0.0)
    func reset(at seconds: Double) { let d = delay.value; aq.async { [out] in out.reset(at: seconds - d) } }

    /// A new delay while stopped or playing: from the picture's current time, `playing` carries on.
    func setDelay(_ d: Double, at seconds: Double, playing: Bool, rate r: Float) {
        delay.value = d
        calm.value = AudioOut.now() + 1
        // playing: the picture clock stops while the sound is set up again and starts when it is heard, as play() does; if it ran on,
        // it would be ahead of the new sound and steering would pull it back in one jump a second later
        if playing { pending.bump(); sync.setRate(0, time: sync.currentTime()) }
        aq.async { [out] in
            out.reset(at: seconds - d)
            if playing { out.play() }
        }
        if playing { clockWhenHeard(r) }
    }
    func pause() { pending.bump(); aq.async { [out] in out.pause() } }
    /// Silent at once; the engine stops when its queue is free. Not waited for: the queue can be in a read of a stalled server,
    /// and closing the window held the main thread until that ended (21 to 56 s, 2026-12-22).
    func stop() { pending.bump(); out.hush(); aq.async { [out] in out.stop() } }
    var volume: Float { get { out.volume } set { out.volume = newValue } }
    var isMuted: Bool { get { out.isMuted } set { out.isMuted = newValue } }

    private let clockQ = DispatchQueue(label: "ffwd.audio.clock", qos: .userInteractive)
    private let pending = Latest()                  // newest scheduled picture-clock change

    /// Start the sound now and the pictures when it is heard (call where any reset is already queued).
    func play(rate r: Float) {
        out.rate = r
        aq.async { [out] in out.play() }
        clockWhenHeard(r)
    }

    /// A seek has landed while playing: as `playNow`, the pictures move at once and the sound is read from the output's latency further
    /// on, so what is heard lines up with them, once the sound for that place is queued (a few ms; owner 2026-12-21: no waiting for
    /// the sound, no sound catching up). Sound not ready (a slow drive) falls back to `clockWhenHeard`, at most 0.5 s.
    func seekLanded(rate r: Float) {
        out.rate = r
        let g = pending.bump(), d = delay.value, t = sync.currentTime(), lead = out.latency * Double(r)
        calm.value = AudioOut.now() + out.latency + 0.5
        aq.async { [self] in
            out.reset(at: t.seconds + lead - d)
            out.play()
            guard g == pending.value else { return }
            if out.hasQueued { sync.setRate(r, time: t) } else { clockWhenHeard(r) }
            traceDrift("seek")
        }
    }

    /// FFWD_SEEKTRACE: how far the sound heard is from the picture a second after a seek or Play (positive: sound ahead).
    private func traceDrift(_ what: String) {
        guard AudioOut.seekTrace else { return }
        for after in [0.3, 1.0] {
            clockQ.asyncAfter(deadline: .now() + after) { [self] in
                let h = out.heard.map { String(format: "%+.1f ms", ($0 + delay.value - sync.currentTime().seconds) * 1000) } ?? "not heard"
                FileHandle.standardError.write("SEEKTRACE \(what) +\(after) s: sound vs picture \(h)\n".data(using: .utf8)!)
            }
        }
    }

    /// After a seek (or a new delay) the pictures wait for the sound to be heard, so it never catches up with them, but never more than
    /// 0.5 s (owner 2026-12-21: longer is noticeable): a TrueHD or DTS track looks for its next sync point first. Before, the
    /// pictures started after the output's fixed latency and the sound joined up to 0.8 s later on a 4K TrueHD film.
    private func clockWhenHeard(_ r: Float) {
        let g = pending.bump(), start = AudioOut.now(), cap = max(out.latency, 0.5)
        calm.value = start + cap + 0.5
        func check() {
            guard g == pending.value else { return }
            let waited = AudioOut.now() - start
            if out.heard != nil || waited >= cap { sync.setRate(r, time: sync.currentTime()); return }
            clockQ.asyncAfter(deadline: .now() + 0.01) { check() }
        }
        clockQ.asyncAfter(deadline: .now() + min(out.latency, cap)) { check() }
    }

    /// Play pressed: the pictures move at once and the sound is read from `latency` further on, so what is heard lines up with them
    /// (issue 11: the picture waited for the sound to be heard, about a quarter second; that much sound is skipped instead).
    func playNow(rate r: Float) {
        out.rate = r
        let lead = out.latency * Double(r), d = delay.value, t = sync.currentTime()
        pending.bump()
        calm.value = AudioOut.now() + out.latency + 0.5
        sync.setRate(r, time: t)
        aq.async { [out] in out.reset(at: t.seconds + lead - d); out.play() }
        traceDrift("play")
    }

    /// New speed: the time-pitch unit takes it at once; the pictures change when that audio is heard,
    /// so they never run ahead of or behind the sound.
    func setRate(_ r: Float, playing: Bool) {
        out.rate = r
        // faster, the scheduled sound drains sooner: top it up now rather than when its next buffer is consumed
        out.topUp()
        guard playing else { return }
        clockFollows(r)
    }

    /// The picture clock takes rate `r` once the sound now going out is heard.
    private func clockFollows(_ r: Float) { later(out.latency) { [sync] in sync.setRate(r, time: sync.currentTime()) } }

    /// Paused or seeking: forget picture-clock changes still waiting.
    func cancelClock() { pending.bump() }

    private func later(_ delay: Double, _ change: @escaping () -> Void) {
        let g = pending.bump()
        calm.value = AudioOut.now() + delay + 0.5
        clockQ.asyncAfter(deadline: .now() + delay) { [pending] in if g == pending.value { change() } }
    }

    /// Every half second while playing: nudge the picture clock (at most 1%) toward the audio being heard;
    /// move it outright only when far apart (an output change).
    func steer(rate r: Float) {
        guard r > 0, AudioOut.now() > calm.value, sync.rate > 0, let heard = out.heard else { return }
        let drift = heard + delay.value - sync.currentTime().seconds
        if abs(drift) > 0.25 {
            sync.setRate(r, time: CMTime(seconds: heard + delay.value, preferredTimescale: 1_000_000_000))
        } else {
            sync.rate = r * Float(1 + max(-0.01, min(0.01, drift * 2)))
        }
    }
}

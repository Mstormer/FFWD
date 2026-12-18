import AppKit
import AVFoundation
import CoreAudio
import CLame
import ScreenCaptureKit

// Audio recording: File › New Audio Recording, `ffwd://record` (and the old `flick://record`; the Alfred "rec" workflow) or `--record`.
// Sound is written as it arrives to a working file that survives a crash; trimming and splitting only change a
// list of ranges over that file (`clips`), and Save writes those ranges out in the chosen format.

enum RecorderError: LocalizedError {
    case noInput, noPermission, noSystemAudio, appNotRunning(String), export(String)
    var errorDescription: String? {
        switch self {
        case .noInput: return L("No microphone or other sound input was found.")
        case .noPermission: return L("FFWD isn't allowed to use the microphone. Allow it in System Settings › Privacy & Security › Microphone.")
        case .noSystemAudio: return L("FFWD isn't allowed to record system audio. Allow it in System Settings › Privacy & Security › Screen & System Audio Recording, then start again.")
        case .appNotRunning(let name): return String(format: L("%@ isn't open. Open it, then start again."), name)
        case .export(let why): return why
        }
    }
}

/// Where the sound comes from: the microphone in the app, generated tones in the test harnesses (a harness must
/// never open the microphone: it would raise a permission prompt and record the room).
protocol AudioCapture: AnyObject {
    func start(_ onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws
    func stop()
    /// A source that fails after `start` returned (system audio starts in the background) says so here, on any thread.
    var onFailure: ((Error) -> Void)? { get set }
}

/// What the recorder listens to: the Mac's current input, one microphone by its Core Audio UID, everything the Mac
/// is playing, or the sound of one app. Kept in the "recordingSource" default as "", "mic:<uid>", "system" or
/// "app:<bundle id>", so `rec` uses the last choice. With System Audio or an app, `addMicrophone` ("recordingAddMicrophone")
/// lays the microphone chosen last over it. ("mix", 0.4.2's Microphone + System Audio entry, reads as System Audio with that on.)
enum RecordingInput: Equatable {
    case defaultMic, mic(uid: String), system, systemApp(bundleID: String)

    private static func decode(_ v: String) -> RecordingInput {
        v == "system" || v == "mix" ? .system : v.hasPrefix("app:") ? .systemApp(bundleID: String(v.dropFirst(4)))
            : v.hasPrefix("mic:") ? .mic(uid: String(v.dropFirst(4))) : .defaultMic
    }
    /// The + Microphone checkbox: only means something while the source is System Audio or an app.
    static var addMicrophone: Bool {
        get { UserDefaults.standard.object(forKey: "recordingAddMicrophone") as? Bool ?? (UserDefaults.standard.string(forKey: "recordingSource") == "mix") }
        set { UserDefaults.standard.set(newValue, forKey: "recordingAddMicrophone") }
    }
    /// The microphone is mixed in: a Mac-side source with the checkbox on.
    var mixesMicrophone: Bool { !isMicrophone && RecordingInput.addMicrophone }
    static var lastMicrophoneName: String {
        if case .mic(let uid) = lastMicrophone, let d = AVCaptureDevice(uniqueID: uid) { return d.localizedName }
        return L("Default Microphone")
    }
    static var current: RecordingInput {
        get { decode(UserDefaults.standard.string(forKey: "recordingSource") ?? "") }
        set {
            let v: String
            switch newValue {
            case .defaultMic: v = ""; case .mic(let uid): v = "mic:" + uid; case .system: v = "system"
            case .systemApp(let id): v = "app:" + id
            }
            if UserDefaults.standard.string(forKey: "recordingSource") == "mix" { addMicrophone = true }       // keep what 0.4.2's entry meant
            UserDefaults.standard.set(v, forKey: "recordingSource")
            UserDefaults.standard.set(v, forKey: newValue.isMicrophone ? "recordingMicrophone" : "recordingSide")
        }
    }
    private var isMicrophone: Bool { switch self { case .defaultMic, .mic: return true; default: return false } }
    /// The microphone chosen last ("recordingMicrophone"): the one Microphone + System Audio listens to.
    static var lastMicrophone: RecordingInput {
        get {
            let m = decode(UserDefaults.standard.string(forKey: "recordingMicrophone") ?? "")
            return m.isMicrophone ? m : .defaultMic
        }
        set { if case .mic(let uid) = newValue { UserDefaults.standard.set("mic:" + uid, forKey: "recordingMicrophone") } else { UserDefaults.standard.set("", forKey: "recordingMicrophone") } }
    }
    /// The Mac-side choice made last ("recordingSide"): System Audio or one app.
    static var lastSide: RecordingInput {
        let m = decode(UserDefaults.standard.string(forKey: "recordingSide") ?? "system")
        return m.isMicrophone ? .system : m
    }
    /// The recorder's two switches. A microphone alone is `current` = that microphone; the Mac's sound is `current` =
    /// System Audio or an app, with `addMicrophone` for the microphone beside it. Never both off: `rec` needs a source.
    static var microphoneOn: Bool { current.needsMicrophone }
    static var sideOn: Bool { !current.isMicrophone }
    static func turn(microphone: Bool, side: Bool) {
        if side { if current.isMicrophone { current = lastSide }; addMicrophone = microphone } else { current = lastMicrophone }
    }
    /// Whether macOS's microphone permission is needed (system audio asks in its own way, when the capture starts).
    var needsMicrophone: Bool { isMicrophone || mixesMicrophone }
    /// The apps that could be recorded alone: those with a Dock icon, by name. Asks for no permission.
    static func apps() -> [(name: String, bundleID: String, icon: NSImage?)] {
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications.compactMap { a -> (name: String, bundleID: String, icon: NSImage?)? in
            guard a.activationPolicy == .regular, let id = a.bundleIdentifier, id != Bundle.main.bundleIdentifier, seen.insert(id).inserted else { return nil }
            return (a.localizedName ?? id, id, a.icon)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
    static func appName(_ bundleID: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? bundleID
    }
    /// The microphones and other sound inputs connected now (listing them asks for no permission).
    static func microphones() -> [(name: String, uid: String)] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices.map { ($0.localizedName, $0.uniqueID) }
    }
    /// This one source alone: a microphone, everything the Mac plays, or one app.
    func partCapture() -> AudioCapture {
        switch self {
        case .defaultMic: return MicCapture()
        case .mic(let uid): return AVCaptureDevice(uniqueID: uid) != nil ? DeviceCapture(uid: uid) : MicCapture()     // gone: the default input
        case .system: return SystemAudioCapture()
        case .systemApp(let id): return AppAudioCapture(bundleID: id)
        }
    }
    func makeCapture() -> AudioCapture {
        mixesMicrophone ? MixCapture(microphone: RecorderWindowController.makePart(RecordingInput.lastMicrophone), system: RecorderWindowController.makePart(self)) : RecorderWindowController.makePart(self)
    }
    /// Sensitivity in decibels (−12 to +24, 0 = as the source delivers it), kept in "recordingGainDB".
    /// Off unless the owner ticks it: where part of the Mac's track is deleted, also take that sound out of the microphone
    /// track (for recordings made over the speakers; with headphones there is nothing to take out).
    static var cleanMicrophone: Bool {
        get { UserDefaults.standard.bool(forKey: "recordingCleanMicrophone") }
        set { UserDefaults.standard.set(newValue, forKey: "recordingCleanMicrophone") }
    }
    static var gainDB: Double {
        get { max(-12, min(24, UserDefaults.standard.double(forKey: "recordingGainDB"))) }
        set { UserDefaults.standard.set(max(-12, min(24, newValue)), forKey: "recordingGainDB") }
    }
    static var gainLinear: Float { Float(pow(10, gainDB / 20)) }
}

final class MicCapture: AudioCapture {
    private let engine = AVAudioEngine()
    var onFailure: ((Error) -> Void)?
    /// The input chosen in System Settings › Sound (a named microphone goes through `DeviceCapture`).
    func start(_ onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
        let input = engine.inputNode
        let f = input.outputFormat(forBus: 0)
        guard f.sampleRate > 0, f.channelCount > 0 else { throw RecorderError.noInput }
        input.installTap(onBus: 0, bufferSize: 4096, format: f) { b, _ in onBuffer(b) }
        engine.prepare()
        try engine.start()
    }
    /// No more sound arrives once the tap is gone; shutting the input down can take a second or more (a Bluetooth
    /// microphone switching back), so that happens off the main thread and the window shows its buttons at once.
    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        DispatchQueue.global(qos: .userInitiated).async { [engine] in engine.stop() }
    }
}

/// The sound in a sample buffer as a PCM buffer (capture sessions and ScreenCaptureKit both deliver sample buffers).
private func pcmBuffer(_ sb: CMSampleBuffer) -> AVAudioPCMBuffer? {
    guard sb.isValid, sb.numSamples > 0, let fd = sb.formatDescription else { return nil }
    let format = AVAudioFormat(cmAudioFormatDescription: fd), n = AVAudioFrameCount(sb.numSamples)
    guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n) else { return nil }
    pcm.frameLength = n
    return CMSampleBufferCopyPCMDataIntoAudioBufferList(sb, at: 0, frameCount: Int32(n), into: pcm.mutableAudioBufferList) == noErr ? pcm : nil
}

/// One named microphone, through a capture session (the way macOS offers to record from a chosen device; pointing
/// AVAudioEngine's input at another device delivered nothing). Starting and stopping block, so both run off the main thread.
final class DeviceCapture: NSObject, AudioCapture, AVCaptureAudioDataOutputSampleBufferDelegate {
    var onFailure: ((Error) -> Void)?
    private let uid: String, session = AVCaptureSession(), output = AVCaptureAudioDataOutput()
    private let queue = DispatchQueue(label: "ffwd.microphone"), work = DispatchQueue(label: "ffwd.microphone.session")
    private var onBuffer: ((AVAudioPCMBuffer) -> Void)?, watch: NSObjectProtocol?
    init(uid: String) { self.uid = uid }

    func start(_ onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
        guard let device = AVCaptureDevice(uniqueID: uid) else { throw RecorderError.noInput }
        let input = try AVCaptureDeviceInput(device: device)
        output.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                                AVLinearPCMIsNonInterleaved: true, AVLinearPCMIsBigEndianKey: false]
        guard session.canAddInput(input), session.canAddOutput(output) else { throw RecorderError.noInput }
        session.addInput(input); session.addOutput(output)
        queue.sync { self.onBuffer = onBuffer }
        output.setSampleBufferDelegate(self, queue: queue)
        watch = NotificationCenter.default.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] n in
            self?.onFailure?((n.userInfo?[AVCaptureSessionErrorKey] as? Error) ?? RecorderError.noInput)
        }
        work.async { [session] in session.startRunning() }
    }
    func stop() {
        queue.sync { onBuffer = nil }                    // nothing more is handed on once this returns
        if let watch { NotificationCenter.default.removeObserver(watch) }
        work.async { [session] in session.stopRunning() }
    }
    func captureOutput(_ o: AVCaptureOutput, didOutput sb: CMSampleBuffer, from c: AVCaptureConnection) {
        if let pcm = pcmBuffer(sb) { onBuffer?(pcm) }
    }
}

/// Everything the Mac is playing, through ScreenCaptureKit's audio capture (48 kHz stereo; macOS asks for the Screen &
/// System Audio Recording permission the first time). A stream must be tied to a display, so a 2×2-pixel picture once
/// a second comes along and is dropped. Starting is asynchronous: a refusal arrives through `onFailure`.
final class SystemAudioCapture: NSObject, AudioCapture, SCStreamOutput, SCStreamDelegate {
    var onFailure: ((Error) -> Void)?
    private var stream: SCStream?, onBuffer: ((AVAudioPCMBuffer) -> Void)?, stopped = false      // main thread
    private let queue = DispatchQueue(label: "ffwd.system-audio")
    private let bundleID: String?                  // nil: everything the Mac plays; else only this app's sound
    init(bundleID: String? = nil) { self.bundleID = bundleID }

    func start(_ onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
        self.onBuffer = onBuffer
        Task { [self] in
            do {
                let content: SCShareableContent
                // one app: every running copy, also one with no window on screen (a music player playing while hidden)
                do { content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: bundleID == nil) } catch { throw RecorderError.noSystemAudio }
                guard let display = content.displays.first else { throw RecorderError.noInput }
                let filter: SCContentFilter
                if let bundleID {
                    let apps = content.applications.filter { $0.bundleIdentifier == bundleID }
                    guard !apps.isEmpty else { throw RecorderError.appNotRunning(RecordingInput.appName(bundleID)) }
                    filter = SCContentFilter(display: display, including: apps, exceptingWindows: [])
                } else { filter = SCContentFilter(display: display, excludingWindows: []) }
                let cfg = SCStreamConfiguration()
                cfg.capturesAudio = true; cfg.sampleRate = 48000; cfg.channelCount = 2
                cfg.width = 2; cfg.height = 2; cfg.minimumFrameInterval = CMTime(value: 1, timescale: 1); cfg.showsCursor = false
                let s = SCStream(filter: filter, configuration: cfg, delegate: self)
                try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
                try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
                try await s.startCapture()
                await MainActor.run { if stopped { s.stopCapture { _ in } } else { stream = s } }
            } catch {
                let denied = (error as NSError).domain == SCStreamErrorDomain && (error as NSError).code == SCStreamError.userDeclined.rawValue
                onFailure?(denied ? RecorderError.noSystemAudio : error)
            }
        }
    }
    func stop() { stopped = true; stream?.stopCapture { _ in }; stream = nil; queue.sync { onBuffer = nil } }   // nothing handed on after stop

    func stream(_ s: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .audio, let pcm = pcmBuffer(sb) { onBuffer?(pcm) }
    }
    func stream(_ s: SCStream, didStopWithError error: Error) { onFailure?(error) }
}

// MARK: one app's sound (Core Audio process tap)

private func audioValue<T>(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector, _ zero: T) -> T? {
    var a = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var v = zero, n = UInt32(MemoryLayout<T>.size)
    return withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(id, &a, 0, nil, &n, $0) } == noErr ? v : nil
}
private func audioString(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
    var a = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var s: Unmanaged<CFString>?, n = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(id, &a, 0, nil, &n, &s) == noErr, let s else { return nil }
    return s.takeRetainedValue() as String
}
private func parentProcess(of pid: pid_t) -> pid_t {
    var info = kinfo_proc(), n = MemoryLayout<kinfo_proc>.size
    var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    return sysctl(&mib, 4, &info, &n, nil, 0) == 0 && n > 0 ? info.kp_eproc.e_ppid : 0
}

/// One app's sound through a Core Audio process tap (macOS 14.2): the sound of the app's audio processes (its own, the
/// processes it started, and helpers whose bundle ID begins with its own) before it reaches the speakers, which go on
/// playing. Unlike ScreenCaptureKit this needs no window, and macOS asks only for audio recording. The tap is read through
/// a private aggregate device. An app that is playing nothing has no audio process and delivers nothing, so silence is
/// filled in from the clock (the recording keeps its pauses), and the tap is rebuilt when the app's processes change
/// (a browser starts a helper when a tab first plays). Sound comes out as plain stereo at the output device's rate.
final class ProcessTapCapture: AudioCapture {
    var onFailure: ((Error) -> Void)?
    private let bundleID: String
    private let queue = DispatchQueue(label: "ffwd.app-audio")
    private var tap = AudioObjectID(kAudioObjectUnknown), device = AudioObjectID(kAudioObjectUnknown), proc: AudioDeviceIOProcID?
    private var timer: DispatchSourceTimer?, processes: [AudioObjectID] = []
    private var onBuffer: ((AVAudioPCMBuffer) -> Void)?, format: AVAudioFormat?
    private var began = 0.0, delivered = 0.0                     // seconds: when the recording started, and how much sound has gone out
    init(bundleID: String) { self.bundleID = bundleID }

    /// The audio process objects that belong to the app now.
    static func audioProcesses(of bundleID: String) -> [AudioObjectID] {
        let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).map(\.processIdentifier))
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var n: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n) == noErr, n > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(n) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n, &ids) == noErr else { return [] }
        return ids.filter { id in
            if let b = audioString(id, kAudioProcessPropertyBundleID), b == bundleID || b.hasPrefix(bundleID + ".") { return true }
            guard var p = audioValue(id, kAudioProcessPropertyPID, pid_t(0)) else { return false }
            for _ in 0..<8 { if pids.contains(p) { return true }; p = parentProcess(of: p); if p <= 1 { break } }
            return false
        }.sorted()
    }

    func start(_ onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else { throw RecorderError.appNotRunning(RecordingInput.appName(bundleID)) }
        guard let out = audioValue(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultSystemOutputDevice, AudioObjectID(0)),
              let rate = audioValue(out, kAudioDevicePropertyNominalSampleRate, 0.0), rate > 0,
              let f = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else { throw RecorderError.noInput }
        var failure: Error?
        queue.sync {
            self.onBuffer = onBuffer; format = f
            processes = Self.audioProcesses(of: bundleID)
            do { try build() } catch { failure = error; teardown() }
        }
        if let failure { throw failure }
        queue.sync { began = CACurrentMediaTime(); delivered = 0 }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.25, repeating: 0.25)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume(); timer = t
    }

    func stop() {
        timer?.cancel(); timer = nil
        queue.sync { onBuffer = nil; teardown() }
    }

    /// Four times a second: follow the app's processes, and fill in silence for any stretch the tap delivered nothing.
    private var ticks = 0
    private func tick() {
        guard onBuffer != nil, let format else { return }
        ticks += 1
        if ticks % 4 == 0 {
            let now = Self.audioProcesses(of: bundleID)
            if now != processes {
                processes = now
                teardown()
                do { try build() } catch { teardown(); let cb = onFailure; onBuffer = nil; cb?(error); return }
            }
        }
        let behind = CACurrentMediaTime() - began - delivered
        guard behind > 0.3 else { return }
        let n = AVAudioFrameCount((behind - 0.05) * format.sampleRate)
        guard let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n) else { return }
        b.frameLength = n                                     // a new buffer is all zeros
        delivered += Double(n) / format.sampleRate
        onBuffer?(b)
    }

    /// The tap on the current processes and the device that reads it. With no audio process there is nothing to tap yet.
    private func build() throws {
        guard !processes.isEmpty, let format else { return }
        func check(_ st: OSStatus) throws { if st != noErr { throw NSError(domain: NSOSStatusErrorDomain, code: Int(st)) } }
        let d = CATapDescription(stereoMixdownOfProcesses: processes)
        d.uuid = UUID(); d.isPrivate = true; d.muteBehavior = .unmuted; d.name = "FFWD"
        try check(AudioHardwareCreateProcessTap(d, &tap))
        guard var asbd = audioValue(tap, kAudioTapPropertyFormat, AudioStreamBasicDescription()), let tapFormat = AVAudioFormat(streamDescription: &asbd),
              tapFormat.commonFormat == .pcmFormatFloat32, tapFormat.sampleRate == format.sampleRate,
              let out = audioValue(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultSystemOutputDevice, AudioObjectID(0)),
              let outUID = audioString(out, kAudioDevicePropertyDeviceUID) else { throw RecorderError.noInput }
        let agg: [String: Any] = [kAudioAggregateDeviceNameKey: "FFWD Recording", kAudioAggregateDeviceUIDKey: UUID().uuidString, kAudioAggregateDeviceMainSubDeviceKey: outUID,
                                  kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceIsStackedKey: false, kAudioAggregateDeviceTapAutoStartKey: true,
                                  kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outUID]],
                                  kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: d.uuid.uuidString]]]
        try check(AudioHardwareCreateAggregateDevice(agg as CFDictionary, &device))
        try check(AudioDeviceCreateIOProcIDWithBlock(&proc, device, queue) { [weak self] _, input, _, _, _ in self?.deliver(input, tapFormat) })
        try check(AudioDeviceStart(device, proc))
    }

    /// The tap's sound (interleaved or not, one channel or more) as plain two-channel sound.
    private func deliver(_ input: UnsafePointer<AudioBufferList>, _ tapFormat: AVAudioFormat) {
        guard let onBuffer, let format else { return }
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let first = list.first, let base = first.mData else { return }
        let chans = Int(tapFormat.channelCount), interleaved = tapFormat.isInterleaved
        let n = Int(first.mDataByteSize) / MemoryLayout<Float>.size / (interleaved ? max(1, chans) : 1)
        guard n > 0, let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)), let o = b.floatChannelData else { return }
        b.frameLength = AVAudioFrameCount(n)
        let l = base.assumingMemoryBound(to: Float.self)
        if interleaved {
            let r = chans > 1 ? 1 : 0
            for i in 0..<n { o[0][i] = l[i * chans]; o[1][i] = l[i * chans + r] }
        } else {
            let r = (list.count > 1 ? list[1].mData : base)?.assumingMemoryBound(to: Float.self) ?? l
            memcpy(o[0], l, n * MemoryLayout<Float>.size); memcpy(o[1], r, n * MemoryLayout<Float>.size)
        }
        delivered += Double(n) / format.sampleRate
        onBuffer(b)
    }

    private func teardown() {
        if device != kAudioObjectUnknown {
            if let proc { AudioDeviceStop(device, proc); AudioDeviceDestroyIOProcID(device, proc) }
            AudioHardwareDestroyAggregateDevice(device)
        }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        device = AudioObjectID(kAudioObjectUnknown); tap = AudioObjectID(kAudioObjectUnknown); proc = nil
    }
}

/// One app's sound: the process tap, or where that can't be made, ScreenCaptureKit with a filter on the app.
final class AppAudioCapture: AudioCapture {
    var onFailure: ((Error) -> Void)? { didSet { inner.onFailure = onFailure } }
    private var inner: AudioCapture
    private let bundleID: String
    init(bundleID: String) { self.bundleID = bundleID; inner = ProcessTapCapture(bundleID: bundleID) }
    func start(_ onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
        do { try inner.start(onBuffer) } catch let e as RecorderError { throw e } catch {
            inner = SystemAudioCapture(bundleID: bundleID); inner.onFailure = onFailure
            try inner.start(onBuffer)
        }
    }
    func stop() { inner.stop() }
}

/// Two sources as one 48 kHz stereo sound: a microphone (any rate, its channels averaged and put in the middle) laid
/// over what the Mac plays. The microphone sets the pace and none of it is dropped. The two are lined up by when their
/// sound arrived: a buffer is taken to end at the moment it came, each source is then counted on by its own samples
/// (so the clock's jitter doesn't reach the sound), and it is put back on the clock only when it has strayed by more
/// than `slack` (a pause, a source that started late, a burst). A stretch of microphone goes out once the Mac's sound
/// for it has come, or after `wait` with silence in its place. Before 2026-12-07 the Mac's sound was a plain queue: what
/// had piled up before the microphone started stayed ahead of it, so that track ran up to half a second late.
final class AudioMixer {
    static let rate = 48000.0
    private static let slack = Int64(0.06 * rate), wait = Int64(0.25 * rate), most = Int(rate)
    private let format = AVAudioFormat(standardFormatWithSampleRate: AudioMixer.rate, channels: 2)!
    private let lock = NSLock()                    // the two sources call from their own threads
    private var micConverter = Resampler(), sysConverter = Resampler()
    private var sysL: [Float] = [], sysR: [Float] = [], mic: [Float] = []
    private var sysEnd: Int64?, micEnd: Int64?     // the frame (on the arrival clock) just after the last one queued
    private let out: (AVAudioPCMBuffer) -> Void
    /// Set: each stretch goes out as two buffers of the same length, the microphone (mono) and the Mac's side (stereo),
    /// instead of one sum, so their levels can still be chosen after the recording.
    var separate: ((AVAudioPCMBuffer, AVAudioPCMBuffer) -> Void)?
    private let mono = AVAudioFormat(standardFormatWithSampleRate: AudioMixer.rate, channels: 1)!
    init(_ out: @escaping (AVAudioPCMBuffer) -> Void) { self.out = out }

    func system(_ b: AVAudioPCMBuffer, at t: Double = CACurrentMediaTime()) {
        lock.lock(); defer { lock.unlock() }
        guard let b = sysConverter.at48k(b), let ch = b.floatChannelData, b.frameLength > 0 else { return }
        let n = Int(b.frameLength), right = b.format.channelCount > 1 ? 1 : 0, now = Int64((t * AudioMixer.rate).rounded()), start = now - Int64(n)
        var skip = 0
        if let end = sysEnd, abs(start - end) <= AudioMixer.slack {}                               // in step: counted on by its samples
        else if let end = sysEnd, start < end { skip = Int(min(Int64(n), end - start)) }           // a burst: no stretch twice
        else {                                                                                     // the first, or after a pause
            if let end = sysEnd, start - end < Int64(AudioMixer.most) { let gap = [Float](repeating: 0, count: Int(start - end)); sysL += gap; sysR += gap }
            else { sysL.removeAll(); sysR.removeAll() }
            sysEnd = start
        }
        sysL.append(contentsOf: UnsafeBufferPointer(start: ch[0] + skip, count: n - skip)); sysR.append(contentsOf: UnsafeBufferPointer(start: ch[right] + skip, count: n - skip))
        sysEnd = (sysEnd ?? start) + Int64(n - skip)
        let over = sysL.count - AudioMixer.most
        if over > 0 { sysL.removeFirst(over); sysR.removeFirst(over) }
        emit(now)
    }

    func microphone(_ b: AVAudioPCMBuffer, at t: Double = CACurrentMediaTime()) {
        lock.lock(); defer { lock.unlock() }
        guard let m = micConverter.at48k(b), let ch = m.floatChannelData, m.frameLength > 0 else { return }
        let n = Int(m.frameLength), chans = Int(m.format.channelCount), now = Int64((t * AudioMixer.rate).rounded()), start = now - Int64(n)
        if let end = micEnd, abs(start - end) <= AudioMixer.slack {} else { emit(.max); micEnd = start }   // back on the clock; what was waiting goes out first
        for i in 0..<n {
            var v: Float = 0
            for c in 0..<chans { v += ch[c][i] }
            mic.append(v / Float(chans))
        }
        micEnd = (micEnd ?? start) + Int64(n)
        emit(now)
    }

    /// What is still waiting goes out (the recording is stopping).
    func flush() { lock.lock(); emit(.max); lock.unlock() }

    /// Hands on the microphone sound whose stretch of the Mac's sound has come, or that has waited long enough.
    private func emit(_ now: Int64) {
        guard let micEnd, !mic.isEmpty else { return }
        let micStart = micEnd - Int64(mic.count)
        let known = sysEnd.map { $0 - micStart } ?? 0, old = now == .max ? Int64(mic.count) : now - AudioMixer.wait - micStart
        let n = Int(min(Int64(mic.count), max(known, old)))
        guard n > 0, let o = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)), let oc = o.floatChannelData else { return }
        let off = sysEnd.map { Int(micStart - ($0 - Int64(sysL.count))) } ?? 0      // where the microphone's first frame is in the Mac's queue
        o.frameLength = AVAudioFrameCount(n)
        func sys(_ q: [Float], _ i: Int) -> Float { let j = off + i; return j >= 0 && j < q.count ? q[j] : 0 }
        if let separate, let mb = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(n)), let mc = mb.floatChannelData {
            mb.frameLength = AVAudioFrameCount(n)
            for i in 0..<n { mc[0][i] = mic[i]; oc[0][i] = sys(sysL, i); oc[1][i] = sys(sysR, i) }
            separate(mb, o)
        } else {
            for i in 0..<n { oc[0][i] = max(-1, min(1, mic[i] + sys(sysL, i))); oc[1][i] = max(-1, min(1, mic[i] + sys(sysR, i))) }
            out(o)
        }
        mic.removeFirst(n)
        let used = max(0, min(sysL.count, off + n))
        sysL.removeFirst(used); sysR.removeFirst(used)
    }
}

/// A source's buffers at 48 kHz, plain floats, its own channels (or in any one format): one converter kept for the whole recording.
final class Resampler {
    private var converter: AVAudioConverter?, from: AVAudioFormat?, to: AVAudioFormat?
    func at48k(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if b.format.sampleRate == AudioMixer.rate, b.format.commonFormat == .pcmFormatFloat32, !b.format.isInterleaved { return b }
        guard let target = AVAudioFormat(standardFormatWithSampleRate: AudioMixer.rate, channels: b.format.channelCount) else { return nil }
        return convert(b, to: target)
    }
    func convert(_ b: AVAudioPCMBuffer, to target: AVAudioFormat) -> AVAudioPCMBuffer? {
        if b.format == target { return b }
        if from != b.format || to != target { converter = AVAudioConverter(from: b.format, to: target); from = b.format; to = target }
        let cap = AVAudioFrameCount(Double(b.frameLength) * target.sampleRate / max(1, b.format.sampleRate)) + 64
        guard let converter, let o = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: cap) else { return nil }
        var fed = false, err: NSError?
        converter.convert(to: o, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true; status.pointee = .haveData; return b
        }
        return err == nil ? o : nil
    }
}

/// Lets a source that takes over mid-recording warm up unheard: its sound counts only once the old one has stopped.
final class Gate {
    private let lock = NSLock(); private var isOpen = false
    var open: Bool { get { lock.lock(); defer { lock.unlock() }; return isOpen } set { lock.lock(); isOpen = newValue; lock.unlock() } }
}

/// A microphone and what the Mac is playing, together (`AudioMixer`). Either source failing ends the recording: a
/// refused system-audio permission must not quietly leave a microphone-only recording.
final class MixCapture: AudioCapture {
    var onFailure: ((Error) -> Void)?
    /// Set before `start`: the two sounds arrive apart (see `AudioMixer.separate`) and `onBuffer` is not called.
    var separate: ((AVAudioPCMBuffer, AVAudioPCMBuffer) -> Void)?
    private var mic: AudioCapture, system: AudioCapture, mixer: AudioMixer?
    private var micGate = Gate(), systemGate = Gate()      // closed when a source is replaced: it may still deliver while it shuts down
    init(microphone: AudioCapture, system: AudioCapture) { mic = microphone; self.system = system }
    func start(_ onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
        let mixer = AudioMixer(onBuffer)
        mixer.separate = separate; self.mixer = mixer
        mic.onFailure = { [weak self] e in self?.onFailure?(e) }
        system.onFailure = { [weak self] e in self?.onFailure?(e) }
        let mg = micGate, sg = systemGate
        mg.open = true; sg.open = true
        try system.start { if sg.open { mixer.system($0) } }
        do { try mic.start { if mg.open { mixer.microphone($0) } } } catch { system.stop(); throw error }
    }
    func stop() { mic.stop(); system.stop(); mixer?.flush() }
    /// Another microphone, or another Mac-side source, takes over while recording. If it can't start, the old one stays.
    func swap(microphone new: AudioCapture) throws {
        guard let mixer else { throw RecorderError.noInput }
        let gate = Gate()
        new.onFailure = { [weak self] e in self?.onFailure?(e) }
        try new.start { if gate.open { mixer.microphone($0) } }
        micGate.open = false; mic.onFailure = nil; mic.stop(); mic = new; micGate = gate; gate.open = true
    }
    func swap(system new: AudioCapture) throws {
        guard let mixer else { throw RecorderError.noInput }
        let gate = Gate()
        new.onFailure = { [weak self] e in self?.onFailure?(e) }
        try new.start { if gate.open { mixer.system($0) } }
        systemGate.open = false; system.onFailure = nil; system.stop(); system = new; systemGate = gate; gate.open = true
    }
}

/// What Save can write. M4A uses macOS's AAC encoder; Ogg holds Opus sound from macOS's Opus encoder, in pages
/// written by `OggOpusWriter`; MP3 comes from the bundled LAME library (`MP3Writer`); WAV is the sound as recorded.
enum ExportFormat: String, CaseIterable {
    case m4a, mp3, ogg, wav
    var title: String {
        switch self {
        case .m4a: return "M4A (AAC)"
        case .mp3: return "MP3"
        case .ogg: return "Ogg (Opus)"
        case .wav: return "WAV"
        }
    }
    static var usable: [ExportFormat] { allCases }

    /// The compression choices of a format: kbit/s for each channel, smallest file first. WAV has none (it is the
    /// sound exactly as recorded, 16-bit).
    /// AAC takes at most two bits a sample below 44.1 kHz (a Bluetooth headset records at 16 or 24 kHz), so the list
    /// is cut to what will really be written.
    func levels(sampleRate: Double = 48000) -> [(name: String, perChannel: Int)] {
        guard self == .m4a, sampleRate < 44100 else { return levels }
        let cap = max(8, Int(sampleRate) * 2 / 1000)
        let fit = levels.filter { $0.perChannel <= cap }
        return fit.last?.perChannel == cap ? fit : fit + [(L("Best"), cap)]
    }
    private var levels: [(name: String, perChannel: Int)] {
        switch self {
        case .m4a: return [(L("Low"), 32), (L("Medium"), 64), (L("High"), 96), (L("Best"), 128)]
        case .mp3: return [(L("Low"), 48), (L("Medium"), 64), (L("High"), 96), (L("Best"), 160)]
        case .ogg: return [(L("Low"), 24), (L("Medium"), 32), (L("High"), 64), (L("Best"), 96)]
        case .wav: return []
        }
    }
    static let defaultLevel = 2                       // High
    /// The level last chosen for this format ("recordingQuality.<format>"), High until one is. A shorter list uses its last.
    var level: Int {
        get { (UserDefaults.standard.object(forKey: "recordingQuality." + rawValue) as? Int) ?? ExportFormat.defaultLevel }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: "recordingQuality." + rawValue) }
    }
    /// "High (192 kbps)" for a recording with this many channels at this rate.
    func levelTitles(channels: Int, sampleRate: Double = 48000) -> [String] {
        levels(sampleRate: sampleRate).map { String(format: L("%@ (%d kbps)"), $0.name, $0.perChannel * max(1, channels)) }
    }
}

/// The kept parts of a recording, in order, as frame ranges of the working file. All positions the user sees are
/// on the edited timeline (the clips laid end to end), as in QuickTime after a trim.
enum ClipEdit {
    static func length(_ clips: [Range<Int64>]) -> Int64 { clips.reduce(0) { $0 + Int64($1.count) } }

    /// A cut at timeline position `t`, if it falls inside a clip (not on an edge).
    static func split(_ clips: [Range<Int64>], at t: Int64) -> [Range<Int64>] {
        var out: [Range<Int64>] = [], at: Int64 = 0
        for c in clips {
            let n = Int64(c.count)
            if t > at, t < at + n { let cut = c.lowerBound + (t - at); out += [c.lowerBound..<cut, cut..<c.upperBound] } else { out.append(c) }
            at += n
        }
        return out
    }

    /// Only the timeline range `r` stays (Trim).
    static func keep(_ clips: [Range<Int64>], _ r: Range<Int64>) -> [Range<Int64>] { slice(clips, r) }

    /// The timeline range `r` goes; what was before and after it stays (Delete).
    static func delete(_ clips: [Range<Int64>], _ r: Range<Int64>) -> [Range<Int64>] {
        slice(clips, 0..<max(0, r.lowerBound)) + slice(clips, r.upperBound..<max(r.upperBound, length(clips)))
    }

    /// Sorted, with touching and overlapping ranges joined.
    static func union(_ a: [Range<Int64>], _ b: [Range<Int64>]) -> [Range<Int64>] {
        var out: [Range<Int64>] = []
        for r in (a + b).sorted(by: { $0.lowerBound < $1.lowerBound }) where !r.isEmpty {
            if let l = out.last, r.lowerBound <= l.upperBound { out[out.count - 1] = l.lowerBound..<max(l.upperBound, r.upperBound) } else { out.append(r) }
        }
        return out
    }

    /// `r` in pieces, in order: those inside one of `cuts` (sorted, apart) and those between.
    static func pieces(_ r: Range<Int64>, by cuts: [Range<Int64>], _ each: (Range<Int64>, Bool) -> Void) {
        var at = r.lowerBound
        for m in cuts where m.upperBound > at && m.lowerBound < r.upperBound {
            let lo = max(m.lowerBound, at), hi = min(m.upperBound, r.upperBound)
            if lo > at { each(at..<lo, false) }
            if hi > lo { each(lo..<hi, true) }
            at = max(at, hi)
        }
        if r.upperBound > at { each(at..<r.upperBound, false) }
    }

    /// The frames of the working file behind the timeline range `r`.
    static func slice(_ clips: [Range<Int64>], _ r: Range<Int64>) -> [Range<Int64>] {
        var out: [Range<Int64>] = [], at: Int64 = 0
        for c in clips {
            let n = Int64(c.count), lo = max(r.lowerBound, at), hi = min(r.upperBound, at + n)
            if hi > lo { out.append((c.lowerBound + lo - at)..<(c.lowerBound + hi - at)) }
            at += n
        }
        return out
    }

    /// `parts` (frames of the working file) play `db` louder from now on (0 = as recorded again): what earlier changes set
    /// there is replaced, the rest of them stays. Sorted, apart, with touching parts of one level joined.
    static func setGain(_ gains: [Recording.Gain], _ parts: [Range<Int64>], _ db: Float) -> [Recording.Gain] {
        let cuts = union(parts, [])
        var out: [Recording.Gain] = []
        for g in gains { pieces(g.range, by: cuts) { r, inside in if !inside { out.append(Recording.Gain(range: r, db: g.db)) } } }
        if db != 0 { out += cuts.map { Recording.Gain(range: $0, db: db) } }
        out.sort { $0.range.lowerBound < $1.range.lowerBound }
        var joined: [Recording.Gain] = []
        for g in out {
            if let l = joined.last, l.range.upperBound == g.range.lowerBound, l.db == g.db { joined[joined.count - 1].range = l.range.lowerBound..<g.range.upperBound } else { joined.append(g) }
        }
        return joined
    }

    /// Which clip a timeline position is in, and the timeline position where each clip starts.
    static func starts(_ clips: [Range<Int64>]) -> [Int64] {
        var at: Int64 = 0
        return clips.map { c in defer { at += Int64(c.count) }; return at }
    }
}

/// One recording: the working file, how loud each 1/100 s was (for the waveform) and the clips kept.
final class Recording {
    static let directory: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FFWD/Recordings")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    static let binsPerSecond = 100.0

    /// 16-bit PCM in a CAF, in Application Support (a reboot doesn't clear it): plain PCM stays readable even if
    /// the app dies while recording, which a compressed file would not.
    let url: URL
    private(set) var sampleRate = 48000.0
    private(set) var channels = 1
    var clips: [Range<Int64>] = []
    /// 16-bit little-endian PCM: the working files and the WAV export share one format.
    static func pcm16(rate: Double, channels: Int) -> [String: Any] {
        [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
    }
    var saved = false { didSet { if !saved { changes += 1 } } }   // nothing kept is unsaved
    private(set) var changes = 0                   // bumped by every unsave, so a finished export knows if edits came in meanwhile

    /// Two tracks (a microphone with the Mac's sound): `url` holds the microphone, mono, and this file the Mac's side,
    /// stereo, both 48 kHz and frame for frame the same length, so `clips` cuts both alike. Their levels are chosen
    /// afterwards (`micLevel`, `sideLevel`: 1 = as recorded, 0 = off) and applied when playing and saving.
    var sideURL: URL { url.deletingPathExtension().appendingPathExtension("mac.caf") }
    private(set) var hasSide = false
    var micLevel: Float = 1, sideLevel: Float = 1
    var micName = "", sideName = ""
    /// Parts of one track silenced afterwards, as frames of the working files (so they hold through later cuts and
    /// undo), sorted and joined. The other track sounds on there; the timeline keeps its length.
    var micMutes: [Range<Int64>] = [], sideMutes: [Range<Int64>] = []
    /// A part made louder or quieter afterwards (owner 2026-12-13, "change segment volume"): frames of the working file, so it
    /// holds through later cuts and undo. `off` and below is silence. One-track recordings only (two tracks have a level each).
    struct Gain: Equatable {
        var range: Range<Int64>, db: Float
        static let off: Float = -30
        var factor: Float { db <= Gain.off ? 0 : pow(10, db / 20) }
    }
    var gains: [Gain] = []
    /// An audio file opened for editing (Edit Audio): the file it came from, never written to, and the name a save starts with.
    var source: URL?, exportName: String?
    /// The gained parts laid end to end with their level applied, for Play (a player node plays stretches of files; export
    /// and the waveform work the level out themselves). `gainMap` says where each part starts in it, and for which `gains`.
    var gainURL: URL { url.deletingPathExtension().appendingPathExtension("gain.caf") }
    private var _gainMap: [(range: Range<Int64>, at: Int64)] = [], _gainFor: [Gain] = []
    private static let gainQueue = DispatchQueue(label: "ffwd.recording.gain", qos: .userInitiated)
    /// The map for the gains as they are now, or nil while the file for them is still being written.
    var gainMap: [(range: Range<Int64>, at: Int64)]? { lock.lock(); defer { lock.unlock() }; return _gainFor == gains ? _gainMap : nil }
    /// A few milliseconds over which a level change comes in and goes out, so its edges don't click.
    var gainRamp: Int64 { Int64(sampleRate * 0.005) }
    /// The samples of `p` (one channel, starting at file frame `pos`) at the level `gains` give them, limited to full scale.
    static func amplify(_ p: UnsafeMutablePointer<Float>, _ count: Int, at pos: Int64, _ gains: [Gain], ramp: Int64) {
        for (n, g) in gains.enumerated() where g.range.upperBound > pos && g.range.lowerBound < pos + Int64(count) {
            let f = g.factor, r = max(1, min(ramp, Int64(g.range.count) / 2))
            // beside another gained part the level goes straight from that one's to this one's (through 1 would be a blip)
            let before: Float = n > 0 && gains[n - 1].range.upperBound == g.range.lowerBound ? gains[n - 1].factor : 1
            let joinsNext = n + 1 < gains.count && gains[n + 1].range.lowerBound == g.range.upperBound
            for i in max(g.range.lowerBound, pos)..<min(g.range.upperBound, pos + Int64(count)) {
                let a = i - g.range.lowerBound, b = g.range.upperBound - 1 - i
                let k = a < r ? before + (f - before) * Float(a) / Float(r) : !joinsNext && b < r ? 1 + (f - 1) * Float(b) / Float(r) : f
                p[Int(i - pos)] = max(-1, min(1, p[Int(i - pos)] * k))
            }
        }
    }
    /// The waveform's bars at the level `gains` give them.
    static func scaled(_ peaks: [Float], _ gains: [Gain], _ rate: Double) -> [Float] {
        guard !gains.isEmpty else { return peaks }
        var p = peaks
        for g in gains {
            let lo = min(p.count, Int(Double(g.range.lowerBound) / rate * binsPerSecond)), hi = min(p.count, max(lo, Int(Double(g.range.upperBound) / rate * binsPerSecond)))
            for i in lo..<hi { p[i] = min(1, p[i] * g.factor) }
        }
        return p
    }
    /// Writes the file Play uses for the gained parts, off the main thread, then calls `done` on it. A change made
    /// meanwhile starts its own; the one for gains that are no longer current is skipped.
    func renderGains(_ done: @escaping () -> Void) {
        let want = gains
        Recording.gainQueue.async { [self] in
            defer { DispatchQueue.main.async(execute: done) }
            lock.lock(); let have = _gainFor, gone = discarded; lock.unlock()
            guard !gone, have != want else { return }
            var map: [(range: Range<Int64>, at: Int64)] = []
            try? FileManager.default.removeItem(at: gainURL)
            // a copy of the gained parts: not made when the disk has no room for it (they then play as recorded; a save still has the levels)
            let need = want.reduce(Int64(0)) { $0 + Int64($1.range.count) } * Int64(channels) * 2
            let free = (try? Recording.directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? .max
            if !want.isEmpty, free > need + AudioImport.spare, let src = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false),
               let out = try? AVAudioFile(forWriting: gainURL, settings: Recording.pcm16(rate: sampleRate, channels: channels), commonFormat: .pcmFormatFloat32, interleaved: false),
               let buf = AVAudioPCMBuffer(pcmFormat: src.processingFormat, frameCapacity: 32768) {
                var at: Int64 = 0
                for g in want {
                    let r = max(0, g.range.lowerBound)..<min(src.length, g.range.upperBound)
                    guard r.upperBound > r.lowerBound else { continue }
                    src.framePosition = r.lowerBound
                    var pos = r.lowerBound
                    while pos < r.upperBound {
                        guard (try? src.read(into: buf, frameCount: AVAudioFrameCount(min(32768, r.upperBound - pos)))) != nil, buf.frameLength > 0, let ch = buf.floatChannelData else { break }
                        for c in 0..<Int(buf.format.channelCount) { Recording.amplify(ch[c], Int(buf.frameLength), at: pos, want, ramp: gainRamp) }
                        guard (try? out.write(from: buf)) != nil else { break }
                        pos += Int64(buf.frameLength)
                    }
                    guard pos == r.upperBound else { map = []; break }          // disk full or unreadable: those parts play as recorded
                    map.append((r, at)); at += Int64(r.count)
                }
            }
            lock.lock(); _gainMap = map; _gainFor = want; let late = discarded; lock.unlock()
            if late { try? FileManager.default.removeItem(at: gainURL) }
        }
    }
    /// Where the Mac's side is silenced, the microphone is played and saved from a third working file: the microphone with
    /// the Mac's sound taken out of it (`EchoRemover`; without headphones the microphone hears the speakers, and silencing
    /// the Mac's track alone would leave that copy). Made once, off the main thread, when the first such part appears.
    /// Whether the cleaned microphone is used at all (the recorder's checkbox; off, a deleted part of the Mac's track only silences that track).
    var useClean = RecordingInput.cleanMicrophone
    var cleanURL: URL { url.deletingPathExtension().appendingPathExtension("clean.caf") }
    enum Clean { case none, ready, nothing }       // not made yet; made; the microphone holds none of the Mac's sound (or it couldn't be made)
    private var _clean = Clean.none, _cleanPeaks: [Float] = [], discarded = false
    private let cleanLock = NSLock()
    var clean: Clean { lock.lock(); defer { lock.unlock() }; return _clean }
    var cleanPeaks: [Float] { lock.lock(); defer { lock.unlock() }; return _cleanPeaks }
    /// Makes the cleaned microphone file if there is none yet. Blocks until it is there (also when another caller is making it).
    func makeClean() {
        cleanLock.lock(); defer { cleanLock.unlock() }
        guard hasSide, clean == .none else { return }
        var result = Clean.nothing, peaks: [Float] = []
        defer {
            lock.lock(); _clean = result; _cleanPeaks = peaks; let gone = discarded; lock.unlock()
            if gone { try? FileManager.default.removeItem(at: cleanURL) }
        }
        guard let m = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false),
              let s = try? AVAudioFile(forReading: sideURL, commonFormat: .pcmFormatFloat32, interleaved: false), s.processingFormat.channelCount == 2 else { return }
        let length = Int(min(m.length, s.length))
        func read(_ f: AVAudioFile, _ start: Int, _ count: Int) -> [[Float]] {
            let chans = Int(f.processingFormat.channelCount)
            var out = [[Float]](repeating: [Float](repeating: 0, count: count), count: chans)
            let lo = max(0, start), hi = min(length, start + count)
            guard hi > lo, let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(hi - lo)) else { return out }
            f.framePosition = AVAudioFramePosition(lo)
            guard (try? f.read(into: b, frameCount: AVAudioFrameCount(hi - lo))) != nil, let ch = b.floatChannelData else { return out }
            for c in 0..<chans { out[c].withUnsafeMutableBufferPointer { memcpy($0.baseAddress! + (lo - start), ch[c], Int(b.frameLength) * MemoryLayout<Float>.size) } }
            return out
        }
        let mic: EchoRemover.Mono = { read(m, $0, $1)[0] }, side: EchoRemover.Stereo = { let v = read(s, $0, $1); return (v[0], v[1]) }
        let plan = EchoRemover.plan(length: length, mic: mic, side: side)
        guard !plan.changesNothing else { return }
        try? FileManager.default.removeItem(at: cleanURL)
        var failed = false
        do {
            let settings = Recording.pcm16(rate: sampleRate, channels: 1)
            guard let out = try? AVAudioFile(forWriting: cleanURL, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false) else { return }
            let perBin = sampleRate / Recording.binsPerSecond
            var fill = 0.0, peak: Float = 0
            EchoRemover.apply(plan, length: length, mic: mic, side: side) { piece in
                guard !failed, let b = AVAudioPCMBuffer(pcmFormat: out.processingFormat, frameCapacity: AVAudioFrameCount(piece.count)), let ch = b.floatChannelData else { failed = true; return }
                b.frameLength = AVAudioFrameCount(piece.count)
                for (i, v) in piece.enumerated() {
                    let v = max(-1, min(1, v)); ch[0][i] = v
                    peak = max(peak, abs(v)); fill += 1
                    if fill >= perBin { peaks.append(peak); peak = 0; fill -= perBin }
                }
                do { try out.write(from: b) } catch { failed = true }
            }
        }
        if failed { try? FileManager.default.removeItem(at: cleanURL); peaks = [] } else { result = .ready }
    }
    /// `peaks` with `other`'s values where `parts` are (the cleaned microphone where the Mac's side is silenced).
    static func patched(_ peaks: [Float], _ other: [Float], _ parts: [Range<Int64>], _ rate: Double) -> [Float] {
        guard !parts.isEmpty, !other.isEmpty else { return peaks }
        var p = peaks
        for m in parts {
            let lo = min(p.count, other.count, Int(Double(m.lowerBound) / rate * binsPerSecond)), hi = min(p.count, other.count, max(lo, Int(Double(m.upperBound) / rate * binsPerSecond)))
            for i in lo..<hi { p[i] = other[i] }
        }
        return p
    }
    /// `peaks` with the silenced parts flat, for the waveform.
    static func flat(_ peaks: [Float], _ mutes: [Range<Int64>], _ rate: Double) -> [Float] {
        guard !mutes.isEmpty else { return peaks }
        var p = peaks
        for m in mutes {
            let lo = min(p.count, Int(Double(m.lowerBound) / rate * binsPerSecond)), hi = min(p.count, max(lo, Int(Double(m.upperBound) / rate * binsPerSecond)))
            for i in lo..<hi { p[i] = 0 }
        }
        return p
    }
    /// Zeroes the samples of `p` (which start at file frame `pos`) that fall in `mutes`.
    static func silence(_ p: UnsafeMutablePointer<Float>, _ count: Int, at pos: Int64, _ mutes: [Range<Int64>]) {
        for m in mutes {
            let lo = max(m.lowerBound, pos), hi = min(m.upperBound, pos + Int64(count))
            if hi > lo { for i in Int(lo - pos)..<Int(hi - pos) { p[i] = 0 } }
        }
    }
    private var file: AVAudioFile?, sideFile: AVAudioFile?
    private let lock = NSLock()                    // the capture thread appends, the main thread reads
    private var _frames: Int64 = 0
    private var _peaks: [Float] = [], _sidePeaks: [Float] = []
    private var binFill = 0.0, binPeak: Float = 0, sideBinPeak: Float = 0, finished = false
    private let refit = Resampler()
    private var _gain: Float = 1
    /// Sensitivity: every sample is multiplied by this before it is written (and limited to full scale).
    var gain: Float { get { lock.lock(); defer { lock.unlock() }; return _gain } set { lock.lock(); _gain = newValue; lock.unlock() } }
    private(set) var writeError: Error?

    init(url: URL? = nil) {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        self.url = url ?? Recording.directory.appendingPathComponent("Recording \(f.string(from: Date())).caf")
    }

    var frames: Int64 { lock.lock(); defer { lock.unlock() }; return _frames }
    var peaks: [Float] { lock.lock(); defer { lock.unlock() }; return _peaks }
    var sidePeaks: [Float] { lock.lock(); defer { lock.unlock() }; return _sidePeaks }
    /// The working files that exist: gone for good, or to the Trash.
    func removeFiles(trash: Bool) {
        lock.lock(); discarded = true; lock.unlock()             // a cleaned file still being written removes itself
        for u in [url, sideURL, cleanURL, gainURL] where FileManager.default.fileExists(atPath: u.path) {
            if trash { try? FileManager.default.trashItem(at: u, resultingItemURL: nil) } else { try? FileManager.default.removeItem(at: u) }
        }
    }
    var seconds: Double { Double(ClipEdit.length(clips)) / sampleRate }
    var recordedSeconds: Double { Double(frames) / sampleRate }

    /// Called on the capture thread for every buffer: straight to disk, so nothing is held in memory.
    private func sensitise(_ b: AVAudioPCMBuffer) {
        guard _gain != 1, let ch = b.floatChannelData else { return }
        for c in 0..<Int(b.format.isInterleaved ? 1 : b.format.channelCount) {
            let n = Int(b.frameLength) * (b.format.isInterleaved ? Int(b.format.channelCount) : 1)
            for i in 0..<n { ch[c][i] = max(-1, min(1, ch[c][i] * _gain)) }
        }
    }
    /// Two tracks: a stretch of the microphone (mono) and the same stretch of the Mac's side (stereo), both 48 kHz floats.
    func append(_ m: AVAudioPCMBuffer, side s: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard !finished, writeError == nil, m.frameLength == s.frameLength, let mc = m.floatChannelData, let sc = s.floatChannelData else { return }   // after a failed write the two files would no longer match
        sensitise(m); sensitise(s)
        do {
            if file == nil {
                sampleRate = m.format.sampleRate; channels = 2; hasSide = true
                file = try AVAudioFile(forWriting: url, settings: Recording.pcm16(rate: sampleRate, channels: 1), commonFormat: .pcmFormatFloat32, interleaved: false)
                sideFile = try AVAudioFile(forWriting: sideURL, settings: Recording.pcm16(rate: sampleRate, channels: 2), commonFormat: .pcmFormatFloat32, interleaved: false)
            }
            try file?.write(from: m); try sideFile?.write(from: s)
        } catch { writeError = error; return }
        _frames += Int64(m.frameLength)
        let perBin = sampleRate / Recording.binsPerSecond
        for i in 0..<Int(m.frameLength) {
            binPeak = max(binPeak, abs(mc[0][i])); sideBinPeak = max(sideBinPeak, abs(sc[0][i]), abs(sc[1][i]))
            binFill += 1
            if binFill >= perBin { _peaks.append(binPeak); _sidePeaks.append(sideBinPeak); binPeak = 0; sideBinPeak = 0; binFill -= perBin }
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard !finished, !hasSide else { return }  // a late buffer after Stop must not reopen (and empty) the file
        var b = buffer
        if let f = file, b.format != f.processingFormat {      // another microphone or app took over mid-recording: its sound in this file's form
            guard let c = refit.convert(b, to: f.processingFormat), c.frameLength > 0 else { return }
            b = c
        }
        sensitise(b)
        do {
            if file == nil {
                sampleRate = b.format.sampleRate; channels = Int(b.format.channelCount)
                let settings = Recording.pcm16(rate: sampleRate, channels: channels)
                file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: b.format.commonFormat, interleaved: b.format.isInterleaved)
            }
            try file?.write(from: b)
        } catch { writeError = error; return }
        _frames += Int64(b.frameLength)
        guard let ch = b.floatChannelData else { return }
        let perBin = sampleRate / Recording.binsPerSecond, n = Int(b.frameLength), chans = Int(b.format.channelCount)
        for i in 0..<n {
            var v: Float = 0
            for c in 0..<chans { v = max(v, abs(ch[c][i])) }
            binPeak = max(binPeak, v)
            binFill += 1
            if binFill >= perBin { _peaks.append(binPeak); binPeak = 0; binFill -= perBin }
        }
    }

    /// Recording is over: the file is closed and the whole of it is the one clip.
    func finish() {
        lock.lock(); finished = true; file = nil; sideFile = nil; let n = _frames; lock.unlock()
        clips = n > 0 ? [0..<n] : []
    }

    /// Writes the clips, joined, to `out` (or one file per clip, numbered, when `separately`). Off the main thread.
    func export(to out: URL, format: ExportFormat, level: Int? = nil, separately: Bool = false) throws -> [URL] {
        let levels = format.levels(sampleRate: sampleRate), perChannel = levels.isEmpty ? 0 : levels[max(0, min(levels.count - 1, level ?? ExportFormat.defaultLevel))].perChannel * 1000
        guard !clips.isEmpty else { throw RecorderError.export(L("There is nothing to save.")) }
        let groups: [[Range<Int64>]] = separately && clips.count > 1 ? clips.map { [$0] } : [clips]
        var written: [URL] = []
        for (n, group) in groups.enumerated() {
            let dest = groups.count == 1 ? out : out
                .deletingLastPathComponent().appendingPathComponent("\(out.deletingPathExtension().lastPathComponent) \(n + 1).\(out.pathExtension)")
            // the save panel asked about replacing the single one, but nothing is replaced until the new file is whole
            if groups.count > 1, FileManager.default.fileExists(atPath: dest.path) {         // …it did not ask about the numbered ones
                throw RecorderError.export(String(format: L("“%@” is already in that folder. Choose another name or folder."), dest.lastPathComponent))
            }
            let target = dest.deletingLastPathComponent().appendingPathComponent(".ffwd-\(UUID().uuidString).\(dest.pathExtension)")   // written here, then moved into place
            var whole = false
            TempFiles.note(target)
            defer { if !whole { try? FileManager.default.removeItem(at: target) }; TempFiles.done(target) }          // a failed export leaves the old file and no partial one
            let src = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
            let side = hasSide ? try AVAudioFile(forReading: sideURL, commonFormat: .pcmFormatFloat32, interleaved: false) : nil
            let outFormat = side?.processingFormat ?? src.processingFormat, ml = micLevel, sl = sideLevel, mm = micMutes, sm = sideMutes, gains = hasSide ? [] : self.gains
            if side != nil, !sm.isEmpty, useClean { makeClean() }                                    // what Play uses there (waits if it is still being made)
            let cleaned = side != nil && !sm.isEmpty && useClean && clean == .ready ? try AVAudioFile(forReading: cleanURL, commonFormat: .pcmFormatFloat32, interleaved: false) : nil
            let cleanBuf = cleaned.flatMap { AVAudioPCMBuffer(pcmFormat: $0.processingFormat, frameCapacity: 32768) }
            let write: (AVAudioPCMBuffer) throws -> Void, close: () throws -> Void
            switch format {
            case .m4a, .wav:
                var settings: [String: Any] = format == .m4a
                    ? [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels,
                       AVEncoderBitRateKey: perChannel * Int(channels)]
                    : Recording.pcm16(rate: sampleRate, channels: Int(channels))
                var o: AVAudioFile?
                do { o = try AVAudioFile(forWriting: target, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false) } catch {
                    guard format == .m4a else { throw error }          // an unusual rate: let the encoder choose its own bit rate
                    settings[AVEncoderBitRateKey] = nil
                    try? FileManager.default.removeItem(at: target)
                    o = try AVAudioFile(forWriting: target, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
                }
                write = { try o?.write(from: $0) }
                close = { o = nil }
            case .ogg:
                let enc = try OggOpusWriter(to: target, from: outFormat, bitRate: perChannel * channels)
                write = { try enc.write($0) }
                close = { try enc.finish() }
            case .mp3:
                let enc = try MP3Writer(to: target, from: outFormat, kbps: perChannel * channels / 1000)
                write = { try enc.write($0) }
                close = { try enc.finish() }
            }
            guard let buf = AVAudioPCMBuffer(pcmFormat: src.processingFormat, frameCapacity: 32768) else { throw RecorderError.export(L("Out of memory.")) }
            let sideBuf = side.flatMap { AVAudioPCMBuffer(pcmFormat: $0.processingFormat, frameCapacity: 32768) }, mix = side.flatMap { AVAudioPCMBuffer(pcmFormat: $0.processingFormat, frameCapacity: 32768) }
            for c in group {
                src.framePosition = c.lowerBound; side?.framePosition = c.lowerBound
                var left = Int64(c.count), pos = c.lowerBound
                while left > 0 {
                    try src.read(into: buf, frameCount: AVAudioFrameCount(min(left, 32768)))
                    guard buf.frameLength > 0 else { break }
                    if let side, let sideBuf, let mix, let m = buf.floatChannelData, let o = mix.floatChannelData {     // what Play sounds like is what is written
                        try side.read(into: sideBuf, frameCount: buf.frameLength)
                        let have = Int(sideBuf.frameLength)
                        if let cleaned, let cleanBuf, sm.contains(where: { $0.upperBound > pos && $0.lowerBound < pos + Int64(buf.frameLength) }) {
                            cleaned.framePosition = pos
                            try cleaned.read(into: cleanBuf, frameCount: buf.frameLength)
                            let got = Int64(cleanBuf.frameLength)
                            ClipEdit.pieces(pos..<pos + got, by: sm) { r, inside in if inside { for i in Int(r.lowerBound - pos)..<Int(r.upperBound - pos) { m[0][i] = cleanBuf.floatChannelData![0][i] } } }
                        }
                        Recording.silence(m[0], Int(buf.frameLength), at: pos, mm)
                        for ch in 0..<2 { Recording.silence(sideBuf.floatChannelData![ch], have, at: pos, sm) }
                        mix.frameLength = buf.frameLength
                        for ch in 0..<2 { for i in 0..<Int(buf.frameLength) { o[ch][i] = max(-1, min(1, m[0][i] * ml + (i < have ? sideBuf.floatChannelData![ch][i] * sl : 0))) } }
                        try write(mix)
                    } else {
                        if !gains.isEmpty, let ch = buf.floatChannelData { for c in 0..<Int(buf.format.channelCount) { Recording.amplify(ch[c], Int(buf.frameLength), at: pos, gains, ramp: gainRamp) } }
                        try write(buf)
                    }
                    left -= Int64(buf.frameLength); pos += Int64(buf.frameLength)
                }
            }
            try close()
            if FileManager.default.fileExists(atPath: dest.path) { _ = try FileManager.default.replaceItemAt(dest, withItemAt: target) } else { try FileManager.default.moveItem(at: target, to: dest) }
            whole = true
            written.append(dest)
        }
        return written
    }
}

// MARK: - Window

/// The recorder window: a waveform with a row of buttons under it. One recording per window, as in QuickTime.
final class RecorderWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    static var all: [RecorderWindowController] = []
    /// Tests put a tone generator here (and clear `usesMicrophone`); the app records the microphone.
    static var makeCapture: () -> AudioCapture = { RecordingInput.current.makeCapture() }
    /// One source alone (tests put tones here too): used for each half of a two-track recording and for a source that takes over mid-recording.
    static var makePart: (RecordingInput) -> AudioCapture = { $0.partCapture() }
    static var usesMicrophone = true

    enum State { case ready, recording, stopped }
    private(set) var state = State.ready
    private(set) var recording = Recording()
    private var capture: AudioCapture?, captureGate = Gate()
    let wave = WaveformView()
    private let recordButton = NSButton(), playButton = NSButton(), saveButton = NSButton(title: L("Save…"), target: nil, action: nil)
    private let trimButton = NSButton(title: L("Trim"), target: nil, action: nil), splitButton = NSButton(title: L("Split"), target: nil, action: nil)
    private let deleteButton = NSButton(title: L("Delete"), target: nil, action: nil)
    private let startOverButton = NSButton(title: L("Start Over"), target: nil, action: nil)
    private let micButton = NSButton(), sideButton = NSButton(), micPick = NSButton(), sidePick = NSButton()
    private let cleanBox = NSButton(checkboxWithTitle: L("Reduce system audio bleed from mic track"), target: nil, action: nil)
    private let levelsRow = NSStackView(), micLevelSlider = NSSlider(value: 0, minValue: -30, maxValue: 12, target: nil, action: nil), sideLevelSlider = NSSlider(value: 0, minValue: -30, maxValue: 12, target: nil, action: nil)
    private let micLevelLabel = NSTextField(labelWithString: ""), sideLevelLabel = NSTextField(labelWithString: ""), micTrackName = NSTextField(labelWithString: ""), sideTrackName = NSTextField(labelWithString: "")
    private let timeLabel = NSTextField(labelWithString: "0:00.0"), status = NSTextField(labelWithString: "")
    // one track, once stopped: how loud the selection (else the clip under the playhead, else all of it) plays and saves
    private let volumeRow = NSStackView(), volumeTitle = NSTextField(labelWithString: ""), volumeLabel = NSTextField(labelWithString: "")
    private let volumeSlider = NSSlider(value: 0, minValue: Double(Recording.Gain.off), maxValue: 12, target: nil, action: nil)
    /// Edit Audio: the audio file this window edits a working copy of (nil in a recorder window).
    private(set) var editing: URL?
    private(set) var importing = false, importFailed: String?
    private var importProgress = 0.0, importStop = Gate(), exportWhenRead = false
    private let gainSlider = NSSlider(value: 0, minValue: -12, maxValue: 24, target: nil, action: nil)
    private let gainLabel = NSTextField(labelWithString: ""), setup = NSStackView()
    private var ticker: Timer?
    private let edits = UndoManager()
    let player = ClipPlayer()
    private var startedAt = 0.0

    init() {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 230), styleMask: [.titled, .closable, .miniaturizable, .resizable],
                           backing: .buffered, defer: false)
        win.title = L("Audio Recording")
        win.minSize = NSSize(width: 600, height: 190)
        super.init(window: win)
        win.delegate = self
        win.isReleasedWhenClosed = false

        func symbol(_ b: NSButton, _ name: String, _ label: String, _ sel: Selector, tint: NSColor? = nil) {
            b.image = NSImage(systemSymbolName: name, accessibilityDescription: label)?.withSymbolConfiguration(.init(pointSize: 20, weight: .medium))
            b.isBordered = false; b.contentTintColor = tint; b.target = self; b.action = sel
            b.setAccessibilityLabel(label); b.toolTip = label
            b.widthAnchor.constraint(equalToConstant: 34).isActive = true
        }
        symbol(recordButton, "record.circle.fill", L("Record"), #selector(toggleRecord(_:)), tint: .systemRed)
        symbol(playButton, "play.fill", L("Play"), #selector(togglePlay(_:)), tint: .labelColor)
        for (b, sel, tip) in [(trimButton, #selector(trim(_:)), L("Keep only the selection (⌘T)")), (splitButton, #selector(split(_:)), L("Cut the clip at the playhead (⌘Y)")),
                              (deleteButton, #selector(deleteSelection(_:)), L("Remove the selection, or the clip under the playhead (⌫)")), (saveButton, #selector(saveDocument(_:)), L("Save the recording (⌘S)")),
                              (startOverButton, #selector(startOver(_:)), L("Discard this recording and record again"))] {
            b.target = self; b.action = sel; b.toolTip = tip; b.bezelStyle = .rounded
        }
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        status.font = .systemFont(ofSize: 11); status.textColor = .secondaryLabelColor; status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let spacer = NSView(); spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        // one row: transport and time at the left; at the right the source and sensitivity before and during a
        // recording, and after it the three edits as a group, then Save, the one accented control
        let row = NSStackView(views: [recordButton, playButton, timeLabel, startOverButton, spacer, setup, trimButton, splitButton, deleteButton, saveButton])
        row.spacing = 8; row.setCustomSpacing(16, after: timeLabel)
        row.setCustomSpacing(4, after: trimButton); row.setCustomSpacing(4, after: splitButton); row.setCustomSpacing(16, after: deleteButton)
        saveButton.bezelColor = .controlAccentColor
        // what to record and how sensitively: shown until the recording is over (the source is fixed once it runs)
        let sensLabel = NSTextField(labelWithString: L("Sensitivity:"))
        for l in [sensLabel, gainLabel] { l.font = .systemFont(ofSize: 12); l.textColor = .secondaryLabelColor }
        // two switches, pressed in while on and struck through while off; switching one on drops down its choices
        for (b, sel, label, tip) in [(micButton, #selector(micClicked(_:)), L("Microphone"), L("Record a microphone")),
                                     (sideButton, #selector(sideClicked(_:)), L("System Audio"), L("Record the sound the Mac is playing, or the sound of one app"))] {
            b.setButtonType(.pushOnPushOff); b.bezelStyle = .rounded; b.controlSize = .small; b.font = .systemFont(ofSize: 11)
            b.target = self; b.action = sel; b.setAccessibilityLabel(label); b.toolTip = tip
            b.cell?.lineBreakMode = .byTruncatingTail
            b.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            b.widthAnchor.constraint(lessThanOrEqualToConstant: 150).isActive = true
        }
        gainSlider.controlSize = .small; gainSlider.target = self; gainSlider.action = #selector(gainChanged(_:)); gainSlider.doubleValue = RecordingInput.gainDB
        gainSlider.setAccessibilityLabel(L("Sensitivity")); gainSlider.toolTip = L("Makes the recording louder or quieter. Double-click the number to return to 0 dB.")
        gainSlider.widthAnchor.constraint(equalToConstant: 96).isActive = true
        gainLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        gainLabel.widthAnchor.constraint(equalToConstant: 44).isActive = true
        // beside a switch that is on: its choices again (also while recording, when the switches themselves are fixed)
        for (b, sel, tip) in [(micPick, #selector(micPickClicked(_:)), L("Choose a microphone")), (sidePick, #selector(sidePickClicked(_:)), L("Choose System Audio or one app"))] {
            b.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: tip)?.withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
            b.imagePosition = .imageOnly; b.bezelStyle = .rounded; b.controlSize = .small; b.target = self; b.action = sel; b.toolTip = tip; b.setAccessibilityLabel(tip)
            b.widthAnchor.constraint(equalToConstant: 20).isActive = true
        }
        setup.setViews([micButton, micPick, sideButton, sidePick, sensLabel, gainSlider, gainLabel], in: .leading)
        setup.spacing = 8; setup.setCustomSpacing(2, after: micButton); setup.setCustomSpacing(2, after: sideButton); setup.setCustomSpacing(16, after: sidePick)
        // two tracks, once stopped: how loud each is when played and saved
        for (icon, name, slider, label, title) in [("mic.fill", micTrackName, micLevelSlider, micLevelLabel, L("Microphone Level")), ("speaker.wave.2.fill", sideTrackName, sideLevelSlider, sideLevelLabel, L("System Audio Level"))] {
            let image = NSImageView(image: NSImage(systemSymbolName: icon, accessibilityDescription: nil) ?? NSImage()); image.contentTintColor = .secondaryLabelColor
            image.symbolConfiguration = .init(pointSize: 11, weight: .regular)
            name.font = .systemFont(ofSize: 11); name.textColor = .secondaryLabelColor; name.lineBreakMode = .byTruncatingTail
            name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal); name.widthAnchor.constraint(lessThanOrEqualToConstant: 130).isActive = true
            slider.controlSize = .small; slider.target = self; slider.action = #selector(levelChanged(_:)); slider.setAccessibilityLabel(title)
            slider.toolTip = L("How loud this track is when played and saved. Double-click to return to 0 dB.")
            slider.widthAnchor.constraint(equalToConstant: 110).isActive = true
            label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular); label.textColor = .secondaryLabelColor; label.widthAnchor.constraint(equalToConstant: 44).isActive = true
            levelsRow.addArrangedSubview(image); levelsRow.addArrangedSubview(name); levelsRow.addArrangedSubview(slider); levelsRow.addArrangedSubview(label)
            levelsRow.setCustomSpacing(4, after: image); levelsRow.setCustomSpacing(20, after: label)
        }
        levelsRow.spacing = 8
        cleanBox.target = self; cleanBox.action = #selector(toggleCleanMicrophone(_:)); cleanBox.controlSize = .small; cleanBox.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        cleanBox.toolTip = L("For recordings made over the speakers: where you delete part of the Mac's track, that sound is also taken out of the microphone track, as far as it can be. It can thin a voice that talks over it. Not needed with headphones.")
        volumeTitle.font = .systemFont(ofSize: 11); volumeTitle.textColor = .secondaryLabelColor
        volumeSlider.controlSize = .small; volumeSlider.target = self; volumeSlider.action = #selector(volumeChanged(_:)); volumeSlider.widthAnchor.constraint(equalToConstant: 160).isActive = true
        volumeSlider.toolTip = L("How loud this part is when played and saved. Double-click to return to 0 dB.")
        volumeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular); volumeLabel.textColor = .secondaryLabelColor; volumeLabel.widthAnchor.constraint(equalToConstant: 44).isActive = true
        volumeRow.setViews([volumeTitle, volumeSlider, volumeLabel], in: .leading); volumeRow.spacing = 8
        syncSources()
        recording.gain = RecordingInput.gainLinear
        let stack = NSStackView(views: [wave, levelsRow, cleanBox, volumeRow, row, status])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12
        wave.setContentHuggingPriority(.init(1), for: .vertical)             // the waveform takes the spare height
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 12, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let root = RecorderRoot(); root.owner = self
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor), stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor), stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            wave.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32), row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),

            status.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor, constant: -32), wave.heightAnchor.constraint(greaterThanOrEqualToConstant: 90),
        ])
        win.contentView = root
        win.initialFirstResponder = root
        win.center()
        wave.onSeek = { [weak self] t in self?.seek(to: t) }
        wave.onSelect = { [weak self] _ in self?.refresh() }
        player.onEnd = { [weak self] in self?.refresh() }
        RecorderWindowController.all.append(self)
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: state

    private var hasAudio: Bool { !recording.clips.isEmpty }
    /// Recording now, or recorded and not saved since the last edit.
    var hasUnsavedAudio: Bool { state == .recording || (hasAudio && !recording.saved) }
    private var rate: Double { recording.sampleRate }

    /// The two switches show what is in use: the microphone's name and the Mac-side choice while on, a struck-through symbol while off.
    private func syncSources() {
        func show(_ b: NSButton, _ on: Bool, _ title: String, _ onSymbol: String, _ offSymbol: String) {
            b.state = on ? .on : .off
            b.image = NSImage(systemSymbolName: on ? onSymbol : offSymbol, accessibilityDescription: nil)
            b.title = on ? title : ""; b.imagePosition = on ? .imageLeading : .imageOnly
            b.bezelColor = on ? .controlAccentColor : nil; b.contentTintColor = on ? nil : .tertiaryLabelColor     // on must read at a glance, also in a window that isn't in front
        }
        show(micButton, micOn, micTitle, "mic.fill", "mic.slash.fill")
        show(sideButton, systemOn, systemTitle, "speaker.wave.2.fill", "speaker.slash.fill")
        micPick.isHidden = !micOn; sidePick.isHidden = !systemOn
    }
    var micOn: Bool { RecordingInput.microphoneOn }
    var systemOn: Bool { RecordingInput.sideOn }
    var micTitle: String { RecordingInput.lastMicrophoneName }
    var systemTitle: String {
        if case .systemApp(let id) = RecordingInput.lastSide { return RecordingInput.appName(id) }
        return L("System Audio")
    }
    /// Switching the only one off switches the other on: there is always something to record.
    func setMicrophone(on: Bool) { RecordingInput.turn(microphone: on, side: on ? systemOn : true); syncSources() }
    func setSystem(on: Bool) { RecordingInput.turn(microphone: on ? micOn : true, side: on); syncSources() }
    /// Also while recording: the new choice takes over at once (`swapSource`), or the old one stays if it can't start.
    func chooseMicrophone(_ input: RecordingInput) {
        let was = RecordingInput.lastMicrophone
        func set(_ m: RecordingInput) { RecordingInput.lastMicrophone = m; if !systemOn { RecordingInput.current = RecordingInput.lastMicrophone } }
        set(input)
        if state == .recording, RecordingInput.lastMicrophone != was, !swapSource(microphone: true) { set(was) }
        syncSources()
    }
    func chooseSide(_ input: RecordingInput) {
        let mic = micOn, was = RecordingInput.current
        RecordingInput.current = input; RecordingInput.addMicrophone = mic
        if state == .recording, input != was, !swapSource(microphone: false) { RecordingInput.current = was; RecordingInput.addMicrophone = mic }
        syncSources()
    }
    private func swapSource(microphone: Bool) -> Bool {
        let new = RecorderWindowController.makePart(microphone ? RecordingInput.lastMicrophone : RecordingInput.lastSide)
        do {
            if let mix = capture as? MixCapture {
                if microphone { try mix.swap(microphone: new) } else { try mix.swap(system: new) }
            } else {
                let gate = Gate()
                new.onFailure = { [weak self, weak new] e in DispatchQueue.main.async { if let self, let new, self.capture === new { self.captureFailed(e) } } }
                try new.start { [recording] b in if gate.open { recording.append(b) } }
                captureGate.open = false; capture?.onFailure = nil; capture?.stop(); capture = new; captureGate = gate; gate.open = true
            }
            if microphone { recording.micName = micTitle } else { recording.sideName = systemTitle }
            return true
        } catch {
            status.stringValue = String(format: L("Couldn't switch: %@"), (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            return false
        }
    }
    @objc private func micPickClicked(_ s: Any?) { drop(micMenu(), under: micButton) }
    @objc private func sidePickClicked(_ s: Any?) { drop(sideMenu(), under: sideButton) }
    var picksShown: (mic: Bool, side: Bool) { (!micPick.isHidden && micPick.isEnabled, !sidePick.isHidden && sidePick.isEnabled) }
    /// The two tracks' levels in decibels (−30, the slider's left end, is off). Heard at once, written by Save.
    func setLevels(micDB: Double, sideDB: Double) {
        func linear(_ db: Double) -> Float { db <= -30 ? 0 : Float(pow(10, db / 20)) }
        micLevelSlider.doubleValue = micDB.rounded(); sideLevelSlider.doubleValue = sideDB.rounded()
        let m = linear(micLevelSlider.doubleValue), sd = linear(sideLevelSlider.doubleValue)
        if (m != recording.micLevel || sd != recording.sideLevel), hasAudio { recording.saved = false }
        recording.micLevel = m; recording.sideLevel = sd
        player.setLevels(m, sd)
        refresh()
    }
    @objc private func levelChanged(_ s: Any?) {
        let reset = NSApp.currentEvent?.clickCount == 2
        setLevels(micDB: reset && (s as? NSSlider) === micLevelSlider ? 0 : micLevelSlider.doubleValue, sideDB: reset && (s as? NSSlider) === sideLevelSlider ? 0 : sideLevelSlider.doubleValue)
    }
    var levelsShown: Bool { !levelsRow.isHidden }
    var cleanBoxShown: Bool { !cleanBox.isHidden }
    @objc private func micClicked(_ s: Any?) { let on = !micOn; setMicrophone(on: on); if on { drop(micMenu(), under: micButton) } }
    @objc private func sideClicked(_ s: Any?) { let on = !systemOn; setSystem(on: on); if on { drop(sideMenu(), under: sideButton) } }
    private func drop(_ menu: NSMenu, under b: NSButton) { menu.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height + 4), in: b) }
    /// The Mac's current input and each microphone connected now (built when it opens: they come and go).
    func micMenu() -> NSMenu {
        let menu = NSMenu(); menu.autoenablesItems = false
        func add(_ title: String, _ input: RecordingInput) {
            let item = NSMenuItem(title: title, action: #selector(micChosen(_:)), keyEquivalent: ""); item.target = self
            if case .mic(let uid) = input { item.representedObject = uid }
            item.state = input == RecordingInput.lastMicrophone ? .on : .off
            menu.addItem(item)
        }
        add(L("Default Microphone"), .defaultMic)
        let mics = RecordingInput.microphones()
        if !mics.isEmpty { menu.addItem(.separator()) }
        for m in mics { add(m.name, .mic(uid: m.uid)) }
        if !menu.items.contains(where: { $0.state == .on }) { menu.items.first?.state = .on }       // a microphone that is gone: the default
        return menu
    }
    /// System Audio, then every open app under Sound from One App.
    func sideMenu() -> NSMenu {
        let menu = NSMenu(); menu.autoenablesItems = false
        func add(_ title: String, _ input: RecordingInput, icon: NSImage? = nil) {
            let item = NSMenuItem(title: title, action: #selector(sideChosen(_:)), keyEquivalent: ""); item.target = self
            if case .systemApp(let id) = input { item.representedObject = id }
            if let icon { let i = icon.copy() as! NSImage; i.size = NSSize(width: 16, height: 16); item.image = i }
            item.state = input == RecordingInput.lastSide ? .on : .off
            menu.addItem(item)
        }
        add(L("System Audio"), .system)
        let apps = RecordingInput.apps()
        if !apps.isEmpty { menu.addItem(.separator()); menu.addItem(.sectionHeader(title: L("Sound from One App"))) }
        for a in apps { add(a.name, .systemApp(bundleID: a.bundleID), icon: a.icon) }
        return menu
    }
    @objc private func micChosen(_ item: NSMenuItem) { chooseMicrophone((item.representedObject as? String).map { .mic(uid: $0) } ?? .defaultMic) }
    @objc private func sideChosen(_ item: NSMenuItem) { chooseSide((item.representedObject as? String).map { .systemApp(bundleID: $0) } ?? .system) }
    private func titles(_ m: NSMenu) -> [String] { m.items.filter { !$0.isSeparatorItem && !$0.isSectionHeader }.map(\.title) }
    var micMenuTitles: [String] { titles(micMenu()) }
    var sideMenuTitles: [String] { titles(sideMenu()) }
    @objc private func gainChanged(_ s: Any?) {
        var db = gainSlider.doubleValue.rounded()
        if NSApp.currentEvent?.clickCount == 2 { db = 0 }
        setGain(db)
    }
    /// Takes effect at once, also in a recording that is running.
    func setGain(_ db: Double) {
        RecordingInput.gainDB = db
        gainSlider.doubleValue = RecordingInput.gainDB
        recording.gain = RecordingInput.gainLinear
        refresh()
    }

    func refresh() {
        let recordingNow = state == .recording
        setup.isHidden = state == .stopped
        micButton.isEnabled = state == .ready; sideButton.isEnabled = state == .ready
        micPick.isEnabled = state != .stopped; sidePick.isEnabled = state != .stopped
        levelsRow.isHidden = !(state == .stopped && recording.hasSide)
        cleanBox.isHidden = levelsRow.isHidden || recording.sideMutes.isEmpty; cleanBox.state = recording.useClean ? .on : .off
        for (slider, label) in [(micLevelSlider, micLevelLabel), (sideLevelSlider, sideLevelLabel)] {
            label.stringValue = slider.doubleValue <= -30 ? L("Off") : RecorderWindowController.dbText(slider.doubleValue)
        }
        micTrackName.stringValue = recording.micName; sideTrackName.stringValue = recording.sideName
        startOverButton.isHidden = state != .stopped || editing != nil
        volumeRow.isHidden = !(state == .stopped && hasAudio && !recording.hasSide)
        if !volumeRow.isHidden {
            let t = volumeTarget
            volumeTitle.stringValue = t.kind == 0 ? L("Volume of the selection:") : t.kind == 1 ? L("Volume of this clip:") : L("Volume:")
            volumeSlider.setAccessibilityLabel(volumeTitle.stringValue)
            if !volumeDragging { volumeSlider.doubleValue = Double(volumeNow(t.parts)) }
            volumeLabel.stringValue = volumeSlider.doubleValue <= Double(Recording.Gain.off) ? L("Off") : RecorderWindowController.dbText(volumeSlider.doubleValue.rounded())
        }
        gainLabel.stringValue = RecorderWindowController.dbText(gainSlider.doubleValue)
        recordButton.isHidden = state == .stopped
        recordButton.image = NSImage(systemSymbolName: recordingNow ? "stop.circle.fill" : "record.circle.fill", accessibilityDescription: recordingNow ? L("Stop") : L("Record"))?
            .withSymbolConfiguration(.init(pointSize: 20, weight: .medium))
        recordButton.toolTip = recordingNow ? L("Stop (Space)") : L("Record (Space)")
        playButton.isHidden = state != .stopped
        playButton.isEnabled = !importing && !gaining
        playButton.image = NSImage(systemSymbolName: player.isPlaying ? "pause.fill" : "play.fill", accessibilityDescription: player.isPlaying ? L("Pause") : L("Play"))?
            .withSymbolConfiguration(.init(pointSize: 18, weight: .medium))
        for b in [trimButton, splitButton, deleteButton, saveButton] { b.isHidden = state != .stopped }
        trimButton.isEnabled = wave.selection != nil
        splitButton.isEnabled = canSplit
        deleteButton.isEnabled = hasAudio
        saveButton.isEnabled = hasAudio
        wave.emptyNote = importing ? L("Reading the file…") : importFailed != nil ? L("This file couldn't be read") : nil
        wave.set(peaks: recording.hasSide ? Recording.flat(recording.useClean && recording.clean == .ready ? Recording.patched(recording.peaks, recording.cleanPeaks, recording.sideMutes, rate) : recording.peaks, recording.micMutes, rate) : Recording.scaled(recording.peaks, recording.gains, rate), side: recording.hasSide ? Recording.flat(recording.sidePeaks, recording.sideMutes, rate) : nil, levels: (recording.micLevel, recording.sideLevel), names: (recording.micName, recording.sideName),
                 clips: recording.clips, sampleRate: rate, live: state != .stopped)
        if state == .stopped {
            wave.playhead = playheadFrames
            // the position leads; the length is the quieter figure
            let t = NSMutableAttributedString(string: Self.clock(Double(playheadFrames) / rate), attributes: [.foregroundColor: NSColor.labelColor])
            t.append(NSAttributedString(string: " / " + Self.clock(recording.seconds), attributes: [.foregroundColor: NSColor.secondaryLabelColor]))
            t.addAttribute(.font, value: timeLabel.font as Any, range: NSRange(location: 0, length: t.length))
            timeLabel.attributedStringValue = t
            let n = recording.clips.count
            let lane = recording.hasSide && wave.selection != nil ? wave.selectionLane : nil
            status.stringValue = importing ? String(format: L("Reading “%@”: %d %%. The file itself is never changed."), editing?.lastPathComponent ?? "", Int(importProgress * 100))
                : importFailed != nil ? importFailed!
                : gaining ? L("Applying the volume change…")
                : !hasAudio ? L("Nothing left. Undo with ⌘Z.")
                : cleaning ? String(format: L("Taking %@ out of the microphone track too…"), recording.sideName)
                : lane != nil ? String(format: L("Only %@ is selected. Delete silences this part, Trim the rest."), lane == 0 ? recording.micName : recording.sideName)
                : wave.selection != nil ? L("Trim keeps the selection, Delete removes it.")
                : recording.hasSide && n <= 1 ? L("Drag on one track to select a part of it, or across both tracks. Click to move the playhead.")
                : n > 1 ? String(format: L("%d clips. Drag to select a part, click to move the playhead."), n) : L("Drag to select a part, click to move the playhead. Split cuts at the playhead.")
        } else {
            timeLabel.stringValue = Self.clock(recording.recordedSeconds)
            timeLabel.textColor = recordingNow ? .systemRed : .labelColor          // (the prompt to start is drawn in the empty waveform)
        }
        status.isHidden = status.stringValue.isEmpty                // no empty band under the controls
        window?.isDocumentEdited = hasAudio && !recording.saved
    }

    static func clock(_ s: Double) -> String { String(format: "%d:%04.1f", Int(s) / 60, s - Double(Int(s) / 60 * 60)) }

    // MARK: recording

    /// Starts at once (the Alfred "rec" workflow and `--record` call this); asks for the microphone the first time.
    func startRecording() {
        guard state == .ready else { return }
        let begin = { [self] in
            do {
                let c = RecorderWindowController.makeCapture()
                c.onFailure = { [weak self, weak c] e in DispatchQueue.main.async { if let self, let c, self.capture === c { self.captureFailed(e) } } }
                if let mix = c as? MixCapture { mix.separate = { [recording] m, s in recording.append(m, side: s) } }     // two tracks, levelled afterwards
                recording.micName = micTitle; recording.sideName = systemTitle
                let gate = Gate(); gate.open = true; captureGate = gate
                try c.start { [recording] b in if gate.open { recording.append(b) } }
                capture = c
                state = .recording
                status.stringValue = L("Recording. Press Space or click Stop.")
                ticker = Timer.scheduledTimer(withTimeInterval: 1.0 / 20, repeats: true) { [weak self] _ in self?.refresh() }
                refresh()
            } catch { status.stringValue = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription; refresh() }
        }
        guard RecorderWindowController.usesMicrophone, RecordingInput.current.needsMicrophone else { begin(); return }     // system audio asks in its own way
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: begin()
        case .notDetermined:
            status.stringValue = L("Waiting for permission to use the microphone…")
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                DispatchQueue.main.async { [self] in
                    if ok { begin() } else { status.stringValue = RecorderError.noPermission.errorDescription!; refresh() }
                }
            }
        default: status.stringValue = RecorderError.noPermission.errorDescription!; refresh()
        }
    }

    /// The source gave up (no permission for system audio, a device that went away): what was recorded so far is kept.
    private func captureFailed(_ e: Error) {
        let why = (e as? LocalizedError)?.errorDescription ?? e.localizedDescription
        if recording.frames > 0 { stopRecording(); status.stringValue = String(format: L("The recording stopped: %@"), why); return }
        capture?.stop(); capture = nil
        ticker?.invalidate(); ticker = nil
        state = .ready
        status.stringValue = why
        refresh()
    }

    func stopRecording() {
        guard state == .recording else { return }
        capture?.stop(); capture = nil
        ticker?.invalidate(); ticker = nil
        recording.finish()
        state = .stopped
        if let e = recording.writeError { status.stringValue = String(format: L("The recording stopped early: %@"), e.localizedDescription) }
        player.load(recording); player.setLevels(recording.micLevel, recording.sideLevel)
        refresh()
        RecorderWindowController.warmSavePanel()
    }

    @objc func toggleRecord(_ s: Any?) { state == .recording ? stopRecording() : startRecording() }

    // MARK: playing back

    private var pausedAt: Int64 = 0
    private var playheadFrames: Int64 { player.isPlaying ? player.position : pausedAt }

    @objc func togglePlay(_ s: Any?) {
        guard state == .stopped, hasAudio, !gaining || player.isPlaying else { return }
        if player.isPlaying { pausedAt = player.position; player.stop(); ticker?.invalidate(); ticker = nil }
        else {
            if pausedAt >= ClipEdit.length(recording.clips) { pausedAt = 0 }
            let end = wave.selection.flatMap { $0.contains(pausedAt) ? $0.upperBound : nil }       // inside a selection: play just that
            player.mutes = (recording.micMutes, recording.sideMutes)
            player.play(recording.clips, from: pausedAt, to: end)
            ticker = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                guard let self else { return }
                if !self.player.isPlaying { self.pausedAt = self.player.position; self.ticker?.invalidate(); self.ticker = nil }
                self.refresh()
            }
        }
        refresh()
    }

    private func seek(to t: Int64) {
        guard state == .stopped else { return }
        let was = player.isPlaying
        if was { player.stop() }
        pausedAt = max(0, min(t, ClipEdit.length(recording.clips)))
        if was { player.mutes = (recording.micMutes, recording.sideMutes); player.play(recording.clips, from: pausedAt, to: nil) }
        refresh()
    }

    // MARK: editing

    private func setClips(_ new: [Range<Int64>], _ name: String) {
        let old = recording.clips
        guard new != old else { return }
        if player.isPlaying { player.stop() }
        ticker?.invalidate(); ticker = nil          // else its next fire resets pausedAt to the old position
        edits.groupsByEvent = false                 // one edit, one undo step (not one per pass of the run loop)
        edits.beginUndoGrouping()
        edits.registerUndo(withTarget: self) { $0.setClips(old, name) }
        edits.setActionName(name)
        edits.endUndoGrouping()
        recording.clips = new
        recording.saved = false
        wave.selection = nil
        pausedAt = min(pausedAt, ClipEdit.length(new))
        refresh()
    }

    /// One track's silenced parts change (the other track and the length stay): its own undo step.
    private func setMutes(_ mic: [Range<Int64>], _ side: [Range<Int64>], _ name: String) {
        let old = (recording.micMutes, recording.sideMutes)
        guard mic != old.0 || side != old.1 else { return }
        if player.isPlaying { player.stop() }
        ticker?.invalidate(); ticker = nil          // else its next fire resets pausedAt to the old position
        edits.groupsByEvent = false
        edits.beginUndoGrouping()
        edits.registerUndo(withTarget: self) { $0.setMutes(old.0, old.1, name) }
        edits.setActionName(name)
        edits.endUndoGrouping()
        recording.micMutes = mic; recording.sideMutes = side
        recording.saved = false
        wave.selection = nil
        cleanIfNeeded()
        refresh()
    }
    // MARK: volume of a part (one track)

    private(set) var gaining = false
    private var volumeDragging = false
    /// What the volume slider acts on: the selection (0), else the clip under the playhead when there are several (1), else everything kept (2).
    private var volumeTarget: (kind: Int, parts: [Range<Int64>]) {
        if let sel = wave.selection { return (0, ClipEdit.slice(recording.clips, sel)) }
        let starts = ClipEdit.starts(recording.clips)
        if recording.clips.count > 1, let i = starts.lastIndex(where: { $0 <= playheadFrames }) { return (1, [recording.clips[min(i, recording.clips.count - 1)]]) }
        return (2, recording.clips)
    }
    /// The level where `parts` start (what the slider shows).
    private func volumeNow(_ parts: [Range<Int64>]) -> Float {
        guard let at = parts.first?.lowerBound else { return 0 }
        return recording.gains.first { $0.range.contains(at) }?.db ?? 0
    }
    /// The label follows the drag; the change itself is made once, when the slider is let go (one undo step).
    @objc private func volumeChanged(_ s: Any?) {
        let e = NSApp.currentEvent
        if e?.clickCount == 2 { volumeSlider.doubleValue = 0 }
        volumeDragging = e?.type == .leftMouseDragged || e?.type == .leftMouseDown
        if volumeDragging { refresh() } else { setVolume(db: volumeSlider.doubleValue.rounded()) }
    }
    /// The volume of the slider's target, in dB (−30 and below: silent).
    func setVolume(db: Double) {
        volumeDragging = false
        guard state == .stopped, hasAudio, !recording.hasSide else { return }
        setGains(ClipEdit.setGain(recording.gains, volumeTarget.parts, Float(max(Double(Recording.Gain.off), min(12, db)))), L("Volume Change"))
        refresh()
    }
    private func setGains(_ new: [Recording.Gain], _ name: String) {
        let old = recording.gains
        guard new != old else { return }
        if player.isPlaying { pausedAt = player.position; player.stop() }
        ticker?.invalidate(); ticker = nil
        edits.groupsByEvent = false
        edits.beginUndoGrouping()
        edits.registerUndo(withTarget: self) { $0.setGains(old, name) }
        edits.setActionName(name)
        edits.endUndoGrouping()
        recording.gains = new
        recording.saved = false
        gaining = true                               // Play waits for the file with the new levels (Save works them out itself)
        let r = recording
        r.renderGains { [weak self] in
            guard let self, self.recording === r, r.gainMap != nil else { return }      // a later change is still being written
            self.gaining = false
            self.player.load(r); self.player.setLevels(r.micLevel, r.sideLevel)
            self.refresh()
        }
        refresh()
    }

    // MARK: an audio file opened for editing

    /// Edit Audio: a window on a working copy of `url` (read in off the main thread; the file itself is only ever read).
    /// `export` opens the Save sheet as soon as it is read (Export Audio As… from the player).
    static func edit(_ url: URL, audioIndex: Int? = nil, export: Bool) {
        if !all.contains(where: { $0.editing != nil }) { AudioImport.sweep() }
        if let open = all.first(where: { $0.editing == url && $0.editingTrack == audioIndex }) {
            open.window?.makeKeyAndOrderFront(nil)
            if export { if open.importing { open.exportWhenRead = true } else { open.saveDocument(nil) } }
            return
        }
        let wc = RecorderWindowController()
        wc.beginEditing(url, audioIndex: audioIndex, export: export)
        wc.showWindow(nil); wc.window?.makeKeyAndOrderFront(nil)
    }
    /// Two addresses of one file: the same path, or, when both exist, the same file on disk (another spelling of its name on a
    /// volume that ignores case, a link to it).
    static func sameFile(_ a: URL, _ b: URL) -> Bool {
        let x = a.resolvingSymlinksInPath().standardizedFileURL, y = b.resolvingSymlinksInPath().standardizedFileURL
        if x.path == y.path { return true }
        guard let i = (try? x.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier, let j = (try? y.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier else { return false }
        return i.isEqual(j)
    }
    /// The sound track being edited, of a file with several (nil: its only or best one).
    private(set) var editingTrack: Int?
    func beginEditing(_ url: URL, audioIndex: Int? = nil, export: Bool, then: (() -> Void)? = nil) {
        editingTrack = audioIndex
        editing = url; state = .stopped; importing = true; exportWhenRead = export
        window?.title = String(format: L("Edit Audio: %@"), url.lastPathComponent)
        window?.representedURL = url
        refresh()
        let stop = importStop
        var last = 0.0
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try AudioImport.read(url, audioIndex: audioIndex, stop: { stop.open }) { f in
                guard f - last >= 0.01 else { return }
                last = f
                DispatchQueue.main.async { [weak self] in guard let self, self.importing else { return }; self.importProgress = f; self.refresh() }
            } }
            DispatchQueue.main.async { [weak self] in
                guard let self, !stop.open else { if case .success(let r) = result { r.removeFiles(trash: false) }; return }
                self.importing = false
                switch result {
                case .success(let r):
                    self.recording.removeFiles(trash: false)
                    self.recording = r
                    r.saved = true                          // nothing to lose until an edit is made
                    self.player.load(r); self.player.setLevels(1, 1)
                    self.pausedAt = 0
                    self.refresh()
                    RecorderWindowController.warmSavePanel()
                    if self.exportWhenRead { self.exportWhenRead = false; self.saveDocument(nil) }
                case .failure(let e):
                    self.importFailed = (e as? LocalizedError)?.errorDescription ?? e.localizedDescription
                    self.refresh()
                }
                then?()
            }
        }
    }
    /// Export Audio As… (⇧⌘E): in this window the same sheet as Save.
    @objc func exportAudio(_ s: Any?) { saveDocument(s) }

    /// The first time part of the Mac's side is silenced: the microphone heard the speakers too, so a copy of it with the
    /// Mac's sound taken out is made (off the main thread) and used for those parts. Until it is there they play as recorded.
    private(set) var cleaning = false
    private func cleanIfNeeded() {
        guard recording.hasSide, recording.useClean, !recording.sideMutes.isEmpty, recording.clean == .none, !cleaning else { return }
        let r = recording
        cleaning = true
        DispatchQueue.global(qos: .userInitiated).async {
            r.makeClean()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.cleaning = false
                guard self.recording === r, self.state == .stopped else { return }
                self.reloadPlayer()
            }
        }
    }
    /// The player takes up the recording's files again (the cleaned microphone came, or is no longer wanted), playing on if it was.
    private func reloadPlayer() {
        let was = player.isPlaying
        if was { pausedAt = player.position }
        player.load(recording); player.setLevels(recording.micLevel, recording.sideLevel)
        if was { player.play(recording.clips, from: pausedAt, to: nil) }
        refresh()
    }
    /// The checkbox under the level sliders, there only once part of the Mac's track has been deleted (and Edit › Reduce
    /// System Audio Bleed from Mic Track): remembered for later recordings too.
    @objc func toggleCleanMicrophone(_ s: Any?) { setCleanMicrophone(!recording.useClean) }
    func setCleanMicrophone(_ on: Bool) {
        RecordingInput.cleanMicrophone = on
        guard recording.useClean != on else { refresh(); return }
        recording.useClean = on
        if state == .stopped, recording.hasSide, !recording.sideMutes.isEmpty { recording.saved = false; cleanIfNeeded(); reloadPlayer() } else { refresh() }
    }
    /// Silences `parts` (frames of the working file) of the track in `lane` (0 the microphone, 1 the Mac's side).
    private func silence(_ lane: Int, _ parts: [Range<Int64>], _ name: String) {
        setMutes(lane == 0 ? ClipEdit.union(recording.micMutes, parts) : recording.micMutes, lane == 1 ? ClipEdit.union(recording.sideMutes, parts) : recording.sideMutes, name)
    }

    private var canSplit: Bool { ClipEdit.split(recording.clips, at: playheadFrames).count > recording.clips.count }

    /// Trim: only the selection stays.
    @objc func trim(_ s: Any?) {
        guard state == .stopped, let sel = wave.selection else { return }
        if recording.hasSide, let lane = wave.selectionLane { silence(lane, ClipEdit.delete(recording.clips, sel), L("Trim")); return }     // one track: the rest of it falls silent
        pausedAt = 0
        setClips(ClipEdit.keep(recording.clips, sel), L("Trim"))
    }

    /// Split: the clip under the playhead becomes two.
    @objc func split(_ s: Any?) {
        guard state == .stopped, canSplit else { return }
        setClips(ClipEdit.split(recording.clips, at: playheadFrames), L("Split"))
    }

    /// Delete: the selection goes; with no selection, the clip under the playhead (when there are several).
    @objc func deleteSelection(_ s: Any?) {
        guard state == .stopped, hasAudio else { return }
        if let sel = wave.selection, recording.hasSide, let lane = wave.selectionLane { silence(lane, ClipEdit.slice(recording.clips, sel), L("Delete")); return }
        if let sel = wave.selection { pausedAt = sel.lowerBound; setClips(ClipEdit.delete(recording.clips, sel), L("Delete")); return }
        let starts = ClipEdit.starts(recording.clips)
        guard recording.clips.count > 1, let i = starts.lastIndex(where: { $0 <= playheadFrames }) else { NSSound.beep(); return }
        var c = recording.clips; c.remove(at: min(i, c.count - 1))
        pausedAt = starts[min(i, starts.count - 1)]
        setClips(c, L("Delete Clip"))
    }

    /// Start Over: back to an empty recorder in the same window. An unsaved recording asks first and goes to the Trash.
    @objc func startOver(_ s: Any?) {
        guard state == .stopped, !saving, editing == nil, let w = window else { return }   // a running export still reads the working file
        guard hasAudio, !recording.saved else { resetRecording(trash: false); return }
        let a = NSAlert()
        a.messageText = L("Start over?")
        a.informativeText = L("This recording hasn't been saved. Starting over moves it to the Trash.")
        a.addButton(withTitle: L("Start Over")); a.addButton(withTitle: L("Cancel"))
        a.beginSheetModal(for: w) { [self] r in if r == .alertFirstButtonReturn { resetRecording(trash: true) } }
    }
    func resetRecording(trash: Bool) {
        guard state == .stopped else { return }
        if player.isPlaying { player.stop() }
        ticker?.invalidate(); ticker = nil
        recording.removeFiles(trash: trash)             // not trashed: saved elsewhere or empty, as when the window closes
        recording = Recording()
        recording.gain = RecordingInput.gainLinear
        edits.removeAllActions()
        cleaning = false
        wave.selection = nil; pausedAt = 0
        micLevelSlider.doubleValue = 0; sideLevelSlider.doubleValue = 0
        state = .ready
        status.stringValue = ""
        syncSources()
        refresh()
    }

    @objc func undoEdit(_ s: Any?) { if edits.canUndo { edits.undo() } }
    @objc func redoEdit(_ s: Any?) { if edits.canRedo { edits.redo() } }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undoEdit(_:)): item.title = edits.canUndo ? String(format: L("Undo %@"), edits.undoActionName) : L("Undo"); return edits.canUndo
        case #selector(redoEdit(_:)): item.title = edits.canRedo ? String(format: L("Redo %@"), edits.redoActionName) : L("Redo"); return edits.canRedo
        case #selector(trim(_:)): return state == .stopped && wave.selection != nil
        case #selector(split(_:)): return state == .stopped && canSplit
        case #selector(deleteSelection(_:)), #selector(saveDocument(_:)), #selector(exportAudio(_:)): return state == .stopped && hasAudio
        case #selector(startOver(_:)): return state == .stopped && !saving && editing == nil
        case #selector(toggleCleanMicrophone(_:)): item.state = recording.useClean ? .on : .off; return state == .stopped && recording.hasSide && !recording.sideMutes.isEmpty
        default: return true
        }
    }

    // MARK: saving

    /// One Save dialog for the app, kept and reused (a used panel that is released makes macOS stall the next one
    /// for about 4 s: see `AppDelegate.mediaPanel`). It is made just after Stop, a quarter of a second's work, so the
    /// click on Save only has to show it. Never while recording: making a panel holds the main thread.
    private static var sharedPanel: NSSavePanel?
    private static func savePanel() -> NSSavePanel {
        if let p = sharedPanel { return p }
        let p = NSSavePanel(); sharedPanel = p
        return p
    }
    static func warmSavePanel() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            if usesMicrophone, sharedPanel == nil { _ = savePanel() }
        }
    }

    @objc func saveDocument(_ s: Any?) {
        guard state == .stopped, hasAudio, !saving, let w = window else { closeAfterSave = false; return }
        if player.isPlaying { togglePlay(nil) }
        let panel = RecorderWindowController.savePanel()
        let formats = ExportFormat.usable
        let last = UserDefaults.standard.string(forKey: "recordingFormat").flatMap(ExportFormat.init(rawValue:))
        let popup = NSPopUpButton(), quality = NSPopUpButton()
        popup.addItems(withTitles: formats.map(\.title))
        popup.selectItem(at: formats.firstIndex(of: last ?? .m4a) ?? 0)
        let each = NSButton(checkboxWithTitle: L("Save each clip as its own file"), target: nil, action: nil)
        each.isHidden = recording.clips.count < 2
        // laid out on the dialog's own grid: labels end where "Save As:" and "Where:" end, the menus are as wide as
        // the fields above them (the compact dialog is 364 points wide: labels to 91, fields from 99 to 330)
        let formatLabel = NSTextField(labelWithString: L("Format:")), qualityLabel = NSTextField(labelWithString: L("Quality:"))
        for l in [formatLabel, qualityLabel] { l.textColor = .secondaryLabelColor; l.alignment = .right }
        let grid = NSGridView(views: [[formatLabel, popup], [qualityLabel, quality], [NSGridCell.emptyContentView, each]])
        grid.column(at: 0).width = 79; grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).width = 231; grid.column(at: 1).xPlacement = .fill
        grid.columnSpacing = 8; grid.rowSpacing = 8; grid.rowAlignment = .firstBaseline
        grid.cell(for: each)?.xPlacement = .leading
        grid.row(at: 2).isHidden = each.isHidden
        grid.translatesAutoresizingMaskIntoConstraints = false
        let acc = NSView(frame: NSRect(x: 0, y: 0, width: 364, height: each.isHidden ? 76 : 104))
        acc.addSubview(grid)
        NSLayoutConstraint.activate([grid.leadingAnchor.constraint(equalTo: acc.leadingAnchor, constant: 12), grid.topAnchor.constraint(equalTo: acc.topAnchor, constant: 12),
                                     acc.widthAnchor.constraint(equalToConstant: 364), acc.bottomAnchor.constraint(equalTo: grid.bottomAnchor, constant: 12)])
        panel.accessoryView = acc
        let channels = recording.channels, sampleRate = recording.sampleRate
        // the type and the quality choices follow the format; a quality chosen here is remembered for that format
        let setType = {
            let f = formats[popup.indexOfSelectedItem]
            panel.allowedContentTypes = [UTType(filenameExtension: f.rawValue) ?? .audio]
            quality.removeAllItems()
            let titles = f.levelTitles(channels: channels, sampleRate: sampleRate)
            quality.addItems(withTitles: titles)
            if titles.isEmpty { quality.addItem(withTitle: L("As recorded (16-bit)")) } else { quality.selectItem(at: min(titles.count - 1, f.level)) }
            quality.isEnabled = !titles.isEmpty                       // WAV: the row stays, so the dialog doesn't jump
        }
        let follow = PopupFollower(setType); popup.target = follow; popup.action = #selector(PopupFollower.changed)
        setType()
        panel.nameFieldStringValue = recording.exportName ?? recording.url.deletingPathExtension().lastPathComponent
        panel.beginSheetModal(for: w) { [self] r in
            _ = follow                                                // kept alive while the panel is up
            guard r == .OK, let url = panel.url else { closeAfterSave = false; return }
            // the file being edited is only ever read: a save that failed half way would leave neither the old sound nor the new
            if let src = editing, RecorderWindowController.sameFile(url, src) {
                closeAfterSave = false
                status.stringValue = L("Not saved: choose another name. FFWD doesn't write over the file being edited."); status.isHidden = false
                return
            }
            let format = formats[popup.indexOfSelectedItem], separately = each.state == .on && !each.isHidden
            let level = quality.isEnabled ? quality.indexOfSelectedItem : nil
            UserDefaults.standard.set(format.rawValue, forKey: "recordingFormat")
            if let level { format.level = level }
            status.stringValue = L("Saving…")
            saveButton.isEnabled = false
            saving = true
            let changes = recording.changes
            DispatchQueue.global(qos: .userInitiated).async { [recording] in
                let result = Result { try recording.export(to: url, format: format, level: level, separately: separately) }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.saving = false
                    let close = self.closeAfterSave; self.closeAfterSave = false
                    switch result {
                    case .success(let files):
                        if self.recording === recording, recording.changes == changes { recording.saved = true }   // edits made meanwhile stay unsaved
                        self.refresh()
                        self.status.stringValue = files.count == 1 ? String(format: L("Saved %@."), files[0].lastPathComponent) : String(format: L("Saved %d files."), files.count)
                        files.forEach { RecentOpens.note($0) }
                        if close, self.recording.saved { self.window?.close() }
                    case .failure(let e):
                        self.refresh()
                        self.status.stringValue = String(format: L("Couldn't save: %@"), (e as? LocalizedError)?.errorDescription ?? e.localizedDescription)
                    }
                }
            }
        }
    }

    // MARK: closing

    /// An unsaved recording asks first; Delete moves the working file to the Trash, never straight out of existence.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if state == .recording { stopRecording() }
        guard hasAudio, !recording.saved else { return true }
        let a = NSAlert()
        let copy = editing != nil                     // an edited file: only the working copy goes, and the file itself was never changed
        a.messageText = copy ? L("Save the edited audio as a new file?") : L("Save this recording?")
        a.informativeText = copy ? String(format: L("“%@” itself is unchanged. Without saving, the edits are lost."), editing!.lastPathComponent) : L("It hasn't been saved. Delete moves it to the Trash.")
        a.addButton(withTitle: L("Save…")); a.addButton(withTitle: L("Cancel")); a.addButton(withTitle: copy ? L("Don't Save") : L("Delete"))
        a.beginSheetModal(for: sender) { [self] r in
            if r == .alertFirstButtonReturn { closeAfterSave = true; saveDocument(nil) }
            else if r == .alertThirdButtonReturn { recording.saved = true; discardToTrash = !copy; sender.close() }
        }
        return false
    }
    private var discardToTrash = false
    static func dbText(_ v: Double) -> String { v == 0 ? "0 dB" : String(format: "%+.0f dB", v) }
    private var saving = false, closeAfterSave = false

    func windowWillClose(_ n: Notification) {
        if state == .recording { stopRecording() }
        importStop.open = true                        // a file still being read in: its working copy removes itself
        player.stop(); ticker?.invalidate()
        if discardToTrash { recording.removeFiles(trash: true) }
        removeWorkingFileIfDone()
        RecorderWindowController.all.removeAll { $0 === self }
    }

    /// The working file has no use once the recording is saved elsewhere or nothing of it is kept (also run at quit,
    /// when windows close without `windowWillClose`). An unsaved recording's file always stays.
    func removeWorkingFileIfDone() {
        guard state != .recording, recording.saved || !hasAudio else { return }
        recording.removeFiles(trash: false)
    }

    /// Space and ⌫ in the recorder (plain keys never go through the menu bar here).
    func key(_ e: NSEvent) -> Bool {
        if e.keyCode == 49 { state == .stopped ? togglePlay(nil) : toggleRecord(nil); return true }
        if e.keyCode == 51 || e.keyCode == 117 { deleteSelection(nil); return true }
        return false
    }
}

private final class PopupFollower: NSObject {
    let f: () -> Void
    init(_ f: @escaping () -> Void) { self.f = f }
    @objc func changed() { f() }
}

/// The recorder's content view: takes the keyboard for the window.
private final class RecorderRoot: NSView {
    weak var owner: RecorderWindowController?
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with e: NSEvent) { if owner?.key(e) != true { super.keyDown(with: e) } }
}

/// The recording as bars: growing while it is recorded, then the kept clips end to end with a line at each cut,
/// the selection tinted and the playhead on top. Click moves the playhead, drag selects.
final class WaveformView: NSView {
    var onSeek: ((Int64) -> Void)?
    var onSelect: ((Range<Int64>?) -> Void)?
    var selection: Range<Int64>? { didSet { if selection == nil { selectionLane = nil }; needsDisplay = true } }
    /// With two tracks: the one the selection is in (0 the microphone, 1 the Mac's side), or nil for both.
    var selectionLane: Int? { didSet { needsDisplay = true } }
    private var dragLane: Int?
    var playhead: Int64 = 0 { didSet { if playhead != oldValue { follow(); needsDisplay = true } } }
    private var peaks: [Float] = [], clips: [Range<Int64>] = [], sampleRate = 48000.0, live = true
    /// Two tracks: the microphone in the upper lane, the Mac's side in the lower, each drawn at its level.
    private var side: [Float]?, levels: (Float, Float) = (1, 1), names = ("", "")
    var lanes: Int { side == nil ? 1 : 2 }
    /// Said in the well while it is empty and nothing is being recorded (an audio file still being read in).
    var emptyNote: String? { didSet { if emptyNote != oldValue { needsDisplay = true } } }
    private var dragStart: Int64?
    /// The trackpad view of a finished recording: `zoom` times magnified from `origin` (the frame at the left edge),
    /// with the bars `gain` times taller. Pinch zooms, a sideways swipe moves along, a swipe up or down changes the height.
    private(set) var zoom = 1.0, origin = 0.0, gain = 1.0
    private var visible: Double { Double(total) / zoom }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 110) }

    func set(peaks: [Float], side: [Float]? = nil, levels: (Float, Float) = (1, 1), names: (String, String) = ("", ""), clips: [Range<Int64>], sampleRate: Double, live: Bool) {
        self.peaks = peaks; self.clips = clips; self.sampleRate = sampleRate; self.live = live
        self.side = side; self.levels = levels; self.names = names
        if live { zoom = 1; origin = 0 } else { clamp() }
        needsDisplay = true
    }

    /// Zoom stops at a quarter of a second across the view; the view never runs past either end.
    private func clamp() {
        zoom = max(1, min(zoom, max(1, Double(total) / sampleRate / 0.25)))
        origin = max(0, min(origin, Double(total) - visible))
    }
    /// While playing zoomed in, the view turns the page when the playhead leaves it.
    private func follow() {
        guard !live, zoom > 1, dragStart == nil, Double(playhead) < origin || Double(playhead) > origin + visible else { return }
        origin = Double(playhead); clamp()
    }
    /// Magnifies by `factor`, keeping the frame under `x` where it is.
    func zoom(by factor: Double, atX x: CGFloat) {
        guard !live, total > 0, bounds.width > 0 else { return }
        let part = Double(max(0, min(bounds.width, x)) / bounds.width), anchor = origin + part * visible
        zoom *= factor; clamp()
        origin = anchor - part * visible; clamp()
        needsDisplay = true
    }
    /// Moves the recording `points` to the right under the view (a swipe to the right shows what is earlier).
    func pan(byPoints points: CGFloat) {
        guard !live, zoom > 1, bounds.width > 0 else { return }
        origin -= Double(points / bounds.width) * visible; clamp()
        needsDisplay = true
    }
    /// Fingers moving up by `points` make the bars taller, down shorter (1× to 20×; quiet recordings need it).
    func scaleHeight(byPoints points: CGFloat) {
        gain = max(1, min(20, gain * exp(Double(points) * 0.01)))
        needsDisplay = true
    }
    override func magnify(with e: NSEvent) { zoom(by: 1 + Double(e.magnification), atX: convert(e.locationInWindow, from: nil).x) }
    override func smartMagnify(with e: NSEvent) { zoom = 1; origin = 0; needsDisplay = true }      // two-finger double tap: the whole recording
    override func scrollWheel(with e: NSEvent) {
        let dx = e.scrollingDeltaX, dy = e.scrollingDeltaY, k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 8
        if abs(dx) > abs(dy) { pan(byPoints: dx * k) }
        else if dy != 0 { scaleHeight(byPoints: (e.isDirectionInvertedFromDevice ? -dy : dy) * k) }
    }

    private var total: Int64 { ClipEdit.length(clips) }
    private func frame(atX x: CGFloat) -> Int64 { bounds.width > 0 ? max(0, min(total, Int64(origin + Double(x / bounds.width) * visible))) : 0 }
    private func x(_ f: Int64) -> CGFloat { total > 0 ? CGFloat((Double(f) - origin) / visible) * bounds.width : 0 }

    /// The loudness of each column: while recording, the last stretch that fits (2 points a bin); after, the part
    /// of the clips in view, fitted to the width.
    private func columns(_ n: Int, _ peaks: [Float]) -> [Float] {
        guard n > 0, !peaks.isEmpty else { return [] }
        if live { return Array(peaks.suffix(n)) }
        let bins = clips.flatMap { c -> ArraySlice<Float> in
            let lo = min(peaks.count, Int(Double(c.lowerBound) / sampleRate * Recording.binsPerSecond)), hi = min(peaks.count, max(lo, Int(Double(c.upperBound) / sampleRate * Recording.binsPerSecond)))
            return peaks[lo..<hi]
        }
        guard !bins.isEmpty, total > 0 else { return [] }
        let first = origin / Double(total) * Double(bins.count), span = Double(bins.count) / zoom
        return (0..<n).map { i in
            let lo = min(bins.count - 1, Int(first + Double(i) * span / Double(n))), hi = max(lo + 1, Int(first + Double(i + 1) * span / Double(n)))
            return bins[lo..<min(hi, bins.count)].max() ?? 0
        }
    }

    /// A line of words on the level line, on a patch of the well's own colour.
    private func note(_ words: String, _ mid: CGFloat) {
        let text = NSAttributedString(string: words, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor])
        let size = text.size(), box = NSRect(x: bounds.midX - size.width / 2 - 12, y: mid - size.height / 2 - 4, width: size.width + 24, height: size.height + 8)
        NSColor.windowBackgroundColor.setFill(); NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).fill()
        NSColor.quaternaryLabelColor.setFill(); NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).fill()
        text.draw(at: NSPoint(x: box.minX + 12, y: box.minY + 4))
    }

    override func draw(_ dirty: NSRect) {
        NSColor.quaternaryLabelColor.setFill()
        let well = NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
        well.fill()
        well.addClip()                                   // the selection and the playhead keep to the rounded corners
        let step: CGFloat = 3, n = Int(bounds.width / step), cols = columns(n, peaks), mid = bounds.midY
        if live, cols.isEmpty {                          // nothing recorded yet: a level line and what to do
            NSColor.tertiaryLabelColor.setFill()
            NSRect(x: 16, y: mid - 0.5, width: bounds.width - 32, height: 1).fill()
            note(L("Space to record"), mid)
            return
        }
        if !live, cols.isEmpty, let emptyNote { note(emptyNote, mid) }
        if !live, !cols.isEmpty, max(peaks.max() ?? 0, side?.max() ?? 0) < 0.0005 { note(L("No sound was recorded"), mid) }       // a flat line alone reads as a fault
        if let s = selection, !live {
            NSColor.controlAccentColor.withAlphaComponent(0.25).setFill()
            let half = bounds.height / 2, one = side == nil ? nil : selectionLane
            NSRect(x: x(s.lowerBound), y: one == 1 ? half : 0, width: max(1, x(s.upperBound) - x(s.lowerBound)), height: one == nil ? bounds.height : half).fill()
        }
        NSColor.labelColor.withAlphaComponent(0.85).setFill()
        let offset = live ? CGFloat(n - cols.count) * step : 0          // a short live recording sits at the right, growing left
        let cuts = live ? [] : ClipEdit.starts(clips).dropFirst().map { x($0) }      // a cut shows as a gap in the bars, like cut tape
        func bars(_ cols: [Float], mid: CGFloat, room: CGFloat, level: Float) {
            for (i, v) in cols.enumerated() {
                let h = max(1, CGFloat(min(1, Double(v * level) * gain)) * room), bx = offset + CGFloat(i) * step
                if cuts.contains(where: { abs(bx + 1 - $0) < 4 }) { continue }
                NSRect(x: bx, y: mid - h / 2, width: 2, height: h).fill()
            }
        }
        if let side {
            let half = bounds.height / 2
            let top: CGFloat = 16                     // the lane's name sits above its bars, never under them
            bars(cols, mid: top + (half - top) / 2, room: half - top - 6, level: levels.0); bars(columns(n, side), mid: half + top + (half - top) / 2, room: half - top - 6, level: levels.1)
            NSColor.quaternaryLabelColor.setFill(); NSRect(x: 0, y: half - 0.5, width: bounds.width, height: 1).fill()
            for (name, y) in [(names.0, CGFloat(4)), (names.1, half + 4)] where !name.isEmpty {
                NSAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor]).draw(at: NSPoint(x: 8, y: y))
            }
        } else { bars(cols, mid: mid, room: bounds.height - 16, level: 1) }
        guard !live else {                               // red only where the sound is arriving
            NSColor.systemRed.setFill()
            NSRect(x: bounds.width - 2, y: 0, width: 2, height: bounds.height).fill()
            return
        }
        NSColor.secondaryLabelColor.setFill()
        for c in cuts { NSRect(x: c - 0.5, y: 8, width: 1, height: bounds.height - 16).fill() }
        NSColor.controlAccentColor.setFill()
        if x(playhead) >= 0, x(playhead) <= bounds.width { NSRect(x: min(bounds.width - 2, x(playhead)), y: 0, width: 2, height: bounds.height).fill() }
        if zoom > 1 {                       // where the view sits in the whole recording
            NSColor.tertiaryLabelColor.setFill()
            let w = bounds.width - 8
            NSBezierPath(roundedRect: NSRect(x: 4 + CGFloat(origin / Double(total)) * w, y: bounds.height - 5, width: max(12, w / CGFloat(zoom)), height: 3), xRadius: 1.5, yRadius: 1.5).fill()
        }
    }

    override func mouseDown(with e: NSEvent) {
        guard !live, total > 0 else { return }
        let p = convert(e.locationInWindow, from: nil)
        dragStart = frame(atX: p.x); dragLane = lane(atY: p.y)
    }
    private func lane(atY y: CGFloat) -> Int? { side == nil ? nil : y < bounds.height / 2 ? 0 : 1 }
    override func mouseDragged(with e: NSEvent) {
        guard let a = dragStart else { return }
        let p = convert(e.locationInWindow, from: nil), b = frame(atX: p.x)
        selection = abs(x(b) - x(a)) > 3 ? min(a, b)..<max(a, b) : nil
        selectionLane = selection != nil && lane(atY: p.y) == dragLane ? dragLane : nil      // a drag that stays in one track selects only it
        onSelect?(selection)
    }
    override func mouseUp(with e: NSEvent) {
        guard let a = dragStart else { return }
        dragStart = nil
        let b = frame(atX: convert(e.locationInWindow, from: nil).x)
        if abs(x(b) - x(a)) <= 3 { selection = nil; onSelect?(nil); onSeek?(b) } else { onSeek?(min(a, b)) }
    }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? { L("Waveform of the recording") }
}

/// Plays the kept clips in order from a timeline position.
final class ClipPlayer {
    var onEnd: (() -> Void)?
    private let engine = AVAudioEngine(), node = AVAudioPlayerNode(), node2 = AVAudioPlayerNode()
    private let level = AVAudioUnitEQ(numberOfBands: 1), level2 = AVAudioUnitEQ(numberOfBands: 1)      // only their overall gain is used (a player node's volume stops at 1)
    /// 0 in the test harness, which plays without making a sound.
    static var volume: Float = 1
    private var gained: AVAudioFile?, gainMap: [(range: Range<Int64>, at: Int64)] = []      // one track: its louder and quieter parts, laid end to end
    private var file: AVAudioFile?, file2: AVAudioFile?, cleaned: AVAudioFile?      // cleaned: the microphone without the Mac's sound, for where the Mac's side is silenced
    private var startFrame: Int64 = 0, endFrame: Int64 = 0, gen = 0
    private(set) var isPlaying = false
    private var stoppedAt: Int64 = 0

    private var attached = false, wired = false
    /// Parts of each track that play as silence (frames of its file, sorted): the microphone's, the Mac's side's.
    var mutes: ([Range<Int64>], [Range<Int64>]) = ([], [])
    private var quietBuffers: [AVAudioFormat: AVAudioPCMBuffer] = [:]
    private func quiet(_ f: AVAudioFormat) -> AVAudioPCMBuffer? {
        if let b = quietBuffers[f] { return b }
        let b = ClipPlayer.empty(f, 16384); quietBuffers[f] = b; return b
    }
    private static func empty(_ f: AVAudioFormat, _ n: AVAudioFrameCount) -> AVAudioPCMBuffer? {
        guard let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: n), let ch = b.floatChannelData else { return nil }
        b.frameLength = n
        for c in 0..<Int(f.channelCount) { memset(ch[c], 0, Int(n) * MemoryLayout<Float>.size) }
        return b
    }
    /// Lays the file frames `r` on `node`, with silence of the same length where `mutes` cover them and, where `swaps`
    /// cover them, the same frames of `other`.
    private func lay(_ node: AVAudioPlayerNode, _ file: AVAudioFile, _ r: Range<Int64>, _ mutes: [Range<Int64>], other: AVAudioFile? = nil, swaps: [Range<Int64>] = []) {
        ClipEdit.pieces(r, by: mutes) { a, muted in
            guard muted else {
                ClipEdit.pieces(a, by: other == nil ? [] : swaps) { b, swapped in node.scheduleSegment(swapped ? other! : file, startingFrame: b.lowerBound, frameCount: AVAudioFrameCount(b.count), at: nil) }
                return
            }
            var left = Int64(a.count)
            while left > 0 {                         // one empty buffer laid again and again, so a long silence holds no memory
                let k = AVAudioFrameCount(min(left, 16384))
                if let b = k == 16384 ? quiet(file.processingFormat) : ClipPlayer.empty(file.processingFormat, k) { node.scheduleBuffer(b, at: nil) }
                left -= Int64(k)
            }
        }
    }
    /// A two-track recording brings its second file (the Mac's side), played in step with the first.
    func load(_ r: Recording) {
        if isPlaying { halt() }
        file = try? AVAudioFile(forReading: r.url); file2 = r.hasSide ? try? AVAudioFile(forReading: r.sideURL) : nil
        mutes = (r.micMutes, r.sideMutes)
        cleaned = r.hasSide && r.useClean && r.clean == .ready ? try? AVAudioFile(forReading: r.cleanURL) : nil
        if let c = cleaned, c.processingFormat != file?.processingFormat { cleaned = nil }
        gainMap = r.hasSide ? [] : r.gainMap ?? []
        gained = gainMap.isEmpty ? nil : try? AVAudioFile(forReading: r.gainURL)
        if gained == nil || gained?.processingFormat != file?.processingFormat { gained = nil; gainMap = [] }
        wired = false                                // the next recording in this window may have another format
    }
    func setLevels(_ mic: Float, _ side: Float) {
        func db(_ v: Float) -> Float { v <= 0 ? -96 : max(-96, min(24, 20 * log10(v))) }
        level.globalGain = db(mic); level2.globalGain = db(side)
    }
    var tracks: Int { file2 == nil ? 1 : 2 }
    /// The sound output is set up at the first Play, not when recording stops: it can take a noticeable moment.
    private func wire(_ file: AVAudioFile) {
        guard !wired else { return }
        wired = true
        if !attached { attached = true; for n in [node, node2, level, level2] as [AVAudioNode] { engine.attach(n) } }
        for n in [node, node2, level, level2] as [AVAudioNode] { engine.disconnectNodeOutput(n) }
        if let file2 {
            engine.connect(node, to: level, format: file.processingFormat); engine.connect(level, to: engine.mainMixerNode, format: file.processingFormat)
            engine.connect(node2, to: level2, format: file2.processingFormat); engine.connect(level2, to: engine.mainMixerNode, format: file2.processingFormat)
        } else { engine.connect(node, to: engine.mainMixerNode, format: file.processingFormat) }
    }

    /// Timeline frames played so far.
    var position: Int64 {
        guard isPlaying, let t = node.lastRenderTime, let p = node.playerTime(forNodeTime: t) else { return stoppedAt }
        return min(endFrame, startFrame + max(0, p.sampleTime))
    }

    func play(_ clips: [Range<Int64>], from t: Int64, to end: Int64?) {
        guard let file else { return }
        wire(file)
        stop()
        let stopAt = end ?? ClipEdit.length(clips)
        startFrame = t; endFrame = stopAt
        gen += 1
        let mine = gen
        var at: Int64 = 0, scheduled = false
        for c in clips {
            let n = Int64(c.count), lo = max(t, at), hi = min(stopAt, at + n)
            if hi > lo {
                let part = (c.lowerBound + lo - at)..<(c.lowerBound + hi - at)
                if let gained {                  // each gained stretch from its place in the gain file, the rest as recorded
                    ClipEdit.pieces(part, by: gainMap.map(\.range)) { r, inside in
                        guard inside, let m = gainMap.first(where: { $0.range.contains(r.lowerBound) }) else { node.scheduleSegment(file, startingFrame: r.lowerBound, frameCount: AVAudioFrameCount(r.count), at: nil); return }
                        node.scheduleSegment(gained, startingFrame: m.at + r.lowerBound - m.range.lowerBound, frameCount: AVAudioFrameCount(r.count), at: nil)
                    }
                } else { lay(node, file, part, file2 == nil ? [] : mutes.0, other: cleaned, swaps: mutes.1) }
                if let file2 { lay(node2, file2, part, mutes.1) }
                scheduled = true
            }
            at += n
        }
        guard scheduled else { return }
        // an empty buffer after the last segment marks the end (a completion per segment would fire for every clip)
        if let done = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1) {
            done.frameLength = 1
            node.scheduleBuffer(done, at: nil, options: [], completionCallbackType: .dataPlayedBack) { [weak self] _ in
                DispatchQueue.main.async { guard let self, self.gen == mine, self.isPlaying else { return }; self.stoppedAt = self.endFrame; self.halt(); self.onEnd?() }
            }
        }
        engine.mainMixerNode.outputVolume = ClipPlayer.volume
        do { try engine.start() } catch { return }
        if file2 != nil {                            // both from the same instant, a moment ahead
            let t = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.03))
            node.play(at: t); node2.play(at: t)
        } else { node.play() }
        isPlaying = true
    }

    func stop() { guard isPlaying else { return }; stoppedAt = position; halt() }
    private func halt() { gen += 1; isPlaying = false; node.stop(); node2.stop(); engine.stop() }
}

/// Writes Opus sound into an Ogg file (RFC 7845): macOS's own Opus encoder makes the packets, this lays them into
/// pages. Sound is fed with `write`, a buffer at a time; `finish` flushes the encoder and closes the stream.
final class OggOpusWriter {
    private let converter: AVAudioConverter, out: FileHandle, packetFrames: Int64, preSkip: Int64
    private let serial = UInt32.random(in: 1...UInt32.max)
    private var pageNo: UInt32 = 0, granule: Int64 = 0, inputFrames: Int64 = 0
    private let inRate: Double
    private var pending: [Data] = []                 // packets of the page being filled
    private var segments: Int { pending.reduce(0) { $0 + $1.count / 255 + 1 } }
    private static let packetsPerPage = 50           // one second a page

    init(to url: URL, from format: AVAudioFormat, bitRate: Int) throws {
        guard format.channelCount <= 2 else { throw RecorderError.export(String(format: L("Ogg can hold one or two channels here; this recording has %d."), Int(format.channelCount))) }
        var d = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 960,
                                            mBytesPerFrame: 0, mChannelsPerFrame: format.channelCount, mBitsPerChannel: 0, mReserved: 0)
        guard let opus = AVAudioFormat(streamDescription: &d), let c = AVAudioConverter(from: format, to: opus) else {
            throw RecorderError.export(L("This Mac's Opus encoder couldn't be set up."))
        }
        c.bitRate = bitRate
        converter = c; inRate = format.sampleRate
        packetFrames = Int64(opus.streamDescription.pointee.mFramesPerPacket)
        preSkip = c.primeInfo.leadingFrames > 0 ? Int64(c.primeInfo.leadingFrames) : 312
        FileManager.default.createFile(atPath: url.path, contents: nil)
        out = try FileHandle(forWritingTo: url)
        var head = Data("OpusHead".utf8)
        head.append(contentsOf: [1, UInt8(format.channelCount)])
        head.append(le: UInt16(preSkip)); head.append(le: UInt32(format.sampleRate)); head.append(le: UInt16(0)); head.append(0)
        try page([head], granule: 0, flags: 2)
        var tags = Data("OpusTags".utf8)
        let vendor = Data("FFWD".utf8)
        tags.append(le: UInt32(vendor.count)); tags.append(vendor); tags.append(le: UInt32(0))
        try page([tags], granule: 0, flags: 0)
    }

    func write(_ b: AVAudioPCMBuffer) throws { inputFrames += Int64(b.frameLength); try pump(b) }

    func finish() throws {
        try pump(nil)
        // the end position says how much of the last packet is real sound
        let total = preSkip + Int64((Double(inputFrames) * 48000 / inRate).rounded())
        try page(pending, granule: max(total, 0), flags: 4)
        pending = []
        try out.close()
    }

    /// Runs the encoder over one buffer (nil = the end) and collects the packets it gives.
    private func pump(_ input: AVAudioPCMBuffer?) throws {
        var given = false
        guard let buf = Optional(AVAudioCompressedBuffer(format: converter.outputFormat, packetCapacity: 64, maximumPacketSize: max(1500, converter.maximumOutputPacketSize))) else { return }
        while true {
            var err: NSError?
            let status = converter.convert(to: buf, error: &err) { _, state in
                if let input, !given { given = true; state.pointee = .haveData; return input }
                state.pointee = input == nil ? .endOfStream : .noDataNow
                return nil
            }
            if let err { throw err }
            if let d = buf.packetDescriptions {
                for i in 0..<Int(buf.packetCount) {
                    pending.append(Data(bytes: buf.data + Int(d[i].mStartOffset), count: Int(d[i].mDataByteSize)))
                    granule += packetFrames
                    // the last packet stays behind for the closing page
                    if pending.count > OggOpusWriter.packetsPerPage || segments > 200 { let last = pending.removeLast(); try page(pending, granule: granule - packetFrames, flags: 0); pending = [last] }
                }
            }
            if status != .haveData { break }
        }
    }

    private func page(_ packets: [Data], granule: Int64, flags: UInt8) throws {
        var lacing: [UInt8] = [], body = Data()
        for p in packets {
            lacing += Array(repeating: 255, count: p.count / 255) + [UInt8(p.count % 255)]
            body.append(p)
        }
        guard lacing.count <= 255 else { throw RecorderError.export(L("An Ogg page came out too large.")) }
        var h = Data("OggS".utf8)
        h.append(contentsOf: [0, flags])
        h.append(le: UInt64(bitPattern: granule)); h.append(le: serial); h.append(le: pageNo); h.append(le: UInt32(0))
        h.append(UInt8(lacing.count)); h.append(contentsOf: lacing)
        pageNo += 1
        var crc: UInt32 = 0
        for byte in h { crc = (crc << 8) ^ OggOpusWriter.crcTable[Int(UInt8(truncatingIfNeeded: crc >> 24) ^ byte)] }
        for byte in body { crc = (crc << 8) ^ OggOpusWriter.crcTable[Int(UInt8(truncatingIfNeeded: crc >> 24) ^ byte)] }
        withUnsafeBytes(of: crc.littleEndian) { h.replaceSubrange(22..<26, with: $0) }
        try out.write(contentsOf: h); try out.write(contentsOf: body)
    }

    private static let crcTable: [UInt32] = (0..<256).map { i in
        var r = UInt32(i) << 24
        for _ in 0..<8 { r = r & 0x8000_0000 != 0 ? (r << 1) ^ 0x04C1_1DB7 : r << 1 }
        return r
    }
}

private extension Data {
    mutating func append<T: FixedWidthInteger>(le v: T) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
}

// MARK: - MP3

/// MP3 through LAME, which ships as its own library in the app (LGPL; macOS has no MP3 encoder). Constant bit rate;
/// the first frame holds the length and seek table, so it is written again once they are known.
final class MP3Writer {
    private let lame: OpaquePointer, out: FileHandle, channels: Int
    private var bytes = [UInt8](repeating: 0, count: 32768 * 5 / 4 + 7200)        // LAME's worst case for one 32768-frame buffer

    init(to url: URL, from format: AVAudioFormat, kbps: Int) throws {
        guard format.channelCount <= 2 else { throw RecorderError.export(String(format: L("MP3 can hold one or two channels; this recording has %d."), Int(format.channelCount))) }
        guard let g = lame_init() else { throw RecorderError.export(L("The MP3 encoder couldn't be set up.")) }
        lame_set_in_samplerate(g, Int32(format.sampleRate))                     // above 48 kHz LAME picks the rate it writes
        lame_set_num_channels(g, Int32(format.channelCount))
        lame_set_VBR(g, vbr_off)                                                // a constant rate: the size is what the Save dialog says
        lame_set_brate(g, Int32(kbps))                                          // (LAME moves it to the nearest rate the sample rate allows)
        // keep the recording's own sample rate where MP3 has it; left alone, LAME lowers it at the smaller bit rates
        if [8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000].contains(format.sampleRate) { lame_set_out_samplerate(g, Int32(format.sampleRate)) }
        guard lame_init_params(g) >= 0 else { lame_close(g); throw RecorderError.export(L("The MP3 encoder doesn't take this recording's format.")) }
        FileManager.default.createFile(atPath: url.path, contents: nil)
        do { out = try FileHandle(forWritingTo: url) } catch { lame_close(g); throw error }
        lame = g; channels = Int(format.channelCount)
    }
    deinit { lame_close(lame) }

    func write(_ b: AVAudioPCMBuffer) throws {
        guard let ch = b.floatChannelData, b.frameLength > 0 else { return }
        let need = Int(b.frameLength) * 5 / 4 + 7200
        if bytes.count < need { bytes = [UInt8](repeating: 0, count: need) }
        let n = lame_encode_buffer_ieee_float(lame, ch[0], ch[channels == 2 ? 1 : 0], Int32(b.frameLength), &bytes, Int32(bytes.count))
        try put(n)
    }

    func finish() throws {
        try put(lame_encode_flush(lame, &bytes, Int32(bytes.count)))
        let n = lame_get_lametag_frame(lame, &bytes, bytes.count)
        if n > 0, n <= bytes.count { try out.seek(toOffset: 0); try out.write(contentsOf: Data(bytes[0..<n])) }
        try out.close()
    }

    private func put(_ n: Int32) throws {
        guard n >= 0 else { throw RecorderError.export(String(format: L("The MP3 encoder stopped (error %d)."), Int(n))) }
        if n > 0 { try out.write(contentsOf: Data(bytes[0..<Int(n)])) }
    }
}


// MARK: - Edit Audio

/// Reads an audio file into a `Recording` (the recorder's working format: 16-bit PCM in a CAF), so the recorder's editor
/// and its four export formats work on any file FFWD plays. Decoded by the bundled FFmpeg, as the player does; more than
/// two channels are mixed to stereo and rates above 48 kHz brought down to it (what every export format takes).
enum AudioImport {
    enum Failure: LocalizedError {
        case unreadable, stopped, space(need: Int64, free: Int64)
        var errorDescription: String? {
            switch self {
            case .unreadable: return L("FFWD can't read the sound in this file.")
            case .stopped: return L("Stopped.")
            case .space(let need, let free):
                let f = ByteCountFormatter()
                return String(format: L("Not enough room on the disk: editing this file needs a working copy of about %@, and %@ is free."), f.string(fromByteCount: need), f.string(fromByteCount: free))
            }
        }
    }
    /// Disk space left alone beyond the working copy.
    static let spare: Int64 = 1 << 30

    /// More than two channels mixed to two (AVAudioConverter only keeps the first two, which drops a film's dialogue):
    /// left and right as they are, the centre and the surrounds at 0.707, the bass channel left out, then brought back
    /// under full scale. FFmpeg's order: L R C LFE, then pairs of surrounds; four channels are taken as L R and two surrounds, five as L R C Ls Rs.
    static func stereo(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let n = Int(b.format.channelCount), frames = Int(b.frameLength)
        guard n > 2 else { return b }
        guard let f = AVAudioFormat(standardFormatWithSampleRate: b.format.sampleRate, channels: 2), let o = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: b.frameLength),
              let src = b.floatChannelData, let dst = o.floatChannelData else { return nil }
        o.frameLength = b.frameLength
        var plan: [(from: Int, to: Int, k: Float)] = [(0, 0, 1), (1, 1, 1)]
        if n == 3 || n >= 5 { plan += [(2, 0, 0.707), (2, 1, 0.707)] }
        let first = n == 4 ? 2 : n == 5 ? 3 : 4       // where the surrounds start: 5.0 is L R C Ls Rs with no bass channel
        for c in first..<max(first, n) { plan.append((c, (c - first) % 2, 0.707)) }
        let scale = 1 / max(1, plan.filter { $0.to == 0 }.reduce(Float(0)) { $0 + $1.k } / 1.707)      // 5.1 keeps its level; wider layouts come down a little
        for side in 0..<2 {
            memset(dst[side], 0, frames * MemoryLayout<Float>.size)
            for p in plan where p.to == side { let k = p.k * scale; for i in 0..<frames { dst[side][i] += src[p.from][i] * k } }
            for i in 0..<frames { dst[side][i] = max(-1, min(1, dst[side][i])) }
        }
        return o
    }

    /// Working copies left by a quit or a crash while a file was open for editing: removed before the next one is made
    /// (called only while no edit window is open; they are copies, the files they came from were never touched).
    static func sweep() {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: Recording.directory.path)) ?? [] where name.hasPrefix("Edit ") && name.hasSuffix(".caf") {
            try? fm.removeItem(at: Recording.directory.appendingPathComponent(name))
        }
    }

    /// `audioIndex`: the sound track to take from a file with several (the one playing), as the player counts them.
    static func read(_ url: URL, audioIndex: Int? = nil, stop: () -> Bool = { false }, progress: (Double) -> Void = { _ in }) throws -> Recording {
        guard let (d, a) = FFAudioPlayback.open(url, audioIndex: audioIndex), let dec = AudioDecoder(a) else { throw Failure.unreadable }
        let inFormat = dec.output, length = d.duration
        guard inFormat.sampleRate >= 4000, let format = AVAudioFormat(standardFormatWithSampleRate: min(48000, inFormat.sampleRate), channels: min(2, inFormat.channelCount)) else { throw Failure.unreadable }
        // 16-bit PCM is about 690 MB an hour in stereo: checked before a byte is written
        if length.isFinite, length > 0 {
            let need = Int64(min(length, 360_000) * format.sampleRate) * Int64(format.channelCount) * 2
            if let free = (try? Recording.directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage, free < need + spare {
                throw Failure.space(need: need, free: free)
            }
        }
        let stem = url.deletingPathExtension().lastPathComponent
        let r = Recording(url: Recording.directory.appendingPathComponent("Edit \(UUID().uuidString.prefix(8)).caf"))
        r.source = url; r.exportName = stem + " edited"
        let refit = Resampler()
        dec.reset(at: d.startSeconds)
        var done = 0.0
        while let b = dec.read(16384) {
            if stop() { r.finish(); r.removeFiles(trash: false); throw Failure.stopped }
            guard let two = stereo(b), let c = refit.convert(two, to: format), c.frameLength > 0 else { continue }
            r.append(c)
            if let e = r.writeError { r.finish(); r.removeFiles(trash: false); throw e }
            done += Double(b.frameLength) / inFormat.sampleRate
            if length > 0 { progress(min(1, done / length)) }
        }
        r.finish()
        guard r.frames > 0 else { r.removeFiles(trash: false); throw Failure.unreadable }
        return r
    }
}

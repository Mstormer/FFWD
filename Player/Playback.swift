import AVFoundation
import VideoToolbox

/// What the player view needs from a playback backend. MP4/MOV use AVPlayer; Matroska uses the native
/// pipeline below. Either way the scrub engine handles seeking while the user interacts.
protocol Playback: AnyObject {
    var layer: CALayer { get }
    var isPlaying: Bool { get }
    var currentSeconds: Double { get }
    var volume: Float { get set }
    var isMuted: Bool { get set }
    func play(rate: Float)
    func pause()
    func setRate(_ r: Float)
    /// Move to an exact time; completion runs on main once that picture is on the backend's own layer.
    func seek(to seconds: Double, completion: @escaping (Bool) -> Void)
    func cancelSeeks()
    func teardown()
    /// Called on main when the video reaches its end.
    var onEnd: (() -> Void)? { get set }
    /// Release the video decoder while paused (it holds ~190 MB of 4K frame buffers). The next seek or
    /// play rebuilds it; the caller keeps the current picture on screen meanwhile.
    func suspend()
    var isSuspended: Bool { get }
    /// Audio delay in seconds (positive = sound later than the picture). False where the backend can't shift its
    /// sound against its picture (AVPlayer).
    var supportsAudioDelay: Bool { get }
    func setAudioDelay(_ seconds: Double)
}

extension Playback {
    var supportsAudioDelay: Bool { false }
    func setAudioDelay(_ seconds: Double) {}
}

// MARK: - AVPlayer

/// The highest picture height to stream, chosen from the quality button on a streamed video or Video › Stream Quality, and kept
/// as the default for the next stream; 0 = Auto (AVPlayer picks by the connection).
enum StreamQuality {
    static let key = "streamQuality"
    static let heights = [0, 2160, 1440, 1080, 720, 480, 360]
    static var height: Int { get { UserDefaults.standard.integer(forKey: key) } set { UserDefaults.standard.set(newValue, forKey: key) } }
    static func name(_ h: Int) -> String { h == 0 ? L("Auto") : "\(h)p" }
}

final class AVPlayerPlayback: Playback {
    let player: AVPlayer
    /// The next video in the list took this player over (it is on an AirPlay screen): leave it running.
    var handedOver = false
    /// This player was on an AirPlay screen. The system's own flag drops when a video ends (the screen goes back to its menu before the next
    /// one starts), so this stays set through that; it clears only when the screen is left in the middle of a video.
    private(set) var wasExternal = false
    private var externalWatch: NSKeyValueObservation?
    private let born = CACurrentMediaTime()
    /// The player went onto, or came off, an AirPlay screen.
    var onExternalChange: (() -> Void)?
    private func noteExternal(_ on: Bool) {
        onExternalChange?()
        Trace.log("airplay external=\(on) was=\(wasExternal) rate=\(player.rate) item=\(player.currentItem != nil) t=\(player.currentTime().seconds)")
        if on { wasExternal = true; return }
        guard wasExternal, CACurrentMediaTime() - born > 15, let item = player.currentItem, item.status == .readyToPlay, item.duration.isNumeric else { return }
        if item.currentTime() < item.duration - CMTime(value: 2, timescale: 1) { wasExternal = false }     // left on purpose, mid-video
    }
    private let playerLayer = AVPlayerLayer()
    private var outputObserver: NSObjectProtocol?
    private let asset: AVURLAsset
    private(set) var isSuspended = false
    private var savedTime = CMTime.zero
    /// The subtitle group, so a suspend/revive (which swaps in a fresh item) keeps the chosen subtitles.
    var legibleGroup: AVMediaSelectionGroup?
    private var savedLegible: AVMediaSelectionOption?
    /// The audio tracks (several in one file), so a suspend/revive keeps the chosen one.
    var audibleGroup: AVMediaSelectionGroup?
    /// The file track ID of the sound being played (nil until the item says).
    var audibleTrackID: Int32? { player.currentItem?.tracks.first { $0.isEnabled && $0.assetTrack?.mediaType == .audio }?.assetTrack?.trackID }
    private var savedAudible: AVMediaSelectionOption?
    func selectAudible(_ o: AVMediaSelectionOption) {
        guard let g = audibleGroup else { return }
        savedAudible = o
        player.currentItem?.select(o, in: g)
    }
    var layer: CALayer { playerLayer }
    var avLayer: AVPlayerLayer { playerLayer }                 // Picture in Picture
    /// Picture in Picture shows this item: it must not be released while paused (the idle trim).
    var keepsItem = false
    var onEnd: (() -> Void)?
    /// The player's rate changed (also when AirPlay or the system, not FFWD, started or stopped it): the UI clock wakes.
    var onRateChange: (() -> Void)? { didSet { rateWatch = onRateChange == nil ? nil : player.observe(\.rate) { [weak self] _, _ in DispatchQueue.main.async { self?.onRateChange?() } } } }
    private var rateWatch: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?

    /// FFWD's gamma for this file's pictures (`Retone`); nil until made, and for files it doesn't apply to.
    private(set) var retone: AVVideoComposition?
    private func makeItem() -> AVPlayerItem {
        let item = AVPlayerItem(asset: asset)
        item.videoComposition = retone
        item.audioTimePitchAlgorithm = .timeDomain
        item.audioMix = boostMix
        applyQuality(item)
        return item
    }

    /// `player`: the previous video's, when it was on an AirPlay screen, so the screen stays connected.
    /// `retone`: show SDR pictures at FFWD's gamma (local files, not handed to AirPlay).
    init(asset: AVURLAsset, player reuse: AVPlayer? = nil, retone wants: Bool = false) {
        self.asset = asset
        self.player = reuse ?? AVPlayer()
        wasExternal = reuse != nil
        externalWatch = player.observe(\.isExternalPlaybackActive, options: [.initial, .new]) { [weak self] p, _ in
            let on = p.isExternalPlaybackActive
            DispatchQueue.main.async { self?.noteExternal(on) }
        }
        player.replaceCurrentItem(with: makeItem())
        // any item: a suspend and revive swaps in a fresh one
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, (n.object as? AVPlayerItem) === self.player.currentItem else { return }
            self.onEnd?()
        }
        player.actionAtItemEnd = .pause
        if !wasExternal { player.audioOutputDeviceUniqueID = SoundOutput.deviceUID }      // Audio › Sound Output
        outputObserver = NotificationCenter.default.addObserver(forName: SoundOutput.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self, !self.player.isExternalPlaybackActive else { return }
            self.player.audioOutputDeviceUniqueID = SoundOutput.deviceUID
        }
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspect
        watchEQ()
        if wants, asset.url.isFileURL {
            Task { @MainActor [weak self, asset] in
                guard let c = await Retone.composition(for: asset), let self else { return }
                self.retone = c
                self.player.currentItem?.videoComposition = c
            }
        }
    }

    var isPlaying: Bool { player.rate != 0 }
    var currentSeconds: Double { isSuspended ? savedTime.seconds : player.currentTime().seconds }

    func suspend() {
        guard !isSuspended, !keepsItem, !player.isExternalPlaybackActive, !wasExternal else { return }   // an AirPlay screen would go blank
        savedTime = player.currentTime()
        if let g = legibleGroup { savedLegible = player.currentItem?.currentMediaSelection.selectedMediaOption(in: g) }
        if let g = audibleGroup { savedAudible = player.currentItem?.currentMediaSelection.selectedMediaOption(in: g) }
        player.pause()
        player.replaceCurrentItem(with: nil)
        isSuspended = true
    }

    private func revive() {
        guard isSuspended else { return }
        let item = makeItem()
        if let g = legibleGroup { item.select(savedLegible, in: g) }
        if let g = audibleGroup, let a = savedAudible { item.select(a, in: g) }
        player.replaceCurrentItem(with: item)
        isSuspended = false
    }
    /// Volume past 100%: AVPlayer's own volume stops at 1, so a tap on its audio adds the rest (installed the first time it is asked for).
    private var level: Float = 1
    private let boostTap = BoostTap()
    private var boostMix: AVAudioMix?
    private var boostAsked = false
    var streamed: Bool { asset.url.absoluteString.lowercased().contains(".m3u8") }
    var boostStats: (peakIn: Float, peakOut: Float) { (boostTap.storage.peakIn, boostTap.storage.peakOut) }
    var volume: Float {
        get { level }
        set {
            level = max(0, min(streamed ? 1 : Boost.maxVolume, newValue))      // AVFoundation doesn't run a tap on HLS audio, so a stream stays at 100%
            player.volume = min(1, level)
            boostTap.storage.gain = level > 1 ? level : 1
            if level > 1 { askTap() }
        }
    }
    /// The tap goes in once, for a volume past 100% or the equalizer, and stays (taking it out would drop the sound a moment).
    private func askTap() {
        guard !boostAsked else { return }
        boostAsked = true
        Task { @MainActor in
            boostMix = await boostTap.mix(for: asset)
            player.currentItem?.audioMix = boostMix
        }
    }
    private var eqObserver: NSObjectProtocol?
    /// Called from init: follows Settings › Audio/Visual › Equalizer.
    private func watchEQ() {
        let apply = { [weak self] in
            guard let self else { return }
            let g = AudioEQ.active
            self.boostTap.storage.eq.set(g)
            if g != nil, !self.streamed { self.askTap() }
        }
        apply()
        eqObserver = NotificationCenter.default.addObserver(forName: AudioEQ.changed, object: nil, queue: .main) { _ in apply() }
    }
    var isMuted: Bool { get { player.isMuted } set { player.isMuted = newValue } }

    /// Highest speed to play at (0 = any): a web stream stalls above 2× in AVPlayer, so it plays at 2× until its file is cached.
    var maxRate: Float = 0 { didSet { if player.rate != 0 { player.rate = capped(wanted) } } }
    private var wanted: Float = 1
    private func capped(_ r: Float) -> Float { maxRate > 0 ? min(r, maxRate) : r }
    func play(rate r: Float) {
        wanted = r
        let rate = capped(r)
        if isSuspended {
            revive()
            player.seek(to: savedTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                DispatchQueue.main.async { self?.player.playImmediately(atRate: rate) }
            }
            return
        }
        if let item = player.currentItem, item.currentTime() >= item.duration - CMTime(value: 1, timescale: 10) {
            player.seek(to: .zero)
        }
        player.playImmediately(atRate: rate)
    }
    func pause() { player.pause() }
    /// Highest height to stream (0 = Auto); AVPlayer moves to it at the next segment.
    var maxHeight = StreamQuality.height { didSet { if let i = player.currentItem { applyQuality(i) } } }
    private func applyQuality(_ item: AVPlayerItem) {
        item.preferredMaximumResolution = maxHeight == 0 ? .zero : CGSize(width: ceil(CGFloat(maxHeight) * 16 / 9), height: CGFloat(maxHeight))
    }
    var isStream: Bool { !asset.url.isFileURL }
    /// The height of the pictures playing now (0 before the first).
    var playingSize: CGSize { player.currentItem?.presentationSize ?? .zero }
    var playingHeight: Int { Int(player.currentItem?.presentationSize.height ?? 0) }
    private var scrubBusy = false, scrubNext: Double?
    /// A drag on the seek bar: the newest position only, one seek at a time, to the nearest picture AVPlayer has at hand
    /// (the exact seek comes at release). Main thread.
    func scrub(to seconds: Double) {
        revive()
        if scrubBusy { scrubNext = seconds; return }
        scrubBusy = true
        let tol = CMTime(seconds: 0.5, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 90000), toleranceBefore: tol, toleranceAfter: tol) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.scrubBusy = false
                if let n = self.scrubNext { self.scrubNext = nil; self.scrub(to: n) }
            }
        }
    }
    func setRate(_ r: Float) { wanted = r; player.defaultRate = capped(r); if player.rate != 0 { player.rate = capped(r) } }
    func seek(to seconds: Double, completion: @escaping (Bool) -> Void) {
        revive()
        scrubNext = nil                                  // an exact seek replaces any drag position still waiting
        let go = { [player] in
            player.seek(to: CMTime(seconds: seconds, preferredTimescale: 90000), toleranceBefore: .zero, toleranceAfter: .zero) { ok in
                DispatchQueue.main.async { completion(ok) }
            }
        }
        // a just-revived item can report a seek as unfinished if it isn't ready yet: seek once it is
        guard let item = player.currentItem, item.status != .readyToPlay else { go(); return }
        var token: NSKeyValueObservation?
        var fired = false
        let fire = { DispatchQueue.main.async { guard !fired else { return }; fired = true; token?.invalidate(); token = nil; go() } }
        token = item.observe(\.status) { item, _ in if item.status != .unknown { fire() } }
        if item.status != .unknown { fire() }          // became ready (or failed) before the observer was in place
    }
    func cancelSeeks() { player.currentItem?.cancelPendingSeeks() }
    func teardown() {
        if !handedOver { player.pause() }
        rateWatch = nil; externalWatch = nil; onExternalChange = nil
        if let o = endObserver { NotificationCenter.default.removeObserver(o); endObserver = nil }
    }
    deinit { [endObserver, outputObserver, eqObserver].compactMap { $0 }.forEach { NotificationCenter.default.removeObserver($0) } }
}

// MARK: - Native (Matroska)

/// Video decoded here into a sample-buffer display layer on a render synchronizer; audio through
/// SyncedAudio (AVAudioEngine), which the synchronizer follows. Speed changes are instant on both.
/// Audio for NativePlayback, from wherever the file keeps it. Used on the player's feed queue only.
protocol AudioSource: AnyObject {
    var format: CMAudioFormatDescription { get }
    /// Start over from just before `seconds` (on the video's timeline).
    func reset(at seconds: Double)
    /// The next buffer to play, or nil at the end.
    func next() -> CMSampleBuffer?
    /// How far decoded audio runs behind the buffers' timestamps (encoder priming, Opus pre-skip), seconds.
    var codecDelay: Double { get }
}

extension AudioSource { var codecDelay: Double { 0 } }

/// An audio source reading a Matroska packet table that a big file (MKVLazy) swaps for the next stretch's, then
/// the whole table's, while it plays: the packet next in line is found again by its offset (same mapping).
protocol MKVPacketHolder: AnyObject {
    func replace(from tables: [Int: MKVFile.Packets])
    /// A stretch is being read: at the end of this one, wait for it (a few seconds at most) instead of ending.
    func expectMore(_ on: Bool)
}

/// The packet tables of one track as `MKVPacketHolder` swaps them; every use under the lock.
final class MKVPacketCursor {
    private let cond = NSCondition()
    private var packets: MKVFile.Packets
    private var expecting = false
    private(set) var nextIndex = 0
    let track: Int
    init(_ mkv: MKVFile, track: Int) { self.track = track; packets = mkv.packets[track] ?? .init() }

    func reset(_ first: (MKVFile.Packets) -> Int) { cond.lock(); nextIndex = max(0, min(packets.count, first(packets))); cond.unlock() }

    /// The next packet, or nil at the end (after waiting for a stretch on its way).
    func next() -> MKVFile.Packet? {
        cond.lock(); defer { cond.unlock() }
        let until = Date().addingTimeInterval(5)
        while nextIndex >= packets.count {
            guard expecting, cond.wait(until: until) else { return nil }
        }
        nextIndex += 1
        return packets[nextIndex - 1]
    }

    func replace(from tables: [Int: MKVFile.Packets]) {
        guard let p = tables[track] else { return }
        cond.lock()
        let off = nextIndex < packets.count ? packets[nextIndex].offset : (packets.last.map { $0.offset + 1 } ?? 0)
        packets = p
        nextIndex = p.first(atOrAfter: off)
        cond.broadcast()
        cond.unlock()
    }

    func expectMore(_ on: Bool) { cond.lock(); expecting = on; cond.broadcast(); cond.unlock() }
}

/// Matroska audio packets straight from the mapped file.
final class MKVAudio: AudioSource, MKVPacketHolder {
    let format: CMAudioFormatDescription
    private let mkv: MKVFile
    private let cursor: MKVPacketCursor
    private let isPCM: Bool
    private let tscale: Double                     // seconds per MKV timestamp unit
    let codecDelay: Double

    init?(_ mkv: MKVFile, track chosen: MKVFile.Track) {
        guard let f = MKVCodecs.audioFormat(chosen) else { return nil }
        self.mkv = mkv
        format = f.0
        isPCM = f.isPCM
        cursor = MKVPacketCursor(mkv, track: chosen.number)
        tscale = Double(mkv.timecodeScale) / 1e9
        // Opus pre-skip: macOS's Opus decoder doesn't drop it (its AC-3, E-AC-3 and MP3 decoders already line up)
        // and AAC's 1024-sample decoder delay, which an MP4 records as trim but Matroska doesn't
        codecDelay = chosen.codecID == "A_OPUS" ? Double(chosen.codecDelay) / 1e9
                   : chosen.codecID.hasPrefix("A_AAC") ? 1024 / max(1, chosen.sampleRate) : 0
    }

    func reset(at seconds: Double) {
        // the first packet at or after `seconds`: after the last one before it (whole timestamp units, rounded up)
        let u = (seconds / tscale).rounded(.up), t = u.isFinite ? Int64(max(0, min(9e18, u))) - 1 : -1   // Int64() of NaN traps
        cursor.reset { pk in pk.first(ptsAbove: t) }
    }

    func next() -> CMSampleBuffer? {
        while let p = cursor.next() {
            if let sb = buffer(p) { return sb }
        }
        return nil
    }

    func replace(from tables: [Int: MKVFile.Packets]) { cursor.replace(from: tables) }
    func expectMore(_ on: Bool) { cursor.expectMore(on) }

    private func buffer(_ p: MKVFile.Packet) -> CMSampleBuffer? {
        guard let block = mappedBlock(mkv.base + Int(p.offset), Int(p.size)) else { return nil }
        let t = CMTime(seconds: Double(p.pts) * tscale, preferredTimescale: 48000)
        var sb: CMSampleBuffer?
        if isPCM {
            guard let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee, asbd.mBytesPerFrame > 0 else { return nil }
            let frames = Int(p.size) / Int(asbd.mBytesPerFrame)
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format,
                                                                 sampleCount: frames, presentationTimeStamp: t,
                                                                 packetDescriptions: nil, sampleBufferOut: &sb)
        } else {
            var pd = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(p.size))
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format,
                                                                 sampleCount: 1, presentationTimeStamp: t,
                                                                 packetDescriptions: &pd, sampleBufferOut: &sb)
        }
        return sb
    }
}

/// MP4/MOV audio decoded to PCM by AVAssetReader (a new reader per seek), which also applies the file's
/// priming and edit lists, so every buffer's time is exact.
final class AssetAudio: AudioSource {
    let format: CMAudioFormatDescription
    private let asset: AVURLAsset
    private let track: AVAssetTrack
    private let shift: CMTime                      // movie time → the video's media timeline (edit lists)
    private let settings: [String: Any]
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?

    init?(asset: AVURLAsset, track: AVAssetTrack, format source: CMAudioFormatDescription, shift: CMTime) {
        guard let d = CMAudioFormatDescriptionGetStreamBasicDescription(source)?.pointee, d.mSampleRate > 0, d.mChannelsPerFrame > 0 else { return nil }
        // interleaved Float32 at the track's own rate and channel count, keeping its channel layout
        var asbd = AudioStreamBasicDescription(mSampleRate: d.mSampleRate, mFormatID: kAudioFormatLinearPCM,
                                               mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                               mBytesPerPacket: 4 * d.mChannelsPerFrame, mFramesPerPacket: 1,
                                               mBytesPerFrame: 4 * d.mChannelsPerFrame, mChannelsPerFrame: d.mChannelsPerFrame,
                                               mBitsPerChannel: 32, mReserved: 0)
        var size = 0
        let layout = CMAudioFormatDescriptionGetChannelLayout(source, sizeOut: &size)
        var f: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: layout != nil ? size : 0, layout: layout,
                                             magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &f) == noErr,
              let f else { return nil }
        var s: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                                AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
                                AVSampleRateKey: d.mSampleRate, AVNumberOfChannelsKey: Int(d.mChannelsPerFrame)]
        if let layout { s[AVChannelLayoutKey] = Data(bytes: layout, count: size) }
        settings = s
        format = f
        self.asset = asset
        self.track = track
        self.shift = shift
    }

    func reset(at seconds: Double) {
        reader?.cancelReading()
        reader = nil; output = nil
        guard let r = try? AVAssetReader(asset: asset) else { return }
        let o = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        o.alwaysCopiesSampleData = false
        guard r.canAdd(o) else { return }
        r.add(o)
        let start = CMTimeSubtract(CMTime(seconds: max(0, seconds), preferredTimescale: 90000), shift)
        r.timeRange = CMTimeRange(start: CMTimeMaximum(.zero, start), end: .positiveInfinity)
        guard r.startReading() else { return }
        reader = r; output = o
    }

    func next() -> CMSampleBuffer? {
        guard let sb = output?.copyNextSampleBuffer() else { return nil }
        guard shift != .zero else { return sb }
        var info = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: max(1, CMSampleBufferGetNumSamples(sb)))
        var n = 0
        guard CMSampleBufferGetSampleTimingInfoArray(sb, entryCount: info.count, arrayToFill: &info, entriesNeededOut: &n) == noErr else { return sb }
        for i in 0..<n { info[i].presentationTimeStamp = CMTimeAdd(info[i].presentationTimeStamp, shift); info[i].decodeTimeStamp = .invalid }
        var out: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sb, sampleTimingEntryCount: n, sampleTimingArray: &info, sampleBufferOut: &out)
        return out ?? sb
    }
}

final class NativePlayback: Playback {
    /// On q only after init: a big Matroska file (MKVLazy) swaps its stretch for the next and then for the whole table.
    private var index: MediaIndex
    private let origin: Int64, timescale: Int32          // the same in every table it swaps in
    private var lazy: MKVLazy?                           // on q: playing from stretches until the whole table comes
    /// Set once at init (read on main): the big file this plays from stretches of, until `useWhole`.
    private(set) var stretches: MKVLazy?
    private var reach: (from: Int64, to: Int64) = (.min, .max)   // on q: presentation times the current table covers
    private var extending = false                        // on q: the next stretch is being read
    private var display = AVSampleBufferDisplayLayer()
    private(set) var isSuspended = false
    private weak var host: CALayer?
    private var sound: SyncedAudio?
    private let sync = AVSampleBufferRenderSynchronizer()
    private let q = DispatchQueue(label: "ffwd.native.feed", qos: .userInitiated)
    private let audioSource: AudioSource?
    private var vNext = 0                          // decode index of next video sample to enqueue
    private var hideBefore: Int64 = .min           // video pts below this are decoded but not shown (exact seek)
    private var gen = 0
    private var flushedGen = -1                    // generation whose renderer flush has completed
    private var endTimer: Timer?
    private(set) var isPlaying = false
    private var rate: Float = 1
    let duration: Double
    var onEnd: (() -> Void)?
    /// The hardware decoder turned down a run of frames (damaged data): it shows nothing more until the next
    /// keyframe, so the player hands the file to FFmpeg, which conceals the damage. Called once, on main.
    var onDamaged: (() -> Void)?
    private var badFrames = 0
    // Video is decoded here rather than inside the display layer, so only a few frames are ever queued
    // (the layer decodes up to a second ahead: ~280 MB of 4K pictures). Everything below is on q.
    private var session: VTDecompressionSession?
    private var outFormat: CMVideoFormatDescription?
    private var inflight = 0                       // handed to the decoder, not out yet (this generation)
    private var queued: [Int64] = []               // pts of pictures the layer holds that aren't on screen yet
    // The decoder can hand B-frames back out of display order, and the layer drops a picture that arrives
    // behind a later one (15% of frames at 4x on H.264). Pictures wait here until nothing earlier is still out.
    private var outstanding: [Int64] = []          // pts of frames handed to the decoder, not out yet
    private var reorder: [(pts: Int64, time: CMTime, image: CVImageBuffer)] = []
    private var pumpPending = false
    private var targetQueuedGen = -1               // generation whose exact-seek target has reached the layer
    private var sessionBroken = false
    private let fps: Double
    /// Constant-rate video stored with coarse timestamps (Matroska's are whole milliseconds: 33, 34, 33…)
    /// gets presentation times on an even grid; at 4x the uneven ones beat against a 120 Hz display.
    private let grid: (first: Int64, step: Double)?

    var layer: CALayer { display }

    init(index: MediaIndex, audio source: AudioSource?) {
        self.index = index
        origin = index.startPTS
        timescale = index.timescale
        duration = index.duration
        audioSource = source
        let n = index.byPTS.count
        let first = index.samples[Int(index.byPTS[0])].pts
        var step = n > 1 ? Double(index.samples[Int(index.byPTS[n - 1])].pts - first) / Double(n - 1) : 0
        // constant rate: every timestamp within a quarter frame of the grid (checked over the first 600)
        let cfr = step > 0 && (0..<min(n, 600)).allSatisfy {
            abs(Double(index.samples[Int(index.byPTS[$0])].pts - first) - Double($0) * step) < step / 4
        }
        // the measured spacing comes from the frames read so far (a big Matroska file: its first 40 s) and is off by a fraction of a
        // microsecond, which adds up: about 20 minutes in, two frames snapped to one place and one was dropped, again and again
        // (issue 10, a 24 fps WEB MKV; 2000 frames in two hours, simulated). A standard rate is used exactly; `show` also never
        // moves a frame more than a quarter frame.
        if cfr, step > 0 {
            let measured = Double(index.timescale) / step
            let rates = [24000.0 / 1001, 24, 25, 30000.0 / 1001, 30, 48000.0 / 1001, 48, 50, 60000.0 / 1001, 60, 100, 120000.0 / 1001, 120, 12.5, 15]
            if let r = rates.first(where: { abs(measured - $0) / $0 < 0.0002 }) { step = Double(index.timescale) / r }
        }
        grid = cfr ? (first, step) : nil
        // an uneven file: the average spacing, not the longest gap (issue 19: one 133 ms gap made a 30 fps MP4 count as 7.5 fps,
        // so only 4 pictures were kept ready and refilled every 0.27 s, and about half reached the screen late)
        fps = step > 0 ? Double(index.timescale) / step : 1 / max(index.frameDuration, 0.001)
        display.videoGravity = .resizeAspect; display.allowHDR()
        sync.addRenderer(display.sampleBufferRenderer)
        sound = source.flatMap { SyncedAudio(source: $0, sync: sync) }
        sync.delaysRateChangeUntilHasSufficientMediaData = false
        start(at: 0)
    }

    /// Which of the file's audio tracks is playing (an index into `mkv.audioTracks`); 0 when there is none.
    private(set) var audioIndex = 0
    /// `stretches`: a big file opened on its first stretch (`index`, `mkv` are that stretch's); others are read as needed.
    convenience init(mkv: MKVFile, index: MediaIndex, audioIndex: Int? = nil, stretches: (MKVLazy, MKVLazy.Stretch)? = nil) {
        let c = MKVCodecs.audioChoice(mkv, index: audioIndex)
        self.init(index: index, audio: c?.0)
        self.audioIndex = c?.1 ?? 0
        if let (lz, s) = stretches {
            self.stretches = lz
            q.sync { lazy = lz; reach = Self.bounds(s) }
        }
    }

    // MARK: big Matroska files (MKVLazy)

    private static func bounds(_ s: MKVLazy.Stretch) -> (Int64, Int64) {
        let i = s.index
        return (s.atStart ? .min : i.samples[Int(i.byPTS[0])].pts, s.atEnd ? .max : i.samples[Int(i.byPTS[i.byPTS.count - 1])].pts)
    }

    private var packetHolder: MKVPacketHolder? { audioSource as? MKVPacketHolder ?? (audioSource as? FFAudio)?.feed as? MKVPacketHolder }

    /// The whole table has been read: play on from it. Video and sound go on from the packet next in line.
    func useWhole(_ whole: MediaIndex, mkv: MKVFile) {
        let tables = mkv.packets                         // taken now: the caller drops them from `mkv` next
        q.async { [self] in
            guard lazy != nil else { return }
            install(whole, tables, reach: (.min, .max))
            lazy = nil
            pump(gen)
        }
    }

    /// On q: file offset of the frame next in line (one past the last when all are fed).
    private var nextOffset: Int64 { vNext < index.samples.count ? index.samples[vNext].offset : (index.samples.last.map { $0.offset + 1 } ?? 0) }

    /// On q: swap in another table, the frame next in line found again by its offset.
    private func install(_ new: MediaIndex, _ tables: [Int: MKVFile.Packets], reach r: (Int64, Int64)) {
        let off = nextOffset
        index = new
        vNext = new.first(atOrAfter: off)
        reach = r
        packetHolder?.replace(from: tables)
    }

    /// On q, before a seek: a time outside the current stretch (or near its end) reads the stretch around it.
    private func cover(_ seconds: Double) {
        guard let lz = lazy else { return }
        let tp = origin &+ Int64((seconds * Double(timescale)).rounded(.down))
        guard tp < reach.from || (reach.to != .max && tp > reach.to &- Int64(timescale) * 3) else { return }
        // only 8 s around the target: over SMB a 60 s stretch is often 100+ MB and the jump waited seconds for it (user report
        // 2026-12-20: "mp4 is almost immediate"); extendIfNeeded then reads the next 60 s in the background as it plays
        if let s = lz.stretch(at: seconds, span: 8) { install(s.index, s.mkv.packets, reach: Self.bounds(s)) }
    }

    /// On q, from pump: when what's next is within 20 s of the stretch's end, read the next stretch in the background.
    private func extendIfNeeded() {
        guard let lz = lazy, !extending, reach.to != .max else { return }
        let ahead = vNext < index.samples.count ? index.samples[vNext].pts : reach.to
        guard ahead > reach.to &- Int64(timescale) * 20 else { return }
        extending = true
        let holder = packetHolder
        holder?.expectMore(true)
        let at = Double(ahead &- origin) / Double(timescale)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let s = lz.stretch(at: at)
            self?.q.async {
                guard let self else { return }
                self.extending = false
                defer { holder?.expectMore(false) }
                guard let s, self.lazy === lz else { return }
                // still the right stretch (a seek may have moved on meanwhile): it must hold what is next in line
                let off = self.nextOffset
                guard let f = s.index.samples.first, let l = s.index.samples.last, f.offset <= off, s.atEnd || off <= l.offset else { return }
                self.install(s.index, s.mkv.packets, reach: Self.bounds(s))
                self.pump(self.gen)
            }
        }
    }

    /// A plain MP4/MOV (one video track, at most one audio track, no embedded subtitles, no rotation, SDR)
    /// plays here too; anything fancier stays with AVPlayer. `defaults write com.amplifyinteractions.ffwd avplayer -bool YES`
    /// sends everything to AVPlayer.
    /// Names for the Audio Track menu when the file has more than one (set by `make`).
    private(set) var audioNames: [String] = []

    /// `audioIndex`: the audio track to play (a reopen for another track); nil picks the first one the file has switched on.
    static func make(asset: AVURLAsset, audioIndex want: Int? = nil) async -> (NativePlayback, MediaIndex)? {
        guard !UserDefaults.standard.bool(forKey: "avplayer"),
              let videos = try? await asset.loadTracks(withMediaType: .video), videos.count == 1, let v = videos.first,
              let audios = try? await asset.loadTracks(withMediaType: .audio),
              (try? await asset.loadMediaSelectionGroup(for: .legible))?.embeddedCaptions.isEmpty ?? true,
              let transform = try? await v.load(.preferredTransform), transform.isIdentity,
              let _ = try? await v.load(.formatDescriptions).first
        else { return nil }
        // PQ and HLG play here too since the display layers allow HDR (allowHDR): measured equal to AVPlayer's picture
        var source: AudioSource?
        var names: [String] = [], choice = 0
        if !audios.isEmpty {
            let ok: [AudioFormatID] = [kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2, kAudioFormatAppleLossless,
                                       kAudioFormatAC3, kAudioFormatEnhancedAC3, kAudioFormatMPEGLayer3, kAudioFormatOpus,
                                       kAudioFormatFLAC, kAudioFormatLinearPCM]
            // several audio tracks (since 2026-12-09; AVPlayer took these before and dropped the sound on a speed change): every
            // one must be a kind decoded here, or the menu would offer a track that can't play
            var fmts: [CMAudioFormatDescription] = []
            for t in audios {
                guard let f = try? await t.load(.formatDescriptions).first, ok.contains(CMFormatDescriptionGetMediaSubType(f)) else { return nil }
                fmts.append(f)
            }
            if let w = want, audios.indices.contains(w) { choice = w }
            else { for (i, t) in audios.enumerated() where (try? await t.load(.isEnabled)) == true { choice = i; break } }
            if audios.count > 1 {
                for (i, t) in audios.enumerated() {
                    let title = (try? await AVMetadataItem.metadataItems(from: t.load(.commonMetadata), filteredByIdentifier: .commonIdentifierTitle).first?.load(.stringValue)) ?? nil
                    let tag = (try? await t.load(.extendedLanguageTag)) ?? nil, code = (try? await t.load(.languageCode)) ?? nil
                    let lang = tag ?? code ?? ""
                    let ch = CMAudioFormatDescriptionGetStreamBasicDescription(fmts[i])?.pointee.mChannelsPerFrame ?? 0
                    names.append(TrackName.make(i + 1, title: title, language: MediaInfo.language(lang), codec: MediaInfo.audioCodec(fmts[i]), channels: Int(ch)))
                }
            }
            // audio comes out on the movie timeline; the video index is on the track's own timeline
            let seg = (try? await v.load(.segments))?.first { !$0.isEmpty }
            let shift = seg.map { CMTimeSubtract($0.timeMapping.source.start, $0.timeMapping.target.start) } ?? .zero
            guard let src = AssetAudio(asset: asset, track: audios[choice], format: fmts[choice], shift: shift) else { return nil }
            source = src
        }
        guard let idx = await MediaIndex(asset: asset), ScrubEngine.canDecode(idx) else { return nil }
        let p = NativePlayback(index: idx, audio: source)
        p.audioNames = names; p.audioIndex = choice
        return (p, idx)
    }

    var currentSeconds: Double { max(0, sync.currentTime().seconds - Double(origin) / Double(timescale)) }
    var usesFFmpegAudio: Bool { audioSource is FFAudio }
    var supportsAudioDelay: Bool { sound != nil }
    func setAudioDelay(_ d: Double) { sound?.setDelay(d, at: sync.currentTime().seconds, playing: isPlaying, rate: rate) }
    private var level: (volume: Float, muted: Bool) = (1, false)       // kept when there's no audio
    var volume: Float { get { sound?.volume ?? level.volume } set { level.volume = newValue; sound?.volume = newValue } }
    var isMuted: Bool { get { sound?.isMuted ?? level.muted } set { level.muted = newValue; sound?.isMuted = newValue } }

    func suspend() {
        guard !isSuspended else { return }
        pause()
        q.sync { gen &+= 1 }
        display.sampleBufferRenderer.stopRequestingMediaData()
        display.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        q.sync { dropSession() }
        sync.removeRenderer(display.sampleBufferRenderer, at: sync.currentTime(), completionHandler: nil)
        // a display layer keeps its decoder (and its frame pool) until the layer itself goes away
        host = display.superlayer
        let frame = display.frame
        display.removeFromSuperlayer()
        display = AVSampleBufferDisplayLayer()
        display.videoGravity = .resizeAspect; display.allowHDR()
        display.frame = frame
        isSuspended = true
    }

    private func revive() {
        guard isSuspended else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        host?.insertSublayer(display, at: 0)
        CATransaction.commit()
        sync.addRenderer(display.sampleBufferRenderer)
        isSuspended = false
    }

    func play(rate r: Float) {
        if isSuspended {
            let t = currentSeconds
            revive()
            start(at: t) { [weak self] _ in self?.play(rate: r) }
            return
        }
        rate = r
        let atEnd = currentSeconds >= duration - 0.05
        isPlaying = true
        startEndWatch()
        // from the end: back to the start, and that seek starts the clock and the sound once its picture is up
        if atEnd { seek(to: 0) { _ in }; return }
        // on q, so after any reset queued by a seek (which stops the clock): started here on main, a silent
        // video's clock was stopped again by that reset and stayed at rate 0 while "playing"
        q.async { [self] in
            if let sound { sound.playNow(rate: r) } else if isPlaying { sync.setRate(r, time: sync.currentTime()) }
            pump(gen)
        }
    }

    func pause() {
        isPlaying = false
        sync.rate = 0
        sound?.pause()
        endTimer?.invalidate()
    }

    func setRate(_ r: Float) {
        rate = r
        if let sound { sound.setRate(r, playing: isPlaying) } else if isPlaying { sync.rate = r }
        q.async { [self] in pump(gen) }
    }

    func cancelSeeks() { q.async { self.gen &+= 1 } }

    func seek(to seconds: Double, completion: @escaping (Bool) -> Void) {
        revive()
        let wasPlaying = isPlaying
        sync.rate = 0
        start(at: seconds) { [weak self] ok in
            guard let self else { return }
            if wasPlaying && self.isPlaying {
                if let s = self.sound { self.q.async { s.seekLanded(rate: self.rate) } }
                else { self.sync.setRate(self.rate, time: self.sync.currentTime()) }
            }
            completion(ok)
        }
    }

    func teardown() {
        pause()
        stretches?.stop.value = true
        q.sync { gen &+= 1; dropSession(); lazy = nil; packetHolder?.expectMore(false) }
        display.sampleBufferRenderer.stopRequestingMediaData()
        sound?.stop()
    }

    // MARK: feeding

    private func pts(_ p: Int64) -> CMTime { CMTime(value: p, timescale: timescale) }

    /// Flush both renderers and restart feeding from the keyframe before `seconds`; frames before the
    /// target are decoded but never shown, so the first picture is the exact one.
    private func start(at seconds: Double, completion: ((Bool) -> Void)? = nil) {
        let seconds = min(max(0, seconds), duration)
        q.async { [self] in
            cover(seconds)
            let d = index.frame(at: seconds)
            let targetPTS = index.samples[d].pts
            let start = index.gopStart(for: d)
            gen &+= 1
            let g = gen
            display.sampleBufferRenderer.stopRequestingMediaData()
            // The hand-off back from the scrub layer waits for this flush to land, then for a picture:
            // displayedPixelBuffer() hands out a new object each call, so comparing identities proves nothing.
            flushedGen = -1
            display.sampleBufferRenderer.flush(removingDisplayedImage: true) { [weak self] in
                self?.q.async { self?.flushedGen = g }
            }
            sync.setRate(0, time: pts(targetPTS))
            vNext = start
            hideBefore = targetPTS
            inflight = 0
            queued = []
            outstanding = []
            reorder = []
            pumpPending = false
            if sessionBroken { dropSession() }
            // audio waits (paused) at the exact target until play resumes
            sound?.pause()
            sound?.reset(at: Double(targetPTS) / Double(timescale))
            pump(g)
            if let completion { waitForPicture(g, deadline: CACurrentMediaTime() + 2, completion) }
        }
    }

    private func waitForPicture(_ g: Int, deadline: Double, _ completion: @escaping (Bool) -> Void) {
        guard g == gen else { DispatchQueue.main.async { completion(false) }; return }
        let shown: Bool
        if #available(macOS 14.4, *) {
            // the target itself must have been queued: right after a flush the layer can still hand out the old picture
            shown = flushedGen == g && targetQueuedGen == g && display.sampleBufferRenderer.displayedPixelBuffer() != nil
        }
        else { shown = targetQueuedGen == g && CACurrentMediaTime() > deadline - 1.85 }
        if shown || CACurrentMediaTime() > deadline {
            DispatchQueue.main.async { completion(true) }
            return
        }
        q.asyncAfter(deadline: .now() + 0.004) { [weak self] in self?.waitForPicture(g, deadline: deadline, completion) }
    }

    /// How many pictures to keep decoded ahead: ~0.1 s of video at the current speed, at least 4.
    private var lead: Int { max(4, Int((0.1 * Double(max(rate, 1)) * fps).rounded(.up))) }

    private func dropSession() {
        if let s = session { VTDecompressionSessionInvalidate(s) }
        session = nil
        sessionBroken = false
    }

    /// Keep `lead` pictures decoded ahead of the clock. Frames before an exact-seek target are decoded for
    /// their references only (and skipped entirely when nothing references them).
    private func pump(_ g: Int, timer: Bool = false) {
        if timer { pumpPending = false }
        guard g == gen, !isSuspended else { return }
        if session == nil { session = index.makeSession(realTime: true) }
        guard let s = session else { return }
        let now = Int64((sync.currentTime().seconds * Double(index.timescale)).rounded(.down))
        queued.removeAll { $0 <= now }
        while vNext < index.samples.count && queued.count + reorder.count + inflight < lead {
            let d = vNext
            let smp = index.samples[d]
            vNext += 1
            if smp.pts < hideBefore && index.isDroppable(d) { continue }
            guard let sb = index.sampleBuffer(d) else { continue }
            inflight += 1
            let fed = smp.pts
            outstanding.append(fed)
            let st = VTDecompressionSessionDecodeFrame(s, sampleBuffer: sb, flags: [._EnableAsynchronousDecompression],
                                                       infoFlagsOut: nil) { [weak self] status, _, image, t, _ in
                self?.q.async { self?.decoded(g, fed, status, image, t) }
            }
            if st != noErr { inflight -= 1; sessionBroken = true; outstanding.removeLast(); Trace.log("submit error \(st) at \(fed)") }
        }
        if vNext >= index.samples.count && reach.to == .max { VTDecompressionSessionFinishDelayedFrames(s) }
        extendIfNeeded()
        // playing: come back once about half the queue has been shown
        // playing, not only while the clock runs (it starts once the sound is heard, see FFPlayback.pump)
        if (sync.rate > 0 || isPlaying) && !pumpPending && vNext < index.samples.count {
            pumpPending = true
            let wait = Double(max(1, lead / 2)) / fps / Double(max(sync.rate, rate, 0.25))
            q.asyncAfter(deadline: .now() + wait) { [weak self] in self?.pump(g, timer: true) }
        }
    }

    private func decoded(_ g: Int, _ fed: Int64, _ status: OSStatus, _ image: CVImageBuffer?, _ t: CMTime) {
        guard g == gen else { return }
        inflight = max(0, inflight - 1)
        if let i = outstanding.firstIndex(of: fed) { outstanding.remove(at: i) }
        if status != noErr {
            sessionBroken = true
            Trace.log("decode error \(status) at \(fed)")
            // frames before a seek target can fail for want of references (open-GOP leading pictures): not damage
            if fed >= hideBefore { badFrames += 1 }
            if badFrames == 3, let f = onDamaged { DispatchQueue.main.async(execute: f) }
        }
        if status == noErr { badFrames = 0 }               // a run of failures is damage; one bad frame now and then isn't
        if status == noErr, let image, fed >= hideBefore {
            let at = reorder.firstIndex { $0.pts > fed } ?? reorder.count
            reorder.insert((fed, t, image), at: at)
        }
        // release, in display order, every picture nothing still in the decoder (or about to go in: B-frames
        // follow the frame they show before, within a few frames) can come before
        var floor = outstanding.min() ?? .max
        for d in vNext..<min(vNext + 16, index.samples.count) { floor = min(floor, index.samples[d].pts) }
        while let first = reorder.first, first.pts < floor {
            reorder.removeFirst()
            show(first.image, at: first.time, pts: first.pts, g)
        }
        // every output frees a slot: refill now (frames before a seek target decode back to back,
        // not at the playback pace)
        pump(g)
    }

    private let vivid = VividRenderer()
    /// Ambient mode's copy of the pictures (set by the player; cheap while ambient mode is off).
    var ambientTap: AmbientTap?
    private var lastShown: CMTime?
    private func show(_ image: CVImageBuffer, at t: CMTime, pts p: Int64, _ g: Int) {
        let image = vivid.process(image)                  // Vivid HDR: tone-mapped here, on q (a no-op otherwise)
        ambientTap?.offer(image)
        if outFormat == nil || !CMVideoFormatDescriptionMatchesImageBuffer(outFormat!, imageBuffer: image) {
            var f: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image, formatDescriptionOut: &f)
            outFormat = f
        }
        var t = t
        if let g = grid {
            let k = (Double(p - g.first) / g.step).rounded(), on = Double(g.first) + k * g.step
            if abs(on - Double(p)) < g.step / 4 { t = CMTime(seconds: on / Double(index.timescale), preferredTimescale: 1_000_000) }
        }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(max(1, fps.rounded()))),
                                        presentationTimeStamp: t, decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        if let f = outFormat {
            CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image, formatDescription: f,
                                                     sampleTiming: &timing, sampleBufferOut: &sb)
        }
        guard let sb else { return }
        if sync.rate > 0, CMTimeCompare(t, sync.currentTime()) < 0 { Trace.log("late \(p)"); FrameStats.note(late: true) } else { FrameStats.note(late: false) }
        if let l = queued.last, p <= l { Trace.log("ooo \(p) after \(l)") }
        if Trace.fh != nil, let g = grid, let lt = lastShown, CMTimeCompare(t, lt) > 0 || abs((t - lt).seconds) < 0.001, abs((t - lt).seconds) < 0.5 * g.step / Double(index.timescale) || (t - lt).seconds > 1.5 * g.step / Double(index.timescale) { Trace.log("grid uneven \(p) \((t - lt).seconds)") }
        lastShown = t
        display.sampleBufferRenderer.enqueue(sb)
        queued.append(p)
        targetQueuedGen = g
    }

    private func startEndWatch() {
        endTimer = endWatch(replacing: endTimer, end: { $0.duration }, steer: { $0.sound?.steer(rate: $0.rate) })
    }
}

extension AVMediaSelectionGroup {
    /// The caption tracks stored in the file. macOS adds an automatic "Transcribed" option (no media subtype) to every
    /// asset; counting it sent every file to AVPlayer, whose speed change stalls sound and picture for ~130 ms.
    /// AVFoundation adds a forced-only copy of each MP4 text track ("… Forced"): it shows only the lines marked forced,
    /// usually none, and AVPlayer picks it by itself, so built-in MP4 subtitles looked missing (a user, 2026-12-20). Left out.
    var embeddedCaptions: [AVMediaSelectionOption] { options.filter { !$0.mediaSubTypes.isEmpty && !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) } }
}

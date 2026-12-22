import AppKit
import AVFoundation
import VideoToolbox

/// HandBrake's command-line tool, the user's own (never bundled: x265 is GPL): found at the Homebrew paths, as yt-dlp is.
/// File › Save Video As… offers it for H.265 files smaller than the Mac's own encoder makes at the same quality.
enum HandBrake {
    /// A harness points this at a stand-in.
    static var executableOverride: String?
    static var executable: String? {
        if let o = executableOverride { return FileManager.default.isExecutableFile(atPath: o) ? o : nil }
        return ["/opt/homebrew/bin/HandBrakeCLI", "/usr/local/bin/HandBrakeCLI", NSHomeDirectory() + "/.local/bin/HandBrakeCLI"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    static let presets = ["ultrafast", "superfast", "veryfast", "faster", "fast", "medium", "slow", "slower", "veryslow"]
    /// The owner's own workflow (2026-12-13), which is the default: x265 at constant quality 22, no cropping, the first sound
    /// track copied as it is, MP4. A speed other than x265's own (medium) and a largest height are added only when chosen.
    static func arguments(from src: URL, to out: URL, quality: Double, preset: String, maxHeight: Int) -> [String] {
        var a = ["-i", src.path, "-o", out.path, "-f", "av_mp4", "--crop", "0:0:0:0", "-e", "x265", "-q", String(format: "%g", quality), "-a", "1", "-E", "copy"]
        if preset != "medium", presets.contains(preset) { a += ["--encoder-preset", preset] }
        if maxHeight > 0 { a += ["--maxHeight", "\(maxHeight)"] }
        return a
    }
    /// "Encoding: task 1 of 1, 12.34 % (…": the share done, 0…1.
    static func progress(in line: String) -> Double? {
        guard let r = line.range(of: #"([0-9]+(\.[0-9]+)?) %"#, options: .regularExpression) else { return nil }
        return Double(line[r].dropLast(2)).map { min(1, max(0, $0 / 100)) }
    }
}

/// What Save Video As… makes, remembered between saves.
enum ConvertPrefs {
    enum Kind: Int {
        case original, fast, handBrake, h264, m4a, mp3              // the numbers are saved: new ones go at the end
        var isSound: Bool { self == .m4a || self == .mp3 }
        /// The Mac's own video encoder makes it.
        var isMac: Bool { self == .fast || self == .h264 }
        /// The new file's extension, `source` being the video's own.
        func ext(_ source: String) -> String { self == .original ? source : self == .m4a ? "m4a" : self == .mp3 ? "mp3" : "mp4" }
        /// Added to a name beside the user's own file, so it can't be taken for the original.
        var suffix: String { self == .original ? " copy" : self == .h264 ? "-h264" : isSound ? "" : "-h265" }
    }
    private static let ud = UserDefaults.standard
    static var kind: Kind {
        get { Kind(rawValue: ud.integer(forKey: "saveVideoFormat")) ?? .original }
        set { ud.set(newValue.rawValue, forKey: "saveVideoFormat") }
    }
    /// x265 constant quality: 0…51, lower is better and larger; 22 as in the owner's workflow.
    static var handBrakeQuality: Double {
        get { (ud.object(forKey: "saveVideoHandBrakeQuality") as? Double).map { min(51, max(0, $0)) } ?? 22 }
        set { ud.set(min(51, max(0, newValue)), forKey: "saveVideoHandBrakeQuality") }
    }
    static var handBrakePreset: String {
        get { ud.string(forKey: "saveVideoHandBrakePreset").flatMap { HandBrake.presets.contains($0) ? $0 : nil } ?? "medium" }
        set { ud.set(newValue, forKey: "saveVideoHandBrakePreset") }
    }
    /// The Mac's encoder: 1…100, higher is better and larger.
    static var fastQuality: Int {
        get { (ud.object(forKey: "saveVideoFastQuality") as? Int).map { min(100, max(1, $0)) } ?? 68 }
        set { ud.set(min(100, max(1, newValue)), forKey: "saveVideoFastQuality") }
    }
    /// Sound only, in kbit/s for the whole track; for M4A also 0: AAC goes in as it is (any other sound at `soundRate`).
    static let soundRates = [32, 48, 64, 96, 128, 192, 256, 320], soundRate = 192
    static func soundRate(_ k: Kind) -> Int {
        let r = ud.object(forKey: k == .mp3 ? "saveVideoMP3Rate" : "saveVideoM4ARate") as? Int
        return r.flatMap { soundRates.contains($0) || ($0 == 0 && k == .m4a) ? $0 : nil } ?? (k == .m4a ? 0 : soundRate)
    }
    static func setSoundRate(_ r: Int, _ k: Kind) { ud.set(r, forKey: k == .mp3 ? "saveVideoMP3Rate" : "saveVideoM4ARate") }
    /// 0 = the video's own size.
    static let heights = [0, 2160, 1080, 720, 480]
    static var maxHeight: Int {
        get { let h = ud.integer(forKey: "saveVideoMaxHeight"); return heights.contains(h) ? h : 0 }
        set { ud.set(newValue, forKey: "saveVideoMaxHeight") }
    }
}

/// One conversion: written beside the destination under a hidden name and renamed when whole, so a failed or cancelled one
/// never leaves a half file under the chosen name.
final class ConvertJob {
    struct Options { var kind: ConvertPrefs.Kind; var handBrakeQuality: Double; var handBrakePreset: String; var fastQuality: Int; var maxHeight: Int
        /// Sound only: the track to take from a file with several, as the player counts them (nil: its only or best one).
        var audioIndex: Int? = nil
        /// Sound only: `ConvertPrefs.soundRate(_:)`.
        var soundRate = 0
        static var saved: Options { Options(kind: ConvertPrefs.kind, handBrakeQuality: ConvertPrefs.handBrakeQuality, handBrakePreset: ConvertPrefs.handBrakePreset, fastQuality: ConvertPrefs.fastQuality, maxHeight: ConvertPrefs.maxHeight, soundRate: ConvertPrefs.soundRate(ConvertPrefs.kind)) }
    }
    enum Failure: LocalizedError {
        case noHandBrake, handBrake(Int32, String), noVideo, noSound, cancelled, writer(String)
        var errorDescription: String? {
            switch self {
            case .noHandBrake: return L("HandBrake isn't installed. Settings › Add-ons can install it.")
            case .handBrake(let code, let tail): return String(format: L("HandBrake stopped with an error (%d)."), code) + (tail.isEmpty ? "" : "\n\n" + tail)
            case .noVideo: return L("This file has no video the Mac's own encoder can read. HandBrake can convert it.")
            case .noSound: return L("This video has no sound to save.")
            case .cancelled: return L("Cancelled")
            case .writer(let s): return s
            }
        }
    }
    let source: URL, destination: URL, options: Options
    fileprivate let temp: URL
    fileprivate let lock = NSLock()                          // guards the three below: Cancel comes from the main thread mid-start
    fileprivate var stop = false, process: Process?, reader: AVAssetReader?
    private var placing = false             // the finished file is being moved into place (under `lock`)
    private static let running = Locked([ConvertJob]())

    init(source: URL, destination: URL, options: Options) {
        self.source = source; self.destination = destination; self.options = options
        temp = destination.deletingLastPathComponent().appendingPathComponent(".ffwd-\(UUID().uuidString).\(options.kind.ext("mp4"))")
    }
    /// Stops every conversion (FFWD is quitting): no encoder is left running, no half file is left behind.
    /// The temp files go here, not in start()'s later cleanup, which the quit would outrun.
    static func cancelAll() {
        let jobs = running.value
        jobs.forEach { $0.cancel() }
        let ps = jobs.compactMap { j in j.lock.withLock { j.process } }
        for _ in 0..<40 where ps.contains(where: \.isRunning) { usleep(25_000) }   // up to 1 s in all for the encoders to exit, so none recreates its file
        for j in jobs where !j.lock.withLock({ j.placing }) { try? FileManager.default.removeItem(at: j.temp) }   // one already moving its finished file into place keeps it
    }
    static var anyRunning: Bool { !running.value.isEmpty }

    func cancel() {
        let (p, r) = lock.withLock { stop = true; return (process, reader) }
        if let p, p.isRunning { p.terminate() }
        r?.cancelReading()
    }
    fileprivate var cancelled: Bool { lock.withLock { stop } }

    /// `progress` (0…1) and `done` come on the main thread.
    func start(progress: @escaping (Double) -> Void, done: @escaping (Error?) -> Void) {
        var all = Self.running.value; all.append(self); Self.running.value = all
        TempFiles.note(temp)
        // the encoder reports for every frame: the window hears of a rise of 0.2 % or a tenth of a second, and always of the end
        let gate = NSLock(), last = Locked((p: -1.0, t: 0.0))
        let report: (Double) -> Void = { p in
            let now = ProcessInfo.processInfo.systemUptime
            let send: Bool = gate.withLock {
                let l = last.value
                guard p >= 1 || p - l.p >= 0.002 || now - l.t >= 0.1 else { return false }
                last.value = (p, now); return true
            }
            if send { DispatchQueue.main.async { progress(p) } }
        }
        Task.detached(priority: .userInitiated) { [self] in
            var failure: Error?
            do {
                if options.kind == .handBrake { try await runHandBrake(report) }
                else if options.kind.isSound { try await runSound(report) }
                else { try await runFast(report) }
                if lock.withLock({ if stop { return true }; placing = true; return false }) { throw Failure.cancelled }   // from here quitting leaves the file alone
                let fm = FileManager.default
                if fm.fileExists(atPath: destination.path) { _ = try fm.replaceItemAt(destination, withItemAt: temp) } else { try fm.moveItem(at: temp, to: destination) }
            } catch { failure = cancelled ? Failure.cancelled : error }
            try? FileManager.default.removeItem(at: temp); TempFiles.done(temp)
            var left = Self.running.value; left.removeAll { $0 === self }; Self.running.value = left
            let f = failure
            await MainActor.run { done(f) }
        }
    }

    // MARK: HandBrake

    private func runHandBrake(_ progress: @escaping (Double) -> Void) async throws {
        guard let exe = HandBrake.executable else { throw Failure.noHandBrake }
        let p = Process(); p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = HandBrake.arguments(from: source, to: temp, quality: options.handBrakeQuality, preset: options.handBrakePreset, maxHeight: options.maxHeight)
        let out = Pipe(), err = Pipe(); p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
        let tail = Locked("")
        // chunks can end mid-line (or mid-character): only complete \r / \n-ended lines are read, and the bar never goes back
        let pending = Locked(Data()), best = Locked(0.0)
        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            var buf = pending.value; buf.append(d)
            guard let cut = buf.lastIndex(where: { $0 == 0x0D || $0 == 0x0A }) else { pending.value = buf.suffix(4096); return }
            let whole = buf[buf.startIndex...cut]; pending.value = Data(buf[buf.index(after: cut)...].suffix(4096))
            let lines = String(decoding: whole, as: UTF8.self).split(whereSeparator: { $0 == "\r" || $0 == "\n" })
            if let v = lines.reversed().lazy.compactMap({ HandBrake.progress(in: String($0)) }).first, v > best.value { best.value = v; progress(v) }
        }
        // HandBrake's log goes to stderr: it must be read or the pipe fills and the encoder waits; the end of it explains a failure
        err.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            tail.value = String((tail.value + String(decoding: d, as: UTF8.self)).suffix(600))
        }
        defer { out.fileHandleForReading.readabilityHandler = nil; err.fileHandleForReading.readabilityHandler = nil }   // also when the launch throws
        let code: Int32 = try await withCheckedThrowingContinuation { cont in
            p.terminationHandler = { cont.resume(returning: $0.terminationStatus) }
            if self.cancelled { out.fileHandleForReading.readabilityHandler = nil; err.fileHandleForReading.readabilityHandler = nil; cont.resume(throwing: Failure.cancelled); return }   // quit or cancel came first: no encoder is started
            do { try p.run() } catch {
                out.fileHandleForReading.readabilityHandler = nil; err.fileHandleForReading.readabilityHandler = nil   // before the pipes go: a handler must not read a closed one
                cont.resume(throwing: error); return
            }
            if self.lock.withLock({ self.process = p; return self.stop }) { p.terminate() }
        }
        // what HandBrake wrote last is still in the pipe when it exits, and on a failure those lines are the reason: read
        // to the end before the message is made (our own write end is closed first, or the read would wait for ever)
        err.fileHandleForReading.readabilityHandler = nil
        try? err.fileHandleForWriting.close()
        if code != 0, let d = try? err.fileHandleForReading.readToEnd(), !d.isEmpty { tail.value = String((tail.value + String(decoding: d, as: UTF8.self)).suffix(600)) }
        if cancelled { throw Failure.cancelled }
        guard code == 0, FileManager.default.fileExists(atPath: temp.path) else { throw Failure.handBrake(code, tail.value.split(separator: "\n").suffix(4).joined(separator: "\n")) }
        progress(1)
    }

    // MARK: the Mac's own encoder

    /// H.265 or H.264 through VideoToolbox's hardware encoder at a constant quality; the first sound track is copied when it is AAC,
    /// else made AAC. HDR video stays 10-bit with its colour tags in H.265; H.264 is for players that know no HDR, so there
    /// macOS maps it to standard colour first.
    private func runFast(_ progress: @escaping (Double) -> Void) async throws {
        let asset = AVURLAsset(url: source)
        guard let vt = (try? await asset.loadTracks(withMediaType: .video))?.first else { throw Failure.noVideo }   // AVFoundation's own error here says nothing useful
        let natural = try await vt.load(.naturalSize), tf = try await vt.load(.preferredTransform), total = try await asset.load(.duration).seconds
        let fd = try await vt.load(.formatDescriptions).first
        guard natural.width >= 2, natural.height >= 2 else { throw Failure.noVideo }
        // the height as shown (a turned phone video's width): the limit is on that
        let shown = natural.applying(tf), shownH = abs(shown.height)
        let avc = options.kind == .h264
        var scale = options.maxHeight > 0 && shownH > CGFloat(options.maxHeight) ? CGFloat(options.maxHeight) / shownH : 1
        if avc { scale = min(scale, 4096 / max(natural.width, natural.height)) }       // the widest H.264 players and the encoder take
        let w = max(2, Int((natural.width * scale / 2).rounded()) * 2), h = max(2, Int((natural.height * scale / 2).rounded()) * 2)
        func ext(_ k: CFString) -> String? { fd.flatMap { CMFormatDescriptionGetExtension($0, extensionKey: k) as? String } }
        let transfer = ext(kCMFormatDescriptionExtension_TransferFunction), primaries = ext(kCMFormatDescriptionExtension_ColorPrimaries), matrix = ext(kCMFormatDescriptionExtension_YCbCrMatrix)
        let depth = fd.flatMap { CMFormatDescriptionGetExtension($0, extensionKey: kCMFormatDescriptionExtension_BitsPerComponent) as? Int } ?? 8
        let hdr = transfer == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String) || transfer == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
        let ten = !avc && (hdr || depth > 8)

        let reader = try AVAssetReader(asset: asset)
        let pixels = [kCVPixelBufferPixelFormatTypeKey as String: ten ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        let vout: AVAssetReaderOutput, mapped = avc && hdr
        if mapped {                                                // a composition in standard colour: macOS tone-maps into it, and turns the picture upright
            let c = try await AVMutableVideoComposition.videoComposition(withPropertiesOf: asset)
            c.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2; c.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2; c.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
            let o = AVAssetReaderVideoCompositionOutput(videoTracks: [vt], videoSettings: pixels); o.videoComposition = c
            vout = o
        } else { vout = AVAssetReaderTrackOutput(track: vt, outputSettings: pixels) }
        vout.alwaysCopiesSampleData = false
        guard reader.canAdd(vout) else { throw Failure.noVideo }
        reader.add(vout)
        let writer = try AVAssetWriter(outputURL: temp, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        var comp: [String: Any] = [AVVideoQualityKey: Double(options.fastQuality) / 100]
        if ten { comp[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String }
        if avc { comp[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        let turned = mapped && abs(tf.b) > 0.5                     // the composition's picture is already upright
        var vs: [String: Any] = [AVVideoCodecKey: avc ? AVVideoCodecType.h264 : .hevc, AVVideoWidthKey: turned ? h : w, AVVideoHeightKey: turned ? w : h, AVVideoCompressionPropertiesKey: comp]
        if mapped {
            vs[AVVideoColorPropertiesKey] = [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
        } else if let primaries, let transfer, let matrix {
            vs[AVVideoColorPropertiesKey] = [AVVideoColorPrimariesKey: primaries, AVVideoTransferFunctionKey: transfer, AVVideoYCbCrMatrixKey: matrix]
        }
        guard writer.canApply(outputSettings: vs, forMediaType: .video) else { throw Failure.writer(avc ? L("This Mac's encoder can't make H.264 from this video.") : L("This Mac's encoder can't make H.265 from this video.")) }
        let vin = AVAssetWriterInput(mediaType: .video, outputSettings: vs)
        vin.transform = mapped ? .identity : tf; vin.expectsMediaDataInRealTime = false
        writer.add(vin)

        var pairs: [(AVAssetReaderOutput, AVAssetWriterInput, Bool)] = [(vout, vin, true)]
        if let at = try await asset.loadTracks(withMediaType: .audio).first, let afd = try await at.load(.formatDescriptions).first,
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(afd)?.pointee {
            let copy = asbd.mFormatID == kAudioFormatMPEG4AAC
            let aout = AVAssetReaderTrackOutput(track: at, outputSettings: copy ? nil : [AVFormatIDKey: kAudioFormatLinearPCM])
            aout.alwaysCopiesSampleData = false
            let ch = min(2, max(1, Int(asbd.mChannelsPerFrame))), rate = asbd.mSampleRate >= 44100 && asbd.mSampleRate <= 48000 ? asbd.mSampleRate : 48000
            let settings: [String: Any]? = copy ? nil : [AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: ch, AVSampleRateKey: rate, AVEncoderBitRateKey: ch == 1 ? 96_000 : 160_000]
            let ain = AVAssetWriterInput(mediaType: .audio, outputSettings: settings, sourceFormatHint: copy ? afd : nil)
            ain.expectsMediaDataInRealTime = false
            if reader.canAdd(aout), writer.canAdd(ain) { reader.add(aout); writer.add(ain); pairs.append((aout, ain, false)) }
        }
        if lock.withLock({ self.reader = reader; return stop }) { throw Failure.cancelled }
        guard reader.startReading() else { throw reader.error ?? Failure.noVideo }
        guard writer.startWriting() else { throw writer.error ?? Failure.writer(L("Couldn't start writing the file.")) }
        writer.startSession(atSourceTime: .zero)

        await withTaskGroup(of: Void.self) { group in
            for (i, (output, input, isVideo)) in pairs.enumerated() {
                group.addTask { [self] in
                    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                        var finished = false
                        input.requestMediaDataWhenReady(on: DispatchQueue(label: "ffwd.convert.\(i)")) {
                            while input.isReadyForMoreMediaData, !finished {
                                if !self.cancelled, reader.status == .reading, let b = output.copyNextSampleBuffer() {
                                    if !input.append(b) { reader.cancelReading() }
                                    else if isVideo, total > 0 { progress(min(0.99, max(0, CMSampleBufferGetPresentationTimeStamp(b).seconds / total))) }
                                } else { finished = true; input.markAsFinished(); cont.resume() }
                            }
                        }
                    }
                }
            }
        }
        if cancelled { writer.cancelWriting(); throw Failure.cancelled }
        if reader.status == .failed || writer.status == .failed {
            let e = writer.error ?? reader.error; writer.cancelWriting()
            throw e ?? Failure.writer(L("The conversion stopped part way."))
        }
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? Failure.writer(L("The file couldn't be finished.")) }
        progress(1)
    }
}

extension ConvertJob {
    /// The sound track alone. AAC macOS can read goes into an M4A as it is, nothing lost; any other sound is decoded by FFmpeg (every
    /// file FFWD plays), mixed to stereo as Edit Audio does, and made AAC or MP3 at the chosen rate.
    private func runSound(_ progress: @escaping (Double) -> Void) async throws {
        if options.kind == .m4a, options.soundRate == 0, try await copyAAC(progress) { return }
        guard let (d, a) = FFAudioPlayback.open(source, audioIndex: options.audioIndex), let dec = AudioDecoder(a) else { throw Failure.noSound }
        let input = dec.output, length = d.duration, format: ExportFormat = options.kind == .mp3 ? .mp3 : .m4a
        let ch = min(2, Int(input.channelCount)), wanted = options.soundRate > 0 ? options.soundRate : ConvertPrefs.soundRate
        // below 32 kbit/s a channel AAC needs a lower sample rate: at 48 kHz macOS's encoder refused and wrote 128 instead
        let top = format == .m4a && wanted < 32 * ch ? 24000.0 : 48000
        guard input.sampleRate >= 4000, let out = AVAudioFormat(standardFormatWithSampleRate: min(top, input.sampleRate), channels: AVAudioChannelCount(ch)) else { throw Failure.noSound }
        // AAC takes at most 160 kbit/s a channel, and two bits a sample at the lower rates; LAME moves MP3's to the nearest there is
        let kbps = format == .m4a ? min(wanted, ch * min(160, out.sampleRate < 44100 ? max(8, Int(out.sampleRate) * 2 / 1000) : 160)) : wanted
        let write: (AVAudioPCMBuffer) throws -> Void, close: () throws -> Void
        if format == .mp3 {
            let enc = try MP3Writer(to: temp, from: out, kbps: kbps)
            write = { try enc.write($0) }; close = { try enc.finish() }
        } else {
            var s: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: out.sampleRate, AVNumberOfChannelsKey: ch, AVEncoderBitRateKey: kbps * 1000]
            var f: AVAudioFile?
            do { f = try AVAudioFile(forWriting: temp, settings: s, commonFormat: .pcmFormatFloat32, interleaved: false) } catch {
                s[AVEncoderBitRateKey] = nil                       // an unusual rate: the encoder's own choice
                try? FileManager.default.removeItem(at: temp)
                f = try AVAudioFile(forWriting: temp, settings: s, commonFormat: .pcmFormatFloat32, interleaved: false)
            }
            write = { try f?.write(from: $0) }; close = { f = nil }
        }
        let refit = Resampler()
        dec.reset(at: d.startSeconds)
        var frames: Int64 = 0, seconds = 0.0
        while let b = dec.read(16384) {
            if cancelled { throw Failure.cancelled }
            guard let two = AudioImport.stereo(b), let c = refit.convert(two, to: out), c.frameLength > 0 else { continue }
            try write(c)
            frames += Int64(c.frameLength); seconds += Double(b.frameLength) / input.sampleRate
            if length > 0 { progress(min(0.99, seconds / length)) }
        }
        try close()
        guard frames > 0 else { throw Failure.noSound }
        progress(1)
    }

    /// True when the track was AAC and now stands in the M4A untouched; false leaves it to be encoded.
    private func copyAAC(_ progress: @escaping (Double) -> Void) async throws -> Bool {
        let asset = AVURLAsset(url: source)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty, tracks.count == 1 || options.audioIndex != nil else { return false }
        let i = options.audioIndex ?? 0
        guard tracks.indices.contains(i), let fd = try await tracks[i].load(.formatDescriptions).first,
              CMAudioFormatDescriptionGetStreamBasicDescription(fd)?.pointee.mFormatID == kAudioFormatMPEG4AAC else { return false }
        let total = try await asset.load(.duration).seconds
        let reader = try AVAssetReader(asset: asset), output = AVAssetReaderTrackOutput(track: tracks[i], outputSettings: nil)
        let writer = try AVAssetWriter(outputURL: temp, fileType: .m4a), input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: fd)
        input.expectsMediaDataInRealTime = false
        guard reader.canAdd(output), writer.canAdd(input) else { return false }
        reader.add(output); writer.add(input)
        if lock.withLock({ self.reader = reader; return stop }) { throw Failure.cancelled }
        func giveUp() -> Bool { writer.cancelWriting(); try? FileManager.default.removeItem(at: temp); return false }
        guard reader.startReading(), writer.startWriting() else { return giveUp() }
        writer.startSession(atSourceTime: .zero)
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            var finished = false
            input.requestMediaDataWhenReady(on: DispatchQueue(label: "ffwd.convert.sound")) {
                while input.isReadyForMoreMediaData, !finished {
                    if !self.cancelled, reader.status == .reading, let b = output.copyNextSampleBuffer() {
                        if !input.append(b) { reader.cancelReading() }
                        else if total > 0 { progress(min(0.99, max(0, CMSampleBufferGetPresentationTimeStamp(b).seconds / total))) }
                    } else { finished = true; input.markAsFinished(); cont.resume() }
                }
            }
        }
        if cancelled { writer.cancelWriting(); throw Failure.cancelled }
        guard reader.status == .completed, writer.status == .writing else { return giveUp() }
        await writer.finishWriting()
        guard writer.status == .completed else { return giveUp() }
        progress(1)
        return true
    }
}

/// The small window a conversion shows while it runs: the file's name, a bar, Cancel; then where it went.
final class ConvertWindowController: NSWindowController, NSWindowDelegate {
    private static var open = Set<ConvertWindowController>()
    private let job: ConvertJob
    private let bar = NSProgressIndicator(), status = NSTextField(labelWithString: ""), button = NSButton()
    private var finished = false
    /// Called once, on the main thread, with nil when the file is in place.
    var onDone: ((Error?) -> Void)?

    init(job: ConvertJob) {
        self.job = job
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 96), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        w.title = L("Converting"); w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self
        let name = NSTextField(labelWithString: job.destination.lastPathComponent); name.lineBreakMode = .byTruncatingMiddle; name.font = .systemFont(ofSize: 13, weight: .medium)
        bar.isIndeterminate = true; bar.minValue = 0; bar.maxValue = 1; bar.style = .bar; bar.startAnimation(nil)
        status.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular); status.textColor = .secondaryLabelColor
        status.stringValue = job.options.kind == .handBrake ? L("Starting HandBrake…") : L("Starting…")
        button.title = L("Cancel"); button.bezelStyle = .rounded; button.target = self; button.action = #selector(pressed)
        let foot = NSStackView(views: [status, NSView(), button]); foot.spacing = 8
        let stack = NSStackView(views: [name, bar, foot]); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)
        for v in [name, bar, foot] as [NSView] { v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true }
        w.contentView = stack
        w.setContentSize(NSSize(width: 380, height: stack.fittingSize.height))
    }
    required init?(coder: NSCoder) { fatalError() }

    func run() {
        Self.open.insert(self)
        window?.center(); showWindow(nil)
        let began = Date()
        job.start(progress: { [weak self] p in
            guard let self, !self.finished else { return }
            if p > 0, self.bar.isIndeterminate { self.bar.stopAnimation(nil); self.bar.isIndeterminate = false }
            self.bar.doubleValue = p
            let spent = Date().timeIntervalSince(began)
            // a time left only once it means something: a twentieth done and ten seconds in
            let left = p > 0.05 && spent > 10 ? String(format: L(", about %@ left"), Self.span(spent / p * (1 - p))) : ""
            self.status.stringValue = String(format: "%d%%", Int(p * 100)) + left
        }, done: { [weak self] error in
            guard let self else { return }
            self.finished = true
            self.bar.stopAnimation(nil); self.bar.isIndeterminate = false
            if let error {
                let cancelled = (error as? ConvertJob.Failure).map { if case .cancelled = $0 { return true } else { return false } } ?? false
                if cancelled { self.close() } else {
                    self.window?.title = L("Couldn't Convert"); self.status.stringValue = L("Nothing was saved"); self.button.title = L("Close")
                    let a = NSAlert(); a.messageText = L("Couldn't convert the video"); a.informativeText = error.localizedDescription
                    if let w = self.window { a.beginSheetModal(for: w, completionHandler: nil) }
                }
            } else {
                self.bar.doubleValue = 1
                let size = (try? self.job.destination.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? ""
                self.window?.title = L("Converted"); self.status.stringValue = String(format: L("Done in %@"), Self.span(Date().timeIntervalSince(began))) + (size.isEmpty ? "" : ", " + size)
                self.button.title = L("Show in Finder")
            }
            self.onDone?(error); self.onDone = nil
        })
    }
    static func span(_ s: Double) -> String {
        let t = Int(s.rounded()); return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t % 3600 / 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
    @objc private func pressed() {
        if !finished { job.cancel(); button.isEnabled = false; status.stringValue = L("Cancelling…") }
        else if button.title == L("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([job.destination]); close() }
        else { close() }
    }
    /// Closing the window while it runs stops the conversion (the window is all there is to show it).
    func windowWillClose(_ n: Notification) { if !finished { job.cancel() }; Self.open.remove(self) }
}

/// The strip under the Save panel's name field: what to make, and (More Options) how.
final class SaveFormatView: NSView {
    private let format = NSPopUpButton(), more = NSButton(), options = NSStackView()
    private let qualityLabel = NSTextField(labelWithString: ""), quality = NSTextField(), stepper = NSStepper(), speed = NSPopUpButton(), speedLabel = NSTextField(labelWithString: ""), size = NSPopUpButton(), rate = NSPopUpButton()
    private let hint = NSTextField(labelWithString: "")
    /// The format changed: the panel sets the name's extension.
    var onKind: ((ConvertPrefs.Kind) -> Void)?
    /// Whether the Mac's own encoder can read this video (MP4, MOV and the like), and the video's own extension.
    var fastPossible = true { didSet { rebuild() } }
    var sourceExtension = "mp4" { didSet { rebuild() } }
    /// A sound-only file has nothing to make H.265 from: it is saved as it is (other sound formats: Export Audio As…).
    var hasSound = true { didSet { if hasSound != oldValue { rebuild() } } }
    var hasPicture = true { didSet { if hasPicture != oldValue { rebuild() } } }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 520, height: 92))
        format.target = self; format.action = #selector(changed)
        // a plain push button (owner 2026-12-13: the small disclosure triangle with a grey label did not read as a control)
        more.bezelStyle = .rounded; more.target = self; more.action = #selector(toggleMore)
        open = UserDefaults.standard.bool(forKey: "saveVideoMoreOptions")
        quality.alignment = .right; quality.target = self; quality.action = #selector(typed); quality.widthAnchor.constraint(equalToConstant: 44).isActive = true
        stepper.target = self; stepper.action = #selector(stepped); stepper.valueWraps = false
        speed.addItems(withTitles: HandBrake.presets.map { $0 == "medium" ? L("medium (HandBrake's own)") : $0 }); speed.target = self; speed.action = #selector(changed)
        speedLabel.stringValue = L("Speed:")
        size.addItems(withTitles: ConvertPrefs.heights.map { $0 == 0 ? L("Same size") : String(format: L("Up to %dp"), $0) }); size.target = self; size.action = #selector(changed)
        rate.target = self; rate.action = #selector(changed)
        for c in [speed, size, rate] { c.controlSize = .small; c.font = .systemFont(ofSize: 11) }
        for l in [qualityLabel, speedLabel] { l.font = .systemFont(ofSize: 11) }
        quality.controlSize = .small; quality.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular); stepper.controlSize = .small
        options.setViews([qualityLabel, quality, stepper, speedLabel, speed, size, rate], in: .leading); options.spacing = 6
        options.setCustomSpacing(2, after: quality); options.setCustomSpacing(14, after: stepper); options.setCustomSpacing(14, after: speed)
        hint.font = .systemFont(ofSize: 11); hint.textColor = .secondaryLabelColor; hint.lineBreakMode = .byTruncatingTail
        let top = NSStackView(views: [NSTextField(labelWithString: L("Format:")), format, more]); top.spacing = 8; top.setCustomSpacing(12, after: format)
        let stack = NSStackView(views: [top, options, hint]); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20), stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),
                                     stack.topAnchor.constraint(equalTo: topAnchor, constant: 8)])
        rebuild()
    }
    required init?(coder: NSCoder) { fatalError() }

    private(set) var kind = ConvertPrefs.Kind.original
    /// The options row is showing.
    private var open = false
    /// The choices as they stand (also saved for the next time).
    var chosen: ConvertJob.Options { commit(); return .saved }

    /// The menu for this video and this Mac: a choice that can't work is listed greyed with the reason.
    func rebuild() {
        let hb = HandBrake.executable != nil
        format.removeAllItems(); format.autoenablesItems = false
        format.addItem(withTitle: String(format: L("Same as original (.%@, no conversion)"), sourceExtension)); format.lastItem?.tag = ConvertPrefs.Kind.original.rawValue
        guard hasPicture else { kind = .original; format.selectItem(at: 0); show(); return }
        format.addItem(withTitle: fastPossible ? L("H.265 MP4, fast (this Mac's encoder)") : L("H.265 MP4, fast (not for this kind of file)"))
        format.lastItem?.tag = ConvertPrefs.Kind.fast.rawValue; format.lastItem?.isEnabled = fastPossible
        format.addItem(withTitle: fastPossible ? L("H.264 MP4, plays almost anywhere (this Mac's encoder)") : L("H.264 MP4 (not for this kind of file)"))
        format.lastItem?.tag = ConvertPrefs.Kind.h264.rawValue; format.lastItem?.isEnabled = fastPossible
        format.addItem(withTitle: hb ? L("H.265 MP4, smallest (HandBrake)") : L("H.265 MP4, smallest (HandBrake: install in Settings › Add-ons)"))
        format.lastItem?.tag = ConvertPrefs.Kind.handBrake.rawValue; format.lastItem?.isEnabled = hb
        format.menu?.addItem(.separator())
        for (title, k) in [(L("Sound only, M4A"), ConvertPrefs.Kind.m4a), (L("Sound only, MP3"), .mp3)] {
            format.addItem(withTitle: title); format.lastItem?.tag = k.rawValue; format.lastItem?.isEnabled = hasSound
        }
        var k = ConvertPrefs.kind
        if (k == .handBrake && !hb) || (k.isMac && !fastPossible) || (k.isSound && !hasSound) { k = .original }
        kind = k; format.selectItem(withTag: k.rawValue)
        speed.selectItem(at: HandBrake.presets.firstIndex(of: ConvertPrefs.handBrakePreset) ?? 5)
        size.selectItem(at: ConvertPrefs.heights.firstIndex(of: ConvertPrefs.maxHeight) ?? 0)
        show()
    }
    private func show() {
        let choices = kind != .original                            // a plain copy has nothing to set
        let on = open && choices
        more.isEnabled = choices; more.title = on ? L("Fewer Options") : L("More Options")
        options.isHidden = !on
        speed.isHidden = kind != .handBrake; speedLabel.isHidden = kind != .handBrake
        for v in [quality, stepper, size] as [NSView] { v.isHidden = kind.isSound }
        rate.isHidden = !kind.isSound
        if kind.isSound {
            qualityLabel.stringValue = L("Bitrate:")
            rate.removeAllItems()
            if kind == .m4a { rate.addItem(withTitle: String(format: L("Original AAC, else %d kbps"), ConvertPrefs.soundRate)); rate.lastItem?.tag = 0 }
            for r in ConvertPrefs.soundRates { rate.addItem(withTitle: String(format: L("%d kbps"), r)); rate.lastItem?.tag = r }
            rate.selectItem(withTag: ConvertPrefs.soundRate(kind))
        } else if kind == .handBrake {
            qualityLabel.stringValue = L("Quality (0–51, lower is better):"); stepper.minValue = 0; stepper.maxValue = 51; stepper.increment = 1
            stepper.doubleValue = ConvertPrefs.handBrakeQuality; quality.stringValue = String(format: "%g", ConvertPrefs.handBrakeQuality)
        } else {
            qualityLabel.stringValue = L("Quality (1–100, higher is better):"); stepper.minValue = 1; stepper.maxValue = 100; stepper.increment = 1
            stepper.doubleValue = Double(ConvertPrefs.fastQuality); quality.stringValue = "\(ConvertPrefs.fastQuality)"
        }
        switch kind {
        case .original: hint.stringValue = L("The file as it is: nothing is converted")
        case .fast: hint.stringValue = L("Quick, on the graphics chip; a larger file than HandBrake makes at the same quality")
        case .h264: hint.stringValue = L("For older TVs, browsers and apps; a larger file than H.265 at the same quality")
        case .m4a, .mp3: hint.stringValue = L("The sound you are listening to, without the picture")
        case .handBrake: hint.stringValue = L("x265: slower, the smallest file for the quality; the first sound track is copied")
        }
    }
    private func commit() {
        ConvertPrefs.kind = kind
        let v = Double(quality.stringValue.replacingOccurrences(of: ",", with: "."))
        if kind == .handBrake { if let v { ConvertPrefs.handBrakeQuality = v } } else if kind.isMac { if let v { ConvertPrefs.fastQuality = Int(v.rounded()) } }
        if kind.isSound, let r = rate.selectedItem { ConvertPrefs.setSoundRate(r.tag, kind) }
        if speed.indexOfSelectedItem >= 0 { ConvertPrefs.handBrakePreset = HandBrake.presets[speed.indexOfSelectedItem] }
        if size.indexOfSelectedItem >= 0 { ConvertPrefs.maxHeight = ConvertPrefs.heights[size.indexOfSelectedItem] }
    }
    @objc private func changed() {
        commit()                                                    // the figure typed for the format being left
        let k = ConvertPrefs.Kind(rawValue: format.selectedTag()) ?? .original
        if k != kind { kind = k; ConvertPrefs.kind = k; onKind?(k) }
        show()
    }
    @objc private func typed() { commit(); show() }
    @objc private func stepped() { quality.stringValue = String(format: "%g", stepper.doubleValue); commit() }
    @objc private func toggleMore() { open.toggle(); UserDefaults.standard.set(open, forKey: "saveVideoMoreOptions"); show() }
    /// A test's way in.
    func choose(_ k: ConvertPrefs.Kind) { format.selectItem(withTag: k.rawValue); changed() }
    func chooseRate(_ r: Int) { rate.selectItem(withTag: r); changed() }
}

/// The hidden working files FFWD writes beside a file it is saving (".ffwd-<id>.<ext>": a conversion, an audio export, a
/// copy). Each is listed while it exists; one still listed and still on disk later was left by a crash or a forced quit,
/// and is removed at the next launch or the next save (owner, 2026-12-13: they must not pile up unseen). Only paths
/// FFWD itself listed are ever touched, and never one written to in the last two minutes (another copy of FFWD at work).
enum TempFiles {
    private static let key = "workingFiles", lock = NSLock()
    private static var mine: Set<String> = []                 // this run's own, never swept by it
    static func note(_ u: URL) {
        sweep()
        lock.withLock {
            mine.insert(u.path)
            var all = UserDefaults.standard.stringArray(forKey: key) ?? []
            if !all.contains(u.path) { all.append(u.path); UserDefaults.standard.set(all, forKey: key) }
        }
    }
    static func done(_ u: URL) {
        lock.withLock {
            mine.remove(u.path)
            UserDefaults.standard.set((UserDefaults.standard.stringArray(forKey: key) ?? []).filter { $0 != u.path }, forKey: key)
        }
    }
    static func sweep() {
        lock.withLock {
            let fm = FileManager.default, all = UserDefaults.standard.stringArray(forKey: key) ?? []
            guard !all.isEmpty else { return }
            let keep = all.filter { p in
                if mine.contains(p) { return true }
                guard (p as NSString).lastPathComponent.hasPrefix(".ffwd-"), fm.fileExists(atPath: p) else { return false }      // gone already, or not one of ours
                if let m = (try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date, Date().timeIntervalSince(m) < 120 { return true }
                return (try? fm.removeItem(atPath: p)) == nil && fm.fileExists(atPath: p)     // stays listed only if it could not be removed
            }
            if keep != all { UserDefaults.standard.set(keep, forKey: key) }
        }
    }
}

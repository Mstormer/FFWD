import AppKit
import AVFoundation
import CFFmpeg

/// The cover picture inside an audio file (owner 2026-12-13: "does it show available album art? Would be cool if it did").
/// The file is untrusted: the picture's bytes are capped, decoded off the main thread by ImageIO and scaled down as they are read.
enum AlbumArt {
    static let maxBytes = 32 << 20, maxSide = 1600

    /// nil when the file has no cover or it can't be read.
    static func image(_ url: URL) async -> CGImage? {
        var data: Data?
        // what AVFoundation reads (MP3, M4A, FLAC…) first; FFmpeg's attached picture for the rest (Ogg, Opus, WMA, Matroska audio)
        if let items = try? await AVURLAsset(url: url).load(.commonMetadata) {
            for i in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .commonIdentifierArtwork) {
                if let d = try? await i.load(.dataValue), d.count > 16 { data = d; break }
            }
        }
        if data == nil { data = FFDemux.attachedPicture(of: url) }
        guard let data, data.count <= maxBytes, let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        // the header's own size first: a small file can declare a gigapixel picture, and a thumbnail of a PNG decodes it whole
        guard let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue, let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              w > 0, h > 0, w * h <= 100_000_000 else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maxSide, kCGImageSourceCreateThumbnailWithTransform: true]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
}

extension FFDemux {
    /// The first picture attached to the file (a cover: ID3 APIC, FLAC and Ogg picture blocks, Matroska attachments), as the
    /// bytes of its image file. Header only: nothing is probed or decoded.
    static func attachedPicture(of url: URL) -> Data? {
        var c: UnsafeMutablePointer<AVFormatContext>?
        guard FFOpen.open(&c, url) >= 0, let c0 = c else { return nil }
        defer { FFOpen.close(&c) }
        for i in 0..<Int(min(c0.pointee.nb_streams, 64)) {
            guard let st = c0.pointee.streams[i], st.pointee.disposition & AV_DISPOSITION_ATTACHED_PIC != 0 else { continue }
            let pkt = st.pointee.attached_pic
            guard let bytes = pkt.data, pkt.size > 16, Int(pkt.size) <= AlbumArt.maxBytes else { continue }
            return Data(bytes: bytes, count: Int(pkt.size))
        }
        return nil
    }
}

/// The timeline preview of a sound-only file: the waveform around the pointer, in place of a video's small picture
/// (owner 2026-12-13). Nothing is read until the pointer first reaches the bar; then the file is decoded once, on a
/// demuxer of its own at utility priority, into one loudness figure per 1/50 s (a few hundred KB for an hour), kept in
/// memory only and dropped with the player.
final class AudioPeaks: PreviewSource {
    var spacing = 0.0
    static let perSecond = 50.0, span = 12.0            // seconds of sound across the bubble
    private let url: URL, audioIndex: Int?, trackID: Int32?
    private let lock = NSLock()
    private var bins: [Float] = [], started = false, finished = false, dead = false
    private var wanted: (seconds: Double, done: (CGImage, Int) -> Void)?, serial = 0

    /// `trackID`: that very track of an MP4 or MOV (the one AVPlayer plays), or no waveform at all; else the nth track.
    init(url: URL, audioIndex: Int?, trackID: Int32? = nil) { self.url = url; self.audioIndex = audioIndex; self.trackID = trackID }
    deinit { stop() }
    /// The player is going: the reading stops at its next buffer.
    func stop() { lock.lock(); dead = true; wanted = nil; lock.unlock() }

    /// The whole file's figures for a waveform seek bar: `each` is called on the main thread with what is read so far, again as
    /// more comes in and once more when it is all there. Starts the reading if nothing has asked yet; nil stops the calls.
    func watch(_ each: (([Float], Bool) -> Void)?) {
        lock.lock()
        watcher = each
        let begin = each != nil && !started; if begin { started = true }
        lock.unlock()
        if begin { DispatchQueue.global(qos: .utility).async { [weak self] in AudioPeaks.read(self) } }
        tell()
    }
    private var watcher: (([Float], Bool) -> Void)?
    private func tell() {
        lock.lock(); let w = watcher, b = bins, f = finished; lock.unlock()
        guard let w else { return }
        DispatchQueue.main.async { w(b, f) }
    }

    /// For tests: how many figures are in, and whether the whole file is.
    var progress: (bins: Int, finished: Bool) { lock.lock(); defer { lock.unlock() }; return (bins.count, finished) }

    func request(seconds: Double, _ done: @escaping (CGImage, Int) -> Void) {
        lock.lock()
        wanted = (seconds, done)
        let begin = !started; started = true
        lock.unlock()
        if begin { DispatchQueue.global(qos: .utility).async { [weak self] in AudioPeaks.read(self) } }
        draw()
    }

    /// The newest request drawn from what is read so far (again as more comes in, until its stretch is whole).
    private func draw() {
        lock.lock()
        guard let w = wanted, !dead else { lock.unlock(); return }
        let lo = Int(((w.seconds - Self.span / 2) * Self.perSecond).rounded()), n = Int(Self.span * Self.perSecond)
        var part = [Float](repeating: -1, count: n)                 // −1: not read yet, or outside the file
        for i in 0..<n where lo + i >= 0 && lo + i < bins.count { part[i] = bins[lo + i] }
        let whole = finished || lo + n <= bins.count
        if whole { wanted = nil }
        serial += 1; let k = serial
        lock.unlock()
        guard let img = Self.picture(part) else { return }
        DispatchQueue.main.async { w.done(img, k) }
    }

    private static func read(_ me: AudioPeaks?) {
        guard let url = me?.url, let (d, a) = FFAudioPlayback.open(url, audioIndex: me?.audioIndex, trackID: me?.trackID), let dec = AudioDecoder(a) else {
            if let me { me.lock.lock(); me.finished = true; me.lock.unlock(); me.tell() }      // no sound FFmpeg can read: say so, the bar goes plain
            return
        }
        dec.reset(at: d.startSeconds)
        let per = dec.output.sampleRate / perSecond, chans = Int(dec.output.channelCount)
        var fill = 0.0, peak: Float = 0, fresh: [Float] = [], lastDraw = 0
        fresh.reserveCapacity(256)
        while let b = dec.read(16384), let ch = b.floatChannelData {
            for i in 0..<Int(b.frameLength) {
                var v: Float = 0
                for c in 0..<chans { v = max(v, abs(ch[c][i])) }
                peak = max(peak, v); fill += 1
                if fill >= per { fresh.append(min(1, peak)); peak = 0; fill -= per }
            }
            guard let me else { return }
            me.lock.lock()
            if me.dead { me.lock.unlock(); return }                                      // gone
            if me.bins.count > 4_000_000 { me.finished = true; me.lock.unlock(); me.draw(); me.tell(); return }   // more than 22 hours: enough, and say it is whole
            me.bins += fresh; let n = me.bins.count, waiting = me.wanted != nil
            me.lock.unlock()
            fresh.removeAll(keepingCapacity: true)
            if n - lastDraw >= Int(perSecond * 20) { lastDraw = n; if waiting { me.draw() }; me.tell() }   // a waiting pointer, and a waveform seek bar, see it fill in
        }
        guard let me else { return }
        me.lock.lock(); me.finished = true; me.lock.unlock()
        me.draw(); me.tell()
    }

    /// 192 × 64 points at 2×: a bar per 3 px, the pointer's moment marked in the middle.
    static func picture(_ part: [Float]) -> CGImage? {
        let w = 384, h = 128
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 0.06, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let cols = w / 3, mid = CGFloat(h) / 2
        for x in 0..<cols {
            let a = x * part.count / cols, b = max(a + 1, (x + 1) * part.count / cols)
            var v: Float = -1
            for i in a..<min(b, part.count) { v = max(v, part[i]) }
            let past = x < cols / 2
            if v < 0 { ctx.setFillColor(CGColor(gray: 1, alpha: 0.10)); ctx.fill(CGRect(x: CGFloat(x * 3), y: mid - 1, width: 2, height: 2)); continue }
            let tall = max(2, CGFloat(pow(Double(v), 0.6)) * CGFloat(h - 16))      // quiet passages still show their shape
            ctx.setFillColor(CGColor(gray: 1, alpha: past ? 0.55 : 0.9))
            ctx.fill(CGRect(x: CGFloat(x * 3), y: mid - tall / 2, width: 2, height: tall))
        }
        ctx.setFillColor(NSColor.controlAccentColor.usingColorSpace(.sRGB)?.cgColor ?? CGColor(red: 1, green: 0.4, blue: 0.3, alpha: 1))
        ctx.fill(CGRect(x: CGFloat(w) / 2 - 1, y: 4, width: 2, height: CGFloat(h - 8)))
        return ctx.makeImage()
    }
}

/// The seek bar of an audio file drawn as its waveform, the played part in the bar's colour (owner 2026-12-13: ⌥-click on
/// the seek bar, or View › Waveform Seek Bar). Off by default: with it on, an audio file is read through once when it opens.
enum SeekWave {
    static let changed = Notification.Name("FFWDSeekWaveChanged")
    /// Sound files and videos each have their own (owner, 2026-12-26). `seekBarWaveform` is the videos' key, and the one both
    /// had before: until sound files get theirs they follow it.
    private static let videoKey = "seekBarWaveform", soundKey = "seekBarWaveformSound"
    static func on(sound: Bool) -> Bool {
        let ud = UserDefaults.standard
        return sound && ud.object(forKey: soundKey) != nil ? ud.bool(forKey: soundKey) : ud.bool(forKey: videoKey)
    }
    static func set(_ on: Bool, sound: Bool) {
        let ud = UserDefaults.standard
        if ud.object(forKey: soundKey) == nil { ud.set(ud.bool(forKey: videoKey), forKey: soundKey) }   // apart from the first change on
        ud.set(on, forKey: sound ? soundKey : videoKey)
        NotificationCenter.default.post(name: changed, object: nil)
    }
}

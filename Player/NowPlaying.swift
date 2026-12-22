import AppKit
import MediaPlayer
import AVFoundation

/// Media keys and the system's Now Playing widget. Nothing is touched until a video has started playing, and only in
/// the real app (a test harness must never take the Now Playing slot from the owner's music).
final class NowPlaying {
    static let shared = NowPlaying()
    enum Command { case play, pause, toggle, skip(Double), seek(Double), next, previous }

    private weak var current: PlayerView?
    private var wired = false
    /// The Now Playing picture (owner 2026-12-15: it was blank): the file's own cover (MP4/M4V cover, Matroska cover attachment,
    /// album art), else one frame a tenth of the way in. Made once per file, off the main thread, at most 600 px; never fetched online.
    private var artFor: URL?
    private var art: MPMediaItemArtwork?

    private func loadArt(for url: URL, duration: Double) {
        guard url != artFor else { return }
        artFor = url; art = nil
        guard url.isFileURL else { return }                     // web videos: no picture (nothing is fetched for it)
        Task { @MainActor [weak self] in
            let img = await Task.detached(priority: .utility) { await NowPlaying.artwork(url, duration: duration) }.value
            guard let self, let img, self.artFor == url else { return }
            let ns = NSImage(cgImage: img, size: NSSize(width: img.width, height: img.height))
            self.art = MPMediaItemArtwork(boundsSize: ns.size) { _ in ns }
            if let v = self.current { self.update(v) }
        }
    }
    /// The picture Now Playing shows for a file: its cover, else a frame a tenth of the way in (nil: neither). Off the main thread.
    static func artwork(_ url: URL, duration: Double) async -> CGImage? {
        if let i = await AlbumArt.image(url) { return i }
        return await frame(url, at: duration > 0 ? duration * 0.1 : 0)
    }
    /// Matroska through the hardware decoder, from the few seconds of the file around `t`. FFmpeg decoding one 4K picture leaves
    /// about 200 MB the allocator keeps for good, counted against the app (2026-12-22; malloc_zone_pressure_relief frees none of it).
    /// nil: not Matroska, a big file with no seek index, a codec the hardware can't take, or Dolby Vision (FFmpeg has its colours).
    private static func matroskaStill(_ url: URL, at t: Double) -> CGImage? {
        guard let h = MKVFile(url: url, headerOnly: true) else { return nil }
        let index: MediaIndex?
        if let lz = MKVLazy(header: h) { index = lz.stretch(at: t, span: 1)?.index }
        else { index = h.length < 256 << 20 ? MKVFile(url: url).flatMap { MediaIndex(mkv: $0) } : nil }
        guard let index, !FFStill.isDolbyVision(index.format) else { return nil }
        // the keyframe: near enough, and nothing before it to decode
        return FFStill.frame(index: index, at: index.seconds(Int(index.syncOf[index.frame(at: t)])))
    }
    /// One picture of the video, small: AVFoundation where it reads the file (nearest keyframe is fine), else FFmpeg.
    private static func frame(_ url: URL, at t: Double) async -> CGImage? {
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: 600, height: 600)
        g.requestedTimeToleranceBefore = CMTime(seconds: 2, preferredTimescale: 600); g.requestedTimeToleranceAfter = CMTime(seconds: 2, preferredTimescale: 600)
        if let i = try? await g.image(at: CMTime(seconds: t, preferredTimescale: 600)).image { return i }
        guard let full = matroskaStill(url, at: t) ?? FFStill.frame(url: url, at: t, threads: false) else { return nil }
        let k = min(1, 600 / Double(max(full.width, full.height)))
        guard k < 1, let c = CGContext(data: nil, width: Int(Double(full.width) * k), height: Int(Double(full.height) * k), bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return full }
        c.interpolationQuality = .high
        c.draw(full, in: CGRect(x: 0, y: 0, width: c.width, height: c.height))
        return c.makeImage() ?? full
    }

    private func wire() {
        guard !wired else { return }
        wired = true
        let c = MPRemoteCommandCenter.shared()
        func on(_ cmd: MPRemoteCommand, _ make: @escaping (MPRemoteCommandEvent) -> Command?) {
            cmd.isEnabled = true
            cmd.addTarget { [weak self] e in
                guard let c = make(e), self?.current != nil else { return .noActionableNowPlayingItem }
                DispatchQueue.main.async { self?.current?.remote(c) }
                return .success
            }
        }
        on(c.playCommand) { _ in .play }
        on(c.pauseCommand) { _ in .pause }
        on(c.togglePlayPauseCommand) { _ in .toggle }
        c.skipForwardCommand.preferredIntervals = [10]
        c.skipBackwardCommand.preferredIntervals = [10]
        on(c.skipForwardCommand) { e in .skip((e as? MPSkipIntervalCommandEvent)?.interval ?? 10) }
        on(c.skipBackwardCommand) { e in .skip(-((e as? MPSkipIntervalCommandEvent)?.interval ?? 10)) }
        on(c.changePlaybackPositionCommand) { e in (e as? MPChangePlaybackPositionCommandEvent).map { .seek($0.positionTime) } }
        on(c.nextTrackCommand) { _ in .next }
        on(c.previousTrackCommand) { _ in .previous }
    }

    func update(_ v: PlayerView) {
        guard Bundle.main.bundleIdentifier != nil, !PlayerView.noSystemUI else { return }   // not harnesses, not Quick Look
        current = v
        wire()
        let c = MPRemoteCommandCenter.shared()
        c.nextTrackCommand.isEnabled = v.hasPlaylist
        c.previousTrackCommand.isEnabled = v.hasPlaylist
        var info: [String: Any] = [MPMediaItemPropertyTitle: v.title,
                                   MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
                                   MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0, v.nowTime),
                                   MPNowPlayingInfoPropertyPlaybackRate: Double(v.nowRate),
                                   MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0]
        if v.nowDuration > 0 { info[MPMediaItemPropertyPlaybackDuration] = v.nowDuration } else { info[MPNowPlayingInfoPropertyIsLiveStream] = true }
        if let u = v.nowURL { loadArt(for: u, duration: v.nowDuration) }
        if let art { info[MPMediaItemPropertyArtwork] = art }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = v.nowRate > 0 ? .playing : .paused
    }

    /// The view is going away: if it was the one shown, the slot is released.
    func release(_ v: PlayerView) {
        guard current === v else { return }
        current = nil; artFor = nil; art = nil
        guard wired else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }
}

/// Where screenshots go: Pictures/FFWD (no permission prompt, unlike Desktop or Documents).
enum Screenshot {
    /// A harness points this somewhere of its own.
    static var folder = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent("FFWD")

    /// Saves `image` as "Title 0-12-34.png" (a number is added if the name exists); returns the file name.
    static func save(_ image: CGImage, for url: URL, at t: Double) -> String? {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let s = Int(max(0, t)), ms = Int((max(0, t) - Double(s)) * 1000)
        let stamp = String(format: "%d-%02d-%02d.%03d", s / 3600, s / 60 % 60, s % 60, ms)
        let base = (url.isFileURL ? url.deletingPathExtension().lastPathComponent : (url.host ?? "Stream"))
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        var dest = folder.appendingPathComponent("\(base) \(stamp).png")
        var n = 2
        while fm.fileExists(atPath: dest.path) { dest = folder.appendingPathComponent("\(base) \(stamp) \(n).png"); n += 1 }
        guard let d = CGImageDestinationCreateWithURL(dest as CFURL, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(d, image, nil)
        return CGImageDestinationFinalize(d) ? dest.lastPathComponent : nil
    }
}

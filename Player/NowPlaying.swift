import AppKit
import MediaPlayer

/// Media keys and the system's Now Playing widget. Nothing is touched until a video has started playing, and only in
/// the real app (a test harness must never take the Now Playing slot from the owner's music).
final class NowPlaying {
    static let shared = NowPlaying()
    enum Command { case play, pause, toggle, skip(Double), seek(Double), next, previous }

    private weak var current: PlayerView?
    private var wired = false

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
        guard Bundle.main.bundleIdentifier != nil else { return }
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
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = v.nowRate > 0 ? .playing : .paused
    }

    /// The view is going away: if it was the one shown, the slot is released.
    func release(_ v: PlayerView) {
        guard current === v else { return }
        current = nil
        guard wired else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }
}

/// Where screenshots go: Pictures/Flick (no permission prompt, unlike Desktop or Documents).
enum Screenshot {
    /// A harness points this somewhere of its own.
    static var folder = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent("Flick")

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

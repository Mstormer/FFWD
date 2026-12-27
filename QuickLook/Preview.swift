import AppKit
import AVKit
import Quartz
import os
@testable import FFWDKit

/// Quick Look preview (owner 2026-12-20): Space in Finder plays the file in FFWD's own player view, with its controls,
/// for every format FFWD opens. All the player code is FFWDKit.framework in the app, shared with the app, so this
/// extension is only this file.
final class PreviewController: NSViewController, QLPreviewingController {
    private var player: PlayerView?
    private var light: AVPlayerView?
    private var loading: Task<Void, Never>?
    // Finder's Quick Look panel prepares the files either side of the one on show, keeps earlier ones, and tells none of them when
    // they leave the screen (a user's report, 2026-12-25: every track went on playing). So a preview plays only once it is shown,
    // and showing one pauses all the others.
    private static let all = NSHashTable<PreviewController>.weakObjects()
    private var moved: [NSObjectProtocol] = []
    private var shown = false
    private var waiting = false      // to start (or go on) when shown: not played yet, or paused because another was shown
    // Nothing says when Apple's own preview (an MP4) replaces this one; in Finder the window only shifts from where it was on show.
    private static var spot: NSRect?       // where the latest preview's window sat on show; a return puts an earlier one there
    private var appeared = Date.distantPast
    private var settling: DispatchWorkItem?

    override func loadView() { view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 450)) }

    func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
        Self.all.add(self)
        // Leaving a file, and going back to it, show up only as its window moving (and resizing, out of full screen).
        if moved.isEmpty {
            moved = [NSWindow.didMoveNotification, NSWindow.didResizeNotification].map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                    guard let self, let w = self.view.window, n.object as? NSWindow === w else { return }
                    self.settling?.cancel()
                    // Finder moving a new preview into place, however late on a slow Mac: that is where it sits on show.
                    if Date().timeIntervalSince(self.appeared) < 0.4 { Self.spot = w.frame; return }
                    let item = DispatchWorkItem { [weak self] in self?.settle() }
                    self.settling = item
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: item)
                }
            }
        }
        // MP4 and MOV on a network drive: macOS's own player, which reads only what it shows. FFWD's reads the file's index and
        // keeps a second reader ready for seeking, all across the network (a user's lag on a share, 2026-12-22; not reproduced here).
        if ["mp4", "m4v", "mov"].contains(url.pathExtension.lowercased()), (try? url.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == false {
            let asset = AVURLAsset(url: url)
            loading = Task { @MainActor [weak self] in
                let ok = (try? await asset.load(.isPlayable)) == true
                guard let self, !Task.isCancelled else { return }
                if ok { self.showLight(asset, url) } else { self.showFull(url) }
            }
        } else { showFull(url) }
        handler(nil)
    }

    private func showLight(_ asset: AVURLAsset, _ url: URL) {
        let v = AVPlayerView(frame: view.bounds)
        v.autoresizingMask = [.width, .height]
        v.controlsStyle = .inline
        let p = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        p.isMuted = UserDefaults.standard.bool(forKey: "testMuted")
        v.player = p
        view.addSubview(v)
        light = v
        if shown { p.play() } else { waiting = true }
        Logger(subsystem: "com.amplifyinteractions.ffwd.preview", category: "preview").log("light \(url.lastPathComponent, privacy: .public)")
    }

    private func showFull(_ url: URL) {
        if UserDefaults.standard.bool(forKey: "testMuted") { PlayerView.startMuted = true }   // set only by Bench/qltest: never heard
        PlayerView.noSystemUI = true                     // no AirPlay popover, no Now Playing slot taken from the owner's music
        UserDefaults.standard.set(false, forKey: "resumeOnOpen")   // a preview starts at the beginning, at normal speed (owner 2026-12-20)
        UserDefaults.standard.set(Float(1), forKey: "rate")
        let v = PlayerView(frame: view.bounds)
        v.autoresizingMask = [.width, .height]
        view.addSubview(v)
        player = v
        v.startPaused = !shown
        waiting = !shown
        v.load(url)
        v.pinControlsQuietly()
        // a sound file has no picture: its waveform in the seek bar, so the preview isn't a black panel (owner 2026-12-20)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak v] in if let v, v.isSoundFile, !SeekWave.on(sound: true) { SeekWave.set(true, sound: true) } }
        let log = Logger(subsystem: "com.amplifyinteractions.ffwd.preview", category: "preview"), name = url.lastPathComponent
        log.log("open \(name, privacy: .public)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak v] in       // what happened, for the log (tests read it)
            guard let v else { return }
            log.log("result \(name, privacy: .public) \(v.openFailed ? "FAILED" : v.backend.map { String(describing: type(of: $0)) } ?? "none", privacy: .public)")
        }
    }

    private func settle() {
        guard let spot = Self.spot, let w = view.window, w.isVisible, let screen = w.screen ?? NSScreen.main else { return }
        if w.frame.width >= screen.frame.width * 0.95 { show(); return }        // full screen
        // A change of size is the panel being resized, not left: note the new place if on show, never pause or resume for it.
        if w.frame.size != spot.size {
            let f = w.frame      // taken only if still so a second later: not a frame of a full-screen animation
            if shown { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in if let self, self.shown, self.view.window?.frame == f { Self.spot = f } } }
            return
        }
        if w.frame.origin == spot.origin { show() } else { hush() }
    }

    private func show() {
        shown = true
        for other in Self.all.allObjects where other !== self { other.hush() }
        guard waiting else { return }
        waiting = false
        light?.player?.play()
        if let player, !player.isPlayingNow { player.togglePlay() }
    }

    private func hush() {
        shown = false
        if let p = light?.player, p.rate != 0 { p.pause(); waiting = true }
        if let player, player.isPlayingNow { player.pauseForAnother(); waiting = true }
    }

    // The panel frees earlier previews without ever saying they disappeared.
    deinit {
        for o in moved { NotificationCenter.default.removeObserver(o) }
        guard Thread.isMainThread else { return }
        MainActor.assumeIsolated { loading?.cancel(); light?.player?.pause(); player?.teardown() }
    }

    override func viewDidAppear() {
        super.viewDidAppear(); appeared = Date(); show()
        // Finder moves a new preview's window into place just after it appears.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in if let f = self?.view.window?.frame { Self.spot = f } }
    }

    override func viewWillDisappear() { super.viewWillDisappear(); shown = false; waiting = false; loading?.cancel(); light?.player?.pause(); light?.player = nil; light = nil; player?.teardown(); player = nil }
}

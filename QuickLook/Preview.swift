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

    override func loadView() { view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 450)) }

    func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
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
        p.play()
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
        v.load(url)
        v.pinControlsQuietly()
        // a sound file has no picture: its waveform in the seek bar, so the preview isn't a black panel (owner 2026-12-20)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak v] in if let v, v.isSoundFile, !SeekWave.on { SeekWave.on = true } }
        let log = Logger(subsystem: "com.amplifyinteractions.ffwd.preview", category: "preview"), name = url.lastPathComponent
        log.log("open \(name, privacy: .public)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak v] in       // what happened, for the log (tests read it)
            guard let v else { return }
            log.log("result \(name, privacy: .public) \(v.openFailed ? "FAILED" : v.backend.map { String(describing: type(of: $0)) } ?? "none", privacy: .public)")
        }
    }

    override func viewWillDisappear() { super.viewWillDisappear(); loading?.cancel(); light?.player?.pause(); light?.player = nil; light = nil; player?.teardown(); player = nil }
}

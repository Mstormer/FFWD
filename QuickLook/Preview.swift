import AppKit
import Quartz
import os
@testable import FFWDKit

/// Quick Look preview (owner 2026-12-20): Space in Finder plays the file in FFWD's own player view, with its controls,
/// for every format FFWD opens. All the player code is FFWDKit.framework in the app, shared with the app, so this
/// extension is only this file.
final class PreviewController: NSViewController, QLPreviewingController {
    private var player: PlayerView?

    override func loadView() { view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 450)) }

    func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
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
        handler(nil)
    }

    override func viewWillDisappear() { super.viewWillDisappear(); player?.teardown(); player = nil }
}

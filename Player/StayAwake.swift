import AppKit
import IOKit.pwr_mgt

/// Keeps the display on while a video plays (owner report 2026-12-15: a user's screen went off 20–30 minutes into a video).
/// AVPlayer does this by itself, but most of FFWD's playback (FFmpeg, AVSampleBufferDisplayLayer) does not, so FFWD holds
/// its own power assertion: display awake while a player window that is on screen plays; only the Mac awake (the display may
/// sleep, the sound goes on) while one plays minimised, hidden or covered; nothing once all are paused. Told on every play,
/// pause, rate change, open and resume (`PlayerView.nowPlayingChanged`; the first build missed a resume, which plays only once
/// its seek lands: owner's test). As a backstop it looks again every 45 s (5 s slack) while any player window is open, for a start
/// or stop nobody reported (an end, an error, a closed window): at most 50 s after the click that started a video, inside
/// macOS's shortest display sleep, 1 minute (owner: 10 s was more than needed). No player window, no timer.
final class StayAwake {
    static let shared = StayAwake()
    enum Level: Equatable { case none, system, display }

    /// What each open player is doing; a harness swaps this out.
    var players: () -> [(playing: Bool, onScreen: Bool)] = {
        NSApp.windows.compactMap { w -> (Bool, Bool)? in
            guard let v = (w.windowController as? PlayerWindowController)?.view else { return nil }
            if v.pausedOnTV { return (true, false) }                      // the Mac serves the film: asleep, Play on the TV's remote would find nothing
            return (v.isPlayingNow, w.isVisible && !w.isMiniaturized && w.occlusionState.contains(.visible))
        }
    }
    private(set) var level = Level.none
    private var id = IOPMAssertionID(0)
    private var recheck: Timer?
    static var every: TimeInterval = 45                                   // a harness shortens it

    static func level(for p: [(playing: Bool, onScreen: Bool)]) -> Level {
        p.contains { $0.playing && $0.onScreen } ? .display : p.contains { $0.playing } ? .system : .none
    }

    func update() {
        let all = players()
        let want = Self.level(for: all)
        if want != level {
            if id != 0 { IOPMAssertionRelease(id); id = 0 }
            if want != .none {
                let type = (want == .display ? kIOPMAssertionTypePreventUserIdleDisplaySleep : kIOPMAssertionTypePreventUserIdleSystemSleep) as CFString
                if IOPMAssertionCreateWithName(type, IOPMAssertionLevel(kIOPMAssertionLevelOn), "FFWD is playing a video" as CFString, &id) != kIOReturnSuccess { id = 0 }
            }
            level = want
        }
        if all.isEmpty { recheck?.invalidate(); recheck = nil }
        else if recheck == nil {
            let t = Timer(timeInterval: Self.every, repeats: true) { [weak self] _ in self?.update() }
            t.tolerance = Self.every / 9
            RunLoop.main.add(t, forMode: .common); recheck = t
        }
    }
    /// For a harness: the assertion is really held.
    var holdsForTest: Bool { id != 0 }
}

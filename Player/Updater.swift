import AppKit
import ObjectiveC

/// Automatic updates through Sparkle 2 (MIT; Contents/Frameworks/Sparkle.framework, put there by make-app.sh). Sparkle is never
/// linked: the framework is opened by hand, so launching FFWD loads, runs and costs nothing of it, and the harnesses build
/// without it. What happens when:
/// - Launch: one 45 s timer, and only when the build has a feed and a key and automatic checks are on. Nothing else.
/// - The timer: loads Sparkle off the main thread, then makes its controller on the main thread, but only while nothing plays and no
///   recording runs (otherwise it asks again in two minutes). Sparkle then checks about once a day by itself and asks
///   `updaterMayCheckForUpdates:` each time, which says no while a video plays or a recording runs.
/// - FFWD › Check for Updates…: the same controller, made on the spot, and a check at once (the user asked).
/// - The switch (Settings › General) is Sparkle's own `SUEnableAutomaticChecks` default; Info.plist turns it on.
/// A build with no real public key (make-app.sh has a placeholder until the owner pastes one) never makes a controller.
@MainActor
final class Updater: NSObject {
    static let shared = Updater()
    private var controller: NSObject?
    private var gate: Gate?
    private var waiting = false

    /// Sparkle's delegate (it asks with `respondsToSelector`, so no protocol is needed).
    private final class Gate: NSObject {
        @objc func updaterMayCheckForUpdates(_ u: AnyObject) -> Bool { MainActor.assumeIsolated { Updater.idle } }
        /// A failed update leaves Sparkle's download and unpacked files in the cache, and the next try reused them ("bookmark
        /// data for update download is stale.. but still continuing": owner, 2026-12-10, a fixed feed kept failing on the old
        /// file). So any error that ends an update clears FFWD's own Sparkle cache folder and the next try starts clean.
        @objc(updater:didAbortWithError:) func updater(_ u: AnyObject, didAbortWithError error: NSError) { Updater.clearCache() }
        /// An update is about to replace the app (now, or when it quits): the quit must not rename the bundle under it.
        @objc(updater:willInstallUpdate:) func updater(_ u: AnyObject, willInstallUpdate item: AnyObject) { Updater.installing = true }
        @objc(updater:willInstallUpdateOnQuit:immediateInstallationBlock:)
        func updater(_ u: AnyObject, willInstallUpdateOnQuit item: AnyObject, immediateInstallationBlock: @escaping () -> Void) -> Bool {
            Updater.installing = true
            return false                                  // Sparkle installs on quit as usual
        }
    }

    /// Set once Sparkle is about to install; read at quit (`renameFromFlick`).
    nonisolated(unsafe) static var installing = false

    /// A Flick copy that Sparkle updated to FFWD keeps its old file name, Flick.app (Sparkle installs at the same path),
    /// so the system named it "Flick.app" in permission prompts and Homebrew's cask (`FFWD.app`) couldn't see it (owner,
    /// 2026-12-10: "it should have renamed itself!"). At quit, never during an install, the bundle renames itself to FFWD.app
    /// beside it when no FFWD.app is there and the folder is writable; the Dock's and Finder's references follow a rename.
    /// Done at quit, not launch: the running app still loads files from its bundle by path (Sparkle, translations).
    static func renameFromFlick() {
        let url = Bundle.main.bundleURL
        guard !installing, url.lastPathComponent == "Flick.app", Bundle.main.bundleIdentifier == "com.amplifyinteractions.ffwd" else { return }
        let dest = url.deletingLastPathComponent().appendingPathComponent("FFWD.app")
        let fm = FileManager.default
        guard !fm.fileExists(atPath: dest.path), fm.isWritableFile(atPath: url.deletingLastPathComponent().path) else { return }
        do { try fm.moveItem(at: url, to: dest); LSRegisterURL(dest as CFURL, true) } catch {}
    }

    /// Removes `Caches/<bundle id>/org.sparkle-project.Sparkle` (downloads and unpacked updates only; Sparkle remakes it).
    nonisolated static func clearCache() {
        guard let id = Bundle.main.bundleIdentifier,
              let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        try? FileManager.default.removeItem(at: caches.appendingPathComponent(id).appendingPathComponent("org.sparkle-project.Sparkle"))
    }

    private static func info(_ k: String) -> String { Bundle.main.object(forInfoDictionaryKey: k) as? String ?? "" }
    /// A feed and a real Ed25519 public key (44 base64 characters; the placeholder is not that).
    static var configured: Bool { !info("SUFeedURL").isEmpty && info("SUPublicEDKey").count == 44 }
    private nonisolated static var frameworkURL: URL? { Bundle.main.privateFrameworksURL?.appendingPathComponent("Sparkle.framework") }

    /// Nothing is playing or opening, and no recording is running.
    static var idle: Bool {
        !RecorderWindowController.all.contains { $0.state == .recording }
            && !NSApp.windows.contains { ($0.contentView as? PlayerView)?.isPlayingNow == true }
    }

    static let autoKey = "SUEnableAutomaticChecks"
    static var automatic: Bool {
        get { UserDefaults.standard.object(forKey: autoKey) as? Bool ?? (Bundle.main.object(forInfoDictionaryKey: autoKey) as? Bool ?? false) }
        set {
            UserDefaults.standard.set(newValue, forKey: autoKey)
            if let u = shared.controller?.value(forKey: "updater") as? NSObject { u.setValue(newValue, forKey: "automaticallyChecksForUpdates") }
            else if newValue { shared.scheduleFirstCheck() }
        }
    }

    /// Called at launch: arms the timer, nothing more. When it fires (FFWD idle) Sparkle is loaded and checks once in the
    /// background, on every launch (owner, 2026-12-10: "check for updates should happen on open unless disabled in the
    /// settings"; before, Sparkle's own daily schedule skipped most launches). 3 s, so the first window is up first.
    func scheduleFirstCheck(after: TimeInterval = 3) {
        guard Updater.configured, Updater.automatic, controller == nil, !waiting else { return }
        waiting = true
        DispatchQueue.main.asyncAfter(deadline: .now() + after) { [self] in
            waiting = false
            guard Updater.automatic, controller == nil else { return }
            guard Updater.idle else { scheduleFirstCheck(after: 120); return }
            Task.detached(priority: .utility) {
                let ok = Updater.frameworkURL.flatMap { Bundle(url: $0)?.load() } ?? false     // the slow part, off the main thread
                await MainActor.run {
                    if ok, Updater.shared.controller == nil, Updater.idle, let c = Updater.shared.make() {
                        // a quiet check: Sparkle shows something only if there is an update
                        (c.value(forKey: "updater") as? NSObject)?.perform(NSSelectorFromString("checkForUpdatesInBackground"))
                    } else { Updater.shared.scheduleFirstCheck(after: 120) }
                }
            }
        }
    }

    /// Sparkle's standard controller, started (its own schedule then runs when automatic checks are on).
    private func make() -> NSObject? {
        if let controller { return controller }
        guard Updater.configured, let dir = Updater.frameworkURL, let fw = Bundle(url: dir), fw.load(),
              let cls = NSClassFromString("SPUStandardUpdaterController") as? NSObject.Type else { return nil }
        let sel = NSSelectorFromString("initWithStartingUpdater:updaterDelegate:userDriverDelegate:")
        guard let obj = class_createInstance(cls, 0) as? NSObject else { return nil }
        guard obj.responds(to: sel) else { return nil }
        typealias Init = @convention(c) (AnyObject, Selector, Bool, AnyObject?, AnyObject?) -> AnyObject
        let g = Gate(); gate = g
        controller = unsafeBitCast(obj.method(for: sel), to: Init.self)(obj, sel, true, g, nil) as? NSObject
        return controller
    }

    /// FFWD › Check for Updates…
    func checkNow() {
        guard let c = make() else {
            let a = NSAlert()
            a.messageText = "Updates aren\u{2019}t set up in this copy of FFWD"
            a.informativeText = "Get new versions from where you got FFWD: github.com/Mstormer/FFWD/releases, or brew upgrade --cask mstormer/tap/ffwd."
            a.runModal(); return
        }
        c.perform(NSSelectorFromString("checkForUpdates:"), with: nil)
    }
}

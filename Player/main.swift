import AppKit

// The bundle identifier moved from app.flick.player to com.amplifyinteractions.flick (0.2.9): bring the saved speed, resume
// positions and settings over once, without overwriting anything already set under the new identifier.
if Bundle.main.bundleIdentifier == "com.amplifyinteractions.flick", !UserDefaults.standard.bool(forKey: "migratedFromAppFlickPlayer") {
    for (k, v) in UserDefaults.standard.persistentDomain(forName: "app.flick.player") ?? [:] where UserDefaults.standard.object(forKey: k) == nil {
        UserDefaults.standard.set(v, forKey: k)
    }
    UserDefaults.standard.set(true, forKey: "migratedFromAppFlickPlayer")
}

// The app was renamed from Flick to FFWD (bundle identifier com.amplifyinteractions.flick -> com.amplifyinteractions.ffwd):
// once, copy every setting the old domain has and the new one lacks,
// and move the folders named Flick to FFWD when no FFWD folder exists yet. Nothing is deleted.
if Bundle.main.bundleIdentifier == "com.amplifyinteractions.ffwd", !UserDefaults.standard.bool(forKey: "migratedFromFlick") {
    // newest first; app.flick.player too, for anyone who skipped the 0.2.9+ Flick builds
    for old in ["com.amplifyinteractions.flick", "app.flick.player"] {
        for (k, v) in UserDefaults.standard.persistentDomain(forName: old) ?? [:] where UserDefaults.standard.object(forKey: k) == nil {
            UserDefaults.standard.set(v, forKey: k)
        }
    }
    let fm = FileManager.default
    for dir in [FileManager.SearchPathDirectory.applicationSupportDirectory, .picturesDirectory] {
        let base = fm.urls(for: dir, in: .userDomainMask)[0]
        let old = base.appendingPathComponent("Flick"), new = base.appendingPathComponent("FFWD")
        if fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) { try? fm.moveItem(at: old, to: new) }
    }
    UserDefaults.standard.set(true, forKey: "migratedFromFlick")
}

Diagnostics.start()
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()

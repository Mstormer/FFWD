import AppKit
// Measures what the app itself costs, off screen and muted, so a change can be compared before and after:
//   perftest play file [seconds]   CPU seconds of the whole process and of the main thread while the file plays
//   perftest ui                    time to build the menu bar, the Settings pages and Flick Help
// A parked transparent window isn't composited, so this measures Flick's own work (decoding, timers, UI updates),
// not the window server's. Never takes focus.
//   swiftc -O -swift-version 5 -target arm64-apple-macos14 -o Bench/perftest/perftest $(print -l Player/*.swift | grep -v /main.swift) \
//     Bench/Park.swift Bench/perftest/main.swift -I Player/CFFmpeg -Xcc -IVendor/ffmpeg/include -Xcc -IVendor/lame/include -L Vendor/ffmpeg/lib -L Vendor/lame/lib \
//     -Xlinker -rpath -Xlinker $PWD/Vendor/ffmpeg/lib -Xlinker -rpath -Xlinker $PWD/Vendor/lame/lib
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "perf test")

func procCPU() -> Double {
    var r = rusage(); getrusage(RUSAGE_SELF, &r)
    return Double(r.ru_utime.tv_sec) + Double(r.ru_utime.tv_usec) / 1e6 + Double(r.ru_stime.tv_sec) + Double(r.ru_stime.tv_usec) / 1e6
}
func mainCPU() -> Double {
    var info = thread_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(mach_thread_self(), thread_flavor_t(THREAD_BASIC_INFO), $0, &count) } }
    guard kr == KERN_SUCCESS else { return 0 }
    return Double(info.user_time.seconds) + Double(info.user_time.microseconds) / 1e6 + Double(info.system_time.seconds) + Double(info.system_time.microseconds) / 1e6
}
func ms(_ n: Int = 1, _ body: () -> Void) -> Double {
    let t = CACurrentMediaTime()
    for _ in 0..<n { body() }
    return (CACurrentMediaTime() - t) * 1000 / Double(n)
}

let args = CommandLine.arguments
if args.count > 2, args[1] == "play" {
    let secs = args.count > 3 ? Double(args[3]) ?? 12 : 12
    let wc = PlayerWindowController(url: URL(fileURLWithPath: args[2]))
    _ = adopt(wc.window!)
    var waited = 0.0
    while wc.view.backend == nil && !wc.view.openFailed && waited < 20 { spin(0.1); waited += 0.1 }
    guard let b = wc.view.backend else { print("no player"); exit(1) }
    spin(1.5)                                      // let the open settle (index, captions, first frames)
    // phase 1: controls showing (the 30 Hz UI clock); phase 2: after they hide (4 Hz)
    for phase in ["controls shown", "controls hidden"] {
        if phase == "controls hidden" { RunLoop.main.run(until: Date().addingTimeInterval(4)) }       // they fade after a few seconds without the mouse
        let p0 = procCPU(), m0 = mainCPU(), t0 = CACurrentMediaTime(), c0 = b.currentSeconds
        RunLoop.main.run(until: Date().addingTimeInterval(secs / 2))                                    // one call: no harness loop on the main thread
        let wall = CACurrentMediaTime() - t0
        print(String(format: "%@ %@ | %@ | process %.1f%% of a core, main thread %.2f%% | clock moved %.1f s in %.1f s",
                     (args[2] as NSString).lastPathComponent, String(describing: type(of: b)), phase,
                     (procCPU() - p0) / wall * 100, (mainCPU() - m0) / wall * 100, b.currentSeconds - c0, wall))
    }
    exit(0)
}

if args.count > 1, args[1] == "reloadloop" {            // for `sample`: where does a Settings rebuild spend its time?
    let s = SettingsWindowController.shared
    for _ in 0..<12 { s.reload() }
    exit(0)
}

// ui
let app = AppDelegate()
NSApp.delegate = app
print(String(format: "MainMenu.build            %.2f ms", ms(20) { NSApp.mainMenu = MainMenu.build(app) }))
var t = CACurrentMediaTime()
let settings = SettingsWindowController.shared
_ = adopt(settings.window!)                                  // parked and transparent, but a real visible window
print(String(format: "Settings first open (General)   %.1f ms", (CACurrentMediaTime() - t) * 1000))
t = CACurrentMediaTime()
settings.select(tab: 1)
print(String(format: "Shortcuts page, first screenful %.1f ms", (CACurrentMediaTime() - t) * 1000))
t = CACurrentMediaTime()
RunLoop.main.run(until: Date().addingTimeInterval(1.5))      // the remaining rows arrive a few per turn
print(String(format: "Settings reload (per edit)      %.1f ms", ms(5) { settings.reload() }))
// one real edit: change a value, as recording a key does
print(String(format: "One edit, saved and shown       %.1f ms", ms(5) { Shortcuts.shared.items[1].value += 0.01; settings.reload() }))
settings.select(tab: 0)
print(String(format: "General page becomes active     %.1f ms", ms(5) { NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp) }))
settings.window?.orderOut(nil)
print(String(format: "…with Settings closed           %.2f ms", ms(5) { NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp) }))
HelpWindow.shared.window?.alphaValue = 0
print(String(format: "Help show                 %.1f ms", ms(5) { HelpWindow.shared.show() }))
HelpWindow.shared.window?.orderOut(nil)
let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "m", charactersIgnoringModifiers: "m", isARepeat: false, keyCode: 46)!
print(String(format: "Shortcuts.match           %.4f ms", ms(2000) { _ = Shortcuts.shared.match(e) }))
exit(0)

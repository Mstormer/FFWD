import AppKit
// Measures what the app itself costs, off screen and muted, so a change can be compared before and after:
//   perftest play file [seconds]   CPU seconds of the whole process and of the main thread while the file plays
//   perftest memory                time of one played-position save (what the 5 s tick costs the main thread) with a 2000-entry table
//   perftest ui                    time to build the menu bar, the Settings pages and FFWD Help
// A parked transparent window isn't composited, so this measures FFWD's own work (decoding, timers, UI updates),
// not the window server's. Never takes focus.
//   swiftc -O -swift-version 5 -target arm64-apple-macos14 -o Bench/perftest/perftest $(print -l Player/*.swift | grep -v /main.swift) \
//     Bench/Park.swift Bench/perftest/main.swift -I Player/CFFmpeg -Xcc -IVendor/ffmpeg/include -Xcc -IVendor/lame/include -L Vendor/ffmpeg/lib -L Vendor/lame/lib \
//     -Xlinker -rpath -Xlinker $PWD/Vendor/ffmpeg/lib -Xlinker -rpath -Xlinker $PWD/Vendor/lame/lib
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "perf test")
// PERFTEST_HDR=vivid plays with Vivid HDR (never written to defaults). Each line also gives the memory footprint and the
// pictures queued / queued after their time (late = dropped by the display layer).
HDRMode.forTest = true
HDRMode.current = ProcessInfo.processInfo.environment["PERFTEST_HDR"] == "vivid" ? .vivid : .standard
FrameStats.on = true
func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
    return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
}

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
        FrameStats.counts.value = (0, 0)
        RunLoop.main.run(until: Date().addingTimeInterval(secs / 2))                                    // one call: no harness loop on the main thread
        let wall = CACurrentMediaTime() - t0
        let fs = FrameStats.counts.value
        print(String(format: "%@ %@ %@ | %@ | process %.1f%% of a core, main thread %.2f%% | clock moved %.1f s in %.1f s | footprint %.0f MB | frames %d, late %d",
                     (args[2] as NSString).lastPathComponent, String(describing: type(of: b)), HDRMode.current == .vivid ? "vivid" : "default", phase,
                     (procCPU() - p0) / wall * 100, (mainCPU() - m0) / wall * 100, b.currentSeconds - c0, wall, footprintMB(), fs.queued, fs.late))
    }
    exit(0)
}

if args.count > 2, args[1] == "mouse" {              // what one pointer move over the player costs the main thread (3000 events, playing, controls up)
    let wc = PlayerWindowController(url: URL(fileURLWithPath: args[2]))
    _ = adopt(wc.window!)
    var waited = 0.0
    while wc.view.backend == nil && !wc.view.openFailed && waited < 20 { spin(0.1); waited += 0.1 }
    spin(1.5)
    let ev = NSEvent.mouseEvent(with: .mouseMoved, location: NSPoint(x: 300, y: 200), modifierFlags: [], timestamp: 0, windowNumber: wc.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
    for _ in 0..<200 { wc.view.mouseMoved(with: ev) }                                  // warm up
    var runs: [Double] = []
    for _ in 0..<5 { runs.append(ms(3000) { wc.view.mouseMoved(with: ev) } * 1000) }   // µs per event
    runs.sort()
    print(String(format: "pointer move: median %.1f µs per event (min %.1f, max %.1f over 5 runs of 3000)", runs[2], runs[0], runs[4]))
    exit(0)
}
if args.count > 1, args[1] == "scrubber" {            // a pointer move over the timeline, drawn (what the bar costs the main thread per hover event)
    let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 60), styleMask: [.borderless], backing: .buffered, defer: false)
    let bar = Scrubber(frame: NSRect(x: 0, y: 20, width: 900, height: 24))
    bar.marks = (1..<40).map { Double($0) / 40 }
    win.contentView?.addSubview(bar); _ = adopt(win); spin(0.3)
    let ev = NSEvent.mouseEvent(with: .mouseMoved, location: NSPoint(x: 300, y: 30), modifierFlags: [], timestamp: 0, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
    for _ in 0..<100 { bar.mouseMoved(with: ev); win.displayIfNeeded() }
    var runs: [Double] = []
    for _ in 0..<5 { runs.append(ms(2000) { bar.mouseMoved(with: ev); win.displayIfNeeded() } * 1000) }
    runs.sort()
    print(String(format: "hover event with redraw: median %.1f µs (min %.1f, max %.1f over 5 runs of 2000)", runs[2], runs[0], runs[4]))
    exit(0)
}
if args.count > 1, args[1] == "badge" {               // one volume-swipe event: the badge's image, text, frame and announcement
    let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 500), styleMask: [.borderless], backing: .buffered, defer: false)
    let badge = VolumeBadge(frame: .zero)
    win.contentView?.addSubview(badge); _ = adopt(win); spin(0.3)
    var v: Float = 0.5
    for _ in 0..<100 { badge.show(v, muted: false, in: NSRect(x: 0, y: 0, width: 900, height: 500)) }
    var runs: [Double] = []
    for _ in 0..<5 { runs.append(ms(2000) { v = v >= 1.99 ? 0.1 : v + 0.01; badge.show(v, muted: false, in: NSRect(x: 0, y: 0, width: 900, height: 500)) } * 1000) }
    runs.sort()
    print(String(format: "volume badge update: median %.1f µs (min %.1f, max %.1f over 5 runs of 2000)", runs[2], runs[0], runs[4]))
    exit(0)
}
if args.count > 2, args[1] == "open" {                 // a fresh process opening a file: window made, player ready, scrub engine ready (ms from the start)
    let t0 = CACurrentMediaTime()
    let wc = PlayerWindowController(url: URL(fileURLWithPath: args[2]))
    _ = adopt(wc.window!)
    let made = (CACurrentMediaTime() - t0) * 1000
    var ready = -1.0, engine = -1.0
    while engine < 0, CACurrentMediaTime() - t0 < 20 {
        spin(0.002)
        if ready < 0, wc.view.backend != nil { ready = (CACurrentMediaTime() - t0) * 1000 }
        if wc.view.engineReady { engine = (CACurrentMediaTime() - t0) * 1000 }
    }
    print(String(format: "%@: window made %.0f ms, player ready %.0f ms, scrub engine ready %.0f ms", (args[2] as NSString).lastPathComponent, made, ready, engine))
    exit(0)
}
if args.count > 1, args[1] == "memory" {
    var t: [String: [Double]] = [:]
    for n in 0..<2000 { t["/Users/test/Movies/clip\(n).mp4|\(1000 + n)"] = [Double(n % 90) + 10, 1.7e9 + Double(n)] }
    UserDefaults.standard.set(t, forKey: "positions")
    let url = URL(fileURLWithPath: "/Users/test/Movies/clip7.mp4")
    var samples: [Double] = []
    for k in 0..<300 { samples.append(ms { PlaybackMemory.save(url, at: 20 + Double(k % 50), duration: 3000) }) }
    samples.sort()
    print(String(format: "one position save with 2000 entries: median %.3f ms, p90 %.3f ms, max %.3f ms", samples[150], samples[270], samples.last!))
    UserDefaults.standard.removeObject(forKey: "positions")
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
for _ in 0..<3 {   // switching back and forth, the way a click does (time spent blocking the main thread, then the animation runs out)
    var a = CACurrentMediaTime(); settings.select(tab: 0); let toGeneral = (CACurrentMediaTime() - a) * 1000
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    a = CACurrentMediaTime(); settings.select(tab: 1); let toShortcuts = (CACurrentMediaTime() - a) * 1000
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    print(String(format: "Tab switch: to General %.1f ms, to Shortcuts %.1f ms", toGeneral, toShortcuts))
}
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

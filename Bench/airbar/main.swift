// The control bar's AirPlay button, off and on a TV, as pictures: airbar out-dir
import AppKit
import AVFoundation
import ScreenCaptureKit
NSApplication.shared.setActivationPolicy(.prohibited)
let out = CommandLine.arguments[1], p = AVPlayer()
for (n, w, tv) in [("off", 760.0, false), ("tv", 760, true), ("tv-narrow", 420, true)] {
    let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: w, height: 56), styleMask: .borderless, backing: .buffered, defer: false); win.isReleasedWhenClosed = false
    let host = NSView(frame: win.contentLayoutRect); host.wantsLayer = true; host.layer?.backgroundColor = NSColor(white: 0.12, alpha: 1).cgColor
    win.appearance = NSAppearance(named: .darkAqua); win.contentView = host
    let c = ControlBar(frame: host.bounds); host.addSubview(c); c.setTime(400, playing: true); c.setAirPlay(onTV: tv, name: tv ? "Living Room" : nil, player: tv ? p : nil, available: true); c.layoutSubtreeIfNeeded()
    c.alphaValue = 1; let keep = adopt(win); park(); spin(0.4)
    let cfg = SCStreamConfiguration(); cfg.width = Int(w * 2); cfg.height = 112; cfg.showsCursor = false
    if let i = capture(win, cfg) { try! NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/\(n).png")) } else { print("no picture", n) }
    _ = keep; win.close()
}

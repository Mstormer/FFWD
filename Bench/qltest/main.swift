import AppKit
import Quartz
import ScreenCaptureKit

// Quick Look through the real system path in a parked window (Bench/Park.swift: off the mouse's screen, transparent except at
// capture): each file is set on a QLPreviewView; after QL_WAIT seconds (default 5) the window is captured and the picture's
// spread of brightness reported (flat = nothing drawn). FFWD's extension logs what it got ("open"/"result", subsystem
// com.amplifyinteractions.ffwd.preview), read with /usr/bin/log. QL_SHOTS=dir saves each capture. Files: argv.
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 270), styleMask: .borderless, backing: .buffered, defer: false)
let obs = adopt(w)
let qv = QLPreviewView(frame: w.contentView!.bounds, style: .normal)!
qv.autoresizingMask = [.width, .height]
w.contentView!.addSubview(qv)
let wait = Double(ProcessInfo.processInfo.environment["QL_WAIT"] ?? "") ?? 5, shots = ProcessInfo.processInfo.environment["QL_SHOTS"]
spin(0.5)
for (i, path) in CommandLine.arguments.dropFirst().enumerated() {
    let name = (path as NSString).lastPathComponent
    qv.previewItem = URL(fileURLWithPath: path) as NSURL
    spin(wait)
    let cfg = SCStreamConfiguration(); cfg.width = 480; cfg.height = 270
    guard let img = capture(w, cfg) else { print(name, "no capture"); continue }
    let rep = NSBitmapImageRep(cgImage: img)
    var vals: [Double] = []
    for y in stride(from: 20, to: rep.pixelsHigh - 60, by: 6) { for x in stride(from: 20, to: rep.pixelsWide - 20, by: 6) {
        if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) { vals.append(Double(c.redComponent + c.greenComponent + c.blueComponent) / 3 * 255) } } }
    let mean = vals.reduce(0, +) / Double(max(1, vals.count)), sd = (vals.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(max(1, vals.count))).squareRoot()
    print(String(format: "%-24@ mean %5.1f spread %5.1f %@", name as NSString, mean, sd, sd < 3 ? "FLAT" : "picture"))
    if let d = shots { try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(d)/\(i)-\(name).png")) }
}
qv.close()
obs.forEach { NotificationCenter.default.removeObserver($0) }

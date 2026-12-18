import AVFoundation
import AppKit

/// A 10-band sound equalizer (GitHub issue 16; owner 2026-12-18: on the Audio/Visual page of Settings). Octave bands from 31 Hz to
/// 16 kHz, ±12 dB each, peaking filters one octave wide. FFWD's own players run it as an `AVAudioUnitEQ` in their engine; files
/// AVPlayer plays get the same filters in the audio tap (`EQFilters`). Off, or with every band at 0, nothing is in the signal path.
struct EQPreset: Codable, Equatable {
    var name: String
    var gains: [Float]
}

enum AudioEQ {
    static let bands: [Float] = [31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let range: Float = 12
    /// A slider moved: the sound follows, no badge.
    static let changed = Notification.Name("FFWDEqualizerChanged")
    /// Switched on or off, or a preset chosen: every player shows a badge.
    static let announced = Notification.Name("FFWDEqualizerAnnounced")
    static let builtIn: [EQPreset] = [
        EQPreset(name: "Flat", gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        EQPreset(name: "Bass Boost", gains: [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]),
        EQPreset(name: "Bass Reducer", gains: [-6, -5, -4, -2, 0, 0, 0, 0, 0, 0]),
        EQPreset(name: "Treble Boost", gains: [0, 0, 0, 0, 0, 1, 2, 4, 5, 6]),
        EQPreset(name: "Treble Reducer", gains: [0, 0, 0, 0, 0, -1, -2, -4, -5, -6]),
        EQPreset(name: "Voice", gains: [-4, -3, -2, 0, 2, 4, 4, 3, 0, -2]),
        EQPreset(name: "Loudness", gains: [6, 4, 2, 0, -1, 0, -1, 1, 4, 5]),
        EQPreset(name: "Small Speakers", gains: [-6, -4, 2, 3, 2, 1, 1, 2, 3, 2]),
    ]

    static var on: Bool {
        get { UserDefaults.standard.bool(forKey: "eqOn") }
        set { UserDefaults.standard.set(newValue, forKey: "eqOn"); post(announce: newValue ? L("Equalizer On") : L("Equalizer Off")) }
    }
    static var gains: [Float] {
        get {
            let g = (UserDefaults.standard.array(forKey: "eqGains") as? [Double])?.map { Float($0) } ?? []
            return g.count == bands.count ? g.map { max(-range, min(range, $0)) } : Array(repeating: 0, count: bands.count)
        }
        set { UserDefaults.standard.set(newValue.map { Double($0) }, forKey: "eqGains"); post() }
    }
    /// The owner's own presets, after the built-in ones.
    static var saved: [EQPreset] {
        get { (UserDefaults.standard.data(forKey: "eqPresets")).flatMap { try? JSONDecoder().decode([EQPreset].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "eqPresets") }
    }
    static var all: [EQPreset] { builtIn + saved }
    /// The preset the bands match now (nil = Custom).
    static var current: EQPreset? { let g = gains; return all.first { $0.gains == g } }
    static func choose(_ p: EQPreset) {
        UserDefaults.standard.set(p.gains.map { Double($0) }, forKey: "eqGains")
        if !on { UserDefaults.standard.set(true, forKey: "eqOn") }
        post(announce: String(format: L("Equalizer: %@"), L(p.name)))
    }
    /// What the players apply: nil when off or flat.
    static var active: [Float]? { on && gains.contains { $0 != 0 } ? gains : nil }

    private static func post(announce: String? = nil) {
        NotificationCenter.default.post(name: changed, object: nil)
        if let announce { NotificationCenter.default.post(name: announced, object: announce) }
    }

    static func makeUnit() -> AVAudioUnitEQ {
        let u = AVAudioUnitEQ(numberOfBands: bands.count)
        for (b, f) in zip(u.bands, bands) { b.filterType = .parametric; b.frequency = f; b.bandwidth = 1; b.gain = 0; b.bypass = false }
        apply(to: u)
        return u
    }
    static func apply(to u: AVAudioUnitEQ) {
        guard let g = active else { u.bypass = true; return }
        for (b, v) in zip(u.bands, g) { b.gain = v }
        u.bypass = false
    }
}

/// The same bands for the AVPlayer tap: RBJ peaking biquads, one octave wide, per channel. Settings are read on the main thread
/// (`set`); the tap's thread picks up a new set at its next buffer (`version`).
final class EQFilters {
    private let lock = NSLock()
    private var pending: [Float]?             // gains, nil = off
    private var version = 0, seen = -1
    private var coeffs: [(b0: Float, b1: Float, b2: Float, a1: Float, a2: Float)] = []
    private var state: [[(Float, Float, Float, Float)]] = []      // per channel, per band: x1, x2, y1, y2
    private var rate: Double = 48000
    var isOn: Bool { lock.lock(); defer { lock.unlock() }; return pending != nil }

    func set(_ g: [Float]?) { lock.lock(); pending = g; version &+= 1; lock.unlock() }
    func prepare(rate r: Double) { lock.lock(); rate = r > 0 ? r : 48000; seen = -1; lock.unlock() }

    /// On the tap's thread. Non-interleaved float buffers (one per channel) or one interleaved buffer of `channels`.
    func process(_ list: UnsafeMutableAudioBufferListPointer, frames: Int) {
        guard lock.try() else { return }                   // never wait on the audio thread: a buffer goes unfiltered at worst
        if seen != version {
            seen = version
            coeffs = pending.map { g in zip(AudioEQ.bands, g).compactMap { f, db in db == 0 ? nil : Self.peak(Double(f), Double(db), rate) } } ?? []
        }
        lock.unlock()
        guard !coeffs.isEmpty else { return }
        let bufs = Array(list)
        let channels = bufs.count == 1 ? Int(bufs[0].mNumberChannels) : bufs.count
        if state.count != channels || state.first?.count != coeffs.count { state = Array(repeating: Array(repeating: (0, 0, 0, 0), count: coeffs.count), count: channels) }
        for (bi, b) in bufs.enumerated() {
            guard let p = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let stride = Int(b.mNumberChannels), n = min(frames, Int(b.mDataByteSize) / 4 / max(1, stride))
            for c in 0..<stride {
                let ch = bufs.count == 1 ? c : bi
                guard ch < state.count else { continue }
                for (k, q) in coeffs.enumerated() {
                    var (x1, x2, y1, y2) = state[ch][k]
                    for i in 0..<n {
                        let x = p[i * stride + c]
                        let y = q.b0 * x + q.b1 * x1 + q.b2 * x2 - q.a1 * y1 - q.a2 * y2
                        x2 = x1; x1 = x; y2 = y1; y1 = y
                        p[i * stride + c] = y
                    }
                    state[ch][k] = (x1, x2, y1, y2)
                }
            }
        }
    }

    /// RBJ cookbook peaking EQ, bandwidth one octave.
    static func peak(_ f: Double, _ db: Double, _ fs: Double) -> (b0: Float, b1: Float, b2: Float, a1: Float, a2: Float)? {
        guard f < fs * 0.49 else { return nil }            // 16 kHz at 22.05 kHz audio: left out
        let a = pow(10, db / 40), w = 2 * Double.pi * f / fs
        let alpha = sin(w) * sinh(log(2) / 2 * 1 * w / sin(w))
        let a0 = 1 + alpha / a
        return (Float((1 + alpha * a) / a0), Float(-2 * cos(w) / a0), Float((1 - alpha * a) / a0), Float(-2 * cos(w) / a0), Float((1 - alpha / a) / a0))
    }
}

/// Settings › Audio/Visual › Sound: on/off, presets, and ten sliders.
final class EqualizerSection: NSObject {
    let view: NSView
    private let toggle = NSButton(checkboxWithTitle: L("Equalizer"), target: nil, action: nil)
    private let preset = NSPopUpButton(), save = NSButton(), remove = NSButton()
    private let spatialCheck = NSButton(checkboxWithTitle: L("Spatial audio with head tracking"), target: nil, action: nil)
    private var sliders: [NSSlider] = [], figures: [NSTextField] = []
    private var observer: NSObjectProtocol?

    init(hint: (String) -> NSView) {
        for b in [save, remove] { b.bezelStyle = .rounded }
        save.title = L("Save Preset…"); remove.title = L("Delete")
        let top = NSStackView(views: [toggle, preset, save, remove]); top.spacing = 8
        let row = NSStackView(); row.spacing = 14; row.alignment = .top
        for f in AudioEQ.bands {
            let sl = NSSlider(value: 0, minValue: Double(-AudioEQ.range), maxValue: Double(AudioEQ.range), target: nil, action: nil)
            sl.isVertical = true; sl.isContinuous = true; sl.tag = sliders.count
            sl.numberOfTickMarks = 3; sl.allowsTickMarkValuesOnly = false
            sl.heightAnchor.constraint(equalToConstant: 110).isActive = true
            let name = f >= 1000 ? "\(Int(f / 1000)) kHz" : f == f.rounded() ? "\(Int(f)) Hz" : String(format: "%.1f Hz", f)
            sl.setAccessibilityLabel(name)
            let fig = NSTextField(labelWithString: "0"); fig.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular); fig.alignment = .center
            let lab = NSTextField(labelWithString: f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))"); lab.font = .systemFont(ofSize: 11); lab.textColor = .secondaryLabelColor; lab.alignment = .center
            let col = NSStackView(views: [fig, sl, lab]); col.orientation = .vertical; col.spacing = 4; col.alignment = .centerX
            col.widthAnchor.constraint(equalToConstant: 38).isActive = true
            sliders.append(sl); figures.append(fig); row.addArrangedSubview(col)
        }
        let h = hint(L("Ten bands from 31 Hz to 16 kHz, 12 dB up or down. Moving a slider changes the sound at once and turns the equalizer on. Live streams (HLS) play without it."))
        let centred = NSStackView(views: [row]); centred.orientation = .vertical; centred.alignment = .centerX
        centred.widthAnchor.constraint(equalToConstant: 530).isActive = true
        let shText = NSTextField(wrappingLabelWithString: L("Puts the sound around you on AirPods and other headphones, and with head tracking it stays put as you turn your head. Stereo and surround both work. Files macOS plays itself (web videos, AirPlay, files with built-in captions) follow the Spatial Audio choice in Control Center instead."))
        shText.font = .systemFont(ofSize: 11); shText.textColor = .secondaryLabelColor
        shText.preferredMaxLayoutWidth = 508; shText.widthAnchor.constraint(equalToConstant: 508).isActive = true
        let sh = NSStackView(views: [shText]); sh.edgeInsets = NSEdgeInsets(top: 0, left: 22, bottom: 0, right: 0)
        let stack = NSStackView(views: [top, centred, h, spatialCheck, sh]); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 8
        stack.setCustomSpacing(12, after: top); stack.setCustomSpacing(4, after: centred); stack.setCustomSpacing(20, after: h)
        stack.setCustomSpacing(2, after: spatialCheck)
        view = stack
        super.init()
        toggle.target = self; toggle.action = #selector(toggled)
        spatialCheck.target = self; spatialCheck.action = #selector(spatialToggled)
        preset.target = self; preset.action = #selector(picked)
        save.target = self; save.action = #selector(savePreset)
        remove.target = self; remove.action = #selector(removePreset)
        for s in sliders { s.target = self; s.action = #selector(slid(_:)) }
        sync()
        observer = NotificationCenter.default.addObserver(forName: AudioEQ.announced, object: nil, queue: .main) { [weak self] _ in self?.sync() }
    }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    var slidersForTest: [NSSlider] { sliders }

    @objc private func spatialToggled() { SpatialAudio.on = spatialCheck.state == .on }
    func sync() {
        spatialCheck.state = SpatialAudio.on ? .on : .off
        toggle.state = AudioEQ.on ? .on : .off
        preset.removeAllItems()
        for (n, p) in AudioEQ.all.enumerated() {
            if n == AudioEQ.builtIn.count { preset.menu?.addItem(.separator()) }
            preset.addItem(withTitle: n < AudioEQ.builtIn.count ? L(p.name) : p.name); preset.lastItem?.tag = n
        }
        let cur = AudioEQ.current
        if let cur, let i = AudioEQ.all.firstIndex(of: cur) { preset.selectItem(withTag: i) }
        else { preset.menu?.addItem(.separator()); preset.addItem(withTitle: L("Custom")); preset.lastItem?.tag = -1; preset.selectItem(withTag: -1) }
        remove.isEnabled = cur.map { p in AudioEQ.saved.contains(p) } ?? false
        let g = AudioEQ.gains
        for (n, s) in sliders.enumerated() { s.doubleValue = Double(g[n]); figures[n].stringValue = Self.figure(g[n]) }
    }
    private static func figure(_ v: Float) -> String { let i = Int(v.rounded()); return i > 0 ? "+\(i)" : "\(i)" }

    @objc private func toggled() { AudioEQ.on = toggle.state == .on }
    @objc private func picked() { let t = preset.selectedTag(); guard t >= 0, t < AudioEQ.all.count else { return }; AudioEQ.choose(AudioEQ.all[t]); sync() }
    @objc private func slid(_ s: NSSlider) {
        let v = Float(s.doubleValue.rounded()); s.doubleValue = Double(v)
        var g = AudioEQ.gains; g[s.tag] = v
        figures[s.tag].stringValue = Self.figure(v)
        if !AudioEQ.on { UserDefaults.standard.set(true, forKey: "eqOn"); toggle.state = .on }
        AudioEQ.gains = g
        // the menu follows without rebuilding mid-drag
        if let cur = AudioEQ.current, let i = AudioEQ.all.firstIndex(of: cur) { preset.selectItem(withTag: i) }
        else if preset.menu?.item(withTag: -1) == nil { preset.menu?.addItem(.separator()); preset.addItem(withTitle: L("Custom")); preset.lastItem?.tag = -1; preset.selectItem(withTag: -1) }
        else { preset.selectItem(withTag: -1) }
        remove.isEnabled = AudioEQ.current.map { AudioEQ.saved.contains($0) } ?? false
    }
    @objc private func savePreset() {
        guard let w = view.window else { return }
        let a = NSAlert(); a.messageText = L("Save Equalizer Preset")
        let f = NSTextField(string: ""); f.placeholderString = L("Name"); f.frame = NSRect(x: 0, y: 0, width: 240, height: 24); a.accessoryView = f
        a.addButton(withTitle: L("Save")); a.addButton(withTitle: L("Cancel")); a.window.initialFirstResponder = f
        a.beginSheetModal(for: w) { [weak self] r in
            let name = String(f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
            guard r == .alertFirstButtonReturn, !name.isEmpty else { return }
            var s = AudioEQ.saved.filter { $0.name != name }; s.append(EQPreset(name: name, gains: AudioEQ.gains)); AudioEQ.saved = s
            self?.sync()
        }
    }
    @objc private func removePreset() {
        guard let cur = AudioEQ.current else { return }
        AudioEQ.saved = AudioEQ.saved.filter { $0 != cur }; sync()
    }
}

/// Spatial audio with head tracking for AirPods and other headphones (owner 2026-12-18, "like Safari when listening to music").
/// FFWD's own players send their sound through an `AVAudioEnvironmentNode` (Apple's spatial mixer: the output type follows the
/// device, head tracking on macOS 15 and later) as an ambience bed, so stereo and surround sit around the listener. Files AVPlayer
/// plays are left to the system (it allows spatial audio for video by default; Control Center switches it). Off: straight out.
enum SpatialAudio {
    static let changed = Notification.Name("FFWDSpatialAudioChanged")
    static var on: Bool {
        get { UserDefaults.standard.bool(forKey: "spatialAudio") }
        set {
            UserDefaults.standard.set(newValue, forKey: "spatialAudio")
            NotificationCenter.default.post(name: changed, object: nil)
            NotificationCenter.default.post(name: AudioEQ.announced, object: newValue ? L("Spatial Audio On") : L("Spatial Audio Off"))
        }
    }
    static func makeNode() -> AVAudioEnvironmentNode {
        let n = AVAudioEnvironmentNode()
        n.renderingAlgorithm = .auto
        n.outputType = .auto
        if #available(macOS 15.0, *) { n.isListenerHeadTrackingEnabled = true }
        return n
    }
    /// The bus feeding the environment node: an ambience bed (each channel placed as its speaker would be), not a point source.
    static func prepare(input: AVAudioMixing) {
        input.renderingAlgorithm = .auto
        input.sourceMode = .ambienceBed
    }
}

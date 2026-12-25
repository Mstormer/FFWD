import AppKit

/// The picture sliders over the video (a user, 2026-12-20: IINA's slide-in panel instead of a trip to Settings). The same
/// figures and rules as Settings › Audio/Visual › Picture: moving a slider in Default or Vivid makes a preset from that mode.
/// Slides in from the player's right edge; Video › Picture Controls (⌥H), its ✕ or Escape closes it.
final class PictureControls: NSVisualEffectView {
    static let width: CGFloat = 264
    private let mode = NSPopUpButton(), reset = NSButton(), close = NSButton(), trash = NSButton()
    private var sliders: [NSSlider] = [], figures: [NSTextField] = []
    private var observers: [NSObjectProtocol] = []
    var onClose: (() -> Void)?
    private static var rows: [(String, Double, WritableKeyPath<PicturePreset, Double>)] { Picture.sliderRows }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 300))
        material = .hudWindow; blendingMode = .withinWindow; state = .active; appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true; layer?.cornerRadius = 12; layer?.masksToBounds = true; layer?.backgroundColor = NSColor(white: 0.08, alpha: 0.78).cgColor   // over video the material alone took the picture's colours
        let title = NSTextField(labelWithString: L("Picture")); title.font = .systemFont(ofSize: 13, weight: .semibold)
        close.bezelStyle = .accessoryBarAction; close.isBordered = false
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: L("Close"))
        close.target = self; close.action = #selector(closeTapped); close.setAccessibilityLabel(L("Close Picture Controls"))
        let top = NSStackView(views: [title, NSView(), close]); top.distribution = .fill
        mode.target = self; mode.action = #selector(modeChanged); mode.controlSize = .small
        var views: [NSView] = [top, mode]
        for (n, r) in Self.rows.enumerated() {
            let name = NSTextField(labelWithString: L(r.0)); name.font = .systemFont(ofSize: 11); name.textColor = .secondaryLabelColor
            let fig = NSTextField(labelWithString: "0"); fig.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular); fig.alignment = .right
            fig.widthAnchor.constraint(equalToConstant: 40).isActive = true
            let head = NSStackView(views: [name, NSView(), fig])
            let sl = NSSlider(value: 0, minValue: -r.1, maxValue: r.1, target: self, action: #selector(slid(_:)))
            sl.tag = n; sl.isContinuous = true; sl.controlSize = .small; sl.setAccessibilityLabel(L(r.0))
            sliders.append(sl); figures.append(fig)
            let col = NSStackView(views: [head, sl]); col.orientation = .vertical; col.spacing = 2; col.alignment = .leading
            head.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true; sl.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true
            views.append(col)
        }
        reset.title = L("Reset Sliders"); reset.bezelStyle = .rounded; reset.controlSize = .small; reset.target = self; reset.action = #selector(resetSliders)
        trash.bezelStyle = .accessoryBarAction; trash.isBordered = false
        trash.image = NSImage(systemSymbolName: "trash", accessibilityDescription: L("Delete Preset"))
        trash.toolTip = L("Delete Preset"); trash.setAccessibilityLabel(L("Delete Preset"))
        trash.target = self; trash.action = #selector(deletePreset)
        let foot = NSStackView(views: [reset, NSView(), trash])
        views.append(foot)
        let stack = NSStackView(views: views); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 16, right: 12)
        stack.setCustomSpacing(16, after: mode)
        stack.translatesAutoresizingMaskIntoConstraints = false; addSubview(stack)
        for v in views { v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true }
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor), stack.topAnchor.constraint(equalTo: topAnchor)])
        frame.size.height = ceil(stack.fittingSize.height)
        sync()
        for n in [HDRMode.changed] {
            observers.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.sync() } })
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    func sync() {
        mode.removeAllItems(); mode.addItems(withTitles: Picture.titles)
        if !Picture.presets.isEmpty { mode.menu?.insertItem(.separator(), at: 2) }
        mode.menu?.addItem(.separator()); mode.addItem(withTitle: L("New Preset")); mode.lastItem?.tag = -1
        for (n, i) in mode.itemArray.filter({ !$0.isSeparatorItem && $0.tag != -1 }).enumerated() { i.tag = n }
        mode.selectItem(withTag: Picture.index)
        let p = Picture.active, shown = p ?? Picture.sliderBaseline
        reset.isEnabled = p.map { !$0.isNeutral } ?? false
        trash.isEnabled = p != nil              // Default and Vivid can't be deleted
        for (n, r) in Self.rows.enumerated() { let v = shown[keyPath: r.2]; sliders[n].doubleValue = v; figures[n].stringValue = Picture.figure(n, v) }
    }
    @objc private func modeChanged() { if mode.selectedTag() == -1 { Picture.add() } else { Picture.index = mode.selectedTag() } }
    @objc private func slid(_ s: NSSlider) {
        guard let p = Picture.slide(s) else { return }
        figures[s.tag].stringValue = Picture.figure(s.tag, p[keyPath: Self.rows[s.tag].2]); reset.isEnabled = !p.isNeutral
    }
    @objc private func resetSliders() {
        guard var p = Picture.active else { return }
        for r in Self.rows { p[keyPath: r.2] = 0 }
        Picture.update(p, live: true); sync()
    }
    /// Deletes the preset in use at once (its base mode stays); no confirmation, like the Delete button in Settings.
    @objc private func deletePreset() { Picture.removeActive() }
    @objc private func closeTapped() { onClose?() }
    // clicks, double-clicks and swipes on the panel stay on it (the player under it would play, go full screen or seek)
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override func cancelOperation(_ sender: Any?) { onClose?() }
    var slidersForTest: [NSSlider] { sliders }
}

/// The sliders' part shared by the panel over the video and Settings › Appearance.
extension Picture {
    static let sliderRows: [(String, Double, WritableKeyPath<PicturePreset, Double>)] = [
        ("Brightness", 100, \.brightness), ("Contrast", 100, \.contrast), ("Saturation", 100, \.saturation), ("Gamma", 100, \.gamma), ("Hue", 180, \.hue)]
    /// What the sliders show with no preset chosen: zeros in Default, Vivid's look in Vivid.
    static var sliderBaseline: PicturePreset {
        var b = PicturePreset(name: "")
        if HDRMode.current == .vivid { b.gamma = Picture.vividLook.gamma; b.saturation = Picture.vividLook.saturation }
        return b
    }
    static func figure(_ n: Int, _ v: Double) -> String { let i = Int(v.rounded()); return n == 4 ? "\(i)°" : i > 0 ? "+\(i)" : "\(i)" }
    /// Every move of a slider goes to the video at once. In Default or Vivid the first move makes a preset from that mode.
    /// Returns the preset as changed (nil: nothing to do).
    static func slide(_ s: NSSlider) -> PicturePreset? {
        let v = s.doubleValue.rounded(), key = sliderRows[s.tag].2       // every whole figure can be chosen (a hold at the middle skipped ±1 and ±2: owner 2026-12-13)
        if active == nil { guard v != sliderBaseline[keyPath: key] else { return nil }; add(); s.doubleValue = v }
        guard var p = active else { return nil }
        p[keyPath: key] = v
        update(p, live: true)
        return p
    }
}

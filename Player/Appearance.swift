import AppKit

/// How the player's controls look (owner 2026-12-12: an alternate theme in the browser extension's style, Settings › Audio/Visual).
/// Both fade up from the bottom edge. Standard is white; FFWD only recolours the speed and the played part of the seek bar in
/// FFWD's coral, as the extension's overlay draws them (owner 2026-12-12: no dark bar, no new elements).
enum PlayerStyle: Int {
    case standard, ffwd
    static let changed = Notification.Name("FFWDPlayerStyleChanged")
    private static let key = "playerStyle"
    static var current: PlayerStyle {
        get { PlayerStyle(rawValue: UserDefaults.standard.integer(forKey: key)) ?? .standard }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key); NotificationCenter.default.post(name: changed, object: nil) }
    }
    /// FFWD's coral (the extension's #ff7a5c).
    static let coral = NSColor(srgbRed: 1, green: 0x7a / 255.0, blue: 0x5c / 255.0, alpha: 1)
    /// The pill's fill: near black, a little more opaque under Increase Contrast, solid under Reduce Transparency.
    static func pillColor() -> CGColor {
        let w = NSWorkspace.shared
        return NSColor(srgbRed: 15 / 255.0, green: 15 / 255.0, blue: 16 / 255.0,
                       alpha: w.accessibilityDisplayShouldReduceTransparency ? 1 : w.accessibilityDisplayShouldIncreaseContrast ? 0.97 : 0.86).cgColor
    }
}

/// Settings › Audio/Visual (was Appearance until 2026-12-18): how the controls look, the picture, and the sound's equalizer.
/// The picture part: (Default, Vivid and the owner's presets, 2026-12-13: sliders
/// that change the playing video as they move).
final class AppearancePane: NSObject {
    let view: NSView
    private let popup = NSPopUpButton(), ambient = NSPopUpButton()
    private var observers: [NSObjectProtocol] = []
    private let mode = NSPopUpButton(), base = NSPopUpButton(), rename = NSButton(), remove = NSButton(), reset = NSButton()
    private let baseLabel = NSTextField(labelWithString: "")
    private var sliders: [NSSlider] = [], figures: [NSTextField] = []
    let eqSection: EqualizerSection
    private static let rows: [(String, Double, WritableKeyPath<PicturePreset, Double>)] = [
        ("Brightness:", 100, \.brightness), ("Contrast:", 100, \.contrast), ("Saturation:", 100, \.saturation), ("Gamma:", 100, \.gamma), ("Hue:", 180, \.hue)]

    override init() {
        func heading(_ t: String) -> NSTextField { let h = NSTextField(labelWithString: t); h.font = .systemFont(ofSize: 15, weight: .semibold); return h }
        // one label column for the whole page (labels end at 84 pt), and each hint right under the control it explains, in the control column
        let labelW: CGFloat = 84, inset = labelW + 8
        func hint(_ t: String) -> NSView {
            let h = NSTextField(wrappingLabelWithString: t); h.font = .systemFont(ofSize: 11); h.textColor = .secondaryLabelColor
            h.preferredMaxLayoutWidth = 530 - inset; h.widthAnchor.constraint(equalToConstant: 530 - inset).isActive = true
            let box = NSStackView(views: [h]); box.edgeInsets = NSEdgeInsets(top: 0, left: inset, bottom: 0, right: 0); return box
        }
        func form(_ rows: [[NSView]]) -> NSGridView {
            let g = NSGridView(views: rows); g.rowSpacing = 8; g.columnSpacing = 8
            g.column(at: 0).xPlacement = .trailing; g.column(at: 0).width = labelW
            for r in 0..<g.numberOfRows { g.row(at: r).yPlacement = .center }
            return g
        }
        popup.addItems(withTitles: [L("Standard"), L("FFWD")])
        let row = form([[NSTextField(labelWithString: L("Controls:")), popup]])
        let styleHint = hint(L("Standard: white controls. FFWD: the speed and the played part of the seek bar in FFWD’s coral, like the browser extension."))
        let ambientRow = form([[NSTextField(labelWithString: L("Ambient:")), ambient]])
        let ambientHint = hint(L("How often the glow around the window follows the video while it plays (never while paused). ` turns Ambient Mode on and off (in full screen it lights the bars around the picture), ⇧` spreads it over every screen, and the menu bar and Dock hide while it is on."))

        for b in [rename, remove, reset] { b.bezelStyle = .rounded }
        rename.title = L("Rename…"); remove.title = L("Delete"); reset.title = L("Reset Sliders")
        let modeControls = NSStackView(views: [mode, rename, remove]); modeControls.spacing = 8
        let modeRow = form([[NSTextField(labelWithString: L("Mode:")), modeControls]])
        base.addItems(withTitles: [L("As macOS shows it (Default)"), L("Mapped by FFWD (Vivid)")])
        baseLabel.stringValue = L("HDR video:")
        let grid = NSGridView()
        grid.rowSpacing = 8; grid.columnSpacing = 8
        grid.addRow(with: [baseLabel, base])
        for (n, r) in Self.rows.enumerated() {
            let sl = NSSlider(value: 0, minValue: -r.1, maxValue: r.1, target: nil, action: nil)
            sl.isContinuous = true; sl.tag = n; sl.widthAnchor.constraint(equalToConstant: 362).isActive = true
            sl.numberOfTickMarks = 3; sl.allowsTickMarkValuesOnly = false                 // the middle mark is "untouched"
            let fig = NSTextField(labelWithString: "0"); fig.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular); fig.alignment = .right
            fig.widthAnchor.constraint(equalToConstant: 36).isActive = true
            let label = NSTextField(labelWithString: L(r.0))
            sl.setAccessibilityLabel(L(r.0).replacingOccurrences(of: ":", with: ""))
            sliders.append(sl); figures.append(fig)
            grid.addRow(with: [label, sl, fig])
        }
        grid.addRow(with: [NSGridCell.emptyContentView, reset])
        grid.column(at: 0).xPlacement = .trailing; grid.column(at: 0).width = labelW
        for r in 0..<grid.numberOfRows { grid.row(at: r).yPlacement = .center }
        let modeHint = hint(L("Default: macOS shows HDR video with your screen's extra brightness. Vivid: FFWD maps HDR itself for brighter mid-tones and fuller colour, and gives standard video deeper shadows and richer colour."))
        let pictureHint = hint(L("Move a slider and the playing video changes with it. In Default or Vivid that makes a new preset; one made in Vivid starts from Vivid's own figures (Gamma −8 and Saturation +3 on standard video), and Vivid stays as it is. Video › Picture lists the presets, and Next Picture Mode steps through them. Web videos, AirPlay, rotated files, files with built-in captions and screenshots stay unadjusted."))
        eqSection = EqualizerSection(hint: { t in
            let h = NSTextField(wrappingLabelWithString: t); h.font = .systemFont(ofSize: 11); h.textColor = .secondaryLabelColor
            h.preferredMaxLayoutWidth = 530; h.widthAnchor.constraint(equalToConstant: 530).isActive = true; return h })
        let stack = NSStackView(views: [heading(L("Player")), row, styleHint, ambientRow, ambientHint, heading(L("Picture")), modeRow, modeHint, grid, pictureHint, heading(L("Sound")), eqSection.view])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 8
        // a hint 4 pt under its control and 12 pt above the next; sections 28 pt apart; page edges as on every other page
        for v in [row, ambientRow, modeRow, grid] { stack.setCustomSpacing(4, after: v) }
        stack.setCustomSpacing(12, after: styleHint); stack.setCustomSpacing(28, after: ambientHint); stack.setCustomSpacing(12, after: modeHint); stack.setCustomSpacing(28, after: pictureHint)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        view = stack
        super.init()
        popup.target = self; popup.action = #selector(changed)
        ambient.target = self; ambient.action = #selector(ambientChanged)
        mode.target = self; mode.action = #selector(modeChanged)
        base.target = self; base.action = #selector(baseChanged)
        rename.target = self; rename.action = #selector(renamePreset)
        remove.target = self; remove.action = #selector(removePreset)
        reset.target = self; reset.action = #selector(resetSliders)
        for sl in sliders { sl.target = self; sl.action = #selector(slid(_:)) }
        sync(); syncPicture()
        let nc = NotificationCenter.default
        observers = [nc.addObserver(forName: PlayerStyle.changed, object: nil, queue: .main) { [weak self] _ in self?.sync() },
                     nc.addObserver(forName: AmbientRate.changed, object: nil, queue: .main) { [weak self] _ in self?.sync() },
                     nc.addObserver(forName: HDRMode.changed, object: nil, queue: .main) { [weak self] _ in self?.syncPicture() }]
    }
    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }
    var popupForTest: NSPopUpButton { popup }
    var slidersForTest: [NSSlider] { sliders }
    var modeTitlesForTest: [String] { mode.itemTitles }
    func sync() {
        popup.selectItem(at: PlayerStyle.current.rawValue)
        // the usual rates, and one set some other way (defaults) as its own item
        let now = AmbientRate.fps, list = Set(AmbientRate.choices + [now]).sorted()
        ambient.removeAllItems()
        for n in list { ambient.addItem(withTitle: String(format: L("%d times a second"), n)); ambient.lastItem?.tag = n }
        ambient.selectItem(withTag: now)
    }
    var ambientForTest: NSPopUpButton { ambient }
    @objc private func ambientChanged() { AmbientRate.fps = ambient.selectedTag() }
    @objc private func changed() { PlayerStyle.current = PlayerStyle(rawValue: popup.indexOfSelectedItem) ?? .standard }

    /// The menu and the sliders as the mode in use has them (not while a slider is being dragged: `slid` shows its own figure).
    func syncPicture() {
        mode.removeAllItems(); mode.addItems(withTitles: Picture.titles)
        if !Picture.presets.isEmpty { mode.menu?.insertItem(.separator(), at: 2) }
        mode.menu?.addItem(.separator()); mode.addItem(withTitle: L("New Preset")); mode.lastItem?.tag = -1
        for (n, i) in mode.itemArray.filter({ !$0.isSeparatorItem && $0.tag != -1 }).enumerated() { i.tag = n }
        mode.selectItem(withTag: Picture.index)
        let p = Picture.active
        rename.isEnabled = p != nil; remove.isEnabled = p != nil; reset.isEnabled = p.map { !$0.isNeutral } ?? false
        base.isEnabled = p != nil; baseLabel.textColor = p != nil ? .labelColor : .tertiaryLabelColor
        base.selectItem(at: HDRMode.current.rawValue)
        // Vivid itself can't be edited, but its sliders show what it does to standard video: the baseline a preset made from it starts at
        let shown = p ?? Self.baseline
        for (n, r) in Self.rows.enumerated() { let v = shown[keyPath: r.2]; sliders[n].doubleValue = v; figures[n].stringValue = Self.figure(n, v) }
    }
    /// What the sliders show with no preset chosen: zeros in Default, Vivid's look in Vivid.
    private static var baseline: PicturePreset {
        var b = PicturePreset(name: "")
        if HDRMode.current == .vivid { b.gamma = Picture.vividLook.gamma; b.saturation = Picture.vividLook.saturation }
        return b
    }
    private static func figure(_ n: Int, _ v: Double) -> String { let i = Int(v.rounded()); return n == 4 ? "\(i)°" : i > 0 ? "+\(i)" : "\(i)" }
    @objc private func modeChanged() { if mode.selectedTag() == -1 { Picture.add() } else { Picture.index = mode.selectedTag() } }
    @objc private func baseChanged() { guard var p = Picture.active else { return }; p.vivid = base.indexOfSelectedItem == 1; Picture.update(p, live: false) }
    /// Every move of a slider goes to the video at once. In Default or Vivid the first move makes a preset from that mode.
    @objc private func slid(_ s: NSSlider) {
        let n = s.tag, r = Self.rows[n]
        let v = s.doubleValue.rounded()                              // every whole figure can be chosen (a hold at the middle skipped ±1 and ±2: owner 2026-12-13)
        if Picture.active == nil { guard v != Self.baseline[keyPath: r.2] else { return }; Picture.add(); s.doubleValue = v }
        guard var p = Picture.active else { return }
        p[keyPath: r.2] = v; figures[n].stringValue = Self.figure(n, v); reset.isEnabled = !p.isNeutral
        Picture.update(p, live: true)
    }
    @objc private func resetSliders() {
        guard var p = Picture.active else { return }
        for r in Self.rows { p[keyPath: r.2] = 0 }
        Picture.update(p, live: true); syncPicture()
    }
    @objc private func removePreset() { Picture.removeActive() }
    @objc private func renamePreset() {
        guard let p = Picture.active, let w = view.window else { return }
        let a = NSAlert(); a.messageText = L("Rename Preset")
        let f = NSTextField(string: p.name); f.frame = NSRect(x: 0, y: 0, width: 240, height: 24); a.accessoryView = f
        a.addButton(withTitle: L("Rename")); a.addButton(withTitle: L("Cancel")); a.window.initialFirstResponder = f
        a.beginSheetModal(for: w) { r in
            let name = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard r == .alertFirstButtonReturn, !name.isEmpty, var q = Picture.active, q.id == p.id else { return }
            q.name = String(name.prefix(40)); Picture.update(q, live: false)
        }
    }
}

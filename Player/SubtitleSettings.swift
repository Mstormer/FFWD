import AppKit

/// FFWD's own subtitle look (Settings › Subtitles), over the system caption style: a text colour, and an outline drawn
/// around each letter with its own width and colour. Nothing set means the system style (Accessibility › Captions).
enum SubtitleStyle {
    static let changed = SubtitleSize.changed
    private static let ud = UserDefaults.standard
    private static func color(_ k: String) -> NSColor? {
        guard let h = ud.string(forKey: k), h.count == 8, let v = UInt32(h, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat(v >> 24 & 255) / 255, green: CGFloat(v >> 16 & 255) / 255, blue: CGFloat(v >> 8 & 255) / 255, alpha: CGFloat(v & 255) / 255)
    }
    private static func store(_ c: NSColor?, _ k: String) {
        guard let c = c?.usingColorSpace(.sRGB) else { ud.removeObject(forKey: k); post(); return }
        let v = [c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent].map { UInt32(($0 * 255).rounded()) }
        ud.set(String(format: "%02x%02x%02x%02x", v[0], v[1], v[2], v[3]), forKey: k); post()
    }
    private static func post() { NotificationCenter.default.post(name: changed, object: nil) }

    static let textKey = "subtitleTextColor", widthKey = "subtitleOutlineWidth", outlineKey = "subtitleOutlineColor"
    /// nil: the system's caption colour.
    static var textColor: NSColor? { get { color(textKey) } set { store(newValue, textKey) } }
    /// Outline width in points; 0: none (the system's shadow, if it has one).
    static let outlineWidths: [CGFloat] = [0, 1, 2, 3, 4]
    static var outlineWidth: CGFloat {
        get { CGFloat(ud.double(forKey: widthKey)) }
        set { ud.set(Double(newValue), forKey: widthKey); post() }
    }
    static var outlineColor: NSColor { get { color(outlineKey) ?? .black } set { store(newValue, outlineKey) } }

    static var isDefault: Bool { textColor == nil && outlineWidth == 0 && ud.string(forKey: outlineKey) == nil && SubtitleSize.scale == 1 && SubtitlePosition.percent == SubtitlePosition.standard && SecondSubtitle.isDefault }
    static func reset() {
        for k in [textKey, widthKey, outlineKey, SubtitlePosition.key] { ud.removeObject(forKey: k) }
        SecondSubtitle.reset()
        SubtitleSize.scale = 1                                  // posts `changed`
    }

    /// The attributes of the outline copy drawn BEHIND the text: stroke only, twice the width (it is centred on the letter's
    /// edge and the fill in front covers the inner half), so the letters keep their colour and shape.
    static func outline(fontSize: CGFloat) -> [NSAttributedString.Key: Any] {
        guard outlineWidth > 0, fontSize > 0 else { return [:] }
        return [.strokeColor: outlineColor, .strokeWidth: outlineWidth * 2 * 100 / fontSize, .foregroundColor: NSColor.clear]
    }
}

/// Settings › Subtitles: when they come on, which kind first, and how they look, with a preview.
final class SubtitlesPane: NSViewController {
    private let onCheck = NSButton(), prefer = NSPopUpButton(), size = NSPopUpButton()
    private let textWell = NSColorWell(), systemText = NSButton(), width = NSPopUpButton(), outlineWell = NSColorWell()
    private let resetButton = NSButton(title: L("Restore Defaults"), target: nil, action: nil)
    private let preview = NSTextField(labelWithString: L("The quick brown fox jumps over the lazy dog"))
    private let previewBack = NSTextField(labelWithString: "")
    private var previewScene: (CALayer, CALayer)?
    private let position = NSSlider(value: 8, minValue: 0, maxValue: 30, target: nil, action: nil)
    private var previewBottom: NSLayoutConstraint?
    // the second track (SecondSubtitle)
    private let place2 = NSPopUpButton(), size2 = NSPopUpButton()
    private let gap2 = NSSlider(value: 6, minValue: 0, maxValue: 60, target: nil, action: nil)
    private let preview2 = NSTextField(labelWithString: L("Le renard brun rapide saute par-dessus le chien"))
    private var preview2Above: NSLayoutConstraint?, preview2Top: NSLayoutConstraint?, preview2Bottom: NSLayoutConstraint?
    private static let sizes2: [CGFloat] = [50, 60, 70, 85, 100]
    private let regionW = NSSlider(value: 84, minValue: 40, maxValue: 100, target: nil, action: nil)
    private static let placeOrder: [SecondSubtitle.Place] = [.above, .below, .top]
    /// The preview stands for a player about 327 pt tall drawn at 0.6: the text sits where it would there.
    private var previewLift: CGFloat { (SubtitlePosition.lift(in: 327) * 0.6).rounded() }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard let (sky, ground) = previewScene else { return }
        let b = previewBox.bounds
        CATransaction.begin(); CATransaction.setDisableActions(true)
        sky.frame = b; ground.frame = NSRect(x: 0, y: 0, width: b.width, height: (b.height * 0.36).rounded())
        CATransaction.commit()
    }
    private let previewBox = NSView()
    // Online subtitles (only in a build with FFWD's OpenSubtitles key)
    private let osLang = NSPopUpButton()

    override func loadView() {
        view = NSView()
        func heading(_ t: String) -> NSTextField { let f = NSTextField(labelWithString: t); f.font = .systemFont(ofSize: 15, weight: .semibold); return f }
        func row(_ label: String, _ views: [NSView]) -> NSView {
            let l = NSTextField(labelWithString: label)                 // one label column, flush with the headings
            l.widthAnchor.constraint(equalToConstant: 80).isActive = true   // the page's label column
            let s = NSStackView(views: [l] + views); s.spacing = 8; return s
        }
        onCheck.setButtonType(.switch); onCheck.title = L("Turn on subtitles when a video has them")
        prefer.addItems(withTitles: [L("Subtitle files beside the video"), L("The video's own subtitles")])
        let hint = NSTextField(wrappingLabelWithString: L("A video's own subtitles are its text tracks; files beside it are .srt, .vtt or .ass files next to it or in a Subs folder. Subtitles › Next Subtitles goes through them in this order."))
        hint.font = .systemFont(ofSize: 11); hint.textColor = .secondaryLabelColor
        hint.widthAnchor.constraint(equalToConstant: 442).isActive = true; hint.preferredMaxLayoutWidth = 442
        // right under the menu it explains, in the control column (owner, 2026-12-17: a hint sits under its own option)
        let preferHint = NSStackView(views: [hint]); preferHint.edgeInsets = NSEdgeInsets(top: 0, left: 88, bottom: 0, right: 0)

        size.addItems(withTitles: SubtitleSize.steps.map { "\(Int($0 * 100))%" })
        systemText.setButtonType(.switch); systemText.title = L("System colour")
        width.addItems(withTitles: [L("None"), L("Thin"), L("Medium"), L("Thick"), L("Heavy")])
        for c in [textWell, outlineWell] { c.colorWellStyle = .minimal; c.widthAnchor.constraint(equalToConstant: 24).isActive = true; c.heightAnchor.constraint(equalToConstant: 24).isActive = true }
        textWell.setAccessibilityLabel(L("Text colour")); outlineWell.setAccessibilityLabel(L("Outline colour"))
        for c in [onCheck, prefer, size, systemText, width, resetButton, position] as [NSControl] { c.target = self; c.action = #selector(changed) }
        position.isContinuous = true; position.controlSize = .small; position.widthAnchor.constraint(equalToConstant: 200).isActive = true
        position.setAccessibilityLabel(L("Subtitle position"))
        textWell.target = self; textWell.action = #selector(changed); outlineWell.target = self; outlineWell.action = #selector(changed)
        resetButton.action = #selector(resetAll)
        place2.addItems(withTitles: [L("Stacked at the bottom, above the first"), L("Stacked at the bottom, below the first"), L("At the top of the picture")])
        regionW.isContinuous = true; regionW.controlSize = .small; regionW.widthAnchor.constraint(equalToConstant: 200).isActive = true
        regionW.setAccessibilityLabel(L("Subtitle width")); regionW.target = self; regionW.action = #selector(changed)
        size2.addItems(withTitles: Self.sizes2.map { String(format: L("%d%% of the first"), Int($0)) })
        gap2.isContinuous = true; gap2.controlSize = .small; gap2.widthAnchor.constraint(equalToConstant: 200).isActive = true
        gap2.setAccessibilityLabel(L("Distance from the first subtitles"))
        for c in [place2, size2, gap2] as [NSControl] { c.target = self; c.action = #selector(changed) }

        // the preview is a frame of film at dusk: sky falling to a warm horizon over dark ground, where a subtitle really sits.
        // It is the page's one picture; everything around it stays plain.
        previewBox.wantsLayer = true
        let frameLayer = CALayer(); frameLayer.cornerRadius = 8; frameLayer.masksToBounds = true
        let sky = CAGradientLayer()
        sky.colors = [NSColor(srgbRed: 0.10, green: 0.14, blue: 0.24, alpha: 1).cgColor, NSColor(srgbRed: 0.30, green: 0.30, blue: 0.42, alpha: 1).cgColor,
                      NSColor(srgbRed: 0.78, green: 0.50, blue: 0.36, alpha: 1).cgColor]
        sky.locations = [0, 0.55, 1]; sky.startPoint = CGPoint(x: 0.5, y: 1); sky.endPoint = CGPoint(x: 0.5, y: 0.38)
        let ground = CAGradientLayer()
        ground.colors = [NSColor(srgbRed: 0.09, green: 0.09, blue: 0.10, alpha: 1).cgColor, NSColor(srgbRed: 0.04, green: 0.04, blue: 0.05, alpha: 1).cgColor]
        ground.startPoint = CGPoint(x: 0.5, y: 1); ground.endPoint = CGPoint(x: 0.5, y: 0)
        frameLayer.addSublayer(sky); frameLayer.addSublayer(ground)
        previewScene = (sky, ground)
        previewBox.layer = frameLayer
        preview.alignment = .center; preview.maximumNumberOfLines = 3; preview.lineBreakMode = .byWordWrapping; preview.preferredMaxLayoutWidth = 480; previewBack.maximumNumberOfLines = 3; previewBack.preferredMaxLayoutWidth = 480; preview.translatesAutoresizingMaskIntoConstraints = false
        preview.setAccessibilityLabel(L("Preview"))
        previewBack.alignment = .center; previewBack.translatesAutoresizingMaskIntoConstraints = false
        previewBox.addSubview(previewBack); previewBox.addSubview(preview)
        preview2.alignment = .center; preview2.maximumNumberOfLines = 2; preview2.lineBreakMode = .byWordWrapping; preview2.preferredMaxLayoutWidth = 480
        preview2.translatesAutoresizingMaskIntoConstraints = false; preview2.setAccessibilityLabel(L("Second subtitles preview"))
        previewBox.addSubview(preview2)
        preview2Above = preview2.bottomAnchor.constraint(equalTo: preview.topAnchor, constant: -4)
        preview2Bottom = preview2.bottomAnchor.constraint(equalTo: previewBox.bottomAnchor, constant: -previewLift)
        preview2Top = preview2.topAnchor.constraint(equalTo: previewBox.topAnchor, constant: previewLift)
        NSLayoutConstraint.activate([preview2.centerXAnchor.constraint(equalTo: previewBox.centerXAnchor), preview2.widthAnchor.constraint(lessThanOrEqualTo: previewBox.widthAnchor, constant: -16)])
        previewBox.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([previewBox.widthAnchor.constraint(equalToConstant: 530), previewBox.heightAnchor.constraint(equalToConstant: 196),
                                     preview.centerXAnchor.constraint(equalTo: previewBox.centerXAnchor), { let c = preview.bottomAnchor.constraint(equalTo: previewBox.bottomAnchor, constant: -previewLift); previewBottom = c; return c }(),
                                     preview.widthAnchor.constraint(lessThanOrEqualTo: previewBox.widthAnchor, constant: -16),
                                     previewBack.leadingAnchor.constraint(equalTo: preview.leadingAnchor), previewBack.trailingAnchor.constraint(equalTo: preview.trailingAnchor), previewBack.topAnchor.constraint(equalTo: preview.topAnchor), previewBack.bottomAnchor.constraint(equalTo: preview.bottomAnchor)])

        // the three controls, then the preview across the page's width
        // Size with Restore Defaults across from it; Text and Outline share the next line, split by a thin rule
        let push = NSView(); push.setContentHuggingPriority(.init(1), for: .horizontal)
        let sizeRow = NSStackView(views: [row(L("Size:"), [size]), push, resetButton]); sizeRow.widthAnchor.constraint(equalToConstant: 530).isActive = true
        let bar = NSBox(); bar.boxType = .separator; bar.translatesAutoresizingMaskIntoConstraints = false
        bar.widthAnchor.constraint(equalToConstant: 1).isActive = true; bar.heightAnchor.constraint(equalToConstant: 18).isActive = true
        let outlineLabel = NSTextField(labelWithString: L("Outline:"))
        let lookLine = NSStackView(views: [row(L("Text:"), [textWell, systemText]), bar, outlineLabel, width, outlineWell])
        lookLine.spacing = 8; lookLine.setCustomSpacing(16, after: lookLine.arrangedSubviews[0]); lookLine.setCustomSpacing(16, after: bar)
        lookLine.setHuggingPriority(.required, for: .horizontal)     // its natural width: the gaps stay 16 pt, Outline doesn't drift right
        let lower = NSTextField(labelWithString: L("Lower")), higher = NSTextField(labelWithString: L("Higher"))
        for l in [lower, higher] { l.font = .systemFont(ofSize: 11); l.textColor = .secondaryLabelColor }
        let controls = NSStackView(views: [sizeRow, lookLine, row(L("Position:"), [lower, position, higher])])
        controls.orientation = .vertical; controls.alignment = .leading; controls.spacing = 12
        let preferRow = row(L("Prefer:"), [prefer])
        let narrow = NSTextField(labelWithString: L("Narrower")), wide = NSTextField(labelWithString: L("Wider"))
        for l in [narrow, wide] { l.font = .systemFont(ofSize: 11); l.textColor = .secondaryLabelColor }
        let closer = NSTextField(labelWithString: L("Closer")), farther = NSTextField(labelWithString: L("Farther"))
        for l in [closer, farther] { l.font = .systemFont(ofSize: 11); l.textColor = .secondaryLabelColor }
        let hint2 = NSTextField(wrappingLabelWithString: L("Choose a second track from the subtitles button, under Second Subtitles. Dragging that button moves and resizes both. Width is how much of the picture both may take before wrapping."))
        hint2.font = .systemFont(ofSize: 11); hint2.textColor = .secondaryLabelColor
        hint2.widthAnchor.constraint(equalToConstant: 442).isActive = true; hint2.preferredMaxLayoutWidth = 442
        let placeHint = NSStackView(views: [hint2]); placeHint.edgeInsets = NSEdgeInsets(top: 0, left: 88, bottom: 0, right: 0)
        let placeRow = row(L("Place:"), [place2])
        let second = NSStackView(views: [placeRow, placeHint, row(L("Distance:"), [closer, gap2, farther]), row(L("Size:"), [size2]), row(L("Width:"), [narrow, regionW, wide])])
        second.orientation = .vertical; second.alignment = .leading; second.spacing = 12; second.setCustomSpacing(4, after: placeRow)
        var views: [NSView] = [heading(L("When a video opens")), onCheck, preferRow, preferHint,
                               heading(L("Look")), controls, previewBox, heading(L("Second subtitles")), second]
        if OpenSubtitles.enabled { views += onlineSection(heading) }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12
        stack.setCustomSpacing(4, after: preferRow); stack.setCustomSpacing(28, after: preferHint)
        for i in [0, 4] { stack.setCustomSpacing(8, after: stack.arrangedSubviews[i]) }        // headings sit close to their section
        stack.setCustomSpacing(20, after: controls)
        stack.setCustomSpacing(28, after: previewBox); stack.setCustomSpacing(8, after: stack.arrangedSubviews[7])
        if OpenSubtitles.enabled { stack.setCustomSpacing(28, after: second); stack.setCustomSpacing(8, after: stack.arrangedSubviews[9]) }
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: view.leadingAnchor), stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                                     stack.topAnchor.constraint(equalTo: view.topAnchor), stack.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor),
                                     view.widthAnchor.constraint(equalToConstant: 560)])
        sync()
        NotificationCenter.default.addObserver(forName: SubtitleSize.changed, object: nil, queue: .main) { [weak self] _ in self?.sync() }
    }

    private(set) lazy var fittingHeight: CGFloat = { _ = view; view.layoutSubtreeIfNeeded(); return view.fittingSize.height }()

    private var syncing = false
    func sync() {
        syncing = true; defer { syncing = false }
        onCheck.state = OpenPrefs.subtitles ? .on : .off
        prefer.selectItem(at: OpenPrefs.preferSidecars ? 0 : 1)
        size.selectItem(at: SubtitleSize.steps.firstIndex { abs($0 - SubtitleSize.scale) < 0.001 } ?? 2)
        systemText.state = SubtitleStyle.textColor == nil ? .on : .off
        textWell.color = SubtitleStyle.textColor ?? .white
        width.selectItem(at: SubtitleStyle.outlineWidths.firstIndex(of: SubtitleStyle.outlineWidth) ?? 0)
        outlineWell.color = SubtitleStyle.outlineColor
        outlineWell.isEnabled = SubtitleStyle.outlineWidth > 0
        resetButton.isEnabled = !SubtitleStyle.isDefault
        if abs(position.doubleValue - Double(SubtitlePosition.percent)) > 0.01 { position.doubleValue = Double(SubtitlePosition.percent) }
        previewBottom?.constant = -previewLift
        let fs = min(34, 18 * SubtitleSize.scale)                  // the frame is about 0.6 of a small player window: scaled with it
        let font = NSFont.systemFont(ofSize: fs, weight: .medium), text = preview.stringValue
        let para = NSMutableParagraphStyle(); para.alignment = .center
        preview.attributedStringValue = NSAttributedString(string: text, attributes: [.font: font, .paragraphStyle: para, .foregroundColor: SubtitleStyle.textColor ?? .white])
        var back: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: para]
        back.merge(SubtitleStyle.outline(fontSize: fs)) { $1 }
        previewBack.attributedStringValue = NSAttributedString(string: text, attributes: back)
        previewBack.isHidden = SubtitleStyle.outlineWidth == 0
        place2.selectItem(at: Self.placeOrder.firstIndex(of: SecondSubtitle.place) ?? 0)
        if abs(regionW.doubleValue - Double(SecondSubtitle.width)) > 0.01 { regionW.doubleValue = Double(SecondSubtitle.width) }
        size2.selectItem(at: Self.sizes2.firstIndex { abs($0 - SecondSubtitle.size) < 0.5 } ?? 3)
        if abs(gap2.doubleValue - Double(SecondSubtitle.gap)) > 0.01 { gap2.doubleValue = Double(SecondSubtitle.gap) }
        gap2.isEnabled = !SecondSubtitle.onTop
        let fs2 = fs * SecondSubtitle.size / 100
        var a2: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: fs2, weight: .medium), .paragraphStyle: para, .foregroundColor: SubtitleStyle.textColor ?? .white]
        let sh = NSShadow(); sh.shadowColor = NSColor(white: 0, alpha: 0.9); sh.shadowBlurRadius = 3; a2[.shadow] = sh
        preview2.attributedStringValue = NSAttributedString(string: preview2.stringValue, attributes: a2)
        preview2Above?.constant = -(4 + SecondSubtitle.gap * 0.6)        // the preview is drawn at 0.6
        preview2Top?.constant = previewLift
        let below = SecondSubtitle.place == .below
        preview2Above?.isActive = SecondSubtitle.place == .above; preview2Top?.isActive = SecondSubtitle.onTop
        preview2Bottom?.isActive = below
        if below { previewBottom?.constant = -(previewLift + preview2.intrinsicContentSize.height + 4 + SecondSubtitle.gap * 0.6) }
    }

    @objc private func changed(_ s: NSControl) {
        guard !syncing else { return }
        OpenPrefs.subtitles = onCheck.state == .on
        OpenPrefs.preferSidecars = prefer.indexOfSelectedItem != 1
        if s === size { SubtitleSize.scale = SubtitleSize.steps[size.indexOfSelectedItem] }
        if s === systemText { SubtitleStyle.textColor = systemText.state == .on ? nil : textWell.color }
        if s === textWell { SubtitleStyle.textColor = textWell.color }
        if s === width { SubtitleStyle.outlineWidth = SubtitleStyle.outlineWidths[width.indexOfSelectedItem] }
        if s === outlineWell { SubtitleStyle.outlineColor = outlineWell.color }
        if s === position { SubtitlePosition.percent = CGFloat(position.doubleValue.rounded()) }
        if s === place2 { SecondSubtitle.place = Self.placeOrder[max(0, place2.indexOfSelectedItem)] }
        if s === regionW { SecondSubtitle.width = CGFloat(regionW.doubleValue.rounded()) }
        if s === gap2 { SecondSubtitle.gap = CGFloat(gap2.doubleValue.rounded()) }
        if s === size2 { SecondSubtitle.size = Self.sizes2[max(0, size2.indexOfSelectedItem)] }
        sync()
    }
    @objc private func resetAll() { SubtitleStyle.reset(); sync() }

    /// Subtitles › Search Online Subtitles…: the language it starts in. No account option (owner 2026-12-15).
    private func onlineSection(_ heading: (String) -> NSTextField) -> [NSView] {
        func row(_ label: String, _ v: NSView) -> NSView {
            let l = NSTextField(labelWithString: label); l.widthAnchor.constraint(equalToConstant: 80).isActive = true     // the page's label column
            let s = NSStackView(views: [l, v]); s.spacing = 8; return s
        }
        let hint = NSTextField(wrappingLabelWithString: L("Subtitles › Search Online Subtitles looks on OpenSubtitles.com. Nothing is sent until you open it: then the words, the language and a fingerprint of the video's size and ends, never the video. You get 5 downloads a day, with no account needed."))
        hint.font = .systemFont(ofSize: 11); hint.textColor = .secondaryLabelColor
        hint.widthAnchor.constraint(equalToConstant: 530).isActive = true; hint.preferredMaxLayoutWidth = 530
        for l in OpenSubtitles.languages { osLang.addItem(withTitle: l.name) }
        osLang.selectItem(at: OpenSubtitles.languages.firstIndex { $0.code == OpenSubtitles.language } ?? 0)
        osLang.target = self; osLang.action = #selector(osLangChanged)
        return [heading(L("Online subtitles")), hint, row(L("Language:"), osLang)]
    }
    @objc private func osLangChanged() {
        OpenSubtitles.language = OpenSubtitles.languages[max(0, osLang.indexOfSelectedItem)].code
        osBadge(String(format: L("Online subtitles: %@"), osLang.titleOfSelectedItem ?? ""))
    }
    /// The HUD badge every setting change shows, on a player window if one is open.
    private func osBadge(_ text: String) {
        (NSApp.orderedWindows.lazy.compactMap { $0.windowController as? PlayerWindowController }.first)?.view.flashMessage(text)
    }

    // harnesses
    func setForTest(textColor: NSColor?, outline: CGFloat, outlineColor: NSColor) {
        SubtitleStyle.textColor = textColor; SubtitleStyle.outlineWidth = outline; SubtitleStyle.outlineColor = outlineColor; sync()
    }
}

import AppKit

// The tour: nine short steps over the real player window. The window dims, the control a step is about is ringed
// and stays live underneath, and a card beside it says what it does. Shown once, the first time a video opens
// (until it has been closed once); Help › Onboarding shows it again. → or Return goes on, ← back, Esc closes.

struct TourStep {
    let title: String, text: String
    let target: ControlBar.TourTarget?           // nil: no control to point at, the card sits in the middle
}

final class Tour: NSView {
    static let steps: [TourStep] = [
        TourStep(title: L("Welcome to FFWD"), text: L("A few quick steps. Press → or Return to go on, ← to go back, Esc to close."), target: nil),
        TourStep(title: L("Seek anywhere"), text: L("Click or drag on the bar; a small picture shows where you'll land. ← and → skip 5 seconds, comma and full stop step one frame."), target: .seekBar),
        TourStep(title: L("Change speed while it plays"), text: L("Click the speed, or press [ and ]. Nothing pauses and voices keep their pitch. 1 to 4 jump to 1× to 4×."), target: .speed),
        TourStep(title: L("Subtitles"), text: L("Press C to show them. FFWD finds subtitle files beside the video, or drop one on the picture to use it at once."), target: .captions),
        TourStep(title: L("Playlist and info"), text: L("Open or drop several files or a folder and they play in one window. L shows the list; Q and W go to the previous and next video. I shows details about the video, and ⇧I keeps them up."), target: nil),
        TourStep(title: L("Pinned"), text: L("⌥P shrinks the player to a small window that stays above every app. Point at it for ✕ to return, or double-click it. ⌥A sends the video to an AirPlay screen."), target: nil),
        TourStep(title: L("Your Library"), text: L("⌘L slides out a list of the videos and audio you come back to. Add files with + or by dropping them and search by name. FFWD remembers where you left off in each one."), target: nil),
        TourStep(title: L("Your keys"), text: L("Every key can be changed in Settings (⌘,) under Shortcuts. Press ? at any time to see the whole list."), target: nil),
        TourStep(title: L("Record sound"), text: L("File › New Audio Recording (⇧⌘N) records the microphone, the Mac's sound or one app, or both as two tracks with a level each. Trim, split and save as M4A, MP3, Ogg or WAV."), target: nil),
    ]
    private static let seenKey = "onboardingSeen"
    static var seen: Bool { UserDefaults.standard.bool(forKey: seenKey) }
    private(set) static weak var current: Tour?

    /// Starts the tour over a player window (one at a time).
    static func start(in wc: PlayerWindowController) {
        guard current == nil, let content = wc.window?.contentView else { return }
        let t = Tour(wc)
        t.frame = content.bounds
        t.autoresizingMask = [.width, .height]
        content.addSubview(t, positioned: .above, relativeTo: nil)
        current = t
        t.before = wc.window?.firstResponder
        wc.window?.makeFirstResponder(t)
        t.show(0)
    }

    private weak var wc: PlayerWindowController?
    private weak var before: NSResponder?
    private var index = 0, hole: NSRect?
    private let card = NSBox()                  // solid: a see-through card can't be read over a bright picture
    private let titleLabel = NSTextField(labelWithString: ""), body = NSTextField(wrappingLabelWithString: ""), count = NSTextField(labelWithString: "")
    private let back = NSButton(title: L("Back"), target: nil, action: nil), next = NSButton(title: L("Next"), target: nil, action: nil)
    private let skip = NSButton(title: L("Close"), target: nil, action: nil)

    private init(_ wc: PlayerWindowController) {
        self.wc = wc
        super.init(frame: .zero)
        card.boxType = .custom; card.titlePosition = .noTitle; card.contentViewMargins = .zero
        card.fillColor = .windowBackgroundColor; card.cornerRadius = 12; card.borderWidth = 1; card.borderColor = .separatorColor
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        body.font = .systemFont(ofSize: 13); body.textColor = .secondaryLabelColor
        body.preferredMaxLayoutWidth = 300
        count.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular); count.textColor = .tertiaryLabelColor
        for (b, sel) in [(back, #selector(goBack)), (next, #selector(goNext)), (skip, #selector(close))] { b.target = self; b.action = sel; b.bezelStyle = .rounded; b.controlSize = .regular }
        next.keyEquivalent = "\r"
        skip.isBordered = false; skip.contentTintColor = .secondaryLabelColor
        let spacer = NSView(); spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [skip, count, spacer, back, next]); buttons.spacing = 8
        let stack = NSStackView(views: [titleLabel, body, buttons])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 14, right: 18)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let inner = NSView()
        inner.addSubview(stack)
        card.contentView = inner
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: inner.leadingAnchor), stack.trailingAnchor.constraint(equalTo: inner.trailingAnchor),
            stack.topAnchor.constraint(equalTo: inner.topAnchor), stack.bottomAnchor.constraint(equalTo: inner.bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: 336), buttons.widthAnchor.constraint(equalToConstant: 300),
        ])
        addSubview(card)
        setAccessibilityRole(.group); setAccessibilityLabel(L("Onboarding"))
    }
    required init?(coder: NSCoder) { fatalError() }

    private func show(_ i: Int) {
        index = max(0, min(Tour.steps.count - 1, i))
        let s = Tour.steps[index]
        titleLabel.stringValue = s.title; body.stringValue = s.text
        count.stringValue = String(format: L("%d of %d"), index + 1, Tour.steps.count)
        back.isEnabled = index > 0
        next.title = index == Tour.steps.count - 1 ? L("Done") : L("Next")
        wc?.view.pinControls = true              // the bar stays up while the tour points at it (a new video brings a new view)
        needsLayout = true; needsDisplay = true
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    override func layout() {
        super.layout()
        // the ringed control, in this view's coordinates, a little larger than the control itself
        hole = Tour.steps[index].target.flatMap { wc?.view.tourRect($0) }.map { convert($0, from: nil).insetBy(dx: -6, dy: -6) }
        let size = card.contentView?.fittingSize ?? card.fittingSize
        var o = NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2)
        if let h = hole {       // above the control (the bar is at the bottom), over its middle, kept inside the window
            o = NSPoint(x: h.midX - size.width / 2, y: h.maxY + 14)
            if o.y + size.height > bounds.maxY - 12 { o.y = h.minY - 14 - size.height }
        }
        o.x = max(12, min(bounds.maxX - size.width - 12, o.x)); o.y = max(12, min(bounds.maxY - size.height - 12, o.y))
        card.frame = NSRect(origin: o, size: size)
        needsDisplay = true
    }

    override func draw(_ dirty: NSRect) {
        let dim = NSBezierPath(rect: bounds)
        let ring = hole.map { NSBezierPath(roundedRect: $0, xRadius: 8, yRadius: 8) }
        if let ring { dim.append(ring); dim.windingRule = .evenOdd }
        NSColor.black.withAlphaComponent(0.55).setFill(); dim.fill()
        if let ring { NSColor.controlAccentColor.setStroke(); ring.lineWidth = 2; ring.stroke() }
    }

    @objc private func goNext() { index == Tour.steps.count - 1 ? close() : show(index + 1) }
    @objc private func goBack() { show(index - 1) }
    @objc func close() {
        UserDefaults.standard.set(true, forKey: Tour.seenKey)
        Tour.current = nil
        wc?.view.pinControls = false
        let w = window
        removeFromSuperview()
        w?.makeFirstResponder((before as? NSView)?.window == nil ? wc?.view : before)   // the view it began over may have been replaced by a video
    }

    // the keyboard and the mouse belong to the tour while it shows (the ringed control is looked at, not used)
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 124, 36, 76, 49: goNext()
        case 123: if index > 0 { goBack() }
        case 53: close()
        default: break
        }
    }
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        // plain keys and arrows stay here, not with the menu bar's player shortcuts; ⌘ keys (Quit, Close…) still work
        if e.modifierFlags.contains(.command) { return super.performKeyEquivalent(with: e) }
        keyDown(with: e); return true
    }
    override func mouseDown(with e: NSEvent) {}
    override func mouseUp(with e: NSEvent) {}
    override func scrollWheel(with e: NSEvent) {}
    override func cancelOperation(_ sender: Any?) { close() }
}

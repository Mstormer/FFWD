import AppKit

/// The look every Settings page shares (owner approved 2026-12-21): grouped inset sections. A heading above a rounded card, rows
/// parted by hairlines, the label on the left and its control on the right, each hint as smaller secondary text under the option
/// it explains, and long notes as captions under the card. Every wrapping label is told its width: the pages are measured once.
enum SettingsStyle {
    static let width: CGFloat = 530                 // the cards; the page has 20 pt edges
    static let side: CGFloat = 12
    static let inner: CGFloat = width - 2 * side    // what a row's content may take
    static let radius: CGFloat = 10

    /// A card stands a little off the window: white in light, a thin white wash in dark (the control background is the window's
    /// own colour there, so a card in it would not show).
    static let cardFill = NSColor(name: nil) { a in
        a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor.white.withAlphaComponent(0.05) : NSColor.black.withAlphaComponent(0.04)   // the window is near white there: a white card vanished
    }

    static func wrapping(_ text: String, size: CGFloat, color: NSColor, width: CGFloat) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: text)
        l.font = .systemFont(ofSize: size); l.textColor = color; l.isSelectable = false
        l.preferredMaxLayoutWidth = width
        l.widthAnchor.constraint(equalToConstant: width).isActive = true
        l.setContentHuggingPriority(.required, for: .vertical)
        l.setContentCompressionResistancePriority(.required, for: .vertical)
        return l
    }
    static func hint(_ text: String, width: CGFloat) -> NSTextField { wrapping(text, size: 11.5, color: .secondaryLabelColor, width: width) }

    /// A form label shown as a row title: the same string as before, without its closing colon.
    static func bare(_ text: String) -> String {
        var s = text
        while let c = s.last, c == ":" || c == "：" || c.isWhitespace { s.removeLast() }
        return s
    }

    private static func vertical(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let s = NSStackView(views: views); s.orientation = .vertical; s.alignment = .leading; s.spacing = spacing
        s.setHuggingPriority(.required, for: .vertical)
        return s
    }
    static func line(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
        let s = NSStackView(views: views); s.spacing = spacing; s.alignment = .centerY
        s.setHuggingPriority(.defaultHigh, for: .vertical); s.setHuggingPriority(.required, for: .horizontal)
        return s
    }

    /// A card row around `content`, which is centred in it and takes its whole width.
    static func row(_ content: NSView, vertical v: CGFloat = 9, side: CGFloat = SettingsStyle.side) -> NSView {
        let r = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        r.addSubview(content)
        let snug = r.heightAnchor.constraint(equalTo: content.heightAnchor, constant: 2 * v); snug.priority = .defaultHigh
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: r.leadingAnchor, constant: side),
            content.trailingAnchor.constraint(equalTo: r.trailingAnchor, constant: -side),
            content.centerYAnchor.constraint(equalTo: r.centerYAnchor),
            content.topAnchor.constraint(greaterThanOrEqualTo: r.topAnchor, constant: v),
            r.heightAnchor.constraint(greaterThanOrEqualToConstant: 36), snug,
        ])
        return r
    }

    /// Views at both ends of one line, centred on each other; the line is as tall as its tallest (a stack view squeezed a
    /// title-over-hint column to the height of the control beside it).
    static func spread(_ leading: [NSView], _ trailing: [NSView], width: CGFloat = SettingsStyle.inner) -> NSView {
        let box = NSView()
        box.widthAnchor.constraint(equalToConstant: width).isActive = true
        let snug = box.heightAnchor.constraint(equalToConstant: 0); snug.priority = .defaultLow; snug.isActive = true
        func place(_ views: [NSView], fromRight: Bool) {
            var edge: NSLayoutXAxisAnchor?
            for v in fromRight ? views.reversed() : views {
                v.translatesAutoresizingMaskIntoConstraints = false; box.addSubview(v)
                NSLayoutConstraint.activate([
                    v.centerYAnchor.constraint(equalTo: box.centerYAnchor), v.topAnchor.constraint(greaterThanOrEqualTo: box.topAnchor),
                    fromRight ? v.trailingAnchor.constraint(equalTo: edge ?? box.trailingAnchor, constant: edge == nil ? 0 : -8)
                              : v.leadingAnchor.constraint(equalTo: edge ?? box.leadingAnchor, constant: edge == nil ? 0 : 8),
                ])
                edge = fromRight ? v.leadingAnchor : v.trailingAnchor
            }
        }
        place(leading, fromRight: false); place(trailing, fromRight: true)
        return box
    }
    /// Two groups of buttons at the ends of a line, or on two lines when a language makes them too wide for one.
    static func ends(_ leading: [NSView], _ trailing: [NSView]) -> NSView {
        let all = leading + trailing
        let need = all.reduce(0) { $0 + $1.fittingSize.width } + 8 * CGFloat(all.count)
        if need <= inner { return spread(leading, trailing) }
        return vertical([line(leading), spread([], trailing)], spacing: 8)
    }

    /// Title (and hint under it) on the left, control on the right. When the control leaves the text too little room
    /// (longer languages), the text takes the card's width and the control goes under it, at the right. `hintLabel`: a hint the page
    /// changes itself, between `hint` and `orHint`.
    static func option(_ title: String, hint text: String? = nil, control: NSView, controlWidth: CGFloat? = nil, label: NSTextField? = nil, hintLabel: NSTextField? = nil, orHint other: String? = nil) -> NSView {
        let l = label ?? NSTextField(labelWithString: "")
        l.stringValue = bare(title); l.font = .systemFont(ofSize: 13)
        let cw = ceil(controlWidth ?? control.fittingSize.width), tw = inner - cw - side
        let natural = ceil(l.intrinsicContentSize.width)
        let stacked = tw < (text == nil ? min(natural, 150) : 180)
        let w = stacked ? inner : tw
        if natural > w {                                       // a long title wraps
            l.maximumNumberOfLines = 0; l.lineBreakMode = .byWordWrapping; l.cell?.wraps = true
            l.preferredMaxLayoutWidth = w; l.widthAnchor.constraint(equalToConstant: w).isActive = true
        }
        var words: [NSView] = [l]
        if let text, let h = hintLabel {                       // a hint that changes with the choice: as tall as the longer of its two texts
            let tall = [text, other ?? text].map { ceil(hint($0, width: w).fittingSize.height) }.max()!
            h.stringValue = text; h.font = .systemFont(ofSize: 11.5); h.textColor = .secondaryLabelColor; h.isSelectable = false
            h.maximumNumberOfLines = 0; h.lineBreakMode = .byWordWrapping; h.cell?.wraps = true; h.preferredMaxLayoutWidth = w
            h.widthAnchor.constraint(equalToConstant: w).isActive = true; h.heightAnchor.constraint(equalToConstant: tall).isActive = true
            words.append(h)
        } else if let text { words.append(hint(text, width: w)) }
        let column = vertical(words, spacing: 2)
        if stacked { return row(vertical([column, spread([], [control])], spacing: 6)) }
        column.widthAnchor.constraint(equalToConstant: w).isActive = true
        control.setContentHuggingPriority(.required, for: .vertical)
        return row(spread([column], [control]))
    }

    /// An on/off row: title (and hint) on the left, a small switch at the right, in line with the menus (owner, 2026-12-22; it
    /// was a checkbox). Checkboxes stay where things are ticked in a list, or beside another control in one line.
    static func toggle(_ title: String, _ sw: NSSwitch, hint text: String? = nil) -> NSView {
        name(sw, title)
        let l = NSTextField(labelWithString: "")
        if !sw.isEnabled { l.textColor = .disabledControlTextColor }
        return option(title, hint: text, control: sw, label: l)
    }
    static func name(_ sw: NSSwitch, _ title: String) { sw.controlSize = .mini; sw.setAccessibilityLabel(title) }

    /// The rounded box with its rows, a hairline between each two.
    static func card(_ rows: [NSView]) -> NSView {
        let box = NSBox(); box.boxType = .custom; box.titlePosition = .noTitle
        box.cornerRadius = radius; box.borderWidth = 0.5; box.borderColor = .separatorColor; box.fillColor = cardFill
        var views: [NSView] = []
        for (i, r) in rows.enumerated() {
            if i > 0 { let s = NSBox(); s.boxType = .separator; views.append(s) }
            views.append(r)
        }
        let stack = vertical(views, spacing: 0)
        for v in views { v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        let card = NSView()
        for v in [box, stack] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false; card.addSubview(v)
            NSLayoutConstraint.activate([v.leadingAnchor.constraint(equalTo: card.leadingAnchor), v.trailingAnchor.constraint(equalTo: card.trailingAnchor),
                                         v.topAnchor.constraint(equalTo: card.topAnchor), v.bottomAnchor.constraint(equalTo: card.bottomAnchor)])
        }
        card.widthAnchor.constraint(equalToConstant: width).isActive = true
        return card
    }

    /// One row's part of a card, for a list too long to be built as card views (Shortcuts): the fill, the outline, and a
    /// hairline above every row but the first. The view it draws in is not flipped: `maxY` is its top.
    static func drawSlice(_ b: NSRect, first: Bool, last: Bool) {
        NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: b).addClip()
        var r = b.insetBy(dx: 0.25, dy: 0.25)
        if !first { r.size.height += 2 * radius }                     // the square edge: the rounding falls outside the clip
        if !last { r.origin.y -= 2 * radius; r.size.height += 2 * radius }
        let p = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
        cardFill.setFill(); p.fill()
        NSColor.separatorColor.setStroke(); p.lineWidth = 0.5; p.stroke()
        if !first { NSColor.separatorColor.setFill(); NSBezierPath(rect: NSRect(x: b.minX, y: b.maxY - 1, width: b.width, height: 1)).fill() }
    }

    static func headingLabel(_ text: String) -> NSTextField {
        let h = InsetLabel(labelWithString: text); h.font = .systemFont(ofSize: 13, weight: .semibold)
        return h
    }

    /// A heading (and a line about the section), its card, and a caption under it.
    struct Section {
        var title: String? = nil
        var sub: String? = nil
        let card: NSView
        var note: NSView? = nil
    }
    /// A caption under a card.
    static func note(_ text: String) -> NSView { inset(hint(text, width: width - 8)) }
    static func inset(_ v: NSView) -> NSView {
        let box = NSStackView(views: [v]); box.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        box.setHuggingPriority(.required, for: .vertical)
        return box
    }

    /// The sections down the page: 24 apart, a heading 8 above its card, a caption 7 below it.
    static func page(_ sections: [Section]) -> NSStackView {
        var views: [NSView] = [], gaps: [(NSView, CGFloat)] = []
        for s in sections {
            if let last = views.last { gaps.append((last, 24)) }
            if let t = s.title { let h = headingLabel(t); views.append(h); gaps.append((h, s.sub == nil ? 8 : 4)) }
            if let t = s.sub { let h = inset(wrapping(t, size: 12, color: .secondaryLabelColor, width: width - 8)); views.append(h); gaps.append((h, 8)) }
            views.append(s.card)
            if let n = s.note { gaps.append((s.card, 7)); views.append(n) }
        }
        let stack = vertical(views, spacing: 8)
        for (v, g) in gaps { stack.setCustomSpacing(g, after: v) }
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        return stack
    }
}

/// A heading that sits 4 pt in from the edge it is aligned to, in line with the text under it.
final class InsetLabel: NSTextField {
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets(top: 0, left: -4, bottom: 0, right: 0) }
}

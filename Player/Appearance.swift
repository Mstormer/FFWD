import AppKit

/// How the player's controls look (owner 2026-12-12: an alternate theme in the browser extension's style, Settings › Appearance).
/// Standard: the bar fades up from the bottom edge, white on black. FFWD: a dark pill floating above the bottom edge, with the
/// speed and the played part of the seek bar in FFWD's coral, as the extension's overlay draws them.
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

/// Settings › Appearance.
final class AppearancePane: NSObject {
    let view: NSView
    private let popup = NSPopUpButton()
    private var observer: NSObjectProtocol?

    override init() {
        let heading = NSTextField(labelWithString: L("Player"))
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        popup.addItems(withTitles: [L("Standard"), L("FFWD")])
        let label = NSTextField(labelWithString: L("Controls:"))
        let row = NSStackView(views: [label, popup]); row.spacing = 8
        let hint = NSTextField(wrappingLabelWithString: L("Standard: the controls fade up from the bottom of the video. FFWD: the controls sit in a dark bar that floats above the video, with the speed and the played part of the seek bar in FFWD’s coral, like the browser extension."))
        hint.font = .systemFont(ofSize: 11); hint.textColor = .secondaryLabelColor
        hint.widthAnchor.constraint(equalToConstant: 520).isActive = true
        let stack = NSStackView(views: [heading, row, hint])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        view = stack
        super.init()
        popup.target = self; popup.action = #selector(changed)
        sync()
        observer = NotificationCenter.default.addObserver(forName: PlayerStyle.changed, object: nil, queue: .main) { [weak self] _ in self?.sync() }
    }
    deinit { if let o = observer { NotificationCenter.default.removeObserver(o) } }
    var popupForTest: NSPopUpButton { popup }
    func sync() { popup.selectItem(at: PlayerStyle.current.rawValue) }
    @objc private func changed() { PlayerStyle.current = PlayerStyle(rawValue: popup.indexOfSelectedItem) ?? .standard }
}

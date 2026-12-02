import AppKit

/// Jämmer's own alert, in NSAlert's place and with its interface (messageText, informativeText, accessoryView,
/// addButton, buttons, window, beginSheetModal, runModal), so every question keeps its code as it was. AppKit draws an
/// NSAlert's default button in the system accent whatever the app asks, so a user who had chosen purple saw "Add Echo"
/// in purple (the coordinator for Anders, 2026-12-01: Jämmer stays turquoise; focus rings and the text selection keep
/// the user's colour). Here the buttons are real NSButtons, so a question can still disable its default button until a
/// box is ticked (UnknownPriceBox.gate), give it ⌘↩ instead of Return (returnNeverPays) or mark one destructive; only
/// their look is Jämmer's: the default button (Return) a turquoise pill with near-black text, the others grey, a
/// destructive one with red text. As in NSAlert: the first button answers Return, one titled Cancel answers Escape,
/// the first answers .alertFirstButtonReturn, the second .alertSecondButtonReturn and so on, and an alert with no
/// button gets OK. scripts/accent-shots.sh fails where a question shows the system accent.
@MainActor final class JammerAlert {
    var messageText = ""
    var informativeText = ""
    /// What is asked, under the text: shown at its frame's size, or its fitting size when it lays itself out.
    var accessoryView: NSView?
    private(set) var buttons: [NSButton] = []
    /// The alert's window, there from the start, so that a question can set its first responder before it is shown.
    let window: NSWindow

    init() {
        window = AlertWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 160), styleMask: [.titled, .fullSizeContentView],
                             backing: .buffered, defer: true)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
    }

    /// A button in the order NSAlert adds them: the first answers Return, the one titled with the catalogue's Cancel
    /// answers Escape (a question with another word for it sets its own, as closing a linked document does).
    @discardableResult func addButton(withTitle title: String) -> NSButton {
        let b = PillButton(title: title, target: nil, action: nil)
        b.tag = NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + buttons.count
        if buttons.isEmpty { b.keyEquivalent = "\r" }
        else if title == L10n.text("button.cancel") { b.keyEquivalent = "\u{1b}" }
        buttons.append(b)
        return b
    }

    /// Builds the window's content (beginSheetModal and runModal do it; called again, it builds it anew).
    func layout() {
        if buttons.isEmpty { addButton(withTitle: L10n.text("button.ok")) }
        for b in buttons { b.target = target; b.action = #selector(Target.pressed(_:)) }
        let width: CGFloat = max(260, accessorySize.width)
        func label(_ text: String, bold: Bool) -> NSTextField {
            let l = NSTextField(wrappingLabelWithString: text)
            l.font = bold ? .boldSystemFont(ofSize: 13) : .systemFont(ofSize: 11)
            l.preferredMaxLayoutWidth = width
            l.isSelectable = false
            return l
        }
        // The app's icon, as decoration: a plain view with the picture as its layer's contents, which VoiceOver doesn't
        // meet (an NSImageView was read as an image without a name: scripts/ax-audit.sh, 2026-12-02).
        let icon = NSView()
        icon.wantsLayer = true
        icon.layer?.contents = NSApp.applicationIconImage
        icon.layer?.contentsGravity = .resizeAspect
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 48).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 48).isActive = true
        var views: [NSView] = [icon, label(messageText, bold: true)]
        if !informativeText.isEmpty { views.append(label(informativeText, bold: false)) }
        if let accessoryView {
            let size = accessorySize
            accessoryView.translatesAutoresizingMaskIntoConstraints = false
            accessoryView.widthAnchor.constraint(equalToConstant: size.width).isActive = true
            accessoryView.heightAnchor.constraint(equalToConstant: size.height).isActive = true
            views.append(accessoryView)
        }
        // Two buttons side by side, the first on the right as in an alert; more, one under the other, the first on top.
        let row: NSStackView
        if buttons.count <= 2 {
            row = NSStackView(views: buttons.reversed())
            row.orientation = .horizontal
            row.distribution = .fillEqually
        } else {
            row = NSStackView(views: buttons)
            row.orientation = .vertical
            row.alignment = .width
        }
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant: width).isActive = true
        if row.orientation == .vertical { for b in buttons { b.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true } }
        views.append(row)
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(16, after: views[views.count - 2])
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor), stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        let first = window.initialFirstResponder
        window.contentView = content
        window.setContentSize(content.fittingSize)
        window.initialFirstResponder = first
        window.setAccessibilityLabel(messageText)
    }

    private var accessorySize: NSSize {
        guard let v = accessoryView else { return .zero }
        let fit = v.fittingSize
        return NSSize(width: max(v.frame.width, fit.width), height: max(v.frame.height, fit.height))
    }

    // MARK: Showing

    private var finish: ((NSApplication.ModalResponse) -> Void)?
    private lazy var target = Target(self)

    func beginSheetModal(for parent: NSWindow, completionHandler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        layout()
        finish = { [weak self] code in
            guard let self else { return }
            parent.endSheet(self.window, returnCode: code)
        }
        retain = self
        parent.beginSheet(window) { [weak self] code in
            self?.retain = nil
            completionHandler?(code)
        }
        if let first = window.initialFirstResponder { window.makeFirstResponder(first) }
    }

    func beginSheetModal(for parent: NSWindow) async -> NSApplication.ModalResponse {
        await withCheckedContinuation { c in beginSheetModal(for: parent) { c.resume(returning: $0) } }
    }

    @discardableResult func runModal() -> NSApplication.ModalResponse {
        layout()
        finish = { code in NSApp.stopModal(withCode: code) }
        window.center()
        if let first = window.initialFirstResponder { window.makeFirstResponder(first) }
        let code = NSApp.runModal(for: window)
        window.orderOut(nil)
        return code
    }

    /// Held while shown as a sheet: the caller usually keeps no reference.
    private var retain: JammerAlert?

    fileprivate func pressed(_ b: NSButton) {
        finish?(NSApplication.ModalResponse(rawValue: b.tag))
        finish = nil
    }

    /// The buttons' target (an NSObject, which JammerAlert need not be).
    @MainActor final class Target: NSObject {
        weak var alert: JammerAlert?
        init(_ alert: JammerAlert) { self.alert = alert }
        @objc func pressed(_ b: NSButton) { alert?.pressed(b) }
    }
}

/// The alert's window: Escape (and ⌘.) chooses the button that answers Escape, as an alert does, also when no button
/// has it as its key (an alert of one button: EscapeCloses).
private final class AlertWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) {
        (contentView.flatMap { find($0) })?.performClick(nil)
    }
    private func find(_ v: NSView) -> NSButton? {
        if let b = v as? NSButton, b.keyEquivalent == "\u{1b}", b.isEnabled { return b }
        for s in v.subviews { if let b = find(s) { return b } }
        return nil
    }
}

/// An alert's button in Jämmer's look: a pill, the default one (Return) filled with Jämmer's turquoise and near-black
/// text (white on it would be 1.4 : 1), the others grey with the ordinary text colour, a destructive one with red text;
/// dimmed when it can't be pressed, darker while pressed. Drawn here in full, so AppKit's default-button look, which
/// follows the system accent, never shows. The focus ring is the system's (the user's colour), round the pill.
private final class PillButton: NSButton {
    override init(frame: NSRect) { super.init(frame: frame); setUp() }
    required init?(coder: NSCoder) { super.init(coder: coder); setUp() }
    private func setUp() {
        bezelStyle = .push   // as a push button for EscapeCloses and VoiceOver; the bezel itself isn't drawn
        isBordered = false
        setContentHuggingPriority(.defaultLow, for: .horizontal)
    }
    override var intrinsicContentSize: NSSize {
        let t = (title as NSString).size(withAttributes: [.font: font ?? .systemFont(ofSize: 13)])
        return NSSize(width: ceil(t.width) + 32, height: 28)
    }
    private var isDefault: Bool { keyEquivalent == "\r" && keyEquivalentModifierMask.isEmpty }
    override func draw(_ dirtyRect: NSRect) {
        let pill = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        let fill = isDefault ? Theme.neon : NSColor.white.withAlphaComponent(0.12)
        (isHighlighted ? fill.withAlphaComponent(fill.alphaComponent * 0.75) : fill).setFill()
        pill.fill()
        let colour: NSColor = isDefault ? Theme.ink : (hasDestructiveAction ? .systemRed : .labelColor)
        let font = isDefault ? NSFont.systemFont(ofSize: 13, weight: .semibold) : NSFont.systemFont(ofSize: 13)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: isEnabled ? colour : colour.withAlphaComponent(0.4)]
        let size = (title as NSString).size(withAttributes: attrs)
        (title as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attrs)
    }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }
    override var keyEquivalent: String { didSet { needsDisplay = true } }
    override var isEnabled: Bool { didSet { needsDisplay = true } }
}

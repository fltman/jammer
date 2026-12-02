import AppKit
import JammerControls
import SwiftUI

/// Allowing a paid request is not allowing any price (the-apps/SIBLINGS.md, "Okänt pris"). Where Jämmer
/// has no price for a service, the window asks once per service, keeps the answer where it can be taken
/// back (Settings › Paid Services), and says that the price is unknown every time all the same. An
/// agent's request carries `allowUnknownPrice` every time; nothing here answers for an agent.
@MainActor
enum UnknownPrice {
    private static let key = "paid.unknownPriceAccepted"
    private static var stored: [String: String] { UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:] }

    /// The services the user has said may be used without a known price: id and the name shown.
    static var accepted: [(id: String, name: String)] { stored.map { ($0.key, $0.value) }.sorted { $0.name < $1.name } }
    static func isAccepted(_ service: String) -> Bool { stored[service] != nil }
    static func accept(_ service: String, name: String) {
        var s = stored
        s[service] = name
        UserDefaults.standard.set(s, forKey: key)
    }
    static func takeBack(_ service: String) {
        var s = stored
        s[service] = nil
        UserDefaults.standard.set(s, forKey: key)
    }
}

/// What a sheet before a paid request with no known price carries: a box to tick the first time (Send
/// stays grey until it is), and afterwards the same fact as a line.
@MainActor
final class UnknownPriceBox: NSObject {
    let view: NSView
    private let service: String, name: String
    private let box: NSButton?
    private weak var send: NSButton?

    init(service: String, name: String, width: CGFloat = 380) {
        self.service = service
        self.name = name
        if UnknownPrice.isAccepted(service) {
            let line = NSTextField(wrappingLabelWithString: L10n.text("paid.unknownPrice.accepted", name))
            line.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            line.preferredMaxLayoutWidth = width
            line.frame.size = line.sizeThatFits(NSSize(width: width, height: 400))
            line.setAccessibilityIdentifier("paid.unknownPrice.line")
            view = line
            box = nil
        } else {
            let b = NSButton(checkboxWithTitle: L10n.text("paid.unknownPrice.tick", name), target: nil, action: nil)
            b.setAccessibilityIdentifier("paid.unknownPrice")
            b.sizeToFit()
            view = b
            box = b
        }
        super.init()
        box?.target = self
        box?.action = #selector(changed)
    }

    /// Puts `views` one under the other as the alert's accessory view, with their left edge under the
    /// left edge of the alert's text. (An alert places its accessory view by its own rules, which differ
    /// with the view's width; so the difference is measured when the alert is shown.)
    static func place(_ views: [NSView], in alert: JammerAlert) {
        // A view with no size of its own (a scroll view round a text field) is held at the size it was made with:
        // a stack view gives it none and it collapses to a line, with nowhere to click (Anders, 2026-11-30, in the
        // Suno sheet).
        for v in views where v.intrinsicContentSize.width == NSView.noIntrinsicMetric || v.intrinsicContentSize.height == NSView.noIntrinsicMetric {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.widthAnchor.constraint(equalToConstant: v.frame.width).isActive = true
            v.heightAnchor.constraint(equalToConstant: v.frame.height).isActive = true
        }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        let height = views.reduce(0) { $0 + $1.frame.height } + CGFloat(views.count - 1) * 10
        // Room to move in: the measured inset is at most this.
        stack.frame = NSRect(x: 0, y: 0, width: 44 + (views.map(\.frame.width).max() ?? 0), height: height)
        alert.accessoryView = stack
        // Measured once the alert is on the screen: where it puts the view is only settled then.
        let informative = alert.informativeText
        DispatchQueue.main.async {
            func find(_ v: NSView) -> NSTextField? {
                if let f = v as? NSTextField, f.stringValue == informative { return f }
                for s in v.subviews { if let f = find(s) { return f } }
                return nil
            }
            guard stack.window != nil, let content = alert.window.contentView, let text = find(content) else { return }
            let want = text.convert(text.bounds, to: nil).minX, have = stack.convert(stack.bounds, to: nil).minX
            stack.edgeInsets = NSEdgeInsets(top: 0, left: min(44, max(0, want - have)), bottom: 0, right: 0)
        }
    }

    /// Keeps `button` disabled until the box is ticked (or was, an earlier time).
    func gate(_ button: NSButton) {
        send = button
        button.isEnabled = box.map { $0.state == .on } ?? true
    }
    /// The request is going: a tick made now is kept for the service.
    func sent() { if box?.state == .on { UnknownPrice.accept(service, name: name) } }

    @objc private func changed() { send?.isEnabled = box?.state == .on }
}

/// Settings › Paid Services: where an answer about an unknown price is taken back.
struct PaidSettings: View {
    @State private var accepted = UnknownPrice.accepted
    @State private var elevenKey = ""
    @State private var elevenSaved = Keychain.get("elevenlabs") != nil
    @State private var bergetKey = ""
    @State private var bergetSaved = Keychain.get("berget") != nil
    @State private var sunoSignedIn = SunoConnection.isSignedIn
    @State private var sunoWaiting = false
    @State private var sunoProblem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // The user's own Suno account, signed in at Suno's page in the browser (docs/plans/SUNO.md); never a key typed here.
            Text(L10n.text("paid.suno.title")).font(.headline)
            HStack {
                Text(sunoSignedIn ? L10n.text("paid.suno.signedIn") : (sunoWaiting ? L10n.text("paid.suno.waiting") : L10n.text("paid.suno.notSignedIn")))
                    .accessibilityIdentifier("paid.suno.state")
                Spacer()
                if sunoSignedIn {
                    Button(L10n.text("paid.suno.signOut")) { SunoConnection.signOut(); sunoSignedIn = false }
                } else {
                    Button(L10n.text("paid.suno.signIn")) { signInSuno() }.disabled(sunoWaiting)
                }
            }
            if let sunoProblem {
                StateLine(kind: .error, text: sunoProblem)
            }
            Text(L10n.text("paid.suno.note")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            // The user's own ElevenLabs key, for Overdub (PROVIDERS.md rules 1 and 8; Anders, 2026-11-17).
            Text(L10n.text("paid.elevenlabs.title")).font(.headline)
            HStack {
                SecureField(elevenSaved ? L10n.text("paid.elevenlabs.saved") : L10n.text("paid.elevenlabs.key"), text: $elevenKey)
                    .followsAccessibilityValue($elevenKey)
                    .accessibilityLabel(L10n.text("paid.elevenlabs.key"))
                    .accessibilityIdentifier("paid.elevenlabs.key")
                    .onSubmit { saveElevenKey() }
                Button(L10n.text("button.save")) { saveElevenKey() }.disabled(elevenKey.isEmpty)
                Button(L10n.text("paid.elevenlabs.remove")) { Keychain.set("elevenlabs", nil); elevenSaved = false }.disabled(!elevenSaved)
            }
            Text(L10n.text("paid.elevenlabs.note")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            Text(L10n.text("paid.berget.title")).font(.headline)
            HStack {
                SecureField(bergetSaved ? L10n.text("paid.berget.saved") : L10n.text("paid.berget.key"), text: $bergetKey)
                    .followsAccessibilityValue($bergetKey)
                    .accessibilityLabel(L10n.text("paid.berget.key"))
                    .accessibilityIdentifier("paid.berget.key")
                    .onSubmit { saveBergetKey() }
                Button(L10n.text("button.save")) { saveBergetKey() }.disabled(bergetKey.isEmpty)
                Button(L10n.text("paid.elevenlabs.remove")) { Keychain.set("berget", nil); bergetSaved = false }.disabled(!bergetSaved)
            }
            Text(L10n.text("paid.berget.note")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            Text(L10n.text("paid.settings.about")).fixedSize(horizontal: false, vertical: true)
            if accepted.isEmpty {
                Text(L10n.text("paid.settings.none")).foregroundStyle(.secondary).accessibilityIdentifier("paid.settings.none")
            }
            ForEach(accepted, id: \.id) { s in
                HStack {
                    Text(L10n.text("paid.settings.row", s.name))
                    Spacer()
                    Button(L10n.text("paid.settings.takeBack")) {
                        UnknownPrice.takeBack(s.id)
                        accepted = UnknownPrice.accepted
                    }
                    .accessibilityIdentifier("paid.settings.takeBack.\(s.id)")
                }
            }
            Spacer()
        }
        .padding(20)
        .frame(width: 560)
        .frame(maxHeight: .infinity, alignment: .top)
        // The window is kept between showings, and an answer may be given while it is open.
        .onAppear { refreshKeys(); sunoSignedIn = SunoConnection.isSignedIn }
        // A key saved or removed elsewhere (Berget's in a document's assistant settings) while this is open.
        .onReceive(NotificationCenter.default.publisher(for: Keychain.changed)) { _ in refreshKeys() }
        .onReceive(NotificationCenter.default.publisher(for: SunoConnection.changed)) { _ in sunoSignedIn = SunoConnection.isSignedIn }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            let now = UnknownPrice.accepted
            if now.map(\.id) != accepted.map(\.id) { accepted = now }
        }
    }

    private func signInSuno() {
        sunoWaiting = true
        sunoProblem = nil
        Task {
            do { try await SunoConnection.signIn() } catch is CancellationError {} catch { sunoProblem = SunoConnection.problem(error) }
            sunoWaiting = false
            sunoSignedIn = SunoConnection.isSignedIn
        }
    }

    private func refreshKeys() {
        elevenSaved = Keychain.get("elevenlabs") != nil
        bergetSaved = Keychain.get("berget") != nil
    }

    private func saveBergetKey() {
        let key = bergetKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        Keychain.set("berget", key)
        bergetKey = ""
        bergetSaved = Keychain.get("berget") != nil
    }

    private func saveElevenKey() {
        let k = elevenKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return }
        Keychain.set("elevenlabs", k)
        elevenKey = ""
        elevenSaved = true
    }
}

extension JammerAlert {
    /// Return never chooses what costs money or deletes (COMFORT.md 60): the first button (Send, Delete) loses
    /// Return and needs a click, and Cancel answers Esc in every language (NSAlert gives Esc only to a button
    /// titled "Cancel" in English).
    func returnNeverPays() {
        // (Esc for an alert of one button: EscapeCloses.)
        guard buttons.count >= 2 else { return }
        buttons[0].keyEquivalent = ""
        buttons[1].keyEquivalent = "\u{1b}"
    }
}

/// Esc closes every alert and sheet that only says something (one button), as Return does (COMFORT 42): NSAlert gives
/// Esc only to a button titled "Cancel" in English, so an OK-only alert used to stay. One watch for the whole app, so
/// an alert added later needs nothing of its own. An alert with a choice (two buttons or more) is left to its buttons.
@MainActor
enum EscapeCloses {
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  let window = event.window ?? NSApp.keyWindow, window.sheetParent != nil || NSApp.modalWindow === window,
                  let only = soleButton(in: window.contentView) else { return event }
            only.performClick(nil)
            return nil
        }
    }

    /// The one push button of a window's content, if there is exactly one and nothing in the window takes Esc itself.
    static func soleButton(in view: NSView?) -> NSButton? {
        var buttons: [NSButton] = []
        func walk(_ v: NSView) {
            // A pop-up button is an NSButton with a push bezel too, but never the sheet's OK: Set Tempo's time signature was
            // taken for its only button, so Esc opened its menu instead of closing the sheet (found 2026-12-02).
            if let b = v as? NSButton, !(b is NSPopUpButton), !b.isHidden, b.bezelStyle == .push || b.bezelStyle == .rounded, b.isEnabled { buttons.append(b) }
            v.subviews.forEach(walk)
        }
        if let view { walk(view) }
        guard buttons.count == 1, buttons[0].keyEquivalent != "\u{1b}" else { return nil }
        return buttons[0]
    }
}

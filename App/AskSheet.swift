import AppKit
import SwiftUI

/// Jämmer's own question sheet, where an NSAlert stood: AppKit draws an alert's default button in the system accent
/// whatever the app asks (Accent), so a user who has chosen purple saw Echo's "Add Echo" in purple. The same parts as an
/// alert: the app's icon, a title, a text, what is asked (the AppKit fields and checkboxes as they were, so their arrow
/// keys and labels stay), the default button in Jämmer's colour on Return and Cancel on Escape (the coordinator for
/// Anders, 2026-12-01). scripts/accent-shots.sh fails where a converted sheet shows the system accent.
@MainActor final class AskSheet {
    let title: String
    let text: String
    let button: String
    var cancel = L10n.text("button.cancel")
    /// What is asked, as an AppKit view (a grid of fields, a checkbox): shown at its fitting size.
    var accessory: NSView?
    /// Where the keyboard goes when the sheet is shown.
    var firstResponder: NSView?
    private var sheet: NSWindow?

    init(title: String, text: String, button: String) {
        self.title = title; self.text = text; self.button = button
    }

    /// Shows the sheet on `window`; `then` gets true for the default button (or Return), false for Cancel (or Escape).
    func begin(for window: NSWindow, then: @escaping @MainActor (Bool) -> Void) {
        let host = TintedHost()
        let sheet = AskWindow(contentViewController: host)
        var answered = false
        let answer: (Bool) -> Void = { [weak window, weak sheet] ok in
            guard !answered else { return }
            answered = true
            if let sheet { window?.endSheet(sheet) }
            then(ok)
        }
        sheet.answer = answer
        host.show(AskView(title: title, text: text, accessory: accessory, button: button, cancel: cancel, answer: answer))
        self.sheet = sheet
        window.beginSheet(sheet)

        if let firstResponder { DispatchQueue.main.async { sheet.makeFirstResponder(firstResponder) } }
    }
}

/// The sheet's window takes Return and Escape itself, before any view in it, so nothing that happens to sit in what is
/// asked can take them: Return is the default button, Escape (or ⌘.) Cancel, as in an alert. (Set Tempo's Escape was
/// lost to EscapeCloses, which took its time-signature pop-up for the sheet's only button; fixed there, 2026-12-02.)
private final class AskWindow: NSWindow {
    var answer: ((Bool) -> Void)?
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.type == .keyDown, mods.isEmpty, event.keyCode == 36 || event.keyCode == 76 { answer?(true); return true }
        if event.type == .keyDown, mods.isEmpty, event.keyCode == 53 { answer?(false); return true }
        if event.type == .keyDown, mods == .command, event.charactersIgnoringModifiers == "." { answer?(false); return true }
        return super.performKeyEquivalent(with: event)
    }
    override func cancelOperation(_ sender: Any?) { answer?(false) }
}

private struct AskView: View {
    let title: String
    let text: String
    let accessory: NSView?
    let button: String
    let cancel: String
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48).accessibilityHidden(true)
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            if !text.isEmpty {
                Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if let accessory {
                let size = accessory.fittingSize.width > 0 ? accessory.fittingSize : accessory.frame.size
                AppKitAccessory(view: accessory).frame(width: size.width, height: size.height).padding(.top, 4)
            }
            HStack(spacing: 10) {
                Button(cancel) { answer(false) }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(AskButtonStyle(prominent: false))
                Button(button) { answer(true) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(AskButtonStyle(prominent: true))
            }
            .padding(.top, 6)
        }
        .padding(20)
        .frame(width: 300)
    }
}

/// The alert's pill-shaped buttons, side by side: the default one filled with Jämmer's colour and near-black text (the
/// system's prominent style puts white on it, 1.4 : 1), the other grey.
private struct AskButtonStyle: ButtonStyle {
    let prominent: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(prominent ? .semibold : .regular))
            .foregroundStyle(prominent ? Theme.inkColor : Color.primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background((prominent ? Theme.neonColor : Color.white.opacity(0.12)).opacity(configuration.isPressed ? 0.75 : 1), in: .capsule)
            .contentShape(.capsule)
    }
}

/// An AppKit view inside the SwiftUI sheet, as it is.
private struct AppKitAccessory: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

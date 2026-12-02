import AppKit
import SwiftUI

// A TEXT FIELD'S BINDING FOLLOWS A VALUE SET THROUGH ACCESSIBILITY (COMFORT 83).
//
// Voice Control, dictation and other assistive apps write a text field's text by setting its AXValue. A SwiftUI
// `TextField` on macOS is an NSTextField (`SwiftUI.AppKitTextField`, cell `_SystemTextFieldCell`), and the element an
// assistive app talks to is its CELL: setting AXValue makes AppKit call the cell's `setAccessibilityValue(_:)`, which
// sets the cell's string. No field editor is involved, so no `NSControl.textDidChangeNotification`, and the field's
// delegate (SwiftUI's coordinator) never gets `controlTextDidChange(_:)`, the one place it writes the binding while the
// text changes. The field shows the new text and the binding keeps the old one: in the Mixer, a bus name set that way
// left Add Bus off (measured in a guest of 0.6.1, 2026-12-02). Typed keys, and an AX set while the field is being
// edited, go through the field editor and work. Jämmer's AppKit fields (JammerAlert's) read `stringValue` when the
// button is pressed and were never affected.
//
// `.followsAccessibilityValue($text)` puts a view without size or accessibility behind the field. It finds the field
// (the editable NSTextField under the same frame) and, while the field isn't being edited, hands on a text the FIELD
// changed by itself the way typing does: it tells the field's delegate `controlTextDidChange(_:)`, and writes the
// binding itself only if the delegate didn't. It looks on the next turn of the main queue after the cell's or the
// control's `stringValue` changes (so a Save pressed straight after the AX set has the text), and otherwise every half
// second while the window has it. `TextFieldFollow` decides on strings alone and never fights the binding: a text the
// app put into the binding isn't undone. Ported from Flimmer (spark-native 861b7ff), where it was found.
// Every SwiftUI `TextField` and `SecureField` in App/ has it (AXValueFollowerTests holds the app to it).

/// The decision: what the binding must take from the field, or nothing.
public struct TextFieldFollow: Equatable, Sendable {
    /// What the field showed at the last look.
    public private(set) var lastSeen: String

    public init(_ shown: String = "") { lastSeen = shown }

    /// The field shows `shown`, the binding holds `bound`. Only the field's own change (it shows something other than at
    /// the last look, and other than the binding) is taken; a new text in the binding that the field doesn't show yet
    /// is the app's, and is left alone.
    public mutating func adopt(shown: String, bound: String) -> String? {
        defer { lastSeen = shown }
        guard shown != lastSeen, shown != bound else { return nil }
        return shown
    }
}

public extension View {
    /// The binding follows a text an assistive app sets as the field's AXValue (see above). For a `TextField` or
    /// `SecureField` bound to `text`; put it on the field itself.
    func followsAccessibilityValue(_ text: Binding<String>) -> some View {
        background(AXValueFollower(text: text))
    }
}

/// The view behind the field. Public for its tests.
public struct AXValueFollower: NSViewRepresentable {
    @Binding public var text: String

    public init(text: Binding<String>) { _text = text }

    public func makeNSView(context: Context) -> AXValueFollowerView {
        let view = AXValueFollowerView()
        updateNSView(view, context: context)
        return view
    }

    public func updateNSView(_ view: AXValueFollowerView, context: Context) {
        let binding = $text
        view.read = { binding.wrappedValue }
        view.write = { binding.wrappedValue = $0 }
    }
}

public final class AXValueFollowerView: NSView {
    var read: () -> String = { "" }
    var write: (String) -> Void = { _ in }
    private var follow = TextFieldFollow()
    private weak var field: NSTextField?
    private var observations: [NSKeyValueObservation] = []
    private var timer: Timer?
    /// How often the field is looked at while the window has it.
    public static let interval: TimeInterval = 0.5

    public override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    // Never in the way: no clicks, no accessibility element of its own.
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }
    public override func isAccessibilityElement() -> Bool { false }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate(); timer = nil
        observations = []; field = nil
        guard window != nil else { return }
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.check() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // Found as soon as the field is laid out, so that a text set right away is seen as a change.
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { _ = self?.check() } }
    }

    /// One look: finds the field when it isn't known yet, and takes its own change, if any. Returns what the binding
    /// was given (for the tests).
    @discardableResult
    public func check() -> String? {
        guard let field = field ?? attach() else { return nil }
        // While the field is edited its editor tells the binding itself (and an input method may be composing):
        // nothing is taken then, and what it shows is seen again afterwards.
        if field.currentEditor() != nil {
            _ = follow.adopt(shown: read(), bound: read())
            return nil
        }
        guard let taken = follow.adopt(shown: field.stringValue, bound: read()) else { return nil }
        // The way typing hands it on: the delegate hears that the field's text changed (and reads it from the field).
        // Only if it didn't take it is the binding written here.
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        if read() != taken { write(taken) }
        return taken
    }

    /// Looks again on the next turn of the main queue, when the set that changed the field is over.
    private nonisolated static func soon(_ view: AXValueFollowerView?, unlessEditing field: NSTextField?) {
        let look: @MainActor () -> Void = { [weak view, weak field] in
            guard let view, field?.currentEditor() == nil else { return }
            DispatchQueue.main.async { [weak view] in MainActor.assumeIsolated { _ = view?.check() } }
        }
        if Thread.isMainThread { MainActor.assumeIsolated(look) } else { DispatchQueue.main.async { MainActor.assumeIsolated(look) } }
    }

    private func attach() -> NSTextField? {
        guard let found = Self.field(under: self) else { return nil }
        field = found
        follow = TextFieldFollow(found.stringValue)
        // An AX set changes the cell's string, a programmatic one the control's: either is looked at on the next turn of
        // the main queue, before the next click or key.
        //
        // Both are observed WITHOUT asking for values: while the field is edited, `-[NSCell stringValue]` brings the cell
        // up to date from the field editor by calling its own setter, so an observer that asks for the new value reads
        // `stringValue` inside its own change and sets it again without end (Flimmer's guest crashed on that stack
        // overflow when a focused field's text was read). A change while the field is edited is the field editor's,
        // which tells the binding itself, so nothing is queued for it.
        observations = [found.observe(\.stringValue, options: []) { [weak self] field, _ in
            Self.soon(self, unlessEditing: field)
        }]
        if let cell = found.cell {
            observations.append(cell.observe(\.stringValue, options: []) { [weak self, weak found] _, _ in
                Self.soon(self, unlessEditing: found)
            })
        }
        return found
    }

    /// The editable text field under the same frame as `view`: of the nearest ancestor that holds any, the one that
    /// covers most of `view` (not one inside `view`).
    public static func field(under view: NSView) -> NSTextField? {
        let frame = view.convert(view.bounds, to: nil)
        var ancestor = view.superview
        while let current = ancestor {
            var best: NSTextField?
            var bestArea: CGFloat = 0
            for field in textFields(in: current) where field.isEditable && !field.isDescendant(of: view) {
                let overlap = field.convert(field.bounds, to: nil).intersection(frame)
                guard !overlap.isNull else { continue }
                let area = overlap.width * overlap.height
                if area > bestArea { best = field; bestArea = area }
            }
            if let best { return best }
            ancestor = current.superview
        }
        return nil
    }

    private static func textFields(in view: NSView) -> [NSTextField] {
        view.subviews.flatMap { sub -> [NSTextField] in
            (sub as? NSTextField).map { [$0] + textFields(in: sub) } ?? textFields(in: sub)
        }
    }
}

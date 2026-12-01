import AppKit
import SwiftUI

/// Jämmer's turquoise wherever a control is accented, whatever accent the user has chosen in System Settings. macOS gives
/// an app's own AccentColor (App/Assets.xcassets) only while the system accent is Multicolor; with any other choice the
/// system's colour wins wherever the app sets none (the coordinator for Anders, 2026-12-01, as Drömmer does). So:
/// - every SwiftUI root is tinted: windows and sheets are hosted through `Accent.hosting`, `Accent.hostingView` or a
///   `TintedHost`, and AccentColorTests allows hosting nowhere else;
/// - every AppKit window and sheet is tinted as it appears (`watchWindows`, at launch): its sliders, checkboxes and radio
///   buttons, and its default button.
/// Focus rings and text selection keep the user's colour: that is accessibility, and Apple's line.
/// scripts/accent-shots.sh gives a test copy a purple system accent and fails where the purple shows anywhere else.
@MainActor enum Accent {
    /// A SwiftUI view as a window's or sheet's content controller, tinted.
    static func hosting<V: View>(_ view: V) -> NSHostingController<some View> {
        NSHostingController(rootView: view.tint(Theme.neonColor))
    }

    /// A SwiftUI view as an AppKit view, tinted.
    static func hostingView<V: View>(_ view: V) -> NSHostingView<some View> {
        NSHostingView(rootView: view.tint(Theme.neonColor))
    }

    /// Tints every AppKit window and sheet as it appears: a sheet before it is drawn (the parent's willBeginSheet), any
    /// other window when it becomes key or main (an alert run modally, a panel, a window of Jämmer's own).
    static func watchWindows() {
        let center = NotificationCenter.default
        center.addObserver(watcher, selector: #selector(Watcher.sheetBegins(_:)), name: NSWindow.willBeginSheetNotification, object: nil)
        center.addObserver(watcher, selector: #selector(Watcher.windowComes(_:)), name: NSWindow.didBecomeKeyNotification, object: nil)
        center.addObserver(watcher, selector: #selector(Watcher.windowComes(_:)), name: NSWindow.didBecomeMainNotification, object: nil)
    }

    private static let watcher = Watcher()

    /// AppKit posts these on the main thread, where the windows live (Swift checks it on entry).
    @MainActor final class Watcher: NSObject {
        @objc func sheetBegins(_ note: Notification) { (note.object as? NSWindow)?.sheets.forEach(Accent.apply(to:)) }
        @objc func windowComes(_ note: Notification) { (note.object as? NSWindow).map(Accent.apply(to:)) }
    }

    static func apply(to window: NSWindow) {
        if let view = window.contentView { apply(to: view) }
        window.sheets.forEach(apply(to:))
    }

    /// The AppKit controls the system would draw in its accent: a slider's filled track, a checkbox's or radio button's
    /// box, the default button (Return). Everything under `view`.
    static func apply(to view: NSView) {
        switch view {
        case let slider as NSSlider:
            slider.trackFillColor = Theme.neon
        case let button as NSButton:
            if isCheckOrRadio(button) || button.keyEquivalent == "\r" { button.bezelColor = Theme.neon }
        default:
            break
        }
        view.subviews.forEach(apply(to:))
    }

    /// A checkbox's or radio button's cell shows and highlights its state by its content (the box), a push button's by
    /// its bezel.
    private static func isCheckOrRadio(_ b: NSButton) -> Bool {
        guard let cell = b.cell as? NSButtonCell else { return false }
        return cell.showsStateBy == .contentsCellMask && cell.highlightsBy == .contentsCellMask
    }
}

/// A hosting controller whose SwiftUI content is set after it is made (a sheet whose view needs the controller to close
/// itself), tinted like every other root.
final class TintedHost: NSHostingController<AnyView> {
    init() { super.init(rootView: AnyView(EmptyView())) }
    @MainActor required dynamic init?(coder: NSCoder) { fatalError("not from a nib") }

    func show<V: View>(_ view: V) { rootView = AnyView(view.tint(Theme.neonColor)) }
}

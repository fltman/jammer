import AppKit
import JammerCore
import SwiftUI

/// View › History: the document's history as a tree. The branch you're on is bright,
/// other branches dim; click a step to go there (one undo step back).
@MainActor
enum HistoryPanel {
    private static var windows: [ObjectIdentifier: NSWindow] = [:]

    static func show(_ session: EditorSession) {
        let key = ObjectIdentifier(session)
        if let w = windows[key] { w.makeKeyAndOrderFront(nil); return }
        let w = EscClosingWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 460), styleMask: [.titled, .closable, .resizable, .utilityWindow],
                                 backing: .buffered, defer: false)
        w.title = L10n.text("history.window.title", session.name)
        w.isReleasedWhenClosed = false
        w.contentViewController = NSHostingController(rootView: HistoryView(session: session))
        w.center()
        w.makeKeyAndOrderFront(nil)
        windows[key] = w
    }
}

struct HistoryView: View {
    let session: EditorSession
    /// The step chosen in the list: a click chooses, a double-click or Return goes there (COMFORT 38, 34).
    @State private var chosen: UUID?

    struct Row: Identifiable {
        var id: UUID
        var action: String
        var time: Date
        var depth: Int
        var active: Bool
        var current: Bool
    }

    /// Depth-first, oldest child first, so each branch reads top to bottom.
    private var rows: [Row] {
        _ = session.historyVersion
        guard let h = session.history else { return [] }
        let active = Set(h.activePath)
        var out: [Row] = []
        func visit(_ n: History.Node, _ depth: Int) {
            out.append(Row(id: n.id, action: n.action, time: n.time, depth: depth, active: active.contains(n.id), current: n.id == h.current))
            let kids = h.children(of: n.id).sorted { $0.time < $1.time }
            for (i, k) in kids.enumerated() { visit(k, depth + (kids.count > 1 && i > 0 ? 1 : 0)) }
        }
        for root in h.nodes.filter({ $0.parent == nil }) { visit(root, 0) }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let pruned = session.history?.pruned, pruned > 0 {
                Label(L10n.text("history.pruned", L10n.count("history.pruned.steps", pruned), String(session.history?.limit ?? 500)),
                      systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary).padding(10)
            }
            List(rows, selection: $chosen) { r in
                HStack(spacing: 6) {
                    // The name on the step's text alone: on the row it went to each text, so the step was read twice and
                    // its time not at all; as one element the row lost its role (the accessibility pass, 2026-12-01).
                    Text(r.action).fontWeight(r.current ? .semibold : .regular)
                        .accessibilityLabel(r.current ? L10n.text("history.ax.current", r.action) : r.active ? r.action : L10n.text("history.ax.otherBranch", r.action))
                    Spacer()
                    Text(r.time, style: .time).font(.caption).foregroundStyle(.secondary)
                }
                .padding(.leading, CGFloat(r.depth) * 14)
                .foregroundStyle(r.current ? Theme.neonColor : (r.active ? Color.primary : Color.secondary))
                .contentShape(.rect)
                .help(L10n.text("history.row.help"))
            }
            .contextMenu(forSelectionType: UUID.self) { _ in } primaryAction: { ids in
                if let id = ids.first { try? session.jump(to: id) }
            }
        }
        .frame(minWidth: 300, minHeight: 300)
    }
}

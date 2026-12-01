import AppKit
import Foundation
import JammerCore
import Observation
import SwiftUI

/// The peak meters (the comfort block, step 4; Anders chose post-fader peak with a clip light): each track, bus and
/// the master, read from the engine 30 times a second while the sound plays. A meter holds its peak 1.5 s and then
/// falls 20 dB a second; a peak at or over full scale lights the strip's clip light, which stays lit until clicked.
/// The numbers are the engine's sample peaks, tested against squares of known amplitude (MeterTests).
@MainActor
@Observable
final class StripMeters {
    /// The bar, the held peak's line, and the clip light: MeterBallistics (no flash faster than 3 Hz).
    typealias Level = MeterBallistics.Level
    /// Not observed: the meters are drawn by MeterLayerView, which is handed its level at each tick, so nothing in
    /// SwiftUI is worked out again 30 times a second while the sound plays (the performance pass, 2026-12-01).
    @ObservationIgnored private(set) var levels: [UUID: Level] = [:]
    /// The meters on screen, each told when its level changes.
    @ObservationIgnored private let views = NSHashTable<MeterLayerView>.weakObjects()
    /// Where the mix first reaches full scale on the timeline (the timeline's clip light, Flimmer's K5): found in the
    /// background 1.5 s after the document last changed, with a plan of its own and never by playing, rendering only
    /// what changed since the last look (ClipScan). nil: nowhere.
    private(set) var clipAt: Frame?
    @ObservationIgnored private var scannedVersion = -1
    @ObservationIgnored private var changedVersion = -1
    @ObservationIgnored private var changedAt = Date()
    @ObservationIgnored private var scan: Task<Void, Never>?
    @ObservationIgnored private var lastFrame: Frame?
    @ObservationIgnored private var lastTick = Date()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private weak var session: EditorSession?
    /// What the look for full scale found, piece by piece, so that an edit renders only what it changed (ClipScan).
    @ObservationIgnored private let clipScan = ClipScan()

    static let floor = MeterBallistics.floor

    func attach(_ session: EditorSession) {
        self.session = session
        loop?.cancel()
        // 30 times a second; ends by itself once the window's session (and so these meters) is gone.
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard let self, self.session != nil else { return }
                self.tick()
            }
        }
    }

    func level(_ id: UUID) -> Level { levels[id] ?? Level() }

    /// A meter on screen, shown its level now and at every change.
    func watch(_ view: MeterLayerView) {
        views.add(view)
        view.show(level(view.id))
    }

    private func set(_ next: [UUID: Level]) {
        guard next != levels else { return }
        let before = levels
        levels = next
        for v in views.allObjects where before[v.id] != next[v.id] { v.show(level(v.id)) }
    }

    private func scanIfDue(_ session: EditorSession) {
        if session.version != changedVersion {
            changedVersion = session.version
            changedAt = Date()
            scan?.cancel()
            scan = nil
        }
        guard changedVersion != scannedVersion, scan == nil, !session.isPlaying, Date().timeIntervalSince(changedAt) > 1.5 else { return }
        let version = changedVersion, project = session.project, pool = session.pool, safe = EditorSession.pluginSafeMode, peaks = session.peaks
        let stop = JobRegistry.StopFlag(), clipScan = clipScan
        scan = Task { [weak self] in
            let found = await withTaskCancellationHandler {
                await Task.detached(priority: .utility) { () -> Frame? in
                    let plan = PlanCompiler.mixBlocking(project, pool: pool, outOfProcess: safe)
                    return clipScan.firstOver(project, plan: plan, peaks: peaks, cancelled: { stop.isSet })
                }.value
            } onCancel: { stop.set() }
            guard let self, !Task.isCancelled, self.changedVersion == version else { return }
            self.clipAt = found
            self.scannedVersion = version
            self.scan = nil
        }
    }
    func clearClip(_ id: UUID) {
        var next = levels
        next[id]?.clipped = false
        set(next)
    }

    private func tick() {
        guard let session else { return }
        scanIfDue(session)
        let now = Date(), dt = now.timeIntervalSince(lastTick)
        lastTick = now
        let p = session.project
        var peaks: [UUID: Float] = [:]
        if session.isPlaying {
            let frame = session.output.playhead
            // What was heard since the last look; after a jump, the last block only.
            let from = lastFrame.flatMap { $0 <= frame && frame - $0 < Frame(p.sampleRate) ? $0 : nil } ?? max(0, frame - 2_048)
            lastFrame = frame
            let t = session.output.meterPeaks(from: from, to: frame + 1, kind: 0, count: p.tracks.count)
            for (i, track) in p.tracks.enumerated() where i < t.count { peaks[track.id] = t[i] }
            let b = session.output.meterPeaks(from: from, to: frame + 1, kind: 1, count: p.buses.count)
            for (i, bus) in p.buses.enumerated() where i < b.count { peaks[bus.id] = b[i] }
            peaks[Master.id] = session.output.meterPeaks(from: from, to: frame + 1, kind: 2, count: 1).first
        } else {
            lastFrame = nil
            if session.armed.isEmpty, levels.values.allSatisfy({ $0.db == -.infinity && $0.held == -.infinity }) { return }
        }
        // An armed track's meter shows its input, before and while it records (the level set before pressing Record).
        for id in session.armed.keys { if let p = session.inputPeak(id) { peaks[id] = p } }
        var next = levels
        for id in p.tracks.map(\.id) + p.buses.map(\.id) + [Master.id] {
            let db = peaks[id].map { $0 > 0 ? 20 * log10(Double($0)) : -.infinity } ?? -.infinity
            // The ballistics, with the bar held 0.4 s after it rises (no flash faster than 3 Hz).
            next[id] = MeterBallistics.next(next[id] ?? Level(), peak: db, dt: dt, now: now)
        }
        set(next)
    }
}

/// A strip's meter, drawn by layers of its own (MeterLayerView). The meters change 30 times a second while the sound
/// plays; read in the view around them (a track's header, a mixer strip) they made all of it be worked out again every
/// time, with its sliders and buttons (2026-11-30), and drawn by SwiftUI even on their own they kept a quarter of the
/// main thread busy laying out (2026-12-01). The level goes from StripMeters to the layers, past SwiftUI.
struct StripMeter: NSViewRepresentable {
    let meters: StripMeters
    let id: UUID
    var vertical = false

    func makeNSView(context: Context) -> MeterLayerView { MeterLayerView(meters: meters, id: id, vertical: vertical) }
    func updateNSView(_ view: MeterLayerView, context: Context) { view.bind(meters: meters, id: id, vertical: vertical) }
}

/// A meter: a bar from −60 to 0 dBFS (green, yellow from −12, red from −3), the held peak as a line, and the clip
/// light, which a click puts out. Core Animation layers, moved without animation (a meter that glides lags the sound);
/// where they go is MeterBallistics.drawn.
final class MeterLayerView: NSView, NSViewToolTipOwner {
    private(set) var id: UUID
    private weak var meters: StripMeters?
    private var vertical: Bool
    private var level = StripMeters.Level()
    private let ground = CALayer(), bar = CAGradientLayer(), barMask = CALayer(), held = CALayer(), light = CALayer()
    private static let lightSize: CGFloat = 7

    init(meters: StripMeters, id: UUID, vertical: Bool) {
        self.id = id
        self.vertical = vertical
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        bar.mask = barMask
        barMask.backgroundColor = NSColor.black.cgColor
        light.cornerRadius = Self.lightSize / 2
        for l in [ground, bar, held, light] {
            layer?.addSublayer(l)
            l.actions = ["bounds": NSNull(), "position": NSNull(), "frame": NSNull(), "backgroundColor": NSNull(), "hidden": NSNull()]
        }
        barMask.actions = ["bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
        setAccessibilityElement(true)
        setAccessibilityRole(.levelIndicator)
        setAccessibilityLabel(L10n.text("meter.ax"))
        colour()
        bind(meters: meters, id: id, vertical: vertical)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    func bind(meters: StripMeters, id: UUID, vertical: Bool) {
        let changed = self.meters !== meters || self.id != id || self.vertical != vertical
        self.id = id
        self.vertical = vertical
        guard changed || self.meters == nil else { return }
        self.meters = meters
        needsLayout = true
        meters.watch(self)
    }

    func show(_ l: StripMeters.Level) {
        let clipChanged = l.clipped != level.clipped
        level = l
        place()
        if clipChanged { colour() }
    }

    override func layout() {
        super.layout()
        place()
        removeAllToolTips()
        addToolTip(lightRect.insetBy(dx: -4, dy: -4), owner: self, userData: nil)
    }

    /// The clip light: after the bar on a horizontal meter, above it on a vertical one.
    private var lightRect: CGRect {
        let s = Self.lightSize
        return vertical ? CGRect(x: (bounds.width - s) / 2, y: 0, width: s, height: s)
                        : CGRect(x: bounds.width - s, y: (bounds.height - s) / 2, width: s, height: s)
    }

    private var barRect: CGRect {
        vertical ? CGRect(x: 0, y: Self.lightSize + 2, width: bounds.width, height: max(0, bounds.height - Self.lightSize - 2))
                 : CGRect(x: 0, y: 0, width: max(0, bounds.width - Self.lightSize - 3), height: bounds.height)
    }

    private func place() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let r = barRect
        ground.frame = r
        bar.frame = r
        light.frame = lightRect
        let d = MeterBallistics.drawn(level, length: Double(vertical ? r.height : r.width))
        let lit = CGFloat(d.lit)
        // Flipped: y counts down, so a vertical bar is lit up from its bottom.
        barMask.frame = vertical ? CGRect(x: 0, y: r.height - lit, width: r.width, height: lit) : CGRect(x: 0, y: 0, width: lit, height: r.height)
        if let line = d.heldLine.map({ CGFloat($0) }) {
            held.isHidden = false
            held.frame = vertical ? CGRect(x: r.minX, y: r.maxY - line - 1, width: r.width, height: 1) : CGRect(x: r.minX + line, y: r.minY, width: 1, height: r.height)
        } else {
            held.isHidden = true
        }
        CATransaction.commit()
    }

    /// Green to −12 dB, yellow to −3, red above, over the whole bar; the system's own, for the appearance in use.
    private func colour() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            ground.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor
            held.backgroundColor = NSColor.white.withAlphaComponent(0.8).cgColor
            let g = NSColor.systemGreen.cgColor, y = NSColor.systemYellow.cgColor, r = NSColor.systemRed.cgColor
            bar.colors = [g, g, y, y, r, r]
            bar.locations = [0, 0.8, 0.8, 0.95, 0.95, 1]
            bar.startPoint = vertical ? CGPoint(x: 0.5, y: 1) : CGPoint(x: 0, y: 0.5)
            bar.endPoint = vertical ? CGPoint(x: 0.5, y: 0) : CGPoint(x: 1, y: 0.5)
            // The clip light is an error state: its colour is the error's (StateKind), as everywhere.
            let e = StateKind.error.colour
            light.backgroundColor = level.clipped ? CGColor(srgbRed: e.r, green: e.g, blue: e.b, alpha: 1) : NSColor.white.withAlphaComponent(0.12).cgColor
        }
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        colour()
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if lightRect.insetBy(dx: -4, dy: -4).contains(p) { meters?.clearClip(id) } else { super.mouseDown(with: event) }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        level.clipped ? L10n.text("meter.clipped.help") : L10n.text("meter.light.help")
    }

    // Read when asked, not posted 30 times a second.
    override func accessibilityValue() -> Any? {
        level.db == -.infinity ? L10n.text("meter.silent") : L10n.text("meter.value", L10n.number(level.db, 1)) + (level.clipped ? ", " + L10n.text("meter.clipped") : "")
    }
}

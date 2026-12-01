import Foundation

/// Where the mix first reaches full scale, for the timeline's clip light, worked out again after every change without
/// rendering all of a long document each time (the performance pass, 2026-11-30: two hours on four tracks rendered
/// whole after every edit, about 1.3 s of a core and every file read again).
///
/// Between two clip edges the same clips sound, each at a fixed place in its source. The mix there is a function of
/// those sources at those places and nothing else, when nothing in the mix keeps a state from one sample to the next:
/// no plugins, no limiter on the master, no automation, no frozen or turning track. Such a stretch is cut into pieces
/// on a grid of the first clip's source frames, and what each piece was found to hold (clean, or full scale at an
/// offset) is remembered by what it is made of, not by where it is on the timeline. A ripple edit moves what comes
/// after it, but what moved sounds the same, so only the pieces around the cut are rendered again. Anything else
/// changed in the mix (a fader, a pan, a bus) and everything is rendered again; so is every mix with a state, the
/// whole of it, as before.
///
/// Before a piece is rendered, its sources' peaks bound it (the performance pass, round three, 2026-12-01): through the
/// mixer each track's sound reaches the output at most at its fader, pan, sends and buses' gains multiplied along every
/// way out, summed; a clip at most at its own gain (a fade only lowers it); so a piece is at most the sum, over the
/// clips that sound in it, of that reach times the clip's gain times the highest sample of its source in that stretch.
/// Under full scale by a margin, the piece can't reach it and isn't rendered: the first look at a long document, and
/// the look after a fader, render only where the mix comes near full scale. A mix the bound can't follow simply (more
/// than two channels, sound fields, a source at another rate or of more channels) renders as before.
public final class ClipScan: @unchecked Sendable {
    /// Pieces are at most this long, on the first clip's source frames: what is rendered again around a cut.
    public static let tile: Frame = 16_384

    struct Part: Hashable {
        let track: Int, source: UUID, gainDB: Double
        /// Its source frame less the first clip's, at the same sample.
        let offset: Frame
    }
    /// A piece: the clips that sound, in the order the engine adds them, and the stretch of the first one's source.
    struct Key: Hashable { let parts: [Part]; let from: Frame, to: Frame }
    /// One clip in a piece: its track, its source, its gain and the stretch of its source that sounds there.
    struct Span { let track: Int, source: UUID, gainDB: Double, frames: Range<Frame> }
    struct Piece { let range: Range<Frame>; let key: Key?; var spans: [Span] = [] }
    /// What a bound must stay under for a piece to count as clean without rendering it: the float sums and a fade's
    /// sine can come out a little over what the bound says.
    static let margin = 0.99

    private let lock = NSLock()
    private var signature: Data?
    /// Each piece found: nil clean, else the offset into it of the first sample at full scale.
    private var known: [Key: Frame?] = [:]
    /// How many frames the last look rendered (for the tests and docs/PERFORMANCE.md).
    public private(set) var rendered: Frame = 0

    public init() {}

    /// Whether the mix keeps no state between samples, so that a piece's samples follow from its clips alone.
    public static func applies(_ p: Project) -> Bool {
        !p.hasActiveInserts && p.master.limiter == nil && !p.automation.contains { $0.enabled && !$0.points.isEmpty }
            && p.tracks.allSatisfy { $0.frozen == nil && $0.rotation == nil }
    }

    /// The first frame of `project` (as `plan` renders it) whose sample reaches full scale, or nil; nil also when
    /// `cancelled` says so. `peaks`: the sources' peak indexes, which spare what can't reach full scale (a source
    /// without one is rendered).
    public func firstOver(_ project: Project, plan: RenderPlan, peaks: [UUID: PeakIndex] = [:], cancelled: () -> Bool = { false }) -> Frame? {
        lock.withLock {
            guard Self.applies(project) else {
                known = [:]
                signature = nil
                rendered = project.length
                return plan.firstOver(0..<project.length, cancelled: cancelled)
            }
            let sig = Self.signature(project)
            if sig != signature { known = [:]; signature = sig }
            if known.count > 500_000 { known = [:] }
            rendered = 0
            let bound = Self.reach(project).map { Bound(reach: $0, peaks: peaks) }
            return scan(Self.pieces(project), plan: plan, bound: bound, cancelled: cancelled)
        }
    }

    /// Everything about the mix but its clips: what, changed, changes every piece.
    static func signature(_ p: Project) -> Data {
        struct Mix: Encodable {
            let sampleRate: Double, channels: Int, tracks: [Track], buses: [Bus], master: Master, vcas: [VCA], sources: [SourceRef]
        }
        let tracks = p.tracks.map { t -> Track in var t = t; t.clips = []; return t }
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return (try? e.encode(Mix(sampleRate: p.sampleRate, channels: p.channels, tracks: tracks, buses: p.buses, master: p.master,
                                  vcas: p.vcas, sources: p.sources))) ?? Data()
    }

    /// The timeline cut where the clips that sound change, and then on the tile grid; a stretch inside a fade has
    /// no key (it is always rendered), and where nothing sounds there is no piece.
    static func pieces(_ p: Project) -> [Piece] {
        struct Entry { let clip: Clip; let track: Int }
        var entries: [Entry] = []
        for (ti, t) in p.tracks.enumerated() {
            for c in t.clips where c.length > 0 { entries.append(Entry(clip: c, track: ti)) }
        }
        // The engine's order: by start, and in the order they were added (track by track, clip by clip).
        entries = entries.enumerated().sorted { a, b in
            a.element.clip.start != b.element.clip.start ? a.element.clip.start < b.element.clip.start : a.offset < b.offset
        }.map(\.element)
        var edges = Set<Frame>()
        for e in entries {
            let c = e.clip
            edges.insert(c.start); edges.insert(c.end)
            if c.fadeIn > 0 { edges.insert(min(c.end, c.start + c.fadeIn)) }
            if c.fadeOut > 0 { edges.insert(max(c.start, c.end - c.fadeOut)) }
        }
        let sorted = edges.sorted()
        var out: [Piece] = []
        var next = 0                       // the first entry not yet started
        var active: [Int] = []             // indices into entries, in the engine's order
        for i in 0..<max(0, sorted.count - 1) {
            let b = sorted[i], e = sorted[i + 1]
            active.removeAll { entries[$0].clip.end <= b }
            while next < entries.count, entries[next].clip.start <= b {
                if entries[next].clip.end > b { active.append(next) }
                next += 1
            }
            guard !active.isEmpty else { continue }
            let clips = active.map { entries[$0] }
            /// The clips' spans over the timeline's stretch `x..<y` inside this one.
            func spans(_ x: Frame, _ y: Frame) -> [Span] {
                clips.map { Span(track: $0.track, source: $0.clip.sourceID, gainDB: $0.clip.gainDB,
                                 frames: ($0.clip.sourceStart + (x - $0.clip.start))..<($0.clip.sourceStart + (y - $0.clip.start))) }
            }
            let fading = clips.contains { b < $0.clip.start + $0.clip.fadeIn || b >= $0.clip.end - $0.clip.fadeOut }
            if fading { out.append(Piece(range: b..<e, key: nil, spans: spans(b, e))); continue }
            let first = clips[0].clip
            let anchor = first.sourceStart + (b - first.start)
            let parts = clips.map { Part(track: $0.track, source: $0.clip.sourceID, gainDB: $0.clip.gainDB,
                                         offset: $0.clip.sourceStart + (b - $0.clip.start) - anchor) }
            var from = anchor
            let to = anchor + (e - b)
            while from < to {
                let end = min(to, (from / tile + 1) * tile)
                let range = (b + from - anchor)..<(b + end - anchor)
                out.append(Piece(range: range, key: Key(parts: parts, from: from, to: end), spans: spans(range.lowerBound, range.upperBound)))
                from = end
            }
        }
        return out
    }

    /// Goes through the pieces in order: what is known is taken as it is, what isn't is rendered (neighbours that
    /// touch, in one go) and remembered. Stops at the first sample at full scale.
    private func scan(_ pieces: [Piece], plan: RenderPlan, bound: Bound?, cancelled: () -> Bool) -> Frame? {
        /// Whether a piece not known yet can't reach full scale, by its sources' peaks.
        func under(_ piece: Piece) -> Bool { bound.map { $0.most(piece.spans) < Self.margin } ?? false }
        var i = 0
        while i < pieces.count {
            if let key = pieces[i].key, let found = known[key] {
                if let at = found { return pieces[i].range.lowerBound + at }
                i += 1
                continue
            }
            if under(pieces[i]) {
                if let key = pieces[i].key { known[key] = .some(nil) }
                i += 1
                continue
            }
            // A run of pieces not known, each touching the one before.
            var j = i + 1
            while j < pieces.count, pieces[j].range.lowerBound == pieces[j - 1].range.upperBound,
                  pieces[j].key.map({ known[$0] == nil }) ?? true, !under(pieces[j]) { j += 1 }
            switch render(pieces[i..<j], plan: plan, cancelled: cancelled) {
            case .over(let at): return at
            case .stopped: return nil
            case .clean: i = j
            }
        }
        return nil
    }

    /// The most a sample of each track can be at the output, as a multiple of the sample: every way from the track to
    /// the master (its fader and pan, its sends, the buses' faders, pans and sends after it, the master's gain) with
    /// their gains multiplied, summed. A mute is left out (it can only lower it). nil when the mix does more than gains
    /// do: more than two channels, a sound field or a turn, a source at another rate or with more channels than the
    /// document (those go through matrices or a resampler).
    static func reach(_ p: Project) -> [Double]? {
        guard p.channels <= 2, !p.usesFields, p.tracks.allSatisfy({ $0.position == nil }),
              p.buses.allSatisfy({ $0.azimuth == nil && $0.rotation == nil }),
              p.sources.allSatisfy({ $0.info.sampleRate == p.sampleRate && $0.info.channels <= p.channels }) else { return nil }
        let master = dbToGain(p.master.gainDB)
        func pan(_ v: Double) -> Double { p.channels == 2 ? Double(max(Mixer.panGains(v).left, Mixer.panGains(v).right)) : 1 }
        var busReach: [UUID: Double] = [:]
        var visiting = Set<UUID>()
        func bus(_ id: UUID) -> Double {
            if let r = busReach[id] { return r }
            guard let b = p.buses.first(where: { $0.id == id }), visiting.insert(id).inserted else { return master }
            let fader = dbToGain(p.heard(gainDB: b.gainDB, muted: false, vca: b.vca).gainDB) * pan(b.pan)
            var r = fader * (b.output.map(bus) ?? master)
            for send in b.sends { r += dbToGain(send.gainDB) * (send.pre ? 1 : fader) * bus(send.to) }
            visiting.remove(id)
            busReach[id] = r
            return r
        }
        return p.tracks.map { t in
            let fader = dbToGain(p.heard(gainDB: t.gainDB, muted: false, vca: t.vca).gainDB) * pan(t.pan)
            var r = fader * (t.output.map(bus) ?? master)
            for send in t.sends { r += dbToGain(send.gainDB) * (send.pre ? 1 : fader) * bus(send.to) }
            return r
        }
    }

    /// The bound on a piece: each clip's reach, gain and highest source sample, summed, over each stretch of
    /// `step` frames of it, and the highest of those sums. (Over the whole piece at once the voices' loudest moments
    /// were added as if they came together, and the first look rendered 40 % of a podcast to find full scale at 67 %.)
    struct Bound {
        let reach: [Double]
        let peaks: [UUID: PeakIndex]
        static let step: Frame = 2_048
        func most(_ spans: [Span]) -> Double {
            guard let length = spans.first.map({ $0.frames.count }) else { return 0 }
            var weights: [(PeakIndex, Double, Frame)] = []
            for s in spans {
                guard s.track < reach.count, let index = peaks[s.source], s.frames.lowerBound >= 0, s.frames.upperBound <= index.frames else { return .infinity }
                weights.append((index, reach[s.track] * dbToGain(s.gainDB), s.frames.lowerBound))
            }
            var highest = 0.0, at: Frame = 0
            while at < Frame(length) {
                let n = min(Self.step, Frame(length) - at)
                var sum = 0.0
                for (index, weight, from) in weights {
                    var high: Float = 0
                    for ch in 0..<index.channels {
                        guard let (lo, hi) = index.minMax(channel: ch, (from + at)..<(from + at + n)) else { return .infinity }
                        high = max(high, abs(lo), abs(hi))
                    }
                    sum += weight * Double(high)
                }
                highest = max(highest, sum)
                at += n
            }
            return highest
        }
    }

    private enum Outcome { case clean, over(Frame), stopped }

    private func render(_ run: ArraySlice<Piece>, plan: RenderPlan, cancelled: () -> Bool) -> Outcome {
        struct Stop: Error {}
        let range = run.first!.range.lowerBound..<run.last!.range.upperBound
        let ch = plan.channels
        var at = range.lowerBound
        var p = run.startIndex
        var result = Outcome.clean
        do {
            try plan.render(range, blockFrames: 65_536) { block in
                if cancelled() { result = .stopped; throw Stop() }
                let frames = block.count / ch
                var f = 0
                while f < frames {
                    let piece = run[p]
                    let n = min(frames - f, Int(piece.range.upperBound - (at + Frame(f))))
                    for i in (f * ch)..<((f + n) * ch) where abs(block[i]) >= 1 {
                        let frame = at + Frame(i / ch)
                        if let key = piece.key { known[key] = .some(frame - piece.range.lowerBound) }
                        rendered += frame - range.lowerBound + 1
                        result = .over(frame)
                        throw Stop()
                    }
                    f += n
                    if at + Frame(f) == piece.range.upperBound {
                        if let key = piece.key { known[key] = .some(nil) }
                        if p + 1 < run.endIndex { p += 1 }
                    }
                }
                at += Frame(frames)
            }
        } catch {
            return result
        }
        rendered += Frame(range.count)
        return .clean
    }
}

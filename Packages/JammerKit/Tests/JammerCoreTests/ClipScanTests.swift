import Foundation
import Testing
@testable import JammerCore

/// The clip light's look for full scale (ClipScan) finds what rendering the whole mix finds, after every edit, while
/// rendering only what an edit changed.
@Suite("The clip light renders only what changed", .timeLimit(.minutes(2)))
struct ClipScanTests {
    static let sr = 48_000.0
    static let frames = 1_440_000   // 30 s

    /// Three voices of quiet noise; `spikes` puts loud samples into the first two at the same frames, so that where
    /// they line up the mix reaches full scale and where an edit parts them it doesn't.
    static func project(spikes: [Int]) -> (Project, SourcePool) {
        let pool = SourcePool()
        var refs: [SourceRef] = []
        for s in 0..<3 {
            var samples = noise(count: frames, seed: UInt64(20 + s)).map { $0 * 0.1 }
            if s < 2 { for f in spikes where f < frames { samples[f] = 0.6 } }
            let info = AudioFileInfo(container: .wav, sampleFormat: .float32, bigEndian: false, channels: 1, sampleRate: sr,
                                     channelMask: nil, dataOffset: 0, frames: Int64(frames), chunks: [], bext: nil, ixml: nil, markers: [])
            let ref = SourceRef(name: "v\(s)", path: "/dev/null", info: info)
            pool.register(ref.id, memory: samples, channels: 1)
            refs.append(ref)
        }
        let tracks = refs.enumerated().map { i, r in Track(name: "t\(i)", clips: [Clip(sourceID: r.id, start: 0, length: Frame(frames))]) }
        return (Project(sampleRate: sr, channels: 2, tracks: tracks, sources: refs), pool)
    }

    static func whole(_ p: Project, _ pool: SourcePool) -> (Frame?, RenderPlan) {
        let plan = PlanCompiler.mixBlocking(p, pool: pool)
        return (plan.firstOver(0..<p.length), plan)
    }

    @Test("After every edit of thirty (ripple cuts, a track moved, a fade, a fader) the same answer as rendering it all, and an edit renders a small part")
    func edits() throws {
        var (p, pool) = Self.project(spikes: [1_300_000, 1_350_000, 1_400_000])   // at 27, 28 and 29 s
        let scan = ClipScan()
        var seed: UInt64 = 5
        func random(_ n: Int) -> Int { seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int(seed >> 33) % n }
        var answers: [Frame?] = [], small = 0
        for step in 0..<30 {
            switch step {
            case 1, 2:
                // A fader, while the spikes line up: everything again, and at −6 dB they no longer reach full scale.
                p.tracks[0].gainDB = step == 1 ? -6 : 0
            case 16:
                p.tracks[2].clips[0].fadeIn = 24_000
            case 25:
                // The second track moved later by a little: the voices no longer line up where they did.
                for i in p.tracks[1].clips.indices { p.tracks[1].clips[i].start += Frame(1 + random(500)) }
            default:
                if step > 0 {
                    let at = Frame(random(Int(p.length) - 48_000))
                    try p.delete(at..<(at + Frame(9_600 + random(24_000))), ripple: true)
                }
            }
            let (expected, plan) = Self.whole(p, pool)
            let got = scan.firstOver(p, plan: plan)
            #expect(got == expected, "step \(step)")
            answers.append(got)
            if ![0, 1, 2, 25].contains(step), scan.rendered < p.length / 4 { small += 1 }
        }
        #expect(answers.contains { $0 != nil } && answers.contains { $0 == nil }, "both kinds of answer came up: \(answers)")
        #expect(small >= 20, "edits rendered a small part (\(small) of 26)")
        #expect(answers[0] != nil && answers[1] == nil && answers[2] == answers[0], "the fader took full scale away and back: \(answers.prefix(3))")
    }

    @Test("A mix with a state (a limiter on the master) is rendered whole, as before")
    func withState() throws {
        var (p, pool) = Self.project(spikes: [100_000])
        p.master.limiter = MasterLimiter(ceilingDB: -1, releaseMs: 100, lookaheadMs: 1.5)
        #expect(!ClipScan.applies(p))
        let (expected, plan) = Self.whole(p, pool)
        let scan = ClipScan()
        #expect(scan.firstOver(p, plan: plan) == expected)
        #expect(scan.rendered == p.length)
    }

    @Test("What a piece is remembered by: a fade over it, or a track moved against the others, is a new piece")
    func remembered() throws {
        var (p, pool) = Self.project(spikes: [1_300_000])
        // The second voice starts a little in, lined up with the first; moved later it stays third in the order the
        // clips are added, so only how it lines up changes.
        p.tracks[1].clips[0] = Clip(sourceID: p.sources[1].id, sourceStart: 1_000, start: 1_000, length: Frame(Self.frames - 1_000))
        let scan = ClipScan()
        func check(_ what: String, _ expectedOver: Bool) {
            let (expected, plan) = Self.whole(p, pool)
            #expect((expected != nil) == expectedOver, "\(what): the case is as meant")
            #expect(scan.firstOver(p, plan: plan) == expected, "\(what)")
        }
        check("lined up", true)
        p.tracks[0].clips[0].fadeOut = p.tracks[0].clips[0].length   // the whole clip fading: the spike at 15 %
        check("faded", false)
        p.tracks[0].clips[0].fadeOut = 0
        check("the fade taken away", true)
        p.tracks[1].clips[0].start += 300   // the second voice 300 frames later: the spikes no longer meet
        check("moved", false)
    }

    /// The sources' peak indexes, as the app has them.
    static func peaks(_ p: Project, _ pool: SourcePool) -> [UUID: PeakIndex] {
        Dictionary(uniqueKeysWithValues: p.sources.map { r in
            (r.id, PeakIndex.build(reading: { at, n in pool.read(r, from: at, count: n) }, channels: r.info.channels, frames: r.info.frames)!)
        })
    }

    @Test("With the sources' peaks, the first look and the look after a fader render only around where the mix comes near full scale")
    func bounded() throws {
        var (p, pool) = Self.project(spikes: [1_300_000])
        let peaks = Self.peaks(p, pool)
        let scan = ClipScan()
        var (expected, plan) = Self.whole(p, pool)
        #expect(expected != nil, "the case is as meant: the spikes reach full scale")
        #expect(scan.firstOver(p, plan: plan, peaks: peaks) == expected)
        #expect(scan.rendered < p.length / 20, "the first look rendered \(scan.rendered) of \(p.length) frames")
        // A fader: everything is new to the scan, and the bound still spares what can't reach full scale.
        p.tracks[0].gainDB = -6
        (expected, plan) = Self.whole(p, pool)
        #expect(scan.firstOver(p, plan: plan, peaks: peaks) == expected)
        #expect(scan.rendered < p.length / 20, "after a fader \(scan.rendered) of \(p.length) frames")
        // Without peaks it is as before: everything up to full scale, or all of it.
        let plain = ClipScan()
        #expect(plain.firstOver(p, plan: plan) == expected && plain.rendered > p.length / 2)
    }

    @Test("With the sources' peaks, the same answer as rendering it all in forty random mixes: mono and stereo, buses in a chain, sends before and after the fader, pans, a VCA, the master's gain, fades")
    func boundedRandom() throws {
        var seed: UInt64 = 11
        func random(_ n: Int) -> Int { seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int(seed >> 33) % n }
        func db(_ lo: Int, _ hi: Int) -> Double { Double(lo + random(hi - lo + 1)) / 2 }
        let frames = 240_000   // 5 s
        var over = 0, clean = 0, spared = 0
        for round in 0..<40 {
            let channels = 1 + random(2)
            let pool = SourcePool()
            var refs: [SourceRef] = []
            for s in 0..<3 {
                let ch = channels == 2 && random(2) == 0 ? 2 : 1
                var samples = noise(count: frames * ch, seed: UInt64(100 * round + s)).map { $0 * 0.15 }
                for _ in 0..<random(4) { samples[random(samples.count)] = Float(30 + random(70)) / 100 }
                let info = AudioFileInfo(container: .wav, sampleFormat: .float32, bigEndian: false, channels: ch, sampleRate: Self.sr,
                                         channelMask: nil, dataOffset: 0, frames: Int64(frames), chunks: [], bext: nil, ixml: nil, markers: [])
                let ref = SourceRef(name: "s\(s)", path: "/dev/null", info: info)
                pool.register(ref.id, memory: samples, channels: ch)
                refs.append(ref)
            }
            var p = Project(sampleRate: Self.sr, channels: channels, tracks: [], sources: refs)
            for b in 0..<random(3) {
                var bus = try p.addBus(name: "b\(b)", output: p.buses.last.flatMap { random(2) == 0 ? $0.id : nil })
                bus.gainDB = db(-12, 6); bus.pan = Double(random(21) - 10) / 10
                if let i = p.buses.firstIndex(where: { $0.id == bus.id }) { p.buses[i].gainDB = bus.gainDB; p.buses[i].pan = bus.pan }
            }
            let vca = random(2) == 0 ? try p.addVCA(name: "v").id as UUID? : nil
            if let vca { try p.setVCA(vca, gainDB: db(-12, 6)) }
            for t in 0..<3 {
                var track = Track(name: "t\(t)", gainDB: db(-24, 12))
                track.pan = Double(random(21) - 10) / 10
                if !p.buses.isEmpty, random(2) == 0 { track.output = p.buses[random(p.buses.count)].id }
                if !p.buses.isEmpty, random(2) == 0 { track.sends = [Send(to: p.buses[random(p.buses.count)].id, gainDB: db(-24, 0), pre: random(2) == 0)] }
                if t == 0 { track.vca = vca }
                for _ in 0..<(1 + random(2)) {
                    let src = refs[random(3)], len = Frame(24_000 + random(frames / 2)), from = Frame(random(frames - Int(len)))
                    var c = Clip(sourceID: src.id, sourceStart: from, start: Frame(random(frames)), length: len, gainDB: db(-12, 6))
                    if random(3) == 0 { c.fadeIn = Frame(random(Int(len) / 2)) }
                    if random(3) == 0 { c.fadeOut = Frame(random(Int(len) / 2)) }
                    if random(4) == 0 { c.fadeShape = .linear }
                    track.clips.append(c)
                }
                p.tracks.append(track)
            }
            // The master set so that the mix's highest sample lands just over or just under full scale (or a little
            // further off): where a bound that leaves out a gain would let a piece through that reaches it.
            let rendered = PlanCompiler.mixBlocking(p, pool: pool).render(from: 0, frames: Int(p.length))
            let high = Double(rendered.map(abs).max() ?? 0)
            guard high > 0 else { continue }
            let target = [1.001, 0.999, 1.03, 0.97][round % 4]
            p.master.gainDB = 20 * log10(target / high)
            #expect(ClipScan.applies(p) && ClipScan.reach(p) != nil, "round \(round): a mix the bound follows")
            let (expected, plan) = Self.whole(p, pool)
            let scan = ClipScan()
            #expect(scan.firstOver(p, plan: plan, peaks: Self.peaks(p, pool)) == expected, "round \(round)")
            if expected == nil { clean += 1; if scan.rendered < p.length / 2 { spared += 1 } } else { over += 1 }
        }
        #expect(over >= 15 && clean >= 15, "both kinds of mix came up: \(over) over, \(clean) clean")
        #expect(spared >= 1, "the bound spared some of the clean mixes (\(spared) of \(clean))")
    }
}

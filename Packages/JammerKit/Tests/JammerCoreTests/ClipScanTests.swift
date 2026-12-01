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
}

import Foundation
import Testing
@testable import JammerCore

/// A delete through audio fades the edges it leaves, so the join doesn't click (`Project.delete`'s `fades`, the
/// default since 2026-12-01), and touches nothing else.
@Suite("Joins made by a delete don't click")
struct JoinFadeTests {
    static let sr = 48_000.0

    /// A 110 Hz tone with a little noise, on one stereo track: a cut away from the tone's zero jumps.
    static func project(seconds: Double = 10) -> (Project, SourcePool) {
        let pool = SourcePool()
        let tone = sine(110, amplitudeDB: -6, seconds: seconds, sampleRate: sr)
        let hiss = noise(count: tone.count, seed: 3)
        let samples = zip(tone, hiss).map { $0 + $1 * 0.002 }
        let frames = samples.count / 2
        let info = AudioFileInfo(container: .wav, sampleFormat: .float32, bigEndian: false, channels: 2, sampleRate: sr,
                                 channelMask: nil, dataOffset: 0, frames: Int64(frames), chunks: [], bext: nil, ixml: nil, markers: [])
        let ref = SourceRef(name: "tone", path: "/dev/null", info: info)
        pool.register(ref.id, memory: samples, channels: 2)
        let p = Project(sampleRate: sr, channels: 2, tracks: [Track(name: "t", clips: [Clip(sourceID: ref.id, start: 0, length: Frame(frames))])], sources: [ref])
        return (p, pool)
    }

    static func render(_ p: Project, _ pool: SourcePool) -> [Float] {
        PlanCompiler.mixBlocking(p, pool: pool).render(from: 0, frames: Int(p.length))
    }

    /// Thirty ranges of 20 to 200 ms, apart, back to front as Remove Fillers deletes them, and where the joins land.
    static func cuts(_ p: Project) -> (ranges: [Range<Frame>], joins: [Frame]) {
        var seed: UInt64 = 9
        func random(_ n: Int) -> Int { seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int(seed >> 33) % n }
        var ranges: [Range<Frame>] = []
        var at: Frame = 4_800
        while ranges.count < 30 {
            at += Frame(4_800 + random(9_600))
            let len = Frame(960 + random(8_640))
            ranges.append(at..<(at + len))
            at += len
        }
        var removed: Frame = 0
        let joins = ranges.map { r -> Frame in defer { removed += Frame(r.count) }; return r.lowerBound - removed }
        return (ranges, joins)
    }

    @Test("Thirty cuts through a tone: without the fades most joins click, with them none does, and every sample away from the joins is the same")
    func tone() throws {
        let (p, pool) = Self.project()
        let (ranges, joins) = Self.cuts(p)
        var hard = p, faded = p
        for r in ranges.reversed() { try hard.delete(r, fades: false); try faded.delete(r) }
        let a = Self.render(hard, pool), b = Self.render(faded, pool)
        #expect(a.count == b.count)
        let before = JoinJumps.ratios(a, channels: 2, joins: joins), after = JoinJumps.ratios(b, channels: 2, joins: joins)
        let clicksBefore = before.filter { $0 >= JoinJumps.click }.count, clicksAfter = after.filter { $0 >= JoinJumps.click }.count
        #expect(clicksBefore >= 20, "the case is as meant: hard joins click (\(clicksBefore) of \(before.count))")
        #expect(clicksAfter == 0, "faded joins: \(clicksAfter) clicks; the highest step \(after.max() ?? 0) times the steps around it")
        // Away from the joins, bit for bit: only the 5 ms on each side of a join differ.
        let fade = Int((Self.sr * Project.joinFadeSeconds).rounded())
        var near = Set<Int>()
        for j in joins { for f in (Int(j) - fade)..<(Int(j) + fade) { near.insert(f) } }
        var differ = 0
        for f in 0..<(a.count / 2) where !near.contains(f) && (a[2 * f] != b[2 * f] || a[2 * f + 1] != b[2 * f + 1]) { differ += 1 }
        #expect(differ == 0, "\(differ) frames away from the joins differ")
    }

    @Test("Only the edges the cut made are faded: a delete along clip edges fades nothing, a gap left by a delete is faded on both sides, a short clip at most to its middle")
    func edges() throws {
        var (p, _) = Self.project(seconds: 2)
        // Along edges that are there: split first, then delete exactly between them.
        p.split(at: 24_000); p.split(at: 48_000)
        var along = p
        try along.delete(24_000..<48_000)
        #expect(along.tracks[0].clips.allSatisfy { $0.fadeIn == 0 && $0.fadeOut == 0 }, "no edge was made, so none was faded")
        // Without ripple: the gap's two edges fade, out before it and in after it.
        var gap = Self.project(seconds: 2).0
        try gap.delete(30_000..<40_000, ripple: false)
        let fade = Frame((Self.sr * Project.joinFadeSeconds).rounded())
        #expect(gap.tracks[0].clips.map(\.fadeOut) == [fade, 0] && gap.tracks[0].clips.map(\.fadeIn) == [0, fade])
        #expect(gap.tracks[0].clips[1].start == 40_000)
        // A clip of 100 frames left by a cut: its new fade goes at most to its middle.
        var short = Self.project(seconds: 2).0
        try short.delete(20_100..<30_000, ripple: false, fades: false)
        try short.delete(10_000..<20_000, ripple: false)
        let middle = short.tracks[0].clips[1]
        #expect(middle.length == 100 && middle.fadeIn == 50 && middle.fadeOut == 0)
        // The old way is still there for a caller that asks for it.
        var plain = Self.project(seconds: 2).0
        try plain.delete(30_000..<40_000, fades: false)
        #expect(plain.tracks[0].clips.allSatisfy { $0.fadeIn == 0 && $0.fadeOut == 0 })
    }
}

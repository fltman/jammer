import Foundation
import Testing
@testable import JammerCore

/// The render path's speed-ups of the performance pass (2026-11-30, docs/PERFORMANCE.md) change no sample: the
/// renderer reads each source ahead in 16 384-frame pieces instead of 512 frames at a time, the common sample
/// formats are decoded in loops of their own, a mono voice into stereo and channel-for-channel clips are summed in
/// loops of their own, and the clips that have ended are skipped by a running end instead of walked. Each is held to
/// a sum worked out here from the samples that were written, over a timeline cut into hundreds of clips that jump
/// back and forth in their sources, rendered whole, in odd pieces and from the middle.
@Suite("Reading ahead changes no sample", .timeLimit(.minutes(1)))
struct ReadAheadTests {
    /// Values that are exact in the file: whole 16-bit or 24-bit steps.
    static func steps(_ count: Int, bits: Int, seed: UInt64) -> [Float] {
        let scale = Float(1 << (bits - 1))
        return noise(count: count, seed: seed).map { ($0 * 0.45 * scale).rounded() / scale }
    }

    @Test("A timeline of 900 clips from 16- and 24-bit files renders as the samples sum, whole, in pieces and from the middle")
    func fragmented() throws {
        let dir = TempDir()
        let sr = 48_000.0, frames = 480_000   // 10 s
        let voiceA = Self.steps(frames, bits: 16, seed: 1), voiceB = Self.steps(frames, bits: 16, seed: 2)
        let wide = Self.steps(frames * 2, bits: 24, seed: 3)
        try writeWAV(voiceA, to: dir.file("a.wav"), channels: 1, encoding: .int16)
        try writeWAV(voiceB, to: dir.file("b.wav"), channels: 1, encoding: .int16)
        try writeWAV(wide, to: dir.file("c.wav"), channels: 2, encoding: .int24)
        let refs = try ["a", "b", "c"].map { SourceRef(name: $0, path: dir.file("\($0).wav").path, info: try AudioFileReader.info(at: dir.file("\($0).wav"))) }
        let samples = [voiceA, voiceB, wide], channels = [1, 1, 2]

        var seed: UInt64 = 7
        func random(_ n: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33) % n
        }
        // The wide source first, as one long clip from the start that outlasts every short one after it; then two
        // voices cut into hundreds of clips, each from anywhere in its source.
        func cut(_ source: Int, count: Int, from: Int) -> [Clip] {
            var t = from, out: [Clip] = []
            for _ in 0..<count {
                let length = 64 + random(2_000)
                guard t + length < frames else { break }
                out.append(Clip(sourceID: refs[source].id, sourceStart: Frame(random(frames - length)), start: Frame(t), length: Frame(length)))
                t += length + random(300)
            }
            return out
        }
        let tracks = [Track(name: "wide", clips: [Clip(sourceID: refs[2].id, sourceStart: 0, start: 0, length: Frame(frames - 1_000))]),
                      Track(name: "a", clips: cut(0, count: 500, from: 1)),
                      Track(name: "b", clips: cut(1, count: 400, from: 3))]
        let project = Project(sampleRate: sr, channels: 2, tracks: tracks, sources: refs)
        #expect(tracks[1].clips.count + tracks[2].clips.count > 600)

        // What the mix is: every clip's samples added, in the order the engine adds them (by start, then by track).
        var expected = [Float](repeating: 0, count: Int(project.length) * 2)
        let order = tracks.enumerated().flatMap { ti, t in t.clips.enumerated().map { (clip: $0.element, key: (Int($0.element.start), ti, $0.offset)) } }
            .sorted { $0.key < $1.key }.map(\.clip)
        for c in order {
            let s = refs.firstIndex { $0.id == c.sourceID }!
            for i in 0..<Int(c.length) {
                let at = (Int(c.start) + i) * 2, from = Int(c.sourceStart) + i
                if channels[s] == 1 {
                    expected[at] += samples[s][from]; expected[at + 1] += samples[s][from]
                } else {
                    expected[at] += samples[s][from * 2]; expected[at + 1] += samples[s][from * 2 + 1]
                }
            }
        }
        let plan = PlanCompiler.mixBlocking(project, pool: SourcePool())
        func render(_ range: Range<Frame>, block: Int) -> [Float] {
            var out: [Float] = []
            plan.render(range, blockFrames: block) { out.append(contentsOf: $0) }
            return out
        }
        #expect(render(0..<project.length, block: 65_536) == expected, "whole")
        #expect(render(0..<project.length, block: 777) == expected, "in pieces of 777 frames")
        let mid: Range<Frame> = 123_457..<301_003
        #expect(render(mid, block: 4_099) == Array(expected[Int(mid.lowerBound) * 2..<Int(mid.upperBound) * 2]), "from the middle")
    }

    @Test("Rendering ahead: a long render gives what rendering block by block gives, and stopping early stops it, many times over")
    func ahead() throws {
        let sr = 48_000.0
        let (project, pool) = memoryProject(noise(count: 96_000 * 2, seed: 9), channels: 2, sampleRate: sr)
        let plan = PlanCompiler.mixBlocking(project, pool: pool)
        var whole: [Float] = []
        plan.render(0..<project.length, blockFrames: 96_000) { whole.append(contentsOf: $0) }   // one block, on this thread
        var pieces: [Float] = []
        plan.render(0..<project.length, blockFrames: 1_000) { pieces.append(contentsOf: $0) }   // 96 blocks, rendered ahead
        #expect(pieces == whole)
        struct Enough: Error {}
        for round in 0..<300 {
            var seen = 0
            #expect(throws: Enough.self) {
                try plan.render(0..<project.length, blockFrames: 512) { _ in
                    seen += 1
                    if seen == 1 + round % 7 { throw Enough() }
                }
            }
            #expect(seen == 1 + round % 7)
        }
        // And the plan renders on as before after all of that.
        var again: [Float] = []
        plan.render(0..<project.length, blockFrames: 777) { again.append(contentsOf: $0) }
        #expect(again == whole)
    }

    @Test("Rendering ahead finishes while every dispatch thread and every task thread is busy waiting (the suite hung so, 2026-11-30)")
    func underLoad() async throws {
        let (project, pool) = memoryProject(noise(count: 48_000 * 2, seed: 11), channels: 2)
        let plan = PlanCompiler.mixBlocking(project, pool: pool)
        var expected: [Float] = []
        plan.render(0..<project.length, blockFrames: 48_000) { expected.append(contentsOf: $0) }
        // Every dispatch thread there is to have, held waiting until the renders are done.
        let release = DispatchSemaphore(value: 0)
        let holders = 128
        for _ in 0..<holders { DispatchQueue.global(qos: .userInitiated).async { release.wait(); release.signal() } }
        defer { release.signal() }
        // More renders at once than there are task threads, each its own plan (a plan renders one block at a time).
        let renders = ProcessInfo.processInfo.activeProcessorCount * 3
        let want = expected
        let results = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<renders {
                group.addTask {
                    let own = PlanCompiler.mixBlocking(project, pool: pool)
                    var out: [Float] = []
                    own.render(0..<project.length, blockFrames: 1_024) { out.append(contentsOf: $0) }
                    return out == want
                }
            }
            return await group.reduce(into: [Bool]()) { $0.append($1) }
        }
        #expect(results.count == renders && results.allSatisfy { $0 })
    }
}

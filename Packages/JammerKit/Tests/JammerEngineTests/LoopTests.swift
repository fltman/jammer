import Foundation
import Testing
import JammerEngine

/// Transport › Loop Selection: the engine plays a range over and over with no gap, each time as a render of that range
/// from its start would be.
@Suite("Looping a range", .timeLimit(.minutes(2)))
struct LoopTests {
    static let frames = 96_000

    /// A tone on the left and a counter on the right: a frame skipped, repeated or moved shows at once.
    static func signal() -> [Float] {
        var s = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames { s[i * 2] = Float(0.3 * sin(2 * .pi * 233 * Double(i) / 48_000)); s[i * 2 + 1] = Float(i % 1_009) / 2_000 }
        return s
    }

    /// A plan of clips `(source frame, length, at)` from one source, each with a 3 ms fade in and out, so that how a
    /// render starts matters: a loop must start each time as a fresh render does.
    static func plan(_ src: OpaquePointer, _ clips: [(Int64, Int64, Int64)]) -> OpaquePointer {
        let plan = jm_plan_create(2, 48_000)
        let t = jm_plan_add_track(plan, 1, false)
        let s = jm_plan_add_source(plan, src)
        for (from, length, at) in clips { jm_plan_add_clip(plan, t, s, from, at, length, 1, 144, 144, JM_FADE_LINEAR) }
        jm_plan_finalize(plan)
        return plan
    }

    static func render(_ plan: OpaquePointer, from: Int64, count: Int) -> [Float] {
        var out = [Float](repeating: 0, count: count * 2)
        _ = jm_render(plan, from, Int64(count), &out)
        return out
    }

    /// Plays `count` frames through an engine at `rate` (the device's), as a device that never runs dry would take them.
    static func played(_ plan: OpaquePointer, rate: Double, count: Int, start: (OpaquePointer) -> Void) async throws -> (out: [Float], playheads: [Int64], underruns: Int64) {
        let engine = jm_engine_create(2, 48_000, 16_384)
        defer { jm_engine_destroy(engine) }
        jm_engine_set_plan(engine, plan)
        if rate != 48_000 {
            let buffers: [Int32] = [0, 0], channels: [Int32] = [0, 1], sources: [Int32] = [0, 1]
            jm_engine_set_output(engine, rate, buffers, channels, sources, nil, 2)
        }
        var left = [Float](repeating: 0, count: 256), right = [Float](repeating: 0, count: 256)
        func pull() {
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    let outs: [UnsafeMutablePointer<Float>] = [l.baseAddress!, r.baseAddress!]
                    outs.withUnsafeBufferPointer { jm_engine_pull(engine, $0.baseAddress!, 2, 256) }
                }
            }
        }
        start(engine)
        while !jm_engine_seek_settled(engine) { pull(); try await Task.sleep(for: .microseconds(500)) }
        var got: [Float] = [], heads: [Int64] = []
        while got.count < count * 2 {
            while jm_engine_buffered(engine) < 256 { try await Task.sleep(for: .microseconds(100)) }
            pull()
            for i in 0..<256 { got.append(left[i]); got.append(right[i]) }
            heads.append(jm_engine_playhead(engine))
        }
        #expect(jm_engine_is_playing(engine), "a loop doesn't stop at its end")
        return (Array(got[0..<(count * 2)]), heads, jm_engine_underruns(engine))
    }

    @Test("At the project's rate: three times round a range is three renders of it one after another, bit for bit, the playhead going round inside it; the plan's end doesn't stop it")
    func exact() async throws {
        let signal = Self.signal()
        let src = jm_source_create_memory(signal, Int64(Self.frames), 2)
        defer { jm_source_release(src) }
        let plan = Self.plan(src, [(0, 30_000, 0), (40_000, 50_000, 30_000)])
        defer { jm_plan_release(plan) }
        // Across the edge between the clips, and up to the plan's end (80 000) for the second.
        for (a, b) in [(Int64(20_011), Int64(41_737)), (Int64(61_000), Int64(80_000))] {
            let once = Self.render(plan, from: a, count: Int(b - a))
            let played = try await Self.played(plan, rate: 48_000, count: 3 * Int(b - a)) { jm_engine_play_loop($0, a, a, b) }
            #expect(played.out == once + once + once, "\(a)..<\(b): the loop is not three renders of the range")
            #expect(played.playheads.allSatisfy { (a..<b).contains($0) }, "\(a)..<\(b): the playhead left the range")
            #expect(played.underruns == 0)
        }
        // Started inside the range, it plays on to the end and then from the start.
        let a: Int64 = 10_000, b: Int64 = 20_000, from: Int64 = 17_000
        let played = try await Self.played(plan, rate: 48_000, count: 13_000) { jm_engine_play_loop($0, from, a, b) }
        #expect(played.out == Self.render(plan, from: from, count: 3_000) + Self.render(plan, from: a, count: 10_000))
    }

    @Test("At another device rate: the loop goes through the converter as one unbroken stream, the same as playing the range written out twice one after the other")
    func resampled() async throws {
        let signal = Self.signal()
        let src = jm_source_create_memory(signal, Int64(Self.frames), 2)
        defer { jm_source_release(src) }
        let a: Int64 = 20_011, b: Int64 = 41_737, n = b - a
        let plan = Self.plan(src, [(0, 30_000, 0), (40_000, 50_000, 30_000)])
        defer { jm_plan_release(plan) }
        // The range twice, as a plan of its own: the two halves are renders of the range, laid end to end.
        let once = Self.render(plan, from: a, count: Int(n))
        let twice = once + once
        let written = jm_source_create_memory(twice, 2 * n, 2)
        defer { jm_source_release(written) }
        let flat = jm_plan_create(2, 48_000)
        defer { jm_plan_release(flat) }
        let t = jm_plan_add_track(flat, 1, false)
        jm_plan_add_clip(flat, t, jm_plan_add_source(flat, written), 0, 0, 2 * n, 1, 0, 0, JM_FADE_LINEAR)
        jm_plan_finalize(flat)
        // 44.1 kHz: what comes out of the converter for 1.9 times round.
        let count = Int(Double(2 * n) * 44_100 / 48_000 * 0.95)
        let looped = try await Self.played(plan, rate: 44_100, count: count) { jm_engine_play_loop($0, a, a, b) }
        let straight = try await Self.played(flat, rate: 44_100, count: count) { jm_engine_play($0, 0) }
        #expect(looped.out == straight.out, "the loop through the converter differs from the range written out twice")
        #expect(looped.underruns == 0)
        #expect(looped.playheads.allSatisfy { (a..<b).contains($0) })
    }
}

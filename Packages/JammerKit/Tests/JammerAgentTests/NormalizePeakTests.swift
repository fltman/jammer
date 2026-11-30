import Foundation
import Testing
@testable import JammerAgent
@testable import JammerCore

/// The coordinator, 2026-11-30 (clip J1): a normalize to −16 LUFS took Small Rooms to 0 dBFS, and the answer didn't say. Now
/// the answer says the true peak the gain leaves and whether it is over full scale (A), and `limit` holds it at −1 dBTP with
/// the limit step's limiter (B). Without `limit` the step is one gain, as before.
@Suite("normalize says its peaks, and limits them when asked")
struct NormalizePeakTests {
    let sr = 48_000.0

    /// Speech-like bursts with sharp peaks: loud peaks for its loudness, so raising the loudness takes them over.
    func document() -> (Project, SourcePool) {
        let n = Int(sr * 6)
        let x = (0..<n).map { i -> Float in
            let burst = (i / 9_600) % 2 == 0 ? Float(1) : 0.05
            let spike: Float = i % 4_800 == 0 ? 0.9 : 0
            return burst * Float(0.08 * sin(Double(i) * 0.06)) + spike
        }
        let info = AudioFileInfo(container: .wav, sampleFormat: .float32, bigEndian: false, channels: 1, sampleRate: sr,
                                 channelMask: nil, dataOffset: 0, frames: Int64(n), chunks: [], bext: nil, ixml: nil, markers: [])
        let src = SourceRef(name: "voice", path: "/dev/null", info: info)
        let pool = SourcePool()
        pool.register(src.id, memory: x, channels: 1)
        return (Project(source: src), pool)
    }

    func run(_ params: [String: JSONValue], media: URL?, op: String = "normalize") -> (StepResult, EditState, SourcePool) {
        let (p, pool) = document()
        var state = EditState(project: p, pool: pool, media: media)
        let r = StepRunner.run([Step(op: op, params: params)], on: &state, measure: { p, range in
            LoudnessMeter.measure(PlanCompiler.compile(p, pool: pool), range)
        })[0]
        return (r, state, pool)
    }

    @Test("Without limit: one gain, as before; the answer says the true peak after it and that it is over full scale")
    func says() {
        let (r, state, _) = run(["target": .string("loudness"), "level": .number(-12)], media: nil)
        #expect(r.status == .done, "\(r.error ?? "")")
        #expect((r.info["truePeakAfter"] ?? -99) > 0 && r.info["wouldClip"] == 1, "\(r.info)")
        #expect(r.info["reductionMaxDB"] == nil && state.project.sources.count == 1, "nothing rendered")
        // A gain that stays under full scale says so too.
        let quiet = run(["target": .string("loudness"), "level": .number(-40)], media: nil).0
        #expect(quiet.info["wouldClip"] == 0 && (quiet.info["truePeakAfter"] ?? 0) < 0)
    }

    @Test("With limit: the gain, then the limiter at −1 dBTP, said with what it took and the loudness reached; needs the app; nothing rendered when nothing is over")
    func limits() throws {
        let media = FileManager.default.temporaryDirectory.appending(path: "jammer-normlimit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: media) }
        let (r, state, pool) = run(["target": .string("loudness"), "level": .number(-12), "limit": .bool(true)], media: media)
        #expect(r.status == .done, "\(r.error ?? "")")
        #expect(r.info["wouldClip"] == 0 && (r.info["reductionMaxDB"] ?? 0) > 0 && r.info["integratedAfter"] != nil, "\(r.info)")
        #expect((r.info["truePeakAfter"] ?? 0) <= -0.95, "\(r.info)")
        let measured = LoudnessMeter.measure(PlanCompiler.compile(state.project, pool: pool), 0..<state.project.length).truePeak
        #expect(measured <= -0.9, "the rendered result's own true peak: \(measured)")
        // Without the app's media folder it says so, before anything changes.
        let noApp = run(["target": .string("loudness"), "level": .number(-12), "limit": .bool(true)], media: nil).0
        #expect(noApp.status == .failed && noApp.keyed?.key == "step.normalize.app_render_audio")
        // Nothing over the ceiling: nothing rendered, and the answer says the limiter took nothing.
        let calm = run(["target": .string("loudness"), "level": .number(-40), "limit": .bool(true)], media: media)
        #expect(calm.0.status == .done && calm.0.info["reductionMaxDB"] == 0 && calm.1.project.sources.count == 1, "\(calm.0.info)")
    }

    @Test("gain says its peaks when it raises the level, and holds them with limit; a lowering is one gain, measured for nothing")
    func gain() throws {
        let (up, _, _) = run(["db": .number(12)], media: nil, op: "gain")
        #expect(up.status == .done && up.info["gainDB"] == 12 && (up.info["truePeakAfter"] ?? -99) > 0 && up.info["wouldClip"] == 1, "\(up.info)")
        let (down, _, _) = run(["db": .number(-3)], media: nil, op: "gain")
        #expect(down.info["gainDB"] == -3 && down.info["truePeakAfter"] == nil, "\(down.info)")
        let media = FileManager.default.temporaryDirectory.appending(path: "jammer-gainlimit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: media) }
        let (held, state, pool) = run(["db": .number(12), "limit": .bool(true)], media: media, op: "gain")
        #expect(held.info["wouldClip"] == 0 && (held.info["reductionMaxDB"] ?? 0) > 0, "\(held.info)")
        let measured = LoudnessMeter.measure(PlanCompiler.compile(state.project, pool: pool), 0..<state.project.length).truePeak
        #expect(measured <= -0.9, "the rendered result's own true peak: \(measured)")
        #expect(run(["db": .number(6), "limit": .bool(true)], media: nil, op: "gain").0.status == .failed, "limit needs the app")
    }

    @Test("echo says the true peak its echoes leave")
    func echo() throws {
        let media = FileManager.default.temporaryDirectory.appending(path: "jammer-echopeak-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: media) }
        let (r, _, _) = run(["delay": .number(0.1), "feedback": .number(0.9), "mix": .number(1), "tail": .bool(true)], media: media, op: "echo")
        #expect(r.status == .done && r.info["truePeakAfter"] != nil && r.info["wouldClip"] != nil, "\(r.info)")
    }
}

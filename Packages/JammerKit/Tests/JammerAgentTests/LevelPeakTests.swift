import Foundation
import Testing
@testable import JammerAgent
@testable import JammerCore

/// The coordinator, 2026-11-30 (film clip JA-2): Level Speakers › One Gain per Speaker took Small Rooms to 0 dBFS, as
/// normalize had (NormalizePeakTests). Now no speaker's gain passes −1 dBTP and the answer says who stopped short; with
/// `limit` the gains go all the way and the limiter holds the mix at −1 dBTP.
@Suite("level_speakers holds the peaks, and says so")
struct LevelPeakTests {
    let sr = 48_000.0

    /// Two speakers on tracks of their own: Anna at an ordinary level, Bo quiet with one click near full scale.
    func document() -> (Project, SourcePool) {
        let n = Int(sr * 12)
        func talker(_ from: Double, _ to: Double, _ amp: Float, seed: UInt64) -> [Float] {
            var x = seed, out = [Float](repeating: 0, count: n)
            for i in Int(from * sr)..<Int(to * sr) {
                x = x &* 6364136223846793005 &+ 1442695040888963407
                let w = Float(Int64(bitPattern: x >> 11) % 2_000_001 - 1_000_000) / 1_000_000
                out[i] = w * amp * Float(0.55 + 0.45 * sin(2 * .pi * 4 * Double(i) / sr))
            }
            return out
        }
        let anna = talker(0.5, 5.5, 0.15, seed: 1)
        var bo = talker(6.5, 11.5, 0.03, seed: 2)
        for i in Int(9 * sr)..<Int(9 * sr) + 24 { bo[i] = 0.89 }
        let pool = SourcePool()
        var p: Project?
        for (name, x) in [("Anna", anna), ("Bo", bo)] {
            let info = AudioFileInfo(container: .wav, sampleFormat: .float32, bigEndian: false, channels: 1, sampleRate: sr,
                                     channelMask: nil, dataOffset: 0, frames: Int64(n), chunks: [], bext: nil, ixml: nil, markers: [])
            let src = SourceRef(name: name, path: "/dev/null", info: info)
            pool.register(src.id, memory: x, channels: 1)
            if p == nil { p = Project(source: src) } else { p!.addTrack(source: src) }
        }
        var q = p!
        q.applyDiarization(Diarization.byTrack(q, pool: pool, tracks: q.tracks.map(\.id)), engine: "by-track")
        return (q, pool)
    }

    func run(_ params: [String: JSONValue], media: URL?) -> (StepResult, EditState, SourcePool) {
        let (p, pool) = document()
        var state = EditState(project: p, pool: pool, media: media)
        let r = StepRunner.run([Step(op: "level_speakers", params: params)], on: &state, measure: { p, range in
            LoudnessMeter.measure(PlanCompiler.compile(p, pool: pool), range)
        })[0]
        return (r, state, pool)
    }

    @Test("Without limit: Bo stops short where his peak would pass −1 dBTP, and the answer says one speaker was held back and by how much")
    func held() {
        let (r, state, pool) = run(["target": .number(-20)], media: nil)
        #expect(r.status == .done, "\(r.error ?? "")")
        #expect(r.info["heldByPeak"] == 1 && (r.info["shortMaxDB"] ?? 0) > 3 && (r.info["truePeakAfter"] ?? 0) <= -1, "\(r.info)")
        let measured = LoudnessMeter.measure(PlanCompiler.compile(state.project, pool: pool), 0..<state.project.length).truePeak
        #expect(measured <= -0.9, "the mix as rendered: \(measured)")
        #expect(state.project.sources.count == 2, "nothing rendered: gains only")
    }

    @Test("Riding: the ride is held where it would take Bo's click over −1 dBTP, said with how long and by how much; with limit it rides all the way and the limiter holds the mix")
    func ride() throws {
        let media = FileManager.default.temporaryDirectory.appending(path: "jammer-levelride-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: media) }
        let (r, state, pool) = run(["mode": .string("dynamic"), "target": .number(-20)], media: media)
        #expect(r.status == .done, "\(r.error ?? "")")
        #expect((r.info["heldSeconds"] ?? 0) > 0 && (r.info["heldMaxDB"] ?? 0) > 3 && (r.info["truePeakAfter"] ?? 0) <= -0.95, "\(r.info)")
        let measured = LoudnessMeter.measure(PlanCompiler.compile(state.project, pool: pool), 0..<state.project.length).truePeak
        #expect(measured <= -0.9, "the mix as rendered: \(measured)")
        let (free, freeState, freePool) = run(["mode": .string("dynamic"), "target": .number(-20), "limit": .bool(true)], media: media)
        #expect(free.status == .done && free.info["heldSeconds"] == 0 && (free.info["reductionMaxDB"] ?? 0) > 0, "\(free.info)")
        let limited = LoudnessMeter.measure(PlanCompiler.compile(freeState.project, pool: freePool), 0..<freeState.project.length).truePeak
        #expect(limited <= -0.9, "limited: \(limited)")
    }

    @Test("With limit: every speaker gets the gain the target asks and the limiter holds the mix at −1 dBTP, said with what it took; it needs the app")
    func limits() throws {
        let media = FileManager.default.temporaryDirectory.appending(path: "jammer-levellimit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: media) }
        let (r, state, pool) = run(["target": .number(-20), "limit": .bool(true)], media: media)
        #expect(r.status == .done, "\(r.error ?? "")")
        #expect(r.info["heldByPeak"] == 0 && (r.info["reductionMaxDB"] ?? 0) > 3 && (r.info["truePeakAfter"] ?? 0) <= -0.95, "\(r.info)")
        let measured = LoudnessMeter.measure(PlanCompiler.compile(state.project, pool: pool), 0..<state.project.length).truePeak
        #expect(measured <= -0.9, "the mix as rendered: \(measured)")
        let without = run(["target": .number(-20), "limit": .bool(true)], media: nil).0
        #expect(without.status == .failed && without.error?.contains("needs the app") == true, "\(without.error ?? "")")
    }
}

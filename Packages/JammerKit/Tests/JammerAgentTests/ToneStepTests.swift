import Foundation
import Testing
import JammerCore
@testable import JammerAgent

@Suite("Bass and Treble: the tone step", .serialized)
struct ToneStepTests {
    func state() -> EditState {
        let info = AudioFileInfo(container: .wav, sampleFormat: .float32, bigEndian: false, channels: 2, sampleRate: 48_000,
                                 channelMask: nil, dataOffset: 0, frames: 48_000, chunks: [], bext: nil, ixml: nil, markers: [])
        return EditState(project: Project(source: SourceRef(name: "t", path: "/dev/null", info: info)))
    }
    func tone(_ s: inout EditState, _ params: [String: JSONValue]) -> StepResult {
        StepRunner.run([Step(op: "tone", params: params)], on: &s, measure: { _, _ in LoudnessResult(integrated: -20, range: 5, maxMomentary: -15, maxShortTerm: -17, samplePeak: -3, truePeak: -2.5, duration: 1) })[0]
    }

    @Test("On the master by default; the values are where the tone ends up; one left out stays; both at 0 takes the plugin away")
    func master() {
        var s = state()
        let up = tone(&s, ["bass": .number(6)])
        #expect(up.status == .done)
        #expect(up.info["bass"] == 6 && up.info["treble"] == 0 && up.info["bassFrequency"] == 100)
        #expect(s.project.master.inserts.map(\.name) == [ToneEQ.name])
        #expect(up.warnings.contains { $0.contains("limiter is off") }, "more bass with the limiter off is said")
        let more = tone(&s, ["bass": .number(9), "treble": .number(2)])
        #expect(more.info["bass"] == 9 && more.info["treble"] == 2)
        #expect(s.project.master.inserts.count == 1, "the same plugin, changed")
        let trebleOnly = tone(&s, ["treble": .number(0)])
        #expect(trebleOnly.info["bass"] == 9, "a value left out stays")
        let flat = tone(&s, ["bass": .number(0)])
        #expect(flat.status == .done && s.project.master.isDefault)
    }

    @Test("On a track by its id; no warning with the master's limiter on; nothing given, or out of range, is refused")
    func trackAndRefusals() {
        var s = state()
        s.project.master.limiter = MasterLimiter()
        let id = s.project.tracks[0].id.uuidString
        let r = tone(&s, ["strip": .string(id), "bass": .number(-4)])
        #expect(r.status == .done && r.warnings.isEmpty)
        #expect(s.project.tracks[0].inserts.map(\.name) == [ToneEQ.name] && s.project.master.inserts.isEmpty)
        let nothing = tone(&s, [:])
        #expect(nothing.status == .failed && nothing.reason == "bad_params")
        #expect(tone(&s, ["strip": .string("nope"), "bass": .number(3)]).reason == "not_found")
        #expect(throws: (any Error).self) { try StepRunner.validate(Step(op: "tone", params: ["bass": .number(30)])) }
    }
}

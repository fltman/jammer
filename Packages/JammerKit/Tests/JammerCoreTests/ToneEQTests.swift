import Foundation
import Testing
@testable import JammerCore

/// Bass and Treble (`ToneEQ`), measured through Apple's AUNBandEQ as it plays: sines under, between and over the two
/// shelves, the level before and after.
@Suite("Bass and Treble", .serialized)
struct ToneEQTests {
    let sr = 48_000.0

    /// A one-second sine as a document, at −20 dBFS.
    private func document(_ hz: Double, _ dir: TempDir) throws -> (Project, SourcePool) {
        let url = dir.file("\(Int(hz)).wav")
        try writeWAV(sine(hz, amplitudeDB: -20, seconds: 1), to: url)
        return (Project(source: SourceRef(name: "s", path: url.path, info: try AudioFileReader.info(at: url))), SourcePool())
    }

    /// The RMS of the middle half, in dB (the filter's start and the end left out).
    private func level(_ x: [Float]) -> Double {
        let a = x.count / 4, b = x.count * 3 / 4
        let sum = x[a..<b].reduce(0.0) { $0 + Double($1) * Double($1) }
        return 10 * log10(sum / Double(b - a))
    }

    private func change(_ hz: Double, _ s: ToneEQ.Setting, onMaster: Bool = true) async throws -> Double {
        let dir = TempDir()
        var (p, pool) = try document(hz, dir)
        let dry = PlanCompiler.compile(p, pool: pool).render(from: 0, frames: Int(p.length))
        let id = onMaster ? Master.id : p.tracks[0].id
        p.setInserts(try ToneEQ.applying(s, to: p.strip(id)!.inserts, channels: p.channels, sampleRate: sr), on: id)
        let wet = await PlanCompiler.mix(p, pool: pool).render(from: 0, frames: Int(p.length))
        return level(wet) - level(dry)
    }

    @Test("6 dB of bass: +6 dB at 40 Hz, nothing at 1 kHz or 12 kHz; 6 dB of treble: +6 dB at 16 kHz, nothing at 1 kHz or 40 Hz")
    func response() async throws {
        let bass = ToneEQ.Setting(bass: 6)
        let b40 = try await change(40, bass), b1k = try await change(1_000, bass), b12k = try await change(12_000, bass)
        #expect(abs(b40 - 6) < 0.75, "40 Hz: \(b40) dB")
        #expect(abs(b1k) < 0.5, "1 kHz: \(b1k) dB")
        #expect(abs(b12k) < 0.1, "12 kHz: \(b12k) dB")
        let treble = ToneEQ.Setting(treble: 6)
        let t16k = try await change(16_000, treble), t1k = try await change(1_000, treble), t40 = try await change(40, treble)
        #expect(abs(t16k - 6) < 0.75, "16 kHz: \(t16k) dB")
        #expect(abs(t1k) < 0.5, "1 kHz: \(t1k) dB")
        #expect(abs(t40) < 0.1, "40 Hz: \(t40) dB")
        // Down as well as up, and on a track as on the master.
        let cut = try await change(40, ToneEQ.Setting(bass: -6), onMaster: false)
        #expect(abs(cut + 6) < 0.75, "−6 dB at 40 Hz: \(cut) dB")
    }

    @Test("The values read back from the plugin's settings; a second tone changes the same plugin; flat takes it away")
    func readBackAndRemove() throws {
        let dir = TempDir()
        let (p, _) = try document(1_000, dir)
        let other = Insert(plugin: PluginID("aufx/lpas/appl")!, name: "AULowpass")
        let first = try ToneEQ.applying(ToneEQ.Setting(bass: 6, treble: -3, bassFrequency: 80), to: [other], channels: p.channels, sampleRate: sr)
        #expect(first.map(\.name) == ["AULowpass", ToneEQ.name], "last in the chain")
        let read = try ToneEQ.read(first[1], channels: p.channels, sampleRate: sr)
        #expect(read == ToneEQ.Setting(bass: 6, treble: -3, bassFrequency: 80))
        let second = try ToneEQ.applying(ToneEQ.Setting(bass: 12, treble: -3, bassFrequency: 80), to: first, channels: p.channels, sampleRate: sr)
        #expect(second.count == 2 && second[1].id == first[1].id, "the same plugin, changed")
        #expect(try ToneEQ.read(second[1], channels: p.channels, sampleRate: sr).bass == 12)
        #expect(try ToneEQ.applying(ToneEQ.Setting(), to: second, channels: p.channels, sampleRate: sr) == [other], "flat: taken away, the rest kept")
        #expect(try ToneEQ.applying(ToneEQ.Setting(), to: [other], channels: p.channels, sampleRate: sr) == [other], "flat on a strip without one: nothing")
    }

    @Test("A tone brought back to flat leaves the mix bit for bit as it was")
    func nullsWhenFlat() async throws {
        let dir = TempDir()
        var (p, pool) = try document(440, dir)
        let dry = PlanCompiler.compile(p, pool: pool).render(from: 0, frames: Int(p.length))
        let up = try ToneEQ.applying(ToneEQ.Setting(bass: 9), to: p.master.inserts, channels: p.channels, sampleRate: sr)
        p.master.inserts = try ToneEQ.applying(ToneEQ.Setting(), to: up, channels: p.channels, sampleRate: sr)
        #expect(p.master.isDefault)
        #expect(await PlanCompiler.mix(p, pool: pool).render(from: 0, frames: Int(p.length)) == dry)
    }
}

import Foundation
import Testing
@testable import JammerCore

/// The coordinator, 2026-11-30 (Flimmer's COVER-FINDINGS): GET /waveform asked about a second after a 4:08 mix at
/// 48 kHz opened, before its peak index was built, answered zeros: without an index the visible part of a clip was
/// read in one go, and a part over 8M frames was skipped without a word. Now it is read in pieces.
@Suite("Waveform of a long clip with no peak index yet (just after opening)")
struct WaveformLongClipTests {
    /// 8.6M frames (about 3 minutes at 48 kHz, mono 16-bit): a quiet sine, and one loud sample past 8M frames.
    static let frames = 8_600_000, spike = 8_400_000

    static func file() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "jammer-long-\(UUID().uuidString).wav")
        let w = try WAVWriter(url: url, options: .init(encoding: .int16, channels: 1, sampleRate: 48_000))
        var x = [Float](repeating: 0, count: frames)
        for i in 0..<frames { x[i] = Float(sin(Double(i) * 0.01)) * 0.25 }
        x[spike] = 0.9
        try w.write(x)
        try w.finish()
        return url
    }

    @Test("No index: every column has the sound, the loud sample past 8M frames is where it is, as wide as one column or as narrow as many")
    func noIndex() throws {
        let url = try Self.file()
        defer { try? FileManager.default.removeItem(at: url) }
        let ref = SourceRef(name: "mix", path: url.path, info: try AudioFileReader.info(at: url))
        let project = Project(source: ref)
        #expect(project.length == Frame(Self.frames))
        let pool = SourcePool()
        for width in [200, 1, 4_000] {
            let fpc = Double(project.length) / Double(width)
            let cols = Waveform.columns(project, track: 0, start: 0, framesPerColumn: fpc, count: width, peaks: [:], pool: pool)[0]
            #expect(cols.allSatisfy { $0.max > 0.2 && $0.min < -0.2 }, "width \(width): a column without the sound")
            let at = Int(Double(Self.spike) / fpc)
            #expect(abs(cols[at].max - 0.9) < 0.001, "width \(width): the loud sample's column says \(cols[at].max)")
            #expect(cols.enumerated().filter { $0.element.max > 0.5 }.map(\.offset) == [at], "width \(width)")
        }
        // Zoomed in past single samples near the end: still read, sample by sample.
        let near = Waveform.columns(project, track: 0, start: Double(Self.spike - 2), framesPerColumn: 0.5, count: 8, peaks: [:], pool: pool)[0]
        #expect(near.filter { $0.max > 0.5 }.count == 2, "the loud sample's two half-sample columns")
        // The same as from the index once it is built.
        let index = try #require(PeakIndex.build(reading: { at, n in pool.read(ref, from: at, count: n) }, channels: 1, frames: Int64(Self.frames), progress: { _ in true }))
        let a = Waveform.columns(project, track: 0, start: 0, framesPerColumn: Double(project.length) / 200, count: 200, peaks: [:], pool: pool)[0]
        let b = Waveform.columns(project, track: 0, start: 0, framesPerColumn: Double(project.length) / 200, count: 200, peaks: [ref.id: index], pool: pool)[0]
        #expect(zip(a, b).allSatisfy { abs($0.max - $1.max) < 0.01 && abs($0.min - $1.min) < 0.01 })
    }

    @Test("A file that isn't there gives empty columns, as before, without reading")
    func missing() throws {
        let url = try Self.file()
        let ref = SourceRef(name: "mix", path: url.path, info: try AudioFileReader.info(at: url))
        try FileManager.default.removeItem(at: url)
        let project = Project(source: ref)
        let cols = Waveform.columns(project, track: 0, start: 0, framesPerColumn: Double(project.length) / 10, count: 10, peaks: [:], pool: SourcePool())[0]
        #expect(cols.allSatisfy { $0 == .empty })
    }
}

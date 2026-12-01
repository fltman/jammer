import Foundation
import Testing
@testable import JammerCore

/// Play Around Selection plays the document as Delete would leave it, two seconds each side of the join, on every
/// track, and leaves the document as it was.
@Suite("Play Around Selection")
struct PlayAroundTests {
    static let sr = 48_000.0

    /// Two tracks of different noise, ten seconds, the second starting a little later.
    static func project() -> (Project, SourcePool) {
        let pool = SourcePool()
        var refs: [SourceRef] = []
        for s in 0..<2 {
            let samples = noise(count: 480_000 * 2, seed: UInt64(40 + s)).map { $0 * 0.3 }
            let info = AudioFileInfo(container: .wav, sampleFormat: .float32, bigEndian: false, channels: 2, sampleRate: sr,
                                     channelMask: nil, dataOffset: 0, frames: 480_000, chunks: [], bext: nil, ixml: nil, markers: [])
            let ref = SourceRef(name: "s\(s)", path: "/dev/null", info: info)
            pool.register(ref.id, memory: samples, channels: 2)
            refs.append(ref)
        }
        let tracks = [Track(name: "a", clips: [Clip(sourceID: refs[0].id, start: 0, length: 480_000)]),
                      Track(name: "b", clips: [Clip(sourceID: refs[1].id, start: 12_000, length: 460_000)])]
        return (Project(sampleRate: sr, channels: 2, tracks: tracks, sources: refs), pool)
    }

    static func render(_ p: Project, _ pool: SourcePool, _ range: Range<Frame>) -> [Float] {
        PlanCompiler.mixBlocking(p, pool: pool).render(from: range.lowerBound, frames: range.count)
    }

    @Test("Two tracks: the preview is what Delete would leave, sample for sample, from 2 s before the selection to 2 s after the join, and the document is unchanged")
    func twoTracks() throws {
        let (p, pool) = Self.project()
        let selection: Range<Frame> = 200_000..<230_000
        let around = try #require(PlayAround(p, selection: selection))
        #expect(around.start == 104_000 && around.join == 96_000 && around.removed == 30_000)
        #expect(around.preview.length == 192_000 && around.preview.tracks.count == 2)
        var deleted = p
        try deleted.delete(selection)
        #expect(Self.render(around.preview, pool, 0..<192_000) == Self.render(deleted, pool, 104_000..<296_000))
        #expect(p.length == 480_000 && p.tracks[0].clips.count == 1, "the document itself is as it was")
        // The playhead on the document's timeline: as it is up to the join, then past the selection.
        #expect(around.documentFrame(0) == 104_000 && around.documentFrame(95_999) == 199_999)
        #expect(around.documentFrame(96_000) == 230_000 && around.documentFrame(191_999) == 325_999)
    }

    @Test("Near the ends: as much as there is on each side; an empty selection or one outside the document plays nothing")
    func ends() throws {
        let (p, _) = Self.project()
        let first = try #require(PlayAround(p, selection: 30_000..<60_000))
        #expect(first.start == 0 && first.join == 30_000 && first.preview.length == 30_000 + 96_000)
        let last = try #require(PlayAround(p, selection: 440_000..<480_000))
        #expect(last.join == 96_000 && last.preview.length == 96_000, "nothing after the join at the end")
        #expect(PlayAround(p, selection: 100..<100) == nil && PlayAround(p, selection: 500_000..<510_000) == nil)
    }
}

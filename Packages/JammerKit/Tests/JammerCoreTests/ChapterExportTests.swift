import AVFoundation
import Foundation
import Testing
@testable import JammerCore

/// An M4A with chapters whose last chapter runs longer than a few seconds is written to its end (2026-12-01: every
/// such export waited forever; the writer takes no more audio a few seconds past a chapter's start until it knows
/// where the chapter ends, and the chapters' track was marked finished only after all the audio). The export runs on
/// a thread of its own and the test gives up after a minute, so that a writer that waits fails the test instead of
/// holding the suite.
@Suite("Exporting an M4A with long chapters", .timeLimit(.minutes(2)))
struct ChapterExportTests {
    @Test("Ten minutes with a chapter a minute, in AAC and ALAC: written to the end, every chapter where it was put")
    func longChapters() async throws {
        let dir = TempDir()
        let (project, pool) = memoryProject(noise(count: 28_800_000 * 2, seed: 3).map { $0 * 0.2 }, channels: 2)
        let plan = PlanCompiler.mixBlocking(project, pool: pool)
        let list = (0..<10).map { Chapter(title: "Part \($0 + 1)", start: Double($0) * 60, end: Double($0 + 1) * 60) }
        for format in [ExportFormat.aac, .alac] {
            let url = dir.file("long-\(format.rawValue).m4a")
            let outcome = Outcome()
            Thread {
                do { try EncodedWriter.export(plan, range: 0..<project.length, to: url, options: .init(format: format, bitDepth: 16, bitRate: 128_000, chapters: list, language: "en-US")) } catch { outcome.error = "\(error)" }
                outcome.finish()
            }.start()
            let until = ContinuousClock.now + .seconds(60)
            while !outcome.finished, ContinuousClock.now < until { try await Task.sleep(for: .milliseconds(100)) }
            let finished = outcome.finished
            #expect(finished, "\(format): the export didn't finish in a minute (it waited on itself)")
            guard finished else { continue }
            #expect(outcome.error == nil, "\(format): \(outcome.error ?? "")")
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration).seconds
            #expect(abs(duration - 600) < 0.1, "\(format) duration \(duration)")
            let groups = try await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: ["en"])
            #expect(groups.map { $0.timeRange.start.seconds.rounded() } == (0..<10).map { Double($0) * 60 }, "\(format)")
        }
    }

    final class Outcome: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        var error: String?
        var finished: Bool { lock.withLock { done } }
        func finish() { lock.withLock { done = true } }
    }
}

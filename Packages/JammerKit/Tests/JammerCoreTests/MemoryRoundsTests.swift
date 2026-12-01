import Darwin
import Foundation
import Testing
@testable import JammerCore

/// Whether the heavy jobs leave memory behind when they run off the main thread, round after round (the series'
/// COMFORT line 80, from Glimmer: work in Task.detached or long GCD jobs drains no autorelease pool, and what
/// AVFoundation, ImageIO or Core ML autoreleases stays until the thread's pool is drained). Each job runs six times in
/// Task.detached, as the app runs it, and the process's footprint is read after each round. Off by default:
///
///     JAMMER_PERF_DIR=…   the folder scripts/perf.sh fills (ten.m4a and ten.wav: ten minutes of a voice)
@Suite("Memory over rounds of the heavy jobs", .serialized, .enabled(if: ProcessInfo.processInfo.environment["JAMMER_PERF_DIR"] != nil))
struct MemoryRoundsTests {
    static let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["JAMMER_PERF_DIR"] ?? "/")

    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return r == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    /// Six rounds of `job`, each in Task.detached; the footprint before and after each. Returns the growth from the
    /// first round's end to the last's, in MB.
    static func rounds(_ name: String, _ job: @escaping @Sendable () throws -> Void) async throws -> Double {
        var line = String(format: "MEM  %@: before %.0f MB, after each round", name, footprintMB())
        var first = 0.0, last = 0.0
        for r in 0..<6 {
            try await Task.detached(priority: .utility) { try job() }.value
            try await Task.sleep(for: .milliseconds(300))
            let mb = footprintMB()
            if r == 0 { first = mb }
            last = mb
            line += String(format: " %.0f", mb)
        }
        print(line + String(format: " MB; growth after the first round %.0f MB", last - first))
        return last - first
    }

    static func plan(_ url: URL) throws -> (RenderPlan, Frame) {
        let info = try AudioFileReader.info(at: url)
        let ref = SourceRef(name: url.lastPathComponent, path: url.path, info: info)
        let project = Project(sampleRate: info.sampleRate, channels: 2, tracks: [Track(name: "v", clips: [Clip(sourceID: ref.id, start: 0, length: info.frames)])], sources: [ref])
        return (PlanCompiler.mixBlocking(project, pool: SourcePool()), project.length)
    }

    @Test("Import (AVAudioFile), export to AAC and to M4A with chapters (AVAssetWriter), loudness and peaks: memory after six rounds each")
    func heavyJobs() async throws {
        let temp = TempDir()
        let m4a = Self.dir.appending(path: "ten.m4a"), wav = Self.dir.appending(path: "ten.wav")
        let media = temp.file("media"), out = temp.file("out.m4a"), chaptered = temp.file("chapters.m4a")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        let growth: [(String, Double)] = [
            ("import of 10 min AAC", try await Self.rounds("import of 10 min AAC") {
                let r = try AudioImporter.importFile(m4a, mediaFolder: media)
                try? FileManager.default.removeItem(atPath: r.source.path)
            }),
            ("export of 10 min to AAC", try await Self.rounds("export of 10 min to AAC") {
                let (plan, length) = try Self.plan(wav)
                try EncodedWriter.export(plan, range: 0..<length, to: out, options: .init(format: .aac, bitRate: 128_000))
            }),
            ("export of 10 min to M4A with chapters", try await Self.rounds("export of 10 min to M4A with chapters") {
                let (plan, length) = try Self.plan(wav)
                let chapters = (0..<10).map { Chapter(title: "Part \($0 + 1)", start: Double($0) * 60, end: Double($0 + 1) * 60) }
                try EncodedWriter.export(plan, range: 0..<length, to: chaptered,
                                         options: .init(format: .aac, bitRate: 128_000, chapters: chapters))
            }),
            ("loudness of 10 min", try await Self.rounds("loudness of 10 min") {
                let (plan, length) = try Self.plan(wav)
                _ = LoudnessMeter.measure(plan, 0..<length)
            }),
            ("peaks of 10 min", try await Self.rounds("peaks of 10 min") {
                let info = try AudioFileReader.info(at: wav)
                let pool = SourcePool(), ref = SourceRef(name: "ten", path: wav.path, info: info)
                _ = PeakIndex.build(reading: { pool.read(ref, from: $0, count: $1) }, channels: info.channels, frames: info.frames)
            }),
        ]
        for (name, mb) in growth { #expect(mb < 50, "\(name) grew \(mb) MB over five rounds") }
    }
}

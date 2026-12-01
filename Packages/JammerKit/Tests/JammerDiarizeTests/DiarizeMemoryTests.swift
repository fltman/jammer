import Darwin
import Foundation
import Testing
@testable import JammerCore
@testable import JammerDiarize

/// Whether Find Speakers leaves memory behind, round after round (the series' COMFORT 80): in the app, four rounds on
/// 90 s grew the footprint from 180 MB to 2.2 GB (2026-12-01). Runs the installed model, read where it is, on the
/// voice scripts/perf.sh makes; nothing is fetched (the source is no address at all). Off unless both are given:
///
///     JAMMER_PERF_DIR=…           the folder scripts/perf.sh fills (short.wav: 90 s of a voice)
///     JAMMER_DIARISATION_DIR=…    an installed diarisation model (Application Support/Jammer/Models/diarisation)
///
/// The leak was in the voiceprints: a kept FluidAudio manager held on to what each call's embeddings made, about 600 MB
/// a round here, until the manager went; the speakers alone stayed flat.
@Suite("Find Speakers: memory over rounds", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["JAMMER_PERF_DIR"] != nil && ProcessInfo.processInfo.environment["JAMMER_DIARISATION_DIR"] != nil))
struct DiarizeMemoryTests {
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return r == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    @Test("Six rounds of the model on 90 s, speakers and voiceprints, each in Task.detached as the app runs it: the footprint stays where the second round left it")
    func rounds() async throws {
        let env = ProcessInfo.processInfo.environment
        let wav = URL(fileURLWithPath: env["JAMMER_PERF_DIR"]!).appending(path: "short.wav")
        let info = try AudioFileReader.info(at: wav)
        let ref = SourceRef(name: "short", path: wav.path, info: info)
        let project = Project(sampleRate: info.sampleRate, channels: 1, tracks: [Track(name: "v", clips: [Clip(sourceID: ref.id, start: 0, length: info.frames)])], sources: [ref])
        let audio = try Diarization.mono16k(project, track: 0, pool: SourcePool())
        let diarizer = FluidDiarizer(folder: URL(fileURLWithPath: env["JAMMER_DIARISATION_DIR"]!), source: URL(fileURLWithPath: "/dev/null"))
        try #require(diarizer.isInstalled, "no installed model in JAMMER_DIARISATION_DIR")
        var line = String(format: "MEM  find speakers on 90 s: before %.0f MB, after each round", Self.footprintMB())
        var first = 0.0, last = 0.0, speakers = 0
        for r in 0..<6 {
            // As the app's job: the speakers, then a voiceprint for each from its own spans.
            let segments = try await Task.detached(priority: .utility) { () -> [DiarizedSegment] in
                let segments = try await diarizer.diarize(mono16k: audio, minSpeakers: nil, maxSpeakers: nil) { _ in }
                var spans: [String: [Range<Double>]] = [:]
                for s in segments where s.end > s.start { spans[s.speaker, default: []].append(s.start..<s.end) }
                _ = try await diarizer.voiceprints(mono16k: audio, spans: spans)
                return segments
            }.value
            speakers = Set(segments.map(\.speaker)).count
            try await Task.sleep(for: .milliseconds(300))
            let mb = Self.footprintMB()
            if r == 1 { first = mb }   // after the first two: the models loaded for each part, which Core ML keeps
            last = mb
            line += String(format: " %.0f", mb)
        }
        print(line + String(format: " MB; growth after the second round %.0f MB; %d speakers", last - first, speakers))
        #expect(speakers > 0, "the model found someone speaking")
        #expect(last - first < 100, "Find Speakers grew \(last - first) MB over the last four rounds")
    }
}

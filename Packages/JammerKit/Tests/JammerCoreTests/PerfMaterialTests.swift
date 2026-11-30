import Foundation
import Testing
@testable import JammerCore

/// The material for docs/PERFORMANCE.md: a two-hour podcast as a Jämmer project, three voice tracks and music, with
/// a transcript as a real one has it (speakers taking turns, about 150 words a minute, a few percent fillers), so
/// that opening, peaks, Remove Fillers and loudness can be measured in the app on something the size of a real show.
/// Off by default; scripts/perf.sh makes the audio with ffmpeg and runs this to write the project beside it:
///
///     JAMMER_PERF_DIR=…   the folder with voice-a.wav, voice-b.wav, voice-c.wav and music.wav; Perf.jammer goes there,
///                         the files hard-linked into its Media folder
@Suite("Performance material", .enabled(if: ProcessInfo.processInfo.environment["JAMMER_PERF_DIR"] != nil))
struct PerfMaterialTests {
    /// A two-hour project over the files in `package`/Media: one clip per track, the voices' words in turns of 15–30 s.
    /// The files are inside the package as in a saved project; a project may read nothing else unasked (ProjectAccess).
    static func project(in package: URL, wordsPerMinute: Double = 150, fillerShare: Double = 0.03) throws -> (Project, words: Int, fillers: Int) {
        let names = ["voice-a", "voice-b", "voice-c", "music"]
        let sources = try names.map { n -> SourceRef in
            let url = package.appending(path: "\(ProjectPackage.mediaFolderName)/\(n).wav")
            var s = SourceRef(name: "\(n).wav", path: url.path, info: try AudioFileReader.info(at: url))
            s.packagePath = "\(ProjectPackage.mediaFolderName)/\(n).wav"
            return s
        }
        let sr = sources[0].info.sampleRate
        let tracks = zip(["Host", "Guest", "Caller", "Music"], sources).map { name, s in
            Track(name: name, clips: [Clip(sourceID: s.id, start: 0, length: s.info.frames)], gainDB: name == "Music" ? -6 : 0)
        }
        // Speakers take turns; each word 0.25–0.6 s with a short gap, so that the rate comes out near `wordsPerMinute`.
        var seed: UInt64 = 0x4A4D_5046
        func random() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seed >> 11) / Double(1 << 53)
        }
        let vocabulary = ["so", "the", "room", "was", "small", "and", "we", "talked", "about", "it", "for", "a", "while",
                          "then", "she", "said", "that", "sound", "really", "matters", "when", "you", "record", "at", "home"]
        let fillers = ["um", "eh", "ehm", "uh"]
        let meanWord = 60 / wordsPerMinute
        var words: [[Word]] = [[], [], []]
        var t = 0.5, speaker = 0, fillerCount = 0
        let end = Double(sources[0].info.frames) / sr - 1
        while t < end {
            let turnEnd = min(end, t + 15 + random() * 15)
            while t < turnEnd {
                let length = 0.25 + random() * 0.35
                let filler = random() < fillerShare
                let text = filler ? fillers[Int(random() * Double(fillers.count))] : vocabulary[Int(random() * Double(vocabulary.count))]
                if filler { fillerCount += 1 }
                words[speaker].append(Word(text: text, start: Frame(t * sr), end: Frame((t + length) * sr), confidence: 0.9))
                t += length + max(0, meanWord - 0.425) * 2 * random()
            }
            speaker = (speaker + 1 + Int(random() * 2)) % 3
            t += 0.3
        }
        let transcripts = (0..<3).map { SourceTranscript(sourceID: sources[$0].id, language: "en-US", engine: "perf-material", words: words[$0]) }
        let p = Project(sampleRate: sr, channels: 2, tracks: tracks, sources: sources, transcripts: transcripts)
        return (p, words.map(\.count).reduce(0, +), fillerCount)
    }

    @Test("Writes Perf.jammer: two hours, four tracks, a transcript with fillers")
    func write() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["JAMMER_PERF_DIR"]!)
        let package = dir.appending(path: "Perf.jammer"), media = package.appending(path: ProjectPackage.mediaFolderName)
        try? FileManager.default.removeItem(at: package)
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        // Hard links: the package holds the files without a second copy of 3 GB.
        for n in ["voice-a", "voice-b", "voice-c", "music"] {
            try FileManager.default.linkItem(at: dir.appending(path: "\(n).wav"), to: media.appending(path: "\(n).wav"))
        }
        let (p, words, fillers) = try Self.project(in: package)
        try ProjectPackage.encode(p).write(to: package.appending(path: ProjectPackage.manifestName))
        print("PERF  Perf.jammer: \(p.tracks.count) tracks, \(String(format: "%.0f", p.seconds(p.length))) s, \(words) words, \(fillers) fillers")
        #expect(p.seconds(p.length) > 7_000 && words > 15_000 && fillers > 300)
        // It reads back as the app reads it.
        let back = try ProjectPackage.decode(Data(contentsOf: package.appending(path: ProjectPackage.manifestName)))
        #expect(back.placedWords().count == words)
    }
}

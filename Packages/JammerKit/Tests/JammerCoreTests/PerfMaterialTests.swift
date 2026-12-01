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

    /// Remove Fillers on Perf.jammer with and without the join fades (`Project.delete`'s `fades`), side by side: how
    /// many joins click (JoinJumps), and that the time it takes stays the same. The voices are shaped pink noise, so
    /// a cut away from zero jumps as in speech.
    @Test("Remove Fillers' joins with and without the fades: clicks counted at every join")
    func joins() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["JAMMER_PERF_DIR"]!)
        let package = dir.appending(path: "Perf.jammer")
        let p = ProjectPackage.resolvedInPackage(try ProjectPackage.decode(Data(contentsOf: package.appending(path: ProjectPackage.manifestName))), package: package)
        let pool = SourcePool()
        let fillers = Set(p.placedWords().filter { Project.fillerWords.contains($0.word.text) }.map(\.word.id))
        let ranges = p.ranges(ofWords: fillers)
        var removed: Frame = 0
        let joins = ranges.map { r -> Frame in defer { removed += Frame(r.count) }; return r.lowerBound - removed }
        func seconds(_ body: () throws -> Void) rethrows -> Double { let t = ContinuousClock.now; try body(); let d = ContinuousClock.now - t; return Double(d.components.attoseconds) / 1e18 + Double(d.components.seconds) }
        var hard = p, faded = p
        let tHard = try seconds { try hard.deleteWords(fillers, fades: false) }
        let tFaded = try seconds { try faded.deleteWords(fillers) }
        // Each join with a stretch around it, rendered from each version.
        func ratios(_ q: Project) -> [Double] {
            let plan = PlanCompiler.mixBlocking(q, pool: pool)
            return joins.flatMap { j -> [Double] in
                let from = max(0, j - 4_096)
                let mix = plan.render(from: from, frames: 8_192)
                return JoinJumps.ratios(mix, channels: q.channels, joins: [j - from])
            }
        }
        let a = ratios(hard), b = ratios(faded)
        func clicks(_ r: [Double]) -> Int { r.filter { $0 >= JoinJumps.click }.count }
        func median(_ r: [Double]) -> Double { let s = r.sorted(); return s.isEmpty ? 0 : s[s.count / 2] }
        print(String(format: "PERF  joins after Remove Fillers (%d words, %d joins): without fades %d click (median step %.1f× the steps around it, highest %.1f×), %.3f s; with fades %d (median %.1f×, highest %.1f×), %.3f s",
                     fillers.count, joins.count, clicks(a), median(a), a.max() ?? 0, tHard, clicks(b), median(b), b.max() ?? 0, tFaded))
        #expect(clicks(b) == 0 && clicks(a) > joins.count / 4)
    }

    /// The clip light's look for full scale on Perf.jammer, without the app: rendering the whole mix against ClipScan,
    /// after Remove Fillers and after one more small edit. Run it in Release for the numbers (scripts/perf.sh does).
    @Test("The clip light after Remove Fillers and after a small edit: the whole mix against ClipScan")
    func clipLight() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["JAMMER_PERF_DIR"]!)
        let package = dir.appending(path: "Perf.jammer")
        var p = ProjectPackage.resolvedInPackage(try ProjectPackage.decode(Data(contentsOf: package.appending(path: ProjectPackage.manifestName))), package: package)
        let pool = SourcePool()
        func seconds(_ body: () -> Void) -> Double { let t = ContinuousClock.now; body(); let d = ContinuousClock.now - t; return Double(d.components.attoseconds) / 1e18 + Double(d.components.seconds) }
        // The sources' peaks, as the app has them before it looks (built here, not timed).
        let peaks = Dictionary(uniqueKeysWithValues: p.sources.map { r in
            (r.id, PeakIndex.build(reading: { at, n in pool.read(r, from: at, count: n) }, channels: r.info.channels, frames: r.info.frames)!)
        })
        // Side by side in one run: the whole mix, ClipScan as it was (no peaks: the same code as before the bound),
        // and ClipScan with the peaks; both must find the frame the whole mix finds.
        let plain = ClipScan(), scan = ClipScan()
        func look(_ what: String) {
            let plan = PlanCompiler.mixBlocking(p, pool: pool)
            var whole: Frame?, before: Frame?, scanned: Frame?
            let tWhole = seconds { whole = plan.firstOver(0..<p.length) }
            let tBefore = seconds { before = plain.firstOver(p, plan: plan) }
            let tScan = seconds { scanned = scan.firstOver(p, plan: plan, peaks: peaks) }
            func share(_ s: ClipScan) -> Double { 100 * Double(s.rendered) / Double(max(1, p.length)) }
            print(String(format: "PERF  clip light, %@: whole mix %.2f s, ClipScan %.2f s (%.1f %% rendered), with peaks %.2f s (%.1f %% rendered)",
                         what, tWhole, tBefore, share(plain), tScan, share(scan)))
            #expect(before == whole && scanned == whole, "\(what): \(String(describing: whole)), \(String(describing: before)), \(String(describing: scanned))")
        }
        look("first look")
        p.tracks[0].gainDB -= 1
        look("after a fader (1 dB down)")
        p.tracks[0].gainDB += 1
        let fillers = Set(p.placedWords().filter { Project.fillerWords.contains($0.word.text) }.map(\.word.id))
        try p.deleteWords(fillers)
        look("after Remove Fillers (\(fillers.count) words)")
        let one = p.placedWords()[p.placedWords().count / 3].word.id
        try p.deleteWords([one])
        look("after deleting one word")
        // 10 dB quieter: nowhere full scale, so every look goes to the end.
        for i in p.tracks.indices { p.tracks[i].gainDB -= 10 }
        look("10 dB quieter, nowhere full scale")
        let another = p.placedWords()[p.placedWords().count / 2].word.id
        try p.deleteWords([another])
        look("quieter, after deleting one word")
    }
}

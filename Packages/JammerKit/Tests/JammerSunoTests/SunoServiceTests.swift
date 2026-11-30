import Foundation
import JammerCore
import Testing
@testable import JammerSuno

/// Suno's tools as Jämmer uses them, against the stand-in (FakeSunoTools.swift): what is sent, what is spent, and the
/// mark every made source carries (docs/plans/SUNO.md, "Paid operations" and "Provenance"). No network.
extension StandInSuno {
@Suite("Suno: making, downloading and marking (a stand-in Suno, no network)", .serialized)
struct SunoServiceTests {
    let oauth = SunoOAuth(resource: FakeSuno.mcp, session: FakeSuno.session)
    /// The accounts, held as the app holds its own: a client only borrows its account.
    let accounts = Held()

    func service(_ change: (inout FakeSuno.State) -> Void = { _ in }) async throws -> SunoService {
        FakeSuno.reset(change)
        let account = SunoAccount(oauth: oauth, credential: try await oauth.signIn(page: "ok", open: browser()), saved: { _ in })
        accounts.add(account)
        var s = SunoService(mcp: await account.client(endpoint: FakeSuno.mcp, session: FakeSuno.session, clientVersion: "0.5.1"), files: FakeSuno.session)
        s.pause = { _ in }
        return s
    }

    func folder() -> URL { FileManager.default.temporaryDirectory.appending(path: "jammer-suno-\(UUID().uuidString)") }

    func calls(_ tool: String) -> [SunoJSON] {
        FakeSuno.asked.compactMap { a in
            guard a.url.path() == "/mcp", let j = try? SunoJSON.parse(a.body), j["params"]?["name"]?.string == tool else { return nil }
            return j["params"]?["arguments"]
        }
    }

    @Test("A song's arguments by the schema: simple or custom mode, never mixed; an instrumental from nothing; the limits before anything is sent")
    func songArguments() throws {
        let simple = try SunoSongRequest(description: " a calm guitar intro ", duration: 30).arguments(idempotencyKey: "k")
        #expect(simple == ["description": "a calm guitar intro", "duration": 30, "idempotency_key": "k"])
        let custom = try SunoSongRequest(lyrics: "la la", style: "folk", title: "T", model: "v6").arguments(idempotencyKey: "k")
        #expect(custom["lyrics"] == "la la" && custom["style"] == "folk" && custom["title"] == "T" && custom["model"] == "v6" && custom["description"] == nil)
        #expect(try SunoSongRequest(instrumental: true).arguments(idempotencyKey: "k")["instrumental"] == true)
        #expect(try SunoSongRequest(description: "x", lyrics: "y", instrumental: true).arguments(idempotencyKey: "k")["lyrics"] == "y")
        #expect(throws: SunoSongRequest.Problem.mixed) { try SunoSongRequest(description: "x", style: "folk").arguments(idempotencyKey: "k") }
        #expect(throws: SunoSongRequest.Problem.mixed) { try SunoSongRequest(description: "x", lyrics: "y").arguments(idempotencyKey: "k") }
        #expect(throws: SunoSongRequest.Problem.nothing) { try SunoSongRequest(style: "folk").arguments(idempotencyKey: "k") }
        #expect(throws: SunoSongRequest.Problem.nothing) { try SunoSongRequest(description: "   ").arguments(idempotencyKey: "k") }
        #expect(throws: SunoSongRequest.Problem.duration) { try SunoSongRequest(description: "x", duration: 10).arguments(idempotencyKey: "k") }
        #expect(throws: SunoSongRequest.Problem.tooLong("description", 3000)) { try SunoSongRequest(description: String(repeating: "a", count: 3001)).arguments(idempotencyKey: "k") }
        #expect(throws: SunoSongRequest.Problem.mixed) { try SunoSoundRequest(description: "rain", key: "H").arguments(idempotencyKey: "k") }
        #expect(try SunoSoundRequest(description: "rain", loop: true, tempo: 90, key: "Am").arguments(idempotencyKey: "k") ==
                ["description": "rain", "loop": true, "tempo": 90, "key": "Am", "idempotency_key": "k"])
    }

    @Test("The account and the library, read as Suno answers them; nothing spent")
    func reads() async throws {
        let s = try await service()
        let u = try await s.usage()
        #expect(u == SunoUsage(plan: "Premier Plan", credits: 9_780, downloads: 45, models: ["v6-mini", "v6", "v6-wild"],
                               features: ["generate.simple", "generate.custom", "audio.download"]))
        _ = try await s.create(SunoSongRequest(description: "an intro", title: "Morning Intro"))
        let all = try await s.library()
        #expect(all.clips.map(\.id) == ["song-a", "song-b"] && all.clips[0].title == "Morning Intro" && all.clips[0].model == "v6" && all.next == nil)
        #expect(try await s.library(query: "evening").clips.isEmpty)
        #expect(calls("library-search").first?["query"] == "evening" && calls("library-list").first?["limit"] == 20)
    }

    @Test("A song made, waited for, downloaded with a credit each, fetched as it came, decoded and marked; the file's address gets no token")
    func makeSong() async throws {
        let s = try await service()
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let steps = Steps()
        let made = try await SunoMaking(service: s).make(.song(SunoSongRequest(description: "a calm guitar intro", title: "Jammer probe intro")),
                                                         spendDownloads: true, sampleRate: 48_000, folder: dir, progress: { steps.add($0) })
        #expect(made.sources.count == 2 && made.failed.isEmpty)
        #expect(made.before?.credits == 9_780 && made.after?.credits == 9_770 && made.before?.downloads == 45 && made.after?.downloads == 43)
        // Asked without confirm first, then with it, for each clip.
        #expect(calls("audio-download").map { $0["confirm"]?.bool ?? false } == [false, true, false, true])
        #expect(calls("audio-download").allSatisfy { $0["format"] == "wav" })
        #expect(calls("audio-wait").count == 2 && calls("audio-wait").first?["until"] == "complete")
        #expect(calls("audio-create").first?["idempotency_key"]?.string?.isEmpty == false)
        let fetched = FakeSuno.asked.filter { $0.url.host() == "files.suno.test" }
        #expect(fetched.count == 2 && fetched.allSatisfy { $0.headers["authorization"] == nil })
        for (src, id) in zip(made.sources, ["song-a", "song-b"]) {
            let m = try #require(src.madeMusic)
            #expect(m.provider == "Suno" && m.clipID == id && m.title == "Jammer probe intro" && m.kind == "song" && m.model == "v6")
            #expect(m.plan == "Premier Plan" && m.commercial == true && m.remix == false && m.allowsCommercialUse == true)
            #expect(m.fileComment == "made with suno; created=2026-11-29T21:08:45Z; id=\(id)" && m.downloaded != nil && m.made != nil)
            #expect(src.name == "Suno: Jammer probe intro" && FileManager.default.fileExists(atPath: src.path))
            // Suno's file, kept as it came: its comment is there.
            #expect(try AudioFileReader.info(at: URL(fileURLWithPath: src.path)).comment == m.fileComment)
        }
        #expect(steps.list.first == .starting && steps.list.contains(.downloading(2, of: 2)) && steps.list.last == .decoding)
    }

    @Test("For another app nothing is decoded: Suno's files as they came, each with its mark and Suno's comment, in the clips' order")
    func keptAsSent() async throws {
        let s = try await service()
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let made = try await SunoMaking(service: s).make(.song(SunoSongRequest(description: "a calm guitar intro", title: "For Flimmer")),
                                                         spendDownloads: true, sampleRate: nil, folder: dir)
        #expect(made.sources.isEmpty && made.failed.isEmpty)
        #expect(made.files.count == 2 && made.marks.map(\.clipID) == made.clips.map(\.id) && made.clips.map(\.id) == ["song-a", "song-b"])
        for (file, mark) in zip(made.files, made.marks) {
            #expect(file.pathExtension == "wav" && file.path.hasPrefix(dir.path))
            #expect(try AudioFileReader.info(at: file).comment == mark.fileComment && mark.fileComment?.contains("made with suno") == true)
            #expect(mark.plan == "Premier Plan" && mark.allowsCommercialUse == true && mark.kind == "song")
        }
        #expect(SunoMaking.name(made.clips[0]) == "Suno: For Flimmer")
    }

    @Test("A song continued from a point in it, and covered in a new style: Suno's own song again, marked as an extension or a cover of it, and asked for as the schemas say")
    func extendAndCover() async throws {
        let s = try await service()
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try await SunoMaking(service: s).make(.song(SunoSongRequest(description: "an intro", title: "Old Song")), keep: 1, spendDownloads: true, sampleRate: 48_000, folder: dir)
        let ext = try await SunoMaking(service: s).make(.extend(SunoExtendRequest(source: "song-a", continueAt: 1.234, lyrics: "and on it goes")), keep: 1,
                                                        spendDownloads: true, sampleRate: 48_000, folder: dir)
        #expect(ext.sources.count == 1 && ext.sources[0].madeMusic?.kind == "extension" && ext.sources[0].madeMusic?.remix == false)
        #expect(ext.sources[0].madeMusic?.title == "Old Song", "an extension takes its source's title")
        let cover = try await SunoMaking(service: s).make(.cover(SunoCoverRequest(source: "song-a", style: "solo piano")), keep: 1,
                                                          spendDownloads: true, sampleRate: 48_000, folder: dir)
        #expect(cover.sources.first?.madeMusic?.kind == "cover")
        let asked = FakeSuno.with { $0.remade }
        #expect(asked.count == 2 && asked[0]["id"] == "song-a" && asked[0]["continue_at"]?.double == 1.23 && asked[0]["lyrics"] == "and on it goes")
        #expect(asked[1]["style"] == "solo piano" && asked[1]["continue_at"] == nil && asked[1]["idempotency_key"]?.string?.isEmpty == false)
        // What Suno would refuse is refused before anything is sent.
        #expect(throws: SunoSongRequest.Problem.continueAt) { try SunoExtendRequest(source: "song-a", continueAt: 0.2).arguments(idempotencyKey: "k") }
        #expect(throws: SunoSongRequest.Problem.nothing) { try SunoCoverRequest(source: "song-a").arguments(idempotencyKey: "k") }
        #expect(throws: SunoSongRequest.Problem.duration) { try SunoCoverRequest(source: "song-a", style: "x", duration: 400).arguments(idempotencyKey: "k") }
        #expect(try SunoExtendRequest(source: "song-a", continueAt: 2, instrumental: false).arguments(idempotencyKey: "k")["instrumental"] == .bool(false))
        // A source Suno doesn't know: its refusal, with its reason.
        do {
            _ = try await SunoMaking(service: s).make(.cover(SunoCoverRequest(source: "nope", style: "x")), spendDownloads: true, sampleRate: 48_000, folder: dir)
            Issue.record("covered")
        } catch let SunoError.tool(_, reason) { #expect(reason == "invalid_asset") }
    }

    @Test("A clip from Suno in the document names its song and where it lies in it; a clip of other sound names none")
    func sourceClip() throws {
        let info = AudioFileInfo(container: .wav, sampleFormat: .float32, bigEndian: false, channels: 2, sampleRate: 48_000,
                                 channelMask: nil, dataOffset: 0, frames: 48_000 * 60, chunks: [], bext: nil, ixml: nil, markers: [])
        var suno = SourceRef(name: "Suno: Old Song", path: "/dev/null", info: info)
        suno.madeMusic = MadeMusic(provider: "Suno", clipID: "song-a", title: "Old Song", kind: "song")
        var p = Project(source: SourceRef(name: "Voice", path: "/dev/null", info: info))
        let t = p.addTrack(source: suno, name: suno.name, start: 96_000)
        let ti = try #require(p.tracks.firstIndex { $0.id == t.id })
        // Trimmed: the clip plays the song from 10 s to 40 s, from 2 s on the timeline.
        p.tracks[ti].clips[0].sourceStart = 480_000
        p.tracks[ti].clips[0].length = 1_440_000
        let found = try #require(SunoSourceClip.find(p.tracks[ti].clips[0].id, in: p))
        #expect(found.song == "song-a" && found.inSong == 10...40 && found.start == 96_000 && found.end == 96_000 + 1_440_000)
        #expect(SunoSourceClip.find(p.tracks[0].clips[0].id, in: p) == nil && SunoSourceClip.find(UUID(), in: p) == nil)
        // The window's choice: the only clip from Suno wherever the playhead is; with two, the one under the playhead,
        // the current track's first; none under it, no way to tell.
        #expect(SunoSourceClip.pick(in: p, playhead: 0, currentTrack: nil)?.clip == p.tracks[ti].clips[0].id)
        let t2 = p.addTrack(source: suno, name: "Suno: Old Song 2", start: 0)
        let t2i = try #require(p.tracks.firstIndex { $0.id == t2.id })
        #expect(SunoSourceClip.pick(in: p, playhead: 48_000, currentTrack: nil)?.clip == p.tracks[t2i].clips[0].id)
        #expect(SunoSourceClip.pick(in: p, playhead: 200_000, currentTrack: t.id)?.clip == p.tracks[ti].clips[0].id)
        #expect(SunoSourceClip.pick(in: p, playhead: 200_000, currentTrack: t2.id)?.clip == p.tracks[t2i].clips[0].id)
        #expect(SunoSourceClip.pick(in: p, playhead: 48_000 * 61, currentTrack: nil) == nil)
    }

    @Test("A song transcribed to MIDI: started, asked again until done, charged once, the file fetched as MIDI; below Premier, Suno's refusal")
    func midi() async throws {
        var s = try await service()
        s.pause = { _ in }
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try await s.create(SunoSongRequest(description: "an intro", title: "Old Song"))
        let before = try await s.usage().credits
        let m = try await s.midi("song-a")
        #expect(m.instruments.map(\.name) == ["Piano", "Bass"] && m.instruments.map(\.notes) == [412, 96])
        let charged = try await s.usage().credits
        #expect(calls("audio-midi").count == 2 && charged == before.map { $0 - 10 })
        let file = try await s.fetchMIDI(m, clip: try await s.clip("song-a"), into: dir)
        let head = try Data(contentsOf: file).prefix(4)
        #expect(file.lastPathComponent == "suno-Old-Song-songa.mid" && head == Data("MThd".utf8))
        // Asked again: served again, not charged again.
        _ = try await s.midi("song-a")
        let again = try await s.usage().credits
        #expect(again == before.map { $0 - 10 })
        let basic = try await service { $0.plan = "Pro Plan" }
        do { _ = try await basic.midi("song-a"); Issue.record("transcribed") } catch let SunoError.tool(_, reason) { #expect(reason == "plan_required") }
    }

    @Test("Suno's stems: the split waited for, the first take's parts downloaded and named, marked as stems, placed all playing; charged once")
    func stems() async throws {
        let s = try await service()
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try await s.create(SunoSongRequest(description: "an intro", title: "Old Song"))
        let before = try await s.usage()
        let made = try await SunoMaking(service: s).make(.stems(song: "song-a", mode: .two), spendDownloads: true, sampleRate: 48_000, folder: dir)
        #expect(made.sources.map(\.name) == ["Suno: Old Song – Vocals", "Suno: Old Song – Instrumental"], "\(made.sources.map(\.name))")
        #expect(made.sources.allSatisfy { $0.madeMusic?.kind == "stem" } && made.failed.isEmpty)
        #expect(calls("audio-stems-create").first?["mode"] == "two" && calls("audio-stems-create").first?["idempotency_key"]?.string?.isEmpty == false)
        let after = try await s.usage()
        #expect(after.credits == before.credits.map { $0 - 10 } && after.downloads == before.downloads.map { $0 - 2 }, "\(before) → \(after)")
        var p = Project(sampleRate: 48_000, channels: 2)
        let tracks = SunoMaking.place(made.sources, in: &p, at: 48_000)
        #expect(tracks.count == 2 && p.tracks.filter { tracks.contains($0.id) }.allSatisfy { !$0.isMuted }, "stems add up to the song: all play")
        let twelve = try await SunoMaking(service: s).make(.stems(song: "song-b", mode: .twelve), spendDownloads: false, sampleRate: 48_000, folder: dir)
        #expect(twelve.failed.count == 12 && twelve.sources.isEmpty, "without leave for download credits, nothing is downloaded and every stem is named")
    }

    @Test("A song's analysis: asked again while processing, free; its sections inside the clip become markers and its tempo the tempo map, on the first downbeat in the clip")
    func analysis() async throws {
        let s = try await service()
        _ = try await s.create(SunoSongRequest(description: "an intro", title: "Old Song"))
        let before = try await s.usage()
        let a = try await s.analysis("song-a")
        #expect(a.status == "complete" && a.bpm == 120 && a.meter == Meter(4, 4) && a.key == "A minor" && a.beats.count == 120)
        #expect(a.sections.map(\.label) == ["Intro", "Chorus", "Verse"] && a.terms == ["female vocal", "synth"] && a.labels == ["pop"])
        let after = try await s.usage()
        #expect(calls("audio-analysis").count == 2 && after.credits == before.credits && after.downloads == before.downloads, "free")
        // A clip that plays the song from 4 s to 28 s, from 2 s on the timeline.
        let info = AudioFileInfo(container: .wav, sampleFormat: .float32, bigEndian: false, channels: 2, sampleRate: 48_000,
                                 channelMask: nil, dataOffset: 0, frames: 48_000 * 40, chunks: [], bext: nil, ixml: nil, markers: [])
        let p = Project(source: SourceRef(name: "Voice", path: "/dev/null", info: info))
        let clip = SunoSourceClip(clip: UUID(), song: "song-a", inSong: 4...28, start: 96_000, end: 96_000 + 48_000 * 24)
        let (q, done) = try a.applied(to: p, clip: clip)
        #expect(done.markers == 2 && done.tempo)
        #expect(q.markers.map(\.name) == ["Chorus", "Verse"])
        #expect(q.markers.map(\.position) == [48_000 * 6, 48_000 * 22] && q.markers.map(\.length) == [48_000 * 16, 48_000 * 4], "the Verse cut at the clip's end")
        // Downbeats at 0.75 + 2k s in the song: the first in the clip is 4.75 s, 2.75 s on the timeline.
        #expect(q.tempo.change(at: 48_000 * 10).bpm == 120 && q.tempo.meter(at: 48_000 * 10) == Meter(4, 4))
        // Bars of 2 s: the bar lines at 0.75 + 2k s on the timeline, the first downbeat in the clip (2.75 s) among them.
        #expect(q.tempo.changes.last?.position == 36_000 && q.tempo.changes.first?.meter == Meter(1, 4), "\(q.tempo.changes)")
        let (r, none) = try a.applied(to: p, clip: clip, tempo: false, sections: false)
        #expect(none == SunoAnalysis.Applied() && r == p)
        // The same answer in another likely shape: the beats a list at the top, the meter a number, a section with an end.
        let other = SunoAnalysis(["status": "complete", "bpm": 90, "time_signature": 3, "key": "D",
                                  "beats": [["time": 1.0, "bar_position": 1], ["time": 1.66]],
                                  "sections": [["name": "Bridge", "start": 2, "end": 5]]])
        #expect(other.bpm == 90 && other.meter == Meter(3, 4) && other.beats.map(\.time) == [1.0, 1.66] && other.sections.first?.duration == 3)
    }

    @Test("Without leave to spend download credits nothing is downloaded and both are named; keep 1 downloads one; a failed clip is named")
    func downloadsAsked() async throws {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        var s = try await service()
        var made = try await SunoMaking(service: s).make(.song(SunoSongRequest(instrumental: true)), spendDownloads: false, sampleRate: 48_000, folder: dir)
        #expect(made.sources.isEmpty && made.failed.map(\.id) == ["song-a", "song-b"] && made.after?.downloads == 45)
        #expect(calls("audio-download").allSatisfy { $0["confirm"] == nil })
        s = try await service()
        made = try await SunoMaking(service: s).make(.song(SunoSongRequest(instrumental: true)), keep: 1, spendDownloads: true, sampleRate: 48_000, folder: dir)
        #expect(made.sources.map { $0.madeMusic?.clipID } == ["song-a"] && made.after?.downloads == 44)
        s = try await service { $0.failNext = "The song couldn't be made" }
        made = try await SunoMaking(service: s).make(.song(SunoSongRequest(instrumental: true)), spendDownloads: true, sampleRate: 48_000, folder: dir)
        #expect(made.sources.count == 1 && made.failed.map(\.id) == ["song-b"] && made.failed.first?.error == "The song couldn't be made")
    }

    @Test("Suno's rate limit is waited out, longer each time; one that outlasts the patience names each clip with Suno's words, the next is still tried, and each stays in the library")
    func rateLimited() async throws {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pauses = Pauses()
        var s = try await service { $0.rateLimited = 3 }
        s.pause = { pauses.add($0) }
        var made = try await SunoMaking(service: s).make(.song(SunoSongRequest(instrumental: true)), spendDownloads: true, sampleRate: 48_000, folder: dir)
        #expect(made.sources.count == 2 && made.failed.isEmpty)
        #expect(pauses.list.filter { $0 >= .seconds(5) } == [.seconds(5), .seconds(10), .seconds(20)])
        // A limit that doesn't end within the patience: each clip named, with Suno's words (the second still tried).
        s = try await service { $0.rateLimited = 1_000 }
        s.pause = { _ in }
        s.patience = .seconds(1)
        made = try await SunoMaking(service: s).make(.song(SunoSongRequest(instrumental: true)), spendDownloads: true, sampleRate: 48_000, folder: dir)
        #expect(made.sources.isEmpty && made.failed.map(\.id) == ["song-a", "song-b"])
        #expect(made.notDownloaded["song-a"]?.contains("too many downloads") == true && made.notDownloaded["song-b"] != nil)
        FakeSuno.with { $0.rateLimited = 0 }
        let again = try await SunoMaking(service: s).make(.library(["song-a"]), spendDownloads: true, sampleRate: 48_000, folder: dir)
        #expect(again.sources.first?.madeMusic?.clipID == "song-a", "what wasn't downloaded is still in the library")
    }

    @Test("A download Suno is still making is waited out; a song from the library costs no credits and is marked as taken from it")
    func libraryAndProcessing() async throws {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = try await service { $0.processingFirst = true }
        _ = try await s.create(SunoSongRequest(description: "an intro", title: "Old Song"))
        let before = try await s.usage()
        let made = try await SunoMaking(service: s).make(.library(["song-b"]), spendDownloads: true, sampleRate: 44_100, folder: dir)
        #expect(made.sources.count == 1 && made.after?.credits == before.credits && made.after?.downloads == before.downloads.map { $0 - 1 })
        let src = try #require(made.sources.first)
        #expect(src.madeMusic?.kind == "library" && src.madeMusic?.remix == nil && src.madeMusic?.clipID == "song-b")
        // At another rate the source is a decoded copy; Suno's file is where it came from.
        #expect(src.info.sampleRate == 44_100 && src.originalPath?.hasSuffix(".wav") == true && src.originalPath != src.path)
        #expect(calls("audio-download").count == 3, "processing, requires_credit, then confirmed")
        await #expect(throws: SunoError.self) { try await SunoMaking(service: s).make(.library([]), spendDownloads: true, sampleRate: 48_000, folder: dir) }
    }

    @Test("Sounds below Pro: Suno's refusal with its reason, and nothing written")
    func soundsRefused() async throws {
        let s = try await service { $0.plan = "Basic Plan" }
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            _ = try await SunoMaking(service: s).make(.sounds(SunoSoundRequest(description: "rain")), spendDownloads: true, sampleRate: 48_000, folder: dir)
            Issue.record("made")
        } catch let SunoError.tool(_, reason) { #expect(reason == "plan_required") }
        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }

    @Test("Placed: a track each from at, all but the first muted, in one value change; the mark follows a render of the track")
    func placing() async throws {
        let s = try await service()
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let made = try await SunoMaking(service: s).make(.sounds(SunoSoundRequest(description: "rain on a tin roof")), spendDownloads: true, sampleRate: 48_000, folder: dir)
        var p = Project(sampleRate: 48_000, channels: 2)
        let before = p
        let ids = SunoMaking.place(made.sources, in: &p, at: 24_000)
        #expect(ids.count == 2 && p.tracks.count == before.tracks.count + 2)
        let tracks = p.tracks.filter { ids.contains($0.id) }
        #expect(tracks.map(\.isMuted) == [false, true] && tracks.allSatisfy { $0.clips.first?.start == 24_000 })
        #expect(p.madeMusic(in: 0..<p.length).map(\.clipID) == ["clip-a", "clip-b"] && p.usesMadeMusic)
        // A render of the first track (a repair, a bounce) takes its mark.
        var plain = made.sources[0].info
        plain.comment = nil
        let rendered = SourceRef(name: "rain (denoise)", path: dir.appending(path: "r.wav").path, info: plain)
        #expect(rendered.madeMusic == nil)
        var after = p
        after.sources.append(rendered)
        let ti = after.tracks.firstIndex { $0.id == ids[0] }!
        after.tracks[ti].clips[0].sourceID = rendered.id
        after.inheritSyntheticMarks(from: p)
        #expect(after.source(rendered.id)?.madeMusic?.clipID == "clip-a")
    }

    @Test("Suno's own comment marks a file opened from disk; the plans' commercial use by the terms as read; a remix never")
    func marks() {
        let m = MadeMusic.fromComment("made with suno; created=2026-11-29T21:08:45Z; id=b8b4ca33-6d4a-423e-ac99-6c1862a9c097")
        #expect(m?.clipID == "b8b4ca33-6d4a-423e-ac99-6c1862a9c097" && m?.made == ISO8601DateFormatter().date(from: "2026-11-29T21:08:45Z"))
        #expect(m?.plan == nil && m?.allowsCommercialUse == nil && m?.kind == "file")
        #expect(MadeMusic.fromComment("Recorded in the kitchen.") == nil && MadeMusic.fromComment("made with suno; created=x") == nil)
        #expect(MadeMusic.commercial(plan: "Premier Plan") == true && MadeMusic.commercial(plan: "Pro Plan") == true && MadeMusic.commercial(plan: "Platinum") == true)
        #expect(MadeMusic.commercial(plan: "Free Plan") == false && MadeMusic.commercial(plan: "Basic Plan") == false)
        #expect(MadeMusic.commercial(plan: "Enterprise") == nil && MadeMusic.commercial(plan: nil) == nil && MadeMusic.commercial(plan: "Professional") == nil)
        var r = MadeMusic(provider: "Suno", clipID: "x", title: "", kind: "song", plan: "Pro Plan", commercial: true, remix: true)
        #expect(r.allowsCommercialUse == false)
        r.remix = false
        #expect(r.allowsCommercialUse == true)
        r.commercial = false
        #expect(r.allowsCommercialUse == false)
    }
}
}

final class Steps: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [SunoMaking.Step] = []
    func add(_ s: SunoMaking.Step) { lock.withLock { all.append(s) } }
    var list: [SunoMaking.Step] { lock.withLock { all } }
}

final class Held: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [SunoAccount] = []
    func add(_ a: SunoAccount) { lock.withLock { all.append(a) } }
}

final class Pauses: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Duration] = []
    func add(_ d: Duration) { lock.withLock { all.append(d) } }
    var list: [Duration] { lock.withLock { all } }
}

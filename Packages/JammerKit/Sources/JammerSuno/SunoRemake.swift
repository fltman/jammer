import Foundation
import JammerCore

/// A song continued from a point in it (`audio-extensions-create`, its schema read 2026-11-30): the new clips hold only
/// the continuation, from `continueAt` seconds into the source's own audio. The source is a finished Suno song: one
/// in the user's library, or the one a clip from Suno in the document came from (its mark names it).
public struct SunoExtendRequest: Sendable, Equatable {
    public var source: String
    /// Seconds into the source, 0.4 or more.
    public var continueAt: Double
    public var lyrics: String?
    public var style: String?
    public var title: String?
    /// nil: as the source (a song with vocals keeps singing).
    public var instrumental: Bool?
    /// 15–360 s: a target, not a promise.
    public var duration: Int?

    public init(source: String, continueAt: Double, lyrics: String? = nil, style: String? = nil, title: String? = nil,
                instrumental: Bool? = nil, duration: Int? = nil) {
        self.source = source; self.continueAt = continueAt; self.lyrics = lyrics; self.style = style; self.title = title
        self.instrumental = instrumental; self.duration = duration
    }

    public func arguments(idempotencyKey: String) throws(SunoSongRequest.Problem) -> [String: SunoJSON] {
        guard let id = SunoSongRequest.clean(source), id.count <= 128 else { throw .nothing }
        guard continueAt.isFinite, continueAt >= 0.4 else { throw .continueAt }
        var a: [String: SunoJSON] = ["id": .string(id), "continue_at": .number((continueAt * 100).rounded() / 100),
                                     "idempotency_key": .string(idempotencyKey)]
        try SunoRemake.common(&a, lyrics: lyrics, style: style, title: title, duration: duration)
        if let instrumental { a["instrumental"] = .bool(instrumental) }
        return a
    }
}

/// A song covered in a new style (`audio-covers-create`, its schema read 2026-11-30). The source's lyrics are not
/// carried over: without `lyrics` the cover is instrumental.
public struct SunoCoverRequest: Sendable, Equatable {
    public var source: String
    public var style: String?
    public var lyrics: String?
    public var title: String?
    public var duration: Int?

    public init(source: String, style: String? = nil, lyrics: String? = nil, title: String? = nil, duration: Int? = nil) {
        self.source = source; self.style = style; self.lyrics = lyrics; self.title = title; self.duration = duration
    }

    public func arguments(idempotencyKey: String) throws(SunoSongRequest.Problem) -> [String: SunoJSON] {
        guard let id = SunoSongRequest.clean(source), id.count <= 128 else { throw .nothing }
        // A cover with neither a new style nor words is the same song again: nothing to ask Suno to pay for.
        guard SunoSongRequest.clean(style) != nil || SunoSongRequest.clean(lyrics) != nil else { throw .nothing }
        var a: [String: SunoJSON] = ["id": .string(id), "idempotency_key": .string(idempotencyKey)]
        try SunoRemake.common(&a, lyrics: lyrics, style: style, title: title, duration: duration)
        return a
    }
}

enum SunoRemake {
    /// `lyrics` ≤ 5000, `style` ≤ 1000, `title` ≤ 256, `duration` 15–360, as both schemas say.
    static func common(_ a: inout [String: SunoJSON], lyrics: String?, style: String?, title: String?, duration: Int?) throws(SunoSongRequest.Problem) {
        for (name, value, limit) in [("lyrics", lyrics, 5000), ("style", style, 1000), ("title", title, 256)] {
            guard let v = SunoSongRequest.clean(value) else { continue }
            guard v.count <= limit else { throw .tooLong(name, limit) }
            a[name] = .string(v)
        }
        if let duration { guard (15...360).contains(duration) else { throw .duration }; a["duration"] = .number(Double(duration)) }
    }
}

extension SunoService {
    /// Continues a song; answers the new clips' ids (one continuation per id).
    public func extend(_ r: SunoExtendRequest, idempotencyKey: String = UUID().uuidString) async throws -> [String] {
        try ids(try await json("audio-extensions-create", try r.arguments(idempotencyKey: idempotencyKey)))
    }

    /// Covers a song in a new style; answers the new clips' ids.
    public func cover(_ r: SunoCoverRequest, idempotencyKey: String = UUID().uuidString) async throws -> [String] {
        try ids(try await json("audio-covers-create", try r.arguments(idempotencyKey: idempotencyKey)))
    }
}

/// A clip in the document whose sound came from Suno, as an extension or a cover needs it: the song its mark names,
/// where the clip lies in that song, and where on the timeline.
public struct SunoSourceClip: Sendable, Equatable {
    public var clip: UUID
    public var song: String
    /// Where the clip starts and ends in the song, in seconds.
    public var inSong: ClosedRange<Double>
    /// Where it starts and ends on the timeline.
    public var start: Frame
    public var end: Frame

    /// nil when there is no such clip, or its sound didn't come from Suno.
    public static func find(_ clipID: UUID, in p: Project) -> SunoSourceClip? {
        for t in p.tracks {
            guard let c = t.clips.first(where: { $0.id == clipID }) else { continue }
            guard let src = p.source(c.sourceID), let m = src.madeMusic, m.provider == "Suno", !m.clipID.isEmpty else { return nil }
            let rate = src.info.sampleRate > 0 ? src.info.sampleRate : p.sampleRate
            let from = Double(c.sourceStart) / rate
            return SunoSourceClip(clip: c.id, song: m.clipID, inSong: from...(from + Double(c.length) / rate), start: c.start, end: c.end)
        }
        return nil
    }

    /// The clip from Suno a window command means: the one under the playhead on the current track, else one under
    /// the playhead on any track (the top one), else the document's only clip from Suno. nil: none, or no way to tell.
    public static func pick(in p: Project, playhead: Frame, currentTrack: UUID?) -> SunoSourceClip? {
        let all = p.tracks.flatMap { t in t.clips.compactMap { c in find(c.id, in: p).map { (t.id, $0) } } }
        let under = all.filter { $0.1.start <= playhead && playhead < $0.1.end }
        if let c = under.first(where: { $0.0 == currentTrack }) ?? under.first { return c.1 }
        return all.count == 1 ? all[0].1 : nil
    }
}

/// What `audio-midi` answered (its schema read 2026-11-30): a song transcribed into a multi-track MIDI file, at
/// suno.com's Studio price (10 credits, none for a stem from Suno's Get Stems; a song already transcribed is served
/// again for free), on Premier only.
public struct SunoMIDI: Sendable, Equatable {
    public var url: URL
    /// Each track's name and how many notes it has.
    public var instruments: [(name: String, notes: Int)]

    public static func == (a: SunoMIDI, b: SunoMIDI) -> Bool {
        a.url == b.url && a.instruments.map(\.name) == b.instruments.map(\.name) && a.instruments.map(\.notes) == b.instruments.map(\.notes)
    }
}

extension SunoService {
    /// Transcribes a song to MIDI: the first call starts it and answers `processing`; called again with the same id until
    /// `ok`, up to `patience`. `failed` (nothing charged) throws with Suno's words.
    public func midi(_ id: String) async throws -> SunoMIDI {
        let started = ContinuousClock.now
        while true {
            try Task.checkCancellation()
            let j = try await json("audio-midi", ["id": .string(id)])
            switch j["status"]?.string {
            case "ok":
                guard let s = j["url"]?.string, let url = URL(string: s), url.scheme == "https" else { throw SunoError.badAnswer("audio-midi gave no https address") }
                let tracks: [(name: String, notes: Int)] = (j["instruments"]?.array ?? []).compactMap { i in
                    guard let name = i["name"]?.string ?? i["instrument"]?.string else { return nil }
                    return (name, i["notes"]?.int ?? i["note_count"]?.int ?? 0)
                }
                return SunoMIDI(url: url, instruments: tracks)
            case "processing":
                if ContinuousClock.now - started > patience { throw SunoError.badAnswer("Suno hadn't finished the MIDI after \(patience)") }
                try await pause(.seconds(3))
            case "failed":
                throw SunoError.tool(j["error"]?.string ?? j["message"]?.string ?? "Suno couldn't transcribe the song to MIDI; nothing was charged.", reason: "failed")
            default:
                throw SunoError.badAnswer("audio-midi answered \(j["status"]?.string ?? "nothing")")
            }
        }
    }

    /// The MIDI file at the signed address, into `folder`, named after the song: "Old-Song-songa.mid".
    public func fetchMIDI(_ midi: SunoMIDI, clip: SunoClip, into folder: URL) async throws -> URL {
        guard midi.url.scheme == "https" else { throw SunoError.badAnswer("not an https address") }
        var r = URLRequest(url: midi.url)
        r.timeoutInterval = 120
        let (temp, response) = try await files.download(for: r)
        defer { try? FileManager.default.removeItem(at: temp) }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw SunoError.http((response as? HTTPURLResponse)?.statusCode ?? 0, "the MIDI file couldn't be fetched")
        }
        // A MIDI file starts with "MThd": anything else is not what was asked for.
        guard (try? FileHandle(forReadingFrom: temp).read(upToCount: 4)) == Data("MThd".utf8) else { throw SunoError.badAnswer("the file Suno sent isn't MIDI") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let dest = folder.appending(path: "suno-\(Self.fileName(clip)).mid")
        if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
        try FileManager.default.moveItem(at: temp, to: dest)
        return dest
    }
}

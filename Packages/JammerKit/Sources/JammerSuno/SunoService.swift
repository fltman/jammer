import Foundation
import JammerCore

/// The plan, balance and grants an account has (`account-usage`). The credits are information, never a price: what
/// an action costs depends on the plan and isn't published (docs/plans/SUNO.md, "Price").
public struct SunoUsage: Sendable, Equatable {
    public var plan: String?
    public var credits: Int?
    public var downloads: Int?
    public var models: [String]
    public var features: Set<String>

    public init(plan: String? = nil, credits: Int? = nil, downloads: Int? = nil, models: [String] = [], features: Set<String> = []) {
        self.plan = plan; self.credits = credits; self.downloads = downloads; self.models = models; self.features = features
    }

    /// Read from `account-usage`'s answer, as it came on 2026-11-29: `suno_account.plan.name`,
    /// `suno_account.credits_remaining`, `suno_account.download_credits_remaining`, `allowed_models`, `features`.
    public init(_ j: SunoJSON) {
        let a = j["suno_account"]
        plan = a?["plan"]?["name"]?.string ?? a?["plan"]?.string
        credits = a?["credits_remaining"]?.int
        downloads = a?["download_credits_remaining"]?.int
        models = j["allowed_models"]?.array?.compactMap(\.string) ?? []
        features = Set(j["features"]?.array?.compactMap(\.string) ?? [])
    }
}

/// A clip as `audio-wait`, `audio-retrieve` and the library show it.
public struct SunoClip: Sendable, Equatable {
    public var id: String
    public var title: String
    /// submitted, queued, streaming, complete or error.
    public var status: String
    public var duration: Double?
    public var style: String?
    public var model: String?
    /// generate, upload, cover, extension…: what Suno says made it.
    public var type: String?
    public var created: Date?
    public var error: String?

    public var isDone: Bool { status == "complete" || status == "error" || error != nil }

    public init(id: String, title: String = "", status: String = "complete", duration: Double? = nil, style: String? = nil,
                model: String? = nil, type: String? = nil, created: Date? = nil, error: String? = nil) {
        self.id = id; self.title = title; self.status = status; self.duration = duration; self.style = style
        self.model = model; self.type = type; self.created = created; self.error = error
    }

    public init?(_ j: SunoJSON) {
        guard let id = j["id"]?.string, !id.isEmpty else { return nil }
        let m = j["metadata"]
        let e = j["error"]
        self.init(id: id, title: j["title"]?.string ?? "", status: j["status"]?.string ?? (e?.isNull == false ? "error" : "unknown"),
                  duration: m?["duration"]?.double, style: m?["style"]?.string, model: m?["model"]?.string, type: m?["type"]?.string,
                  created: j["created_at"]?.string.flatMap(SunoService.date),
                  error: e.flatMap { $0.isNull ? nil : ($0.string ?? $0["message"]?.string ?? "error") })
    }
}

/// What a song is to be made from (`audio-create`): simple mode (a description; Suno writes the lyrics and style) or
/// custom mode (lyrics, usually with a style), or an instrumental from a style alone. The modes don't mix: Suno
/// answers 400, so `arguments` refuses that before anything is sent.
public struct SunoSongRequest: Sendable, Equatable {
    public var description: String?
    public var lyrics: String?
    public var style: String?
    public var title: String?
    public var instrumental: Bool
    /// 15–360 s: a target, not a promise.
    public var duration: Int?
    public var model: String?

    public init(description: String? = nil, lyrics: String? = nil, style: String? = nil, title: String? = nil,
                instrumental: Bool = false, duration: Int? = nil, model: String? = nil) {
        self.description = description; self.lyrics = lyrics; self.style = style; self.title = title
        self.instrumental = instrumental; self.duration = duration; self.model = model
    }

    public enum Problem: Error, Equatable, Sendable {
        case nothing, mixed, tooLong(String, Int), duration
        /// An extension's point in the song: 0.4 s or more.
        case continueAt
    }

    static func clean(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    /// The tool's arguments, by its schema (read 2026-11-29): `description` ≤ 3000, `lyrics` ≤ 5000, `style` ≤ 1000,
    /// `title` ≤ 256, `duration` 15–360; `description` takes no `style`, and no `lyrics` unless instrumental.
    public func arguments(idempotencyKey: String) throws(Problem) -> [String: SunoJSON] {
        let d = Self.clean(description), l = Self.clean(lyrics), s = Self.clean(style), t = Self.clean(title)
        // "With `instrumental: true`, `lyrics` and `description` may both be omitted"; otherwise one of them is needed.
        if d == nil && l == nil && !instrumental { throw .nothing }
        if d != nil && (s != nil || (l != nil && !instrumental)) { throw .mixed }
        for (name, value, limit) in [("description", d, 3000), ("lyrics", l, 5000), ("style", s, 1000), ("title", t, 256)] {
            if let value, value.count > limit { throw .tooLong(name, limit) }
        }
        if let duration, !(15...360).contains(duration) { throw .duration }
        var a: [String: SunoJSON] = ["idempotency_key": .string(idempotencyKey)]
        if let d { a["description"] = .string(d) }
        if let l { a["lyrics"] = .string(l) }
        if let s { a["style"] = .string(s) }
        if let t { a["title"] = .string(t) }
        if instrumental { a["instrumental"] = true }
        if let duration { a["duration"] = .number(Double(duration)) }
        if let model = Self.clean(model) { a["model"] = .string(model) }
        return a
    }
}

/// A sound effect, one-shot or loop (`sounds-create`): two clips, on Pro and up.
public struct SunoSoundRequest: Sendable, Equatable {
    public var description: String
    public var loop: Bool
    public var tempo: Int?
    public var key: String?
    public var title: String?

    public static let keys = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B",
                              "Cm", "C#m", "Dm", "D#m", "Em", "Fm", "F#m", "Gm", "G#m", "Am", "A#m", "Bm"]

    public init(description: String, loop: Bool = false, tempo: Int? = nil, key: String? = nil, title: String? = nil) {
        self.description = description; self.loop = loop; self.tempo = tempo; self.key = key; self.title = title
    }

    public func arguments(idempotencyKey: String) throws(SunoSongRequest.Problem) -> [String: SunoJSON] {
        guard let d = SunoSongRequest.clean(description) else { throw .nothing }
        guard d.count <= 500 else { throw .tooLong("description", 500) }
        var a: [String: SunoJSON] = ["description": .string(d), "idempotency_key": .string(idempotencyKey)]
        if loop { a["loop"] = true }
        if let tempo { guard (1...300).contains(tempo) else { throw .tooLong("tempo", 300) }; a["tempo"] = .number(Double(tempo)) }
        if let key { guard Self.keys.contains(key) else { throw .mixed }; a["key"] = .string(key) }
        if let t = SunoSongRequest.clean(title) { guard t.count <= 256 else { throw .tooLong("title", 256) }; a["title"] = .string(t) }
        return a
    }
}

/// What `audio-download` answered.
public enum SunoDownload: Sendable, Equatable {
    /// The file, at a signed address that lasts about an hour.
    case ready(URL, expires: Date?)
    /// The download would spend one of the account's download credits; `remaining` is how many it has.
    case needsCredit(remaining: Int?)
    /// Suno is still making the file.
    case processing
}

/// Suno's tools as Jämmer uses them, over an `MCPClient`. Nothing here asks the user: the window and the agent API
/// ask before they call `create`, `sounds` or a confirmed `download` (SIBLINGS, "Okänt pris"). Nothing deletes.
public struct SunoService: Sendable {
    public let mcp: MCPClient
    /// For the file at the address `audio-download` gives (no Authorization header goes with it: the address is signed).
    let files: URLSession
    /// How long to keep calling `audio-wait` and `audio-download` while Suno is still making something.
    public var patience: Duration = .seconds(15 * 60)
    /// The pause between those calls (a test passes one that doesn't wait).
    public var pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    /// The terms as read, kept with what Jämmer says about a song's use.
    public static let termsRead = "Suno Terms of Service, revised 2026-08-10, effective 2026-09-03 (read 2026-11-29)"

    public init(mcp: MCPClient, files: URLSession? = nil) {
        self.mcp = mcp
        self.files = files ?? URLSession(configuration: LocalSession.configuration)
    }

    // MARK: Free

    public func usage() async throws -> SunoUsage { SunoUsage(try await json("account-usage")) }

    /// The user's finished songs, newest first, or those whose title or style contains `query`.
    public func library(query: String? = nil, cursor: String? = nil, limit: Int = 20) async throws -> (clips: [SunoClip], next: String?) {
        var a: [String: SunoJSON] = ["limit": .number(Double(max(1, min(50, limit))))]
        if let cursor { a["cursor"] = .string(cursor) }
        let q = SunoSongRequest.clean(query)
        if let q { a["query"] = .string(String(q.prefix(200))) }
        let j = try await json(q == nil ? "library-list" : "library-search", a)
        return ((j["items"]?.array ?? []).compactMap(SunoClip.init), j["next_cursor"]?.string)
    }

    public func clip(_ id: String) async throws -> SunoClip {
        guard let c = SunoClip(try await json("audio-retrieve", ["id": .string(id)])) else { throw SunoError.badAnswer("audio-retrieve gave no clip") }
        return c
    }

    // MARK: Spends credits (asked before)

    /// Starts a song; Suno makes two per call. Answers the clips' ids.
    public func create(_ r: SunoSongRequest, idempotencyKey: String = UUID().uuidString) async throws -> [String] {
        try ids(try await json("audio-create", try r.arguments(idempotencyKey: idempotencyKey)))
    }

    /// Starts two sounds.
    public func sounds(_ r: SunoSoundRequest, idempotencyKey: String = UUID().uuidString) async throws -> [String] {
        try ids(try await json("sounds-create", try r.arguments(idempotencyKey: idempotencyKey)))
    }

    func ids(_ j: SunoJSON) throws -> [String] {
        let ids = j["clip_ids"]?.array?.compactMap(\.string) ?? j["id"]?.string.map { [$0] } ?? []
        guard !ids.isEmpty else { throw SunoError.badAnswer("the creation gave no clip ids") }
        return ids
    }

    /// Waits until every clip is complete or failed: `audio-wait` answers within about 50 s, so it is called again
    /// while one is pending, up to `patience`. Answers the clips in the order of `ids`.
    public func wait(_ ids: [String]) async throws -> [SunoClip] {
        let started = ContinuousClock.now
        var done: [String: SunoClip] = [:]
        while true {
            try Task.checkCancellation()
            let pending = ids.filter { done[$0] == nil }
            if pending.isEmpty { return ids.compactMap { done[$0] } }
            for chunk in stride(from: 0, to: pending.count, by: 12).map({ Array(pending[$0..<min($0 + 12, pending.count)]) }) {
                let j = try await json("audio-wait", ["ids": .array(chunk.map { .string($0) }), "until": "complete"])
                let clips = (j["clips"]?.array ?? [j]).compactMap(SunoClip.init)
                for c in clips where c.isDone && chunk.contains(c.id) { done[c.id] = c }
            }
            if ContinuousClock.now - started > patience { throw SunoError.badAnswer("Suno hadn't finished after \(patience)") }
            if ids.contains(where: { done[$0] == nil }) { try await pause(.seconds(1)) }
        }
    }

    /// Asks for a clip's file. Without `confirm` nothing is spent: an answer of `needsCredit` means the download
    /// would use one of the account's download credits, and must be asked about before it is called with `confirm`.
    /// Waits out `processing` up to `patience`.
    public func download(_ id: String, format: String = "wav", confirm: Bool) async throws -> SunoDownload {
        let started = ContinuousClock.now
        var backoff: Duration = .seconds(5)
        while true {
            var a: [String: SunoJSON] = ["id": .string(id), "format": .string(format)]
            if confirm { a["confirm"] = true }
            let j: SunoJSON
            do { j = try await json("audio-download", a) }
            catch SunoError.tool(let m, reason: "rate_limited") {
                // "rate_limited (429, rate_limited; back off)", in the tool's own words; seen on 2026-11-30 right after
                // a making ("Woah, too many downloads at once. Take a beat and try again."): waited out, longer each
                // time, up to `patience`. `daily_limit_exceeded` is not: it stops until the day's limit resets.
                if ContinuousClock.now - started + backoff > patience { throw SunoError.tool(m, reason: "rate_limited") }
                try await pause(backoff)
                backoff = min(backoff * 2, .seconds(60))
                continue
            }
            switch j["status"]?.string {
            case "ok":
                guard let s = j["url"]?.string, let url = URL(string: s), url.scheme == "https" else { throw SunoError.badAnswer("audio-download gave no https address") }
                return .ready(url, expires: j["expires_at"]?.string.flatMap(Self.date))
            case "requires_credit":
                if confirm { throw SunoError.badAnswer("audio-download asked for a credit after it was confirmed") }
                return .needsCredit(remaining: j["credits_remaining"]?.int)
            case "processing":
                if ContinuousClock.now - started > patience { return .processing }
                try await pause(.seconds(2))
            default:
                throw SunoError.badAnswer("audio-download answered \(j["status"]?.string ?? "nothing")")
            }
        }
    }

    /// Fetches a downloaded clip's file into `folder`, as it came (its metadata and watermark with it), named after
    /// the clip. The address is signed: nothing of the sign-in goes with it.
    public func fetch(_ url: URL, clip: SunoClip, format: String = "wav", into folder: URL) async throws -> URL {
        guard url.scheme == "https" else { throw SunoError.badAnswer("not an https address") }
        var r = URLRequest(url: url)
        r.timeoutInterval = 300
        let (temp, response) = try await files.download(for: r)
        defer { try? FileManager.default.removeItem(at: temp) }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw SunoError.http((response as? HTTPURLResponse)?.statusCode ?? 0, "the file couldn't be fetched")
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let dest = folder.appending(path: "suno-\(Self.fileName(clip)).\(format)")
        if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
        try FileManager.default.moveItem(at: temp, to: dest)
        return dest
    }

    /// The title in letters, digits and dashes, and the clip id's first part: "Jammer-probe-intro-b8b4ca33".
    static func fileName(_ clip: SunoClip) -> String {
        let t = clip.title.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : "-" }
        let title = String(t).split(separator: "-").joined(separator: "-").prefix(60)
        let id = clip.id.prefix(8).filter { $0.isLetter || $0.isNumber }
        return title.isEmpty ? String(id) : "\(title)-\(id)"
    }

    /// The mark a source made from `clip` carries.
    public static func mark(_ clip: SunoClip, kind: String, usage: SunoUsage?, downloaded: Date = Date(), fileComment: String? = nil) -> MadeMusic {
        MadeMusic(provider: "Suno", clipID: clip.id, title: clip.title, kind: kind, model: clip.model, plan: usage?.plan,
                  commercial: MadeMusic.commercial(plan: usage?.plan), remix: kind == "library" ? nil : false,
                  made: clip.created, downloaded: downloaded, fileComment: fileComment)
    }

    // MARK: The calls

    /// A tool's answer as JSON; a tool's own error throws with its reason (`plan_required`, `quota_exhausted`…).
    func json(_ tool: String, _ arguments: [String: SunoJSON] = [:]) async throws -> SunoJSON {
        let r = try await mcp.call(tool, arguments)
        if r.isError {
            let j = r.json
            let message = j?["error"]?.string ?? j?["message"]?.string ?? r.texts.first ?? "\(tool) failed"
            throw SunoError.tool(message, reason: j?["reason"]?.string ?? j?["code"]?.string)
        }
        guard let j = r.json else { throw SunoError.badAnswer("\(tool) answered with no JSON") }
        return j
    }

    static func date(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }
}

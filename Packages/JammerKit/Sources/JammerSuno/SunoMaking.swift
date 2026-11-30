import Foundation
import JammerCore

/// One paid making, from the call to the sources in the project, in the order the plan asks for
/// (docs/plans/SUNO.md, "Paid operations"): the account read (its plan goes in the mark), the clips made, waited for,
/// downloaded and fetched as they came, decoded at the document's rate, each marked as made by Suno. Nothing is
/// written into the project until every file is here (`place`). Asked before it is called: nothing here asks.
public struct SunoMaking: Sendable {
    public enum What: Sendable, Equatable {
        case song(SunoSongRequest)
        case sounds(SunoSoundRequest)
        /// Songs already in the user's library: no credits, but a download may use a download credit.
        case library([String])
        /// A song continued from a point in it, or covered in a new style: the user's own song again, in credits.
        case extend(SunoExtendRequest)
        case cover(SunoCoverRequest)
        /// Suno's own stems of a song: the first take's parts, each a clip of its own.
        case stems(song: String, mode: SunoStemMode)

        var kind: String {
            switch self {
            case .song: "song"; case .sounds: "sound"; case .library: "library"; case .extend: "extension"; case .cover: "cover"; case .stems: "stem"
            }
        }
    }

    public enum Step: Sendable, Equatable {
        case starting, making(Int), downloading(Int, of: Int), decoding
    }

    public struct Made: Sendable {
        public var sources: [SourceRef]
        public var clips: [SunoClip]
        /// Clips Suno made that failed, or that weren't downloaded: named, so what was charged is said. They are in the
        /// user's Suno library (suno_import brings one in later).
        public var failed: [SunoClip]
        /// Why a clip that Suno made wasn't downloaded, by its id (a refusal that outlasted the waiting, a fetch that
        /// failed): what to say beside it.
        public var notDownloaded: [String: String] = [:]
        /// The account before, and after.
        public var before: SunoUsage?
        public var after: SunoUsage?
        /// The files as Suno sent them, in the order of `clips`, with Suno's metadata in them: what another app is
        /// handed (SUNO.md, "Flimmer and Drömmer"), and where each source came from.
        public var files: [URL] = []
        /// Each file's mark, in the order of `clips`: also when nothing was decoded.
        public var marks: [MadeMusic] = []
    }

    public var service: SunoService

    public init(service: SunoService) { self.service = service }

    /// `spendDownloads`: a clip that needs a download credit is downloaded with one (the user or the agent said yes
    /// to that with the paid action); otherwise it is left in the library and named in `failed`. `sampleRate` nil:
    /// nothing is decoded (no sources), the files are kept as Suno sent them, for another app.
    public func make(_ what: What, keep: Int? = nil, spendDownloads: Bool, sampleRate: Double?, folder: URL,
                     progress: @escaping @Sendable (Step) -> Void = { _ in }) async throws -> Made {
        progress(.starting)
        let before = try? await service.usage()
        let ids: [String]
        var stemParts: [String: String] = [:]
        switch what {
        case .song(let r): ids = try await service.create(r)
        case .sounds(let r): ids = try await service.sounds(r)
        case .extend(let r): ids = try await service.extend(r)
        case .cover(let r): ids = try await service.cover(r)
        case .stems(let song, let mode):
            // The split runs at Suno; then the first take's stems, in the order Suno lists them, each named with its part.
            let group = try await service.waitStems(song, group: try await service.stems(song, mode: mode))
            let first = group.stems.filter { $0.take == 1 && ($0.status == nil || $0.status == "complete") }
            guard !first.isEmpty else { throw SunoError.tool("Suno made no stems of the song (\(group.status)).", reason: group.status) }
            stemParts = Dictionary(first.compactMap { s in s.part.map { (s.clip, $0) } }, uniquingKeysWith: { a, _ in a })
            ids = first.map(\.clip)
        case .library(let list):
            guard !list.isEmpty, list.count <= 12 else { throw SunoError.badAnswer("1 to 12 library songs at a time") }
            ids = list
        }
        progress(.making(ids.count))
        var clips: [SunoClip]
        if case .library = what {
            clips = try await withThrowingTaskGroup(of: (Int, SunoClip).self) { g in
                for (i, id) in ids.enumerated() { g.addTask { (i, try await service.clip(id)) } }
                var out: [(Int, SunoClip)] = []
                for try await x in g { out.append(x) }
                return out.sorted { $0.0 < $1.0 }.map(\.1)
            }
        } else if case .stems = what {
            // Each stem is a finished clip already (the group waited for them): read, and named with its part.
            clips = []
            for id in ids {
                var c = try await service.clip(id)
                if let part = stemParts[id], !c.title.localizedCaseInsensitiveContains(part) { c.title = (c.title.isEmpty ? "" : c.title + " – ") + part.capitalized }
                clips.append(c)
            }
        } else {
            clips = try await service.wait(ids)
        }
        let ok = clips.filter { $0.status == "complete" && $0.error == nil }
        var failed = clips.filter { !($0.status == "complete" && $0.error == nil) }
        let wanted = keep.map { Array(ok.prefix(max(1, $0))) } ?? ok
        var files: [(SunoClip, URL)] = []
        var why: [String: String] = [:]
        for (i, c) in wanted.enumerated() {
            try Task.checkCancellation()
            progress(.downloading(i + 1, of: wanted.count))
            // What Suno made is charged and in the library whatever happens to its download: one clip's failure is
            // named, and the next is still downloaded (2026-11-30: a rate limit on the first threw both away).
            do {
                var d = try await service.download(c.id, confirm: false)
                if case .needsCredit = d {
                    guard spendDownloads else { failed.append(c); why[c.id] = "a download credit wasn't allowed"; continue }
                    d = try await service.download(c.id, confirm: true)
                }
                guard case .ready(let url, _) = d else { failed.append(c); why[c.id] = "Suno was still making the file"; continue }
                files.append((c, try await service.fetch(url, clip: c, into: folder)))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failed.append(c)
                why[c.id] = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            }
        }
        progress(.decoding)
        let now = Date()
        var sources: [SourceRef] = []
        var marks: [MadeMusic] = []
        for (c, file) in files {
            let comment = (try? AudioFileReader.info(at: file))?.comment
            let mark = SunoService.mark(c, kind: what.kind, usage: before, downloaded: now, fileComment: comment)
            marks.append(mark)
            guard let sampleRate else { continue }
            let imported = try AudioImporter.importFile(file, sampleRate: sampleRate, mediaFolder: folder)
            var s = imported.source
            s.name = Self.name(c)
            // The file Suno sent stays where it is, as it came: the source names it as where the sound came from.
            if s.path != file.path { s.originalPath = file.path }
            s.madeMusic = mark
            sources.append(s)
        }
        let after = try? await service.usage()
        return Made(sources: sources, clips: files.map(\.0), failed: failed, notDownloaded: why, before: before, after: after,
                    files: files.map(\.1), marks: marks)
    }

    /// What a clip from Suno is called in Jämmer: "Suno: " and its title (its id's start without one).
    public static func name(_ c: SunoClip) -> String {
        "Suno: " + (c.title.isEmpty ? String(c.id.prefix(8)) : String(c.title.prefix(60)))
    }

    /// Puts each made source on a track of its own from `at`, named after it; all but the first muted, so the songs
    /// Suno made together are heard one at a time (stems, which add up to the song, all play). One value change (one
    /// undo step). Answers the new tracks' ids.
    @discardableResult
    public static func place(_ sources: [SourceRef], in project: inout Project, at: Frame) -> [UUID] {
        var ids: [UUID] = []
        let together = sources.allSatisfy { $0.madeMusic?.kind == "stem" }
        for (i, s) in sources.enumerated() {
            let t = project.addTrack(source: s, name: s.name, start: max(0, at))
            if i > 0, !together, let ti = project.tracks.firstIndex(where: { $0.id == t.id }) { project.tracks[ti].isMuted = true }
            ids.append(t.id)
        }
        return ids
    }
}

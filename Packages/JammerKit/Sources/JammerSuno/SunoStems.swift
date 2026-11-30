import Foundation
import JammerCore

/// Suno's own stems of a song (`audio-stems-create` and `audio-stems-retrieve`, their schemas read 2026-11-30): two takes
/// of the mode's parts, each stem an ordinary clip in the user's library. `two` is vocals and instrumental (5 credits a
/// take, 10 in all), `twelve` the 12 parts (25 a take, 50), charged as each take's vocals stem finishes. Jämmer brings
/// in the first take's stems; each download can use a download credit.
public enum SunoStemMode: String, Sendable, CaseIterable {
    case two, twelve
    /// What Suno charges for both takes, in credits (its own figures).
    public var credits: Int { self == .two ? 10 : 50 }
    /// How many stems the first take holds.
    public var parts: Int { self == .two ? 2 : 12 }
}

public struct SunoStem: Sendable, Equatable {
    public var clip: String
    public var take: Int
    /// The part as Suno names it ("vocals", "drums"…), when it does.
    public var part: String?
    public var status: String?
}

public struct SunoStemGroup: Sendable, Equatable {
    public var id: String
    /// pending, complete, error or partial.
    public var status: String
    public var stems: [SunoStem]
    public var isDone: Bool { status != "pending" }

    init?(_ j: SunoJSON, fallbackID: String? = nil) {
        guard let id = j["id"]?.string ?? j["group_id"]?.string ?? fallbackID else { return nil }
        self.id = id
        status = j["status"]?.string ?? "pending"
        stems = (j["stems"]?.array ?? []).compactMap { s in
            guard let clip = s["audio_id"]?.string ?? s["id"]?.string else { return nil }
            // The part's name is not in the schema's words: the fields a stem is likely to carry it in, in that order.
            let part = s["stem"]?.string ?? s["part"]?.string ?? s["name"]?.string ?? s["type"]?.string ?? s["label"]?.string
            return SunoStem(clip: clip, take: s["take"]?.int ?? 1, part: part, status: s["status"]?.string)
        }
    }
}

extension SunoService {
    /// Starts the split (charged as each take's vocals stem finishes); answers the group's id. The idempotency key
    /// makes a retry return the first group instead of starting, and paying for, another.
    public func stems(_ song: String, mode: SunoStemMode, idempotencyKey: String = UUID().uuidString) async throws -> String {
        let j = try await json("audio-stems-create", ["id": .string(song), "mode": .string(mode.rawValue), "idempotency_key": .string(idempotencyKey)])
        guard let g = SunoStemGroup(j) else { throw SunoError.badAnswer("audio-stems-create gave no group id") }
        return g.id
    }

    /// Asks for the group until it leaves `pending`, up to `patience`.
    public func waitStems(_ song: String, group: String) async throws -> SunoStemGroup {
        let started = ContinuousClock.now
        while true {
            try Task.checkCancellation()
            let j = try await json("audio-stems-retrieve", ["id": .string(song), "group_id": .string(group)])
            guard let g = SunoStemGroup(j, fallbackID: group) else { throw SunoError.badAnswer("audio-stems-retrieve gave no group") }
            if g.isDone { return g }
            if ContinuousClock.now - started > patience { throw SunoError.badAnswer("Suno hadn't finished the stems after \(patience)") }
            try await pause(.seconds(3))
        }
    }
}

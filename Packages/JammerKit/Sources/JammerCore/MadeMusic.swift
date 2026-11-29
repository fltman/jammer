import Foundation

/// Audio a music service made (Suno, through its MCP server: docs/plans/SUNO.md): the mark a source carries, in the
/// project and through every edit and render, as a cloned voice's mark does (`SyntheticSpeech`).
///
/// Suno's terms make what may be done with a song depend on how it was had: commercial use only from a paid plan's
/// download ("Pro and Premier: Suno assigns to you…"; Free and Basic "only… personal and non-commercial"), and never
/// for a remix. So the mark keeps the plan at the download and whether that plan allowed it; nothing here judges a
/// use. The file Suno sent is kept as it came (its metadata and watermark with it); Jämmer plays a decoded copy.
public struct MadeMusic: Codable, Hashable, Sendable {
    /// The service, as it is named to a person ("Suno").
    public var provider: String
    /// The service's id for the clip (Suno's clip id), and its title there.
    public var clipID: String
    public var title: String
    /// What made it: "song", "sound", or "library" (a song the user had made before, taken from their library).
    public var kind: String
    /// The service's model, when it said ("v6").
    public var model: String?
    /// The account's plan when the file was downloaded, as the service named it ("Premier Plan"); nil when unknown
    /// (a mark read from a file).
    public var plan: String?
    /// Whether that plan's download allows commercial use under the terms as read (`Suno.termsRead`); nil when
    /// unknown.
    public var commercial: Bool?
    /// Made from someone else's song (a remix under the terms: non-commercial on every plan). Jämmer only makes from
    /// the user's own audio and songs, so false for what it made; nil when unknown.
    public var remix: Bool?
    /// When the service made it, and when Jämmer downloaded it.
    public var made: Date?
    public var downloaded: Date?
    /// The comment the service's file carried (WAV LIST/INFO ICMT), verbatim: it goes out again with the audio.
    public var fileComment: String?

    public init(provider: String, clipID: String, title: String, kind: String, model: String? = nil, plan: String? = nil,
                commercial: Bool? = nil, remix: Bool? = nil, made: Date? = nil, downloaded: Date? = nil, fileComment: String? = nil) {
        self.provider = provider; self.clipID = clipID; self.title = title; self.kind = kind; self.model = model; self.plan = plan
        self.commercial = commercial; self.remix = remix; self.made = made; self.downloaded = downloaded; self.fileComment = fileComment
    }

    /// The mark Suno's own WAV carries in its comment, as downloaded on 2026-11-29:
    /// `made with suno; created=2026-11-29T21:08:45Z; id=<clip id>`. Anything else is nil.
    public static func fromComment(_ comment: String) -> MadeMusic? {
        let fields = comment.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let first = fields.first, first.lowercased() == "made with suno" else { return nil }
        var id = "", created: Date?
        for f in fields.dropFirst() {
            guard let eq = f.firstIndex(of: "=") else { continue }
            let k = f[..<eq].lowercased(), v = String(f[f.index(after: eq)...])
            if k == "id" { id = v }
            if k == "created" { created = ISO8601DateFormatter().date(from: v) }
        }
        guard !id.isEmpty, id.count <= 128 else { return nil }
        return MadeMusic(provider: "Suno", clipID: id, title: "", kind: "file", made: created, fileComment: comment)
    }

    /// Whether a plan's download allows commercial use, by Suno's terms (suno.com/terms, revised 2026-08-10) and its
    /// pricing page: Pro, Premier and Platinum yes, Free and Basic no. Another name is unknown.
    public static func commercial(plan: String?) -> Bool? {
        guard let p = plan?.lowercased() else { return nil }
        if ["pro", "premier", "platinum"].contains(where: { p.range(of: "\\b\($0)\\b", options: .regularExpression) != nil }) { return true }
        if ["free", "basic"].contains(where: { p.range(of: "\\b\($0)\\b", options: .regularExpression) != nil }) { return false }
        return nil
    }

    /// Whether the terms as read leave commercial use open: a paid plan's download, not a remix. nil: unknown.
    public var allowsCommercialUse: Bool? {
        if remix == true || commercial == false { return false }
        guard let commercial, remix == false else { return nil }
        return commercial
    }
}

extension Project {
    /// Music a service made in `range`: each clip once, in the order the tracks play it.
    public func madeMusic(in range: Range<Frame>) -> [MadeMusic] {
        var out: [MadeMusic] = []
        for t in tracks {
            for c in t.clips where c.start < range.upperBound && c.end > range.lowerBound {
                if let m = source(c.sourceID)?.madeMusic, !out.contains(where: { $0.provider == m.provider && $0.clipID == m.clipID }) { out.append(m) }
            }
        }
        return out
    }

    public var usesMadeMusic: Bool { sources.contains { $0.madeMusic != nil } }
}

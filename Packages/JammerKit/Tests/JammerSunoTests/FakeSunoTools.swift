import Foundation
import JammerCore
@testable import JammerSuno

/// Suno's tools as the stand-in answers them, in the shapes they had on 2026-11-29 (docs/plans/SUNO.md, "Tried against
/// the real Suno"): the JSON as a text block, then a sentence for the assistant; a refusal as isError with a reason.
extension FakeSuno {
    static func text(_ j: SunoJSON, _ sentence: String? = nil) -> SunoJSON {
        var content: [SunoJSON] = [["type": "text", "text": .string(String(decoding: try! j.data(), as: UTF8.self))]]
        if let sentence { content.append(["type": "text", "text": .string(sentence)]) }
        return ["content": .array(content)]
    }

    static func refusal(_ error: String, code: String, reason: String) -> SunoJSON {
        ["content": [["type": "text", "text": .string(String(decoding: try! (["error": .string(error), "code": .string(code), "reason": .string(reason)] as SunoJSON).data(), as: UTF8.self))]],
         "isError": true]
    }

    static func clip(_ id: String, title: String, style: String, duration: Double, status: String, error: SunoJSON = .null) -> SunoJSON {
        ["id": .string(id), "title": .string(title), "status": .string(status), "created_at": "2026-11-29T21:08:11Z", "error": error,
         "song_url": .string("https://suno.com/song/\(id)"),
         "metadata": ["duration": .number(duration), "model": "v6", "style": .string(style), "type": "generate", "lyrics": "[Instrumental]"]]
    }

    static func usage(_ s: State) -> SunoJSON {
        ["allowed_models": ["v6-mini", "v6", "v6-wild"], "features": ["generate.simple", "generate.custom", "audio.download"], "metered_features": [:],
         "suno_account": ["credits_remaining": .number(Double(s.credits)), "download_credits_remaining": .number(Double(s.downloads)),
                          "monthly_limit": 10_000, "plan": ["name": .string(s.plan), "period": "year"]]]
    }

    static func made(_ s: inout State, prefix: String, title: String, style: String, cost: Int) -> SunoJSON {
        let ids = ["\(prefix)-a", "\(prefix)-b"]
        s.credits -= cost
        for (i, id) in ids.enumerated() {
            let failed = i == 1 && s.failNext != nil
            s.clips[id] = clip(id, title: title, style: style, duration: i == 0 ? 2 : 1.5, status: failed ? "error" : "complete",
                               error: failed ? .string(s.failNext!) : .null)
        }
        s.failNext = nil
        return text(["clip_ids": .array(ids.map { .string($0) }), "created_at": "2026-11-29T21:08:11Z", "id": .string(ids[0]), "status": "submitted"],
                    "This made 2 songs, one per id: \(ids.joined(separator: ", ")). Call audio-wait once with all of them in ids.")
    }

    /// nil: a tool the stand-in doesn't know.
    static func tool(_ s: inout State, _ name: String, _ a: SunoJSON) -> SunoJSON? {
        switch name {
        case "account-usage":
            return text(usage(s))
        case "sounds-create":
            guard s.plan.lowercased().contains("pro") || s.plan.lowercased().contains("premier") else {
                return refusal("Sounds needs Pro or Premier", code: "feature_not_on_plan", reason: "plan_required")
            }
            guard let d = a["description"]?.string, !d.isEmpty else { return refusal("description is required", code: "invalid_request", reason: "invalid_request") }
            // Named clip-a and clip-b, as the client test reads them.
            let r = made(&s, prefix: "clip", title: a["title"]?.string ?? d, style: d, cost: 2)
            return r
        case "audio-create":
            if a["description"] != nil && a["style"] != nil { return refusal("description takes no style", code: "invalid_request", reason: "invalid_request") }
            return made(&s, prefix: "song", title: a["title"]?.string ?? "Untitled", style: a["style"]?.string ?? a["description"]?.string ?? "", cost: 10)
        case "audio-extensions-create", "audio-covers-create":
            // The source must be a finished song of the user's (400 otherwise; 404 for one Suno doesn't know).
            guard let id = a["id"]?.string, let src = s.clips[id] else { return refusal("Not found", code: "not_found", reason: "invalid_asset") }
            guard src["status"]?.string == "complete" else { return refusal("The source isn't complete", code: "invalid_request", reason: "invalid_request") }
            let extending = name == "audio-extensions-create"
            if extending { guard let at = a["continue_at"]?.double, at >= 0.4 else { return refusal("continue_at must be at least 0.4", code: "invalid_request", reason: "invalid_request") } }
            s.remade.append(a)
            return made(&s, prefix: extending ? "ext" : "cover", title: a["title"]?.string ?? src["title"]?.string ?? "", style: a["style"]?.string ?? "", cost: 10)
        case "audio-stems-create":
            guard let id = a["id"]?.string, let src = s.clips[id], src["status"]?.string == "complete" else { return refusal("Not found", code: "not_found", reason: "invalid_asset") }
            guard let mode = a["mode"]?.string, ["two", "twelve"].contains(mode) else { return refusal("mode is two or twelve", code: "invalid_request", reason: "invalid_request") }
            s.stemGroups["group-\(id)"] = (id, mode, 0)
            return text(["id": .string("group-\(id)"), "status": "pending", "mode": .string(mode)])
        case "audio-stems-retrieve":
            guard let g = a["group_id"]?.string, var group = s.stemGroups[g] else { return refusal("Not found", code: "not_found", reason: "invalid_asset") }
            group.reads += 1; s.stemGroups[g] = group
            guard group.reads > 1 else { return text(["id": .string(g), "status": "pending", "stems": []]) }
            let parts = group.mode == "two" ? ["vocals", "instrumental"]
                : ["vocals", "backing_vocals", "drums", "bass", "guitar", "keyboard", "percussion", "strings", "synth", "fx", "brass", "woodwinds"]
            var stems: [SunoJSON] = []
            for take in 1...2 {
                for p in parts {
                    let cid = "\(group.song)-\(take)-\(p)"
                    if s.clips[cid] == nil {
                        s.clips[cid] = clip(cid, title: s.clips[group.song]?["title"]?.string ?? "", style: "", duration: 1, status: "complete")
                    }
                    stems.append(["audio_id": .string(cid), "take": .number(Double(take)), "stem": .string(p), "status": "complete"])
                }
            }
            if group.reads == 2 { s.credits -= group.mode == "two" ? 10 : 50 }
            return text(["id": .string(g), "status": "complete", "stems": .array(stems)])
        case "audio-analysis":
            // Free; the first read starts the runs and finds it processing. The shape is a guess from the schema's words.
            guard let id = a["id"]?.string, s.clips[id] != nil else { return refusal("Not found", code: "not_found", reason: "invalid_asset") }
            guard s.analysed.contains(id) else { s.analysed.insert(id); return text(["status": "processing", "beats": .null, "sections": .null]) }
            let beats: [SunoJSON] = (0..<120).map { k in ["time_s": .number(0.25 + 0.5 * Double(k)), "bar_position": .number(Double((k + 3) % 4 + 1))] }
            return text(["status": "complete",
                         "beats": ["bpm": 120, "time_signature": "4/4", "key": "A minor", "beats": .array(beats)],
                         "sections": [["label": "Intro", "start_s": 0, "duration_s": 8], ["label": "Chorus", "start_s": 8, "duration_s": 16],
                                      ["label": "Verse", "start_s": 24, "duration_s": 10]],
                         "terms": ["female vocal", "synth"], "labels": ["pop"]])
        case "audio-midi":
            // Studio is Premier's; the first call starts it, the next finds it done (charged once, 10 credits).
            guard s.plan.lowercased().contains("premier") else { return refusal("MIDI needs Premier", code: "feature_not_on_plan", reason: "plan_required") }
            guard let id = a["id"]?.string, s.clips[id] != nil else { return refusal("Not found", code: "not_found", reason: "invalid_asset") }
            guard s.midi.contains(id) else { s.midi.insert(id); return text(["status": "processing"]) }
            if !s.midiCharged.contains(id) { s.midiCharged.insert(id); s.credits -= 10 }
            return text(["status": "ok", "url": .string("https://files.suno.test/midi/\(id).mid?Signature=signed"),
                         "instruments": [["name": "Piano", "notes": 412], ["name": "Bass", "notes": 96]]])
        case "audio-wait":
            let ids = a["ids"]?.array?.compactMap(\.string) ?? a["id"]?.string.map { [$0] } ?? []
            var out: [SunoJSON] = []
            for id in ids {
                guard var c = s.clips[id] else { out.append(["id": .string(id), "error": "not found"]); continue }
                s.waits[id, default: 0] += 1
                // The first wait finds a clip still streaming, as a real one is for a while.
                if s.waits[id] == 1, c["status"]?.string == "complete", case .object(var o) = c { o["status"] = "streaming"; c = .object(o) }
                out.append(c)
            }
            guard var first = out.first?.object else { return refusal("no ids", code: "invalid_request", reason: "invalid_request") }
            first["clips"] = .array(out)
            return text(.object(first))
        case "audio-retrieve":
            guard let id = a["id"]?.string, let c = s.clips[id] else { return refusal("Not found", code: "not_found", reason: "invalid_asset") }
            return text(c)
        case "library-list", "library-search":
            let q = a["query"]?.string?.lowercased()
            let items = s.clips.values.filter { c in
                c["status"]?.string == "complete" && (q.map { (c["title"]?.string ?? "").lowercased().contains($0) || (c["metadata"]?["style"]?.string ?? "").lowercased().contains($0) } ?? true)
            }.sorted { ($0["id"]?.string ?? "") < ($1["id"]?.string ?? "") }
            return text(["items": .array(items), "next_cursor": .null])
        case "audio-download":
            guard let id = a["id"]?.string, let c = s.clips[id], c["status"]?.string == "complete" else {
                return refusal("Not found", code: "not_found", reason: "invalid_asset")
            }
            let format = a["format"]?.string ?? "mp3"
            // As Suno answered on 2026-11-30, right after a making.
            if s.rateLimited > 0 { s.rateLimited -= 1; return refusal("Woah, too many downloads at once. Take a beat and try again.", code: "rate_limited", reason: "rate_limited") }
            if s.processingFirst, !s.processed.contains(id) { s.processed.insert(id); return text(["status": "processing", "format": .string(format)]) }
            if !s.downloaded.contains(id) {
                guard a["confirm"]?.bool == true else {
                    return text(["status": "requires_credit", "format": .string(format), "credits_remaining": .number(Double(s.downloads)),
                                 "message": "Downloading this song uses one of the user's suno.com download credits. Ask them first, then call again with confirm: true."])
                }
                guard s.downloads > 0 else { return refusal("No download credits left", code: "insufficient_credits", reason: "quota_exhausted") }
                s.downloads -= 1
                s.downloaded.insert(id)
            }
            return text(["status": "ok", "format": .string(format), "url": .string("https://files.suno.test/studio/uploads/\(id)_paid_wm.\(format)?Signature=signed&Expires=1795990127"),
                         "expires_at": "2026-11-29T22:08:47Z"])
        default:
            return nil
        }
    }

    /// The signed address's file: a WAV as Suno's was (48 kHz, 16-bit, stereo, LIST/INFO with ICMT before data).
    static func file(_ s: inout State, url: URL, headers: [String: String]) -> (Int, Data, [String: String]) {
        let name = url.lastPathComponent
        if name.hasSuffix(".mid") {
            let id = String(name.dropLast(4))
            guard s.midiCharged.contains(id) else { return (404, Data(), [:]) }
            return (200, Data("MThd".utf8) + Data([0, 0, 0, 6, 0, 1, 0, 2, 1, 224]), ["Content-Type": "audio/midi"])
        }
        guard name.hasSuffix("_paid_wm.wav"), URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "Signature" }) == true else {
            return (403, Data("AccessDenied".utf8), ["Content-Type": "application/xml"])
        }
        let id = String(name.dropLast("_paid_wm.wav".count))
        guard s.downloaded.contains(id), let c = s.clips[id] else { return (404, Data(), [:]) }
        return (200, wav(id: id, seconds: c["metadata"]?["duration"]?.double ?? 1), ["Content-Type": "audio/wav", "x-amz-meta-c2pa": "signed"])
    }

    static func wav(id: String, seconds: Double) -> Data {
        let url = FileManager.default.temporaryDirectory.appending(path: "fake-suno-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let comment = "made with suno; created=2026-11-29T21:08:45Z; id=\(id)"
        let w = try! WAVWriter(url: url, options: .init(encoding: .int16, channels: 2, sampleRate: 48_000,
                                                       foreignChunks: [("LIST", WAVWriter.infoList(comment: comment))]))
        let n = Int(48_000 * seconds)
        var x = [Float](repeating: 0, count: n * 2)
        for i in 0..<n { let v = Float(sin(Double(i) * 0.05)) * 0.25; x[2 * i] = v; x[2 * i + 1] = v }
        try! w.write(x)
        try! w.finish()
        return try! Data(contentsOf: url)
    }
}

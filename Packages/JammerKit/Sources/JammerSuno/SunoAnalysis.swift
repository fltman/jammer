import Foundation
import JammerCore

/// What `audio-analysis` says about a song (its schema read 2026-11-30): the beats with their place in the bar, the tempo,
/// meter and key, the sections, and words for how it sounds. Reading it is free and never changes the song. The schema
/// names the parts but not every field, and no real answer has been read yet: each value is looked for under the names
/// it is likely to have, and what isn't found is left out rather than guessed.
public struct SunoAnalysis: Sendable, Equatable {
    public struct Beat: Sendable, Equatable { public var time: Double; public var barPosition: Int? }
    public struct Section: Sendable, Equatable { public var label: String; public var start: Double; public var duration: Double? }

    /// processing, complete or unavailable.
    public var status: String
    public var bpm: Double?
    public var meter: Meter?
    public var key: String?
    public var beats: [Beat]
    public var sections: [Section]
    public var terms: [String]
    public var labels: [String]

    public var isDone: Bool { status != "processing" }

    public init(status: String = "complete", bpm: Double? = nil, meter: Meter? = nil, key: String? = nil, beats: [Beat] = [],
                sections: [Section] = [], terms: [String] = [], labels: [String] = []) {
        self.status = status; self.bpm = bpm; self.meter = meter; self.key = key; self.beats = beats
        self.sections = sections; self.terms = terms; self.labels = labels
    }

    init(_ j: SunoJSON) {
        func number(_ o: SunoJSON?, _ names: [String]) -> Double? { names.lazy.compactMap { o?[$0]?.double }.first }
        func text(_ o: SunoJSON?, _ names: [String]) -> String? { names.lazy.compactMap { o?[$0]?.string }.first { !$0.isEmpty } }
        // The beats' part: an object with its own fields and list, or a list at the top with the fields beside it.
        let beatsPart: SunoJSON? = j["beats"]?.array == nil ? j["beats"] : nil
        let beatList = j["beats"]?.array ?? beatsPart?["beats"]?.array ?? beatsPart?["items"]?.array ?? []
        status = j["status"]?.string ?? "complete"
        bpm = number(beatsPart, ["bpm", "tempo"]) ?? number(j, ["bpm", "tempo"])
        let sig = beatsPart?["time_signature"] ?? j["time_signature"]
        if let s = sig?.string {
            let parts = s.split(separator: "/").compactMap { Int($0) }
            meter = parts.count == 2 && parts[0] > 0 && parts[1] > 0 ? Meter(parts[0], parts[1]) : nil
        } else if let n = sig?.int, n > 0 {
            meter = Meter(n, 4)
        }
        key = text(beatsPart, ["key"]) ?? text(j, ["key"])
        beats = beatList.compactMap { b in
            guard let t = b.double ?? number(b, ["time_s", "time", "start_s", "start", "t", "position_s"]), t.isFinite, t >= 0 else { return nil }
            return Beat(time: t, barPosition: b["bar_position"]?.int ?? b["beat_in_bar"]?.int)
        }.sorted { $0.time < $1.time }
        sections = (j["sections"]?.array ?? j["sections"]?["sections"]?.array ?? []).compactMap { s in
            guard let start = number(s, ["start_s", "start", "time_s", "time"]), start.isFinite, start >= 0 else { return nil }
            let label = text(s, ["label", "name", "type"]) ?? "Section"
            let duration = number(s, ["duration_s", "duration"]) ?? number(s, ["end_s", "end"]).map { $0 - start }
            return Section(label: label, start: start, duration: duration.flatMap { $0 > 0 ? $0 : nil })
        }.sorted { $0.start < $1.start }
        terms = (j["terms"]?.array ?? j["description"]?["terms"]?.array ?? []).compactMap(\.string)
        labels = (j["labels"]?.array ?? j["description"]?["labels"]?.array ?? []).compactMap { $0.string ?? $0["label"]?.string ?? $0["name"]?.string }
    }

    /// What the analysis puts into the document for a clip from the song: each section that starts inside the clip as a
    /// marker (a region as long as the section, cut at the clip's end) named after its label, and with `tempo` the tempo
    /// map from Suno's tempo and meter, its beats on Suno's first downbeat inside the clip. One value change.
    public func applied(to p: Project, clip: SunoSourceClip, tempo: Bool = true, sections wantSections: Bool = true) throws -> (Project, Applied) {
        var q = p
        var done = Applied()
        let rate = p.sampleRate
        func onTimeline(_ t: Double) -> Frame? {
            guard t >= clip.inSong.lowerBound, t < clip.inSong.upperBound else { return nil }
            return clip.start + Frame(((t - clip.inSong.lowerBound) * rate).rounded())
        }
        if wantSections {
            for s in sections {
                guard let at = onTimeline(s.start) else { continue }
                let end = min(clip.end, at + Frame(((s.duration ?? 0) * rate).rounded()))
                _ = q.addMarker(at: at, length: max(0, end - at), name: s.label)
                done.markers += 1
            }
        }
        if tempo, let bpm, TempoMap.bpmRange.contains(bpm) {
            let downbeat = beats.first { $0.barPosition == 1 && onTimeline($0.time) != nil } ?? beats.first { onTimeline($0.time) != nil }
            if let first = downbeat.flatMap({ onTimeline($0.time) }) {
                q.tempo = try Self.tempoMap(bpm: bpm, downbeat: Double(first) / rate, sampleRate: rate, meter: meter ?? p.tempo.meter(at: 0))
                done.tempo = true
            }
        }
        return (q, done)
    }

    /// A constant tempo whose bars start on `downbeat` (seconds): the time before the first bar line that falls on a
    /// downbeat is one lead-in beat of its own, as Rhythm.tempoMap does for a beat, but folded by the bar, not the beat.
    static func tempoMap(bpm: Double, downbeat: Double, sampleRate: Double, meter: Meter) throws -> TempoMap {
        let bar = 60 / bpm * Double(meter.beats) * 4 / Double(meter.unit)
        var lead = downbeat.truncatingRemainder(dividingBy: bar)
        if lead < 0 { lead += bar }
        var leadFrames = Frame((lead * sampleRate).rounded())
        guard leadFrames > 0 else { return try TempoMap(changes: [TempoChange(position: 0, bpm: bpm, meter: meter)]) }
        // The lead-in's tempo has to be one the map takes (10 to 999): a very short one gets a bar more.
        if 60 / (Double(leadFrames) / sampleRate) > TempoMap.bpmRange.upperBound { leadFrames += Frame((bar * sampleRate).rounded()) }
        let leadSeconds = Double(leadFrames) / sampleRate
        return try TempoMap(changes: [TempoChange(position: 0, bpm: max(TempoMap.bpmRange.lowerBound, 60 / leadSeconds), meter: Meter(1, meter.unit)),
                                      TempoChange(position: leadFrames, bpm: bpm, meter: meter)])
    }

    public struct Applied: Sendable, Equatable {
        public var markers = 0
        public var tempo = false
    }
}

extension SunoService {
    /// The song's analysis, asked for again while it is `processing` (each part comes as its own run finishes), up to
    /// `patience`. Free: reading never changes the song or the library.
    public func analysis(_ id: String) async throws -> SunoAnalysis {
        let started = ContinuousClock.now
        while true {
            try Task.checkCancellation()
            let a = SunoAnalysis(try await json("audio-analysis", ["id": .string(id)]))
            if a.isDone { return a }
            if ContinuousClock.now - started > patience { return a }
            try await pause(.seconds(5))
        }
    }
}

import Foundation
import JammerAgent
import JammerCore

/// What a plan will do, in numbers worked out from its steps (simulated on a copy), not
/// from the model's words, plus warnings when it removes a lot or doesn't match the request.
/// Each line is a `Said`: the window shows it in its own language (it was English under a Swedish heading, found by the
/// accessibility pass of 2026-12-01), `lines` and `warnings` are the English.
public struct PlanImpact: Sendable, Equatable {
    public var said: [Said]
    public var removedSeconds: Double
    public var fractionRemoved: Double
    public var warningsSaid: [Said]
    public var lines: [String] { said.map(\.text) }
    public var warnings: [String] { warningsSaid.map(\.text) }

    public var isAlarming: Bool { !warningsSaid.isEmpty }

    static func clock(_ s: Double) -> String {
        let t = max(0, s)
        let m = Int(t) / 60
        let sec = t - Double(m * 60)
        return m > 0 ? String(format: "%d:%04.1f", m, sec) : String(format: "%.1f s", sec)
    }

    /// Verbs that ask for audio to go.
    static let removalWords = ["ta bort", "radera", "klipp", "rensa", "korta", "kapa", "cut", "delete", "remove", "trim", "crop", "shorten",
                               "get rid", "clean up", "strip", "drop", "ehm", "öh", "filler", "fyllnad", "tystnad", "paus", "silenc", "pause"]

    public static func compute(_ plan: AssistantPlan, goal: String, state: EditState) -> PlanImpact {
        let p0 = state.project
        let length0 = p0.length
        let sr = p0.sampleRate
        func secs(_ f: Frame) -> Double { Double(f) / sr }
        func where_(_ r: Range<Frame>, _ len: Frame) -> Said {
            if r.lowerBound <= 0, r.upperBound >= len { return Said("impact.where.whole", "the whole document") }
            if r.lowerBound <= 0 { return Said("impact.where.start", "at the start") }
            if r.upperBound >= len { return Said("impact.where.end", "at the end") }
            return Said("impact.where.at", "at %1$@–%2$@", clock(secs(r.lowerBound)), clock(secs(r.upperBound)))
        }
        /// An operation's title, by its key in the window's language.
        func title(_ op: String) -> Said {
            guard let t = Operations.named(op)?.title else { return Said("error.said", "%@", op) }
            return Said(text: t, keyed: KeyedMessage("op.\(op).title"))
        }
        var scratch = state
        var lines: [Said] = []
        var removedTotal: Frame = 0
        let measure: StepRunner.Measure = { p, r in LoudnessMeter.measure(PlanCompiler.compile(p, pool: state.pool ?? SourcePool()), r) }
        for s in plan.steps {
            let before = scratch.project
            let len = before.length
            func range(_ wholeIfNone: Bool) -> Range<Frame>? {
                if let a = s.params["start"]?.double, let b = s.params["end"]?.double { return before.frames(a)..<min(len, before.frames(b)) }
                return scratch.selection ?? (wholeIfNone ? 0..<len : nil)
            }
            switch s.op {
            case "transcribe": lines.append(Said("impact.transcribe", "Transcribes the document."))
            case "measure_loudness", "analyze_restoration": lines.append(Said("impact.measure", "Measures; changes nothing."))
            case "tone":
                // Said from the step, not tried on the copy (MacroExpander.notTriedFirst): its plugin isn't started on the main thread.
                let bass = s.params["bass"]?.double, treble = s.params["treble"]?.double
                func db(_ v: Double) -> [SaidValue] { [.text(v < 0 ? "−" : v > 0 ? "+" : ""), Said.n(abs(v), 1)] }
                if let bass, let treble { lines.append(Said("impact.tone.both", "Sets the bass to %1$@%2$@ dB and the treble to %3$@%4$@ dB, with a plugin; nothing is rendered.", values: db(bass) + db(treble))) }
                else if let bass { lines.append(Said("impact.tone.bass", "Sets the bass to %1$@%2$@ dB, with a plugin; nothing is rendered.", values: db(bass))) }
                else if let treble { lines.append(Said("impact.tone.treble", "Sets the treble to %1$@%2$@ dB, with a plugin; nothing is rendered.", values: db(treble))) }
                else { lines.append(title(s.op)) }
            case "restore":
                let r = range(true) ?? 0..<len
                let span = clock(secs(Frame(r.count))), at = where_(r, len)
                switch s.params["kind"]?.string {
                case "dehum": lines.append(Said("impact.restore.dehum", "Removes hum on %1$@ %2$@; the original stays one undo away.", span, inner: at))
                case "declip": lines.append(Said("impact.restore.declip", "Repairs clipping on %1$@ %2$@; the original stays one undo away.", span, inner: at))
                case "declick": lines.append(Said("impact.restore.declick", "Removes clicks on %1$@ %2$@; the original stays one undo away.", span, inner: at))
                case "denoise": lines.append(Said("impact.restore.denoise", "Reduces noise on %1$@ %2$@; the original stays one undo away.", span, inner: at))
                case "dereverb": lines.append(Said("impact.restore.dereverb", "Reduces reverb on %1$@ %2$@; the original stays one undo away.", span, inner: at))
                default: lines.append(Said("impact.restore", "Repairs %1$@ %2$@; the original stays one undo away.", span, inner: at))
                }
            default:
                // Steps and macros: run them on the copy and compare.
                let concrete: [Step]
                do {
                    var named = s
                    named.params = try StepRunner.resolveStrips(Step(op: s.op, params: s.params), in: scratch.project).params
                    concrete = try MacroExpander.expand([named], state: scratch)
                } catch {
                    // Most failures already begin with the step's name ("duck: …"); it isn't said twice.
                    let said = Said.of(error)
                    lines.append(said.text.hasPrefix("\(s.op):") ? said : Said("impact.failed", "%1$@: %2$@", inner: [title(s.op), said])); continue
                }
                for c in concrete { _ = StepRunner.run([c], on: &scratch, measure: measure) }
                let after = scratch.project
                let removed = len - after.length
                switch s.op {
                case "delete", "cut", "crop":
                    let r = s.op == "crop" ? nil : range(false)
                    removedTotal += max(0, removed)
                    if let r { lines.append(Said("impact.delete.where", "Deletes %1$@ of %2$@ %3$@.", clock(secs(removed)), clock(secs(len)), inner: where_(r, len))) }
                    else { lines.append(Said("impact.delete", "Deletes %1$@ of %2$@.", clock(secs(removed)), clock(secs(len)))) }
                case "remove_fillers", "delete_words":
                    let n = concrete.first?.params["words"]?.strings?.count ?? 0
                    removedTotal += max(0, removed)
                    lines.append(counted(n, Said("impact.words.one", "Removes 1 word (%@).", clock(secs(removed))),
                                         Said("impact.words.other", "Removes %1$@ words (%2$@).", "\(n)", clock(secs(removed)))))
                case "remove_silences":
                    removedTotal += max(0, removed)
                    lines.append(counted(concrete.count, Said("impact.pauses.one", "Shortens 1 pause (%@ in all).", clock(secs(removed))),
                                         Said("impact.pauses.other", "Shortens %1$@ pauses (%2$@ in all).", "\(concrete.count)", clock(secs(removed)))))
                case "silence":
                    if let r = range(false) { lines.append(Said("impact.silence", "Silences %1$@ %2$@ without moving anything.", clock(secs(Frame(r.count))), inner: where_(r, len))) }
                case "fade_in", "fade_out":
                    if let r = range(false) {
                        lines.append(s.op == "fade_in" ? Said("impact.fadeIn", "Fades in over %1$@ %2$@.", clock(secs(Frame(r.count))), inner: where_(r, len))
                                     : Said("impact.fadeOut", "Fades out over %1$@ %2$@.", clock(secs(Frame(r.count))), inner: where_(r, len)))
                    }
                case "gain":
                    let r = range(true) ?? 0..<len
                    let db = s.params["db"]?.double ?? 0
                    lines.append(Said("impact.gain", "Changes the level by %1$@%2$@ dB on %3$@ %4$@.",
                                      values: [.text(db < 0 ? "−" : "+"), Said.n(abs(db), 1), .text(clock(secs(Frame(r.count))))], inner: where_(r, len)))
                case "normalize":
                    let level: SaidValue = s.params["level"]?.double.map { Said.n($0) } ?? "?"
                    switch s.params["target"]?.string ?? "loudness" {
                    case "peak": lines.append(Said("impact.normalize.peak", "Sets the peak to %@ dBFS.", values: [level]))
                    case "true_peak": lines.append(Said("impact.normalize.truePeak", "Sets the true peak to %@ dBTP.", values: [level]))
                    default: lines.append(Said("impact.normalize.loudness", "Sets the loudness to %@ LUFS.", values: [level]))
                    }
                case "loudness_preset":
                    let preset = LoudnessPreset(rawValue: s.params["preset"]?.string ?? "")
                    // The preset by its key, so the window names it in its language.
                    let name = preset.map { Said(text: $0.title, keyed: KeyedMessage("preset.\($0.rawValue)")) } ?? Said("error.said", "%@", s.params["preset"]?.string ?? "?")
                    lines.append(Said("impact.preset", "Sets the loudness for %@; if the peaks don't allow the full target, it stops at the ceiling and says so.", inner: [name]))
                case "echo":
                    lines.append(removed < 0 ? Said("impact.echo.longer", "Adds an echo and makes the document %@ longer.", clock(secs(-removed)))
                                 : Said("impact.echo", "Adds an echo."))
                default:
                    if removed > 0 { removedTotal += removed; lines.append(Said("impact.removes", "%2$@: removes %1$@.", values: [.text(clock(secs(removed)))], inner: title(s.op))) }
                    else { lines.append(title(s.op)) }
                }
            }
        }
        let fraction = length0 > 0 ? Double(removedTotal) / Double(length0) : 0
        var warnings: [Said] = []
        if fraction > 0.2 {
            warnings.append(Said("impact.warning.fraction", "This removes %@ of the document.", "\(Int((fraction * 100).rounded())) %"))
        }
        let g = " " + goal.lowercased() + " "
        if removedTotal > 0, !removalWords.contains(where: { g.contains($0) }) {
            warnings.append(Said("impact.warning.notAsked", "Your request doesn't ask to remove anything, but this plan deletes audio."))
        }
        return PlanImpact(said: lines, removedSeconds: secs(removedTotal), fractionRemoved: fraction, warningsSaid: warnings)
    }
}

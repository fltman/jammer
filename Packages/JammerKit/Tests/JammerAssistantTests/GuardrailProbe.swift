import Foundation
import FoundationModels
import JammerAgent
import JammerCore
import Testing
@testable import JammerAssistant

/// Why Apple's model refused "remove the filler words and normalize to -16 LUFS" on Small Rooms, twice in two (the
/// coordinator, 2026-11-30, filming clip J1). `JAMMER_GUARDRAIL_PROBE=1`, under the model lock: each variant asked a few
/// times, refusal or plan printed. Not part of the gate.
@Suite("Guardrail probe", .serialized, .enabled(if: ProcessInfo.processInfo.environment["JAMMER_GUARDRAIL_PROBE"] != nil))
struct GuardrailProbe {
    static let smallRooms = "Welcome back to Small Rooms, the show about the places where people make things. I'm Chris, and today we're, um, we're talking about sound in tiny spaces. And our guest has built a recording booth inside a wardrobe. Welcome, Alice. Thank you. It's uh, it's honestly the best room in the flat now. So how does a wardrobe sound? I imagine it's, you know, very dry. Very dry. All the coats eat the echo, which is exactly what you want for a voice. What about noise? My fridge hums through every recording I make. Everyone has a fridge. I just switch it off for an hour, and I put a note on it, so I remember to turn it back on. That's, um, that's very good advice, actually. The other trick is to sit close to the microphone, about a hand's width away."

    static func project(transcript: Bool) -> Project {
        let info = AudioFileInfo(container: .wav, sampleFormat: .float32, bigEndian: false, channels: 1, sampleRate: 48_000,
                                 channelMask: nil, dataOffset: 0, frames: 48_000 * 88, chunks: [], bext: nil, ixml: nil, markers: [])
        let src = SourceRef(name: "Small Rooms", path: "/dev/null", info: info)
        var p = Project(source: src)
        p.tracks[0].name = "Small Rooms"
        if transcript {
            let tokens = smallRooms.split(separator: " ").map(String.init)
            let words = tokens.enumerated().map { i, t in Word(text: t, start: Frame(i * 12_000), end: Frame(i * 12_000 + 11_000)) }
            p.transcripts = [SourceTranscript(sourceID: src.id, language: "en-US", engine: "apple-dictation", words: words)]
        }
        return p
    }

    func ask(_ goal: String, transcript: Bool) async -> String {
        let p = Self.project(transcript: transcript)
        let context = AssistantContext(project: p, selection: nil, playhead: 0)
        do {
            let plan = try await OnDevicePlanner().plan(goal: goal, context: context, history: [], actions: AssistantCatalog.actions)
            return "plan: " + plan.steps.map { s in s.op + "(" + s.params.map { "\($0.key)=\(AssistantEval.text($0.value))" }.sorted().joined(separator: ", ") + ")" }.joined(separator: "; ")
                + (plan.dropped.isEmpty ? "" : " dropped: \(plan.dropped)")
        } catch {
            if case LanguageModelError.guardrailViolation(let v) = error { return "REFUSED (guardrailViolation: \(v.debugDescription))" }
            if OnDevicePlanner.isRefusal(error) { return "REFUSED (\(error))" }
            return "error: \(error)"
        }
    }

    @Test("Each request with and without the transcript in DOCUMENT")
    func probe() async {
        let goals = ["remove the filler words and normalize to -16 LUFS", "remove the filler words", "normalize to -16 LUFS",
                     "remove the ums and uhs and make it -16 LUFS"]
        for g in goals {
            for transcript in [true, false] {
                var out: [String] = []
                for _ in 0..<3 { out.append(await ask(g, transcript: transcript)) }
                print("PROBE | \(g) | transcript: \(transcript) | " + out.joined(separator: " || "))
            }
        }
    }
}

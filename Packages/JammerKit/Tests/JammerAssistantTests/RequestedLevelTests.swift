import Foundation
import FoundationModels
import JammerAgent
import JammerCore
import Testing
@testable import JammerAssistant

/// What the small model got wrong with "remove the filler words and normalize to -16 LUFS" on Small Rooms (the coordinator,
/// 2026-11-30, filming clip J1; the model's answers as GuardrailProbe printed them): a normalize without a level was left
/// out, one with level 0 would have run, and remove_fillers' extra words came from the transcript.
@Suite("The request's own level and words")
struct RequestedLevelTests {
    @Test("The one LUFS figure a request gives: −16 in its spellings; none, or two different ones, is none")
    func lufs() {
        #expect(PlanParser.requestedLUFS("remove the filler words and normalize to -16 LUFS") == -16)
        #expect(PlanParser.requestedLUFS("make it −16 lufs") == -16)
        #expect(PlanParser.requestedLUFS("normalisera till 16 LUFS") == -16)
        #expect(PlanParser.requestedLUFS("to -23,5 LUFS") == -23.5)
        #expect(PlanParser.requestedLUFS("normalize to -16 LUFS, not -14 LUFS") == nil)
        #expect(PlanParser.requestedLUFS("normalize the peaks to -1 dB") == nil)
    }

    func decode(_ json: String, goal: String) throws -> AssistantPlan {
        let plan = try OnDevicePlanner.decode(try GeneratedContent(json: json), actions: AssistantCatalog.actions, goal: goal)
        return PlanParser.augment(goal: goal, plan: plan)
    }

    @Test("A normalize the model left without a level, or gave level 0, takes the request's −16 LUFS; a peak normalize is left as it is")
    func normalize() throws {
        let goal = "remove the ums and uhs and make it -16 LUFS"
        let none = try decode(#"{"reply":"","steps":[{"op":"remove_fillers","args":[{"name":"words","value":"um,uh"}],"why":""},{"op":"normalize","args":[],"why":""}]}"#, goal: goal)
        #expect(none.dropped.isEmpty, "\(none.dropped)")
        #expect(none.steps.map(\.op) == ["remove_fillers", "normalize", "limit"])
        #expect(none.steps[1].params["level"] == .number(-16) && none.steps[1].params["target"] == .string("loudness"))
        let zero = try decode(#"{"reply":"","steps":[{"op":"normalize","args":[{"name":"target","value":"loudness"},{"name":"level","value":"0"}],"why":""}]}"#,
                              goal: "remove the filler words and normalize to -16 LUFS")
        #expect(zero.steps.first { $0.op == "normalize" }?.params["level"] == .number(-16))
        let spelled = try decode(#"{"reply":"","steps":[{"op":"normalize","args":[{"name":"target","value":"LUFS"}],"why":""}]}"#, goal: goal)
        #expect(spelled.dropped.isEmpty, "\(spelled.dropped)")
        #expect(spelled.steps.first { $0.op == "normalize" }?.params["level"] == .number(-16), "\(spelled.steps)")
        #expect(spelled.steps.first { $0.op == "normalize" }?.params["target"] == .string("loudness"))
        let peak = try decode(#"{"reply":"","steps":[{"op":"normalize","args":[{"name":"target","value":"peak"},{"name":"level","value":"-1"}],"why":""}]}"#,
                              goal: "normalize the peaks to -1 dB")
        #expect(peak.steps.first?.params["level"] == .number(-1) && peak.steps.first?.params["target"] == .string("peak"))
    }

    @Test("remove_fillers keeps only extra words the request says or that are filler words: none of the transcript's")
    func fillerWords() throws {
        let goal = "remove the filler words and normalize to -16 LUFS"
        let p = try decode(#"{"reply":"","steps":[{"op":"remove_fillers","args":[{"name":"words","value":"Welcome,um,uh,eh"}],"why":""},{"op":"normalize","args":[{"name":"target","value":"loudness"},{"name":"level","value":"-16"}],"why":""}]}"#, goal: goal)
        #expect(p.steps.first { $0.op == "remove_fillers" }?.params["words"] == nil, "only filler words were left: the default list has them")
        let whole = try decode(#"{"reply":"","steps":[{"op":"remove_fillers","args":[{"name":"words","value":"Welcome back to Small Rooms,the show about the places where people make things. I'm Chris,um"}],"why":""}]}"#, goal: "remove the filler words")
        #expect(whole.steps.first?.params["words"] == nil)
        let named = try decode(#"{"reply":"","steps":[{"op":"remove_fillers","args":[{"name":"words","value":"like,Welcome"}],"why":""}]}"#, goal: "remove the filler words and every like")
        #expect(named.steps.first?.params["words"] == .array([.string("like")]))
    }

    @Test("A refusal by Apple's model, as macOS 27 throws it and as before, is known as one; it is said with what to do about it")
    func refused() {
        #expect(OnDevicePlanner.isRefusal(LanguageModelError.guardrailViolation(.init(debugDescription: "test"))))
        #expect(OnDevicePlanner.isRefusal(LanguageModelSession.GenerationError.guardrailViolation(.init(debugDescription: "test"))))
        #expect(!OnDevicePlanner.isRefusal(LanguageModelError.contextSizeExceeded(.init(contextSize: 1, tokenCount: 2, debugDescription: "test"))))
        #expect(!OnDevicePlanner.isRefusal(AssistantError.badResponse))
        let e = AssistantError.unavailable(OnDevicePlanner.refused)
        #expect(e.errorDescription?.contains("Say it another way") == true && e.errorDescription?.contains("another model") == true)
        #expect(OnDevicePlanner.refused.keyed.key == "error.assistant.refused")
    }

    @Test("The second wording after a refusal: the document said shorter, the instructions without their examples; the request and the actions unchanged")
    func secondWording() {
        let info = AudioFileInfo(container: .wav, sampleFormat: .float32, bigEndian: false, channels: 1, sampleRate: 48_000,
                                 channelMask: nil, dataOffset: 0, frames: 48_000 * 10, chunks: [], bext: nil, ixml: nil, markers: [])
        var c = AssistantContext(project: Project(source: SourceRef(name: "Small Rooms", path: "/dev/null", info: info)), selection: nil, playhead: 0)
        #expect(c.rendered.contains("- playhead:") && c.rendered.contains("- selection: none"))
        c.compact = true
        #expect(!c.rendered.contains("- playhead:") && !c.rendered.contains("- selection") && c.rendered.contains("- length: 10.00 s"))
        c.selection = (1, 2)
        #expect(c.rendered.contains("- selection: 1.00–2.00 s"), "a selection is always said")
        let full = AssistantPrompt.instructions(AssistantCatalog.actions), plain = AssistantPrompt.instructions(AssistantCatalog.actions, examples: false)
        #expect(full.contains("Examples:") && !plain.contains("Examples:") && !plain.contains("add_marker(name=Chapter 2"))
        #expect(plain.contains("ACTIONS (* = required):") && plain.contains("- remove_fillers("))
    }

    @Test("A normalize to a loudness is followed by a limit at −1 dBTP, a step of its own; not when the request speaks of the peaks or a limiter, nor after a peak normalize or a preset")
    func peakGuard() {
        let n = PlannedStep(op: "normalize", params: ["target": .string("loudness"), "level": .number(-16)])
        let p = PlanParser.augment(goal: "make it -16 LUFS", plan: AssistantPlan(reply: "", steps: [n]))
        #expect(p.steps.map(\.op) == ["normalize", "limit"])
        #expect(p.steps[1].params["ceiling"] == .number(-1) && p.steps[1].why == PlanParser.peakGuardWhy)
        #expect(PlanParser.augment(goal: "make it -16 LUFS without touching the peaks", plan: AssistantPlan(reply: "", steps: [n])).steps.map(\.op) == ["normalize"])
        #expect(PlanParser.augment(goal: "make it -16 LUFS with a limiter at -2 dBTP", plan: AssistantPlan(reply: "", steps: [n, PlannedStep(op: "limit", params: ["ceiling": .number(-2)])])).steps.map(\.op) == ["normalize", "limit"])
        let peak = PlannedStep(op: "normalize", params: ["target": .string("peak"), "level": .number(-1)])
        #expect(PlanParser.augment(goal: "normalize to -1 dB", plan: AssistantPlan(reply: "", steps: [peak])).steps.map(\.op) == ["normalize"])
        // A gain that raises the level is guarded too; one that lowers it isn't.
        let up = PlannedStep(op: "gain", params: ["db": .number(6)]), down = PlannedStep(op: "gain", params: ["db": .number(-3)])
        #expect(PlanParser.augment(goal: "make it 6 dB louder", plan: AssistantPlan(reply: "", steps: [up])).steps.map(\.op) == ["gain", "limit"])
        #expect(PlanParser.augment(goal: "make it 3 dB quieter", plan: AssistantPlan(reply: "", steps: [down])).steps.map(\.op) == ["gain"])
    }

    @Test("A plan not yet run doesn't say it is done: such sentences go, in English and Swedish; a sentence about what will happen stays")
    func notDoneYet() {
        #expect(ReplyGuard.claimsDone("I removed the filler words and normalized to -16 LUFS."))
        #expect(ReplyGuard.claimsDone("I've normalized the episode.") && ReplyGuard.claimsDone("Done.") && ReplyGuard.claimsDone("The ums have been removed."))
        #expect(ReplyGuard.claimsDone("Jag har tagit bort alla ehm.") && ReplyGuard.claimsDone("Klart!") && ReplyGuard.claimsDone("Fyllnadsorden har tagits bort."))
        #expect(!ReplyGuard.claimsDone("I'll remove the filler words and bring it to -16 LUFS.") && !ReplyGuard.claimsDone("Removing the filler words."))
        #expect(!ReplyGuard.claimsDone("Jag tar bort alla ehm och normaliserar."))
        let info = AudioFileInfo(container: .wav, sampleFormat: .float32, bigEndian: false, channels: 1, sampleRate: 48_000,
                                 channelMask: nil, dataOffset: 0, frames: 48_000 * 10, chunks: [], bext: nil, ixml: nil, markers: [])
        let c = AssistantContext(project: Project(source: SourceRef(name: "A", path: "/dev/null", info: info)), selection: nil, playhead: 0)
        let plan = AssistantPlan(reply: "I removed the filler words. I'll keep the peaks under control.", steps: [PlannedStep(op: "remove_fillers")])
        #expect(ReplyGuard.checked(plan, goal: "remove the ums and uhs", context: c).reply == "I'll keep the peaks under control.")
    }
}

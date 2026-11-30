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
        #expect(none.steps.map(\.op) == ["remove_fillers", "normalize"])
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
}

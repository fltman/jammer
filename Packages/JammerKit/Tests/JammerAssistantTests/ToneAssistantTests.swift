import Foundation
import JammerAgent
import JammerCore
import Testing
@testable import JammerAssistant

/// "jag skulle vilja förstärka den här epadunklåten med extrem bas", then "mer bas" and "more bass" (Anders, 2026-12-18):
/// a plan with a cut-only band that couldn't run, and two answers of "What should I change?" in English, the model never
/// asked. Bass and Treble (`tone`) is the assistant's now.
@Suite("The assistant and Bass and Treble")
struct ToneAssistantTests {
    let actions = AssistantCatalog.actions

    @Test("Short requests about bass and treble reach the model; one in Swedish is taken for Swedish")
    func guardrail() {
        for goal in ["mer bas", "more bass", "mindre diskant", "less treble", "lite mer bas tack", "boost the bass", "make it brighter"] {
            #expect(PlanParser.guardrail(goal) == nil, "\(goal)")
        }
        // Still vague, and still answered in the request's language.
        #expect(PlanParser.guardrail("gör den bättre")?.hasPrefix("Vad vill du") == true)
        #expect(PlanParser.guardrail("make it better")?.hasPrefix("What should") == true)
        #expect(PlanParser.guardrail("mer")?.hasPrefix("Vad vill du") == true, "\"mer\" alone is Swedish")
    }

    @Test("The action is offered, to the on-device model only when the request speaks of the tone (\"repair\" isn't \"air\")")
    func offered() {
        #expect(actions.contains { $0.name == "tone" && $0.kind == .step && !$0.destructive })
        #expect(AssistantCatalog.forOnDevice(actions, goal: "mer bas").contains { $0.name == "tone" })
        #expect(AssistantCatalog.forOnDevice(actions, goal: "förstärk med extremmbas som slår i bröstet").contains { $0.name == "tone" })
        #expect(!AssistantCatalog.forOnDevice(actions, goal: "repair the clicks").contains { $0.name == "tone" })
        #expect(!AssistantCatalog.forOnDevice(actions, goal: "remove frequencies over 8 kHz").contains { $0.name == "tone" })
        #expect(AssistantPrompt.instructions(actions).contains("- tone("))
    }

    @Test("The strip by its name or number, the master by its words; one that is neither stays for the step to refuse")
    func strips() throws {
        var project = ReplyGuardTests.project
        let music = try project.addBus(name: "Music")
        let c = AssistantContext(project: project, selection: nil, playhead: 0)
        func step(_ args: [(String, String)]) -> PlannedStep? { PlanParser.typed(op: "tone", args: args, why: "", actions: actions, context: c) }
        #expect(step([("bass", "6")])?.params == ["bass": .number(6)])
        #expect(step([("strip", "master"), ("bass", "6")])?.params["strip"] == .string("master"))
        #expect(step([("strip", "hela låten"), ("bass", "6")])?.params["strip"] == .string("master"))
        #expect(step([("strip", "1"), ("treble", "-3")])?.params["strip"] == .string(project.tracks[0].id.uuidString))
        #expect(step([("strip", "Music"), ("bass", "3")])?.params["strip"] == .string(music.id.uuidString))
        #expect(step([("strip", "Drums"), ("bass", "3")])?.params["strip"] == .string("Drums"))
        #expect(step([("bass", "40")])?.params["bass"] == .number(18), "out of range: the nearest allowed value")
    }

    @Test("More bass or treble comes with the master's limiter, shown and not asked about; less isn't, nor a request about the peaks")
    func limiterAfter() {
        let up = PlanParser.augment(goal: "mer bas", plan: AssistantPlan(reply: "", steps: [PlannedStep(op: "tone", params: ["bass": .number(6)])]))
        #expect(up.steps.map(\.op) == ["set_master", "tone"], "first, so the tone finds it on")
        #expect(up.steps[0].params == ["limiter": .bool(true)] && up.steps[0].why == PlanParser.toneGuardWhy)
        #expect(up.unasked(goal: "mer bas", actions: actions).isEmpty)
        #expect(!up.needsConfirmation(goal: "mer bas", actions: actions), "more bass runs at once")
        let down = PlanParser.augment(goal: "mindre bas", plan: AssistantPlan(reply: "", steps: [PlannedStep(op: "tone", params: ["bass": .number(-4)])]))
        #expect(down.steps.map(\.op) == ["tone"])
        let peaks = PlanParser.augment(goal: "more bass, no limiter", plan: AssistantPlan(reply: "", steps: [PlannedStep(op: "tone", params: ["bass": .number(6)])]))
        #expect(peaks.steps.map(\.op) == ["tone"])
        // A set_master that the model planned itself is the request's, and asked about when the request doesn't name it.
        let own = AssistantPlan(reply: "", steps: [PlannedStep(op: "tone", params: ["bass": .number(6)]), PlannedStep(op: "set_master", params: ["gainDB": .number(-3)])])
        #expect(PlanParser.augment(goal: "mer bas", plan: own).steps.count == 2)
        #expect(own.unasked(goal: "mer bas", actions: actions).map(\.op) == ["set_master"])
    }

    @Test("The document's tone is said to the model, read from the plugin")
    func context() throws {
        var project = ReplyGuardTests.project
        project.master.inserts = try ToneEQ.applying(ToneEQ.Setting(bass: 6, treble: -2.5), to: [], channels: 2, sampleRate: 48_000)
        var c = AssistantContext(project: project, selection: nil, playhead: 0)
        #expect(!c.rendered.contains("bass and treble"), "not read on the way (the main thread builds the context)")
        c.tones = AssistantContext.tones(of: project)
        #expect(c.rendered.contains("- bass and treble (tone): master bass +6 dB, treble -2.5 dB"), "\(c.rendered)")
    }
}

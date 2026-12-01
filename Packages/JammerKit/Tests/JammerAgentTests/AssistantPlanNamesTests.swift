import Foundation
import Testing
@testable import JammerAgent
import JammerAssistant
import JammerCore

/// A step of the assistant's plan names its settings and a loudness preset in the window's language: "Radera: början 2 s,
/// slut 4 s", not "Radera: end 4, start 2" (the accessibility pass, 2026-12-01). The app looks them up by name
/// (`param.<name>`, `preset.<id>`), so nothing would say a missing one was missing: every parameter of every operation
/// in the schema and every preset has its entry in English and Swedish, and there is no entry for one that isn't there.
@Suite("The plan's parameter and preset names")
struct AssistantPlanNamesTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardized

    static func catalogue() throws -> [String: [String: Any]] {
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: repo.appending(path: "App/Localizable.xcstrings"))) as? [String: Any]
        return catalog?["strings"] as? [String: [String: Any]] ?? [:]
    }
    static func value(_ entry: [String: Any]?, _ lang: String) -> String? {
        ((entry?["localizations"] as? [String: Any])?[lang] as? [String: Any]).flatMap { ($0["stringUnit"] as? [String: Any])?["value"] as? String }
    }

    @Test("Every parameter of every operation has a name in English and Swedish, and no name is for a parameter that isn't there")
    func parameters() throws {
        let strings = try Self.catalogue()
        // The steps and the jobs a plan can name (transcribe, export, Suno…), the plugin scan among them, and the assistant's
        // own actions (remove_silences' shortest pause: the site's picture of the plan read "min_length 1", 2026-12-01).
        let operations: [String] = (Operations.all + Operations.fixedEndpoints + [Operations.scanEndpoint]).flatMap { $0.params.map(\.name) }
        let own: [String] = AssistantCatalog.macros.flatMap { $0.params.map(\.name) }
        let names = Set(operations + own)
        #expect(names.contains("start") && names.count > 100, "the schema's parameters were read (\(names.count))")
        for name in names.sorted() {
            let entry = strings["param.\(name)"]
            #expect(Self.value(entry, "en")?.isEmpty == false, "param.\(name) has no English")
            #expect(Self.value(entry, "sv")?.isEmpty == false, "param.\(name) has no Swedish")
        }
        let keys = Set(strings.keys.filter { $0.hasPrefix("param.") && !$0.hasPrefix("param.value.") }.map { String($0.dropFirst("param.".count)) })
        #expect(keys.subtracting(names).isEmpty, "names for parameters no operation has: \(keys.subtracting(names).sorted())")
        #expect(Self.value(strings["param.start"], "sv") == "början")
    }

    @Test("Every loudness preset has a title in English (the schema's) and Swedish, and no other preset has one")
    func presets() throws {
        let strings = try Self.catalogue()
        for p in LoudnessPreset.allCases {
            let entry = strings["preset.\(p.rawValue)"]
            #expect(Self.value(entry, "en") == p.title, "preset.\(p.rawValue): the catalogue's English isn't the preset's title")
            #expect(Self.value(entry, "sv")?.isEmpty == false, "preset.\(p.rawValue) has no Swedish")
        }
        let keys = Set(strings.keys.filter { $0.hasPrefix("preset.") })
        #expect(keys == Set(LoudnessPreset.allCases.map { "preset.\($0.rawValue)" }), "preset keys for no preset: \(keys.sorted())")
    }
}

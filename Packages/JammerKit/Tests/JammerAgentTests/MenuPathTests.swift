import Foundation
import Testing

/// The app's own texts point to menus ("choose Speech › Find Speakers"), in English and Swedish. When the Audio menu
/// was split (2026-11-25) a dozen of them kept the old place, and a Swedish one named the menu in English (found
/// 2026-11-30 looking at the Swedish peaks warning). Each text that names a menu bar's menu and an item after it must
/// name an item that is in that menu: the kept copy of the menus (Config/menus-en.txt, read from the app), and for
/// Swedish the same menus through the catalogue's Swedish titles.
@Suite("The texts name menus that exist")
struct MenuPathTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardized

    @Test("Every \"Menu › Item\" in the catalogue, in English and Swedish, names an item of that menu")
    func paths() throws {
        let menus = try String(contentsOf: Self.repo.appending(path: "Config/menus-en.txt"), encoding: .utf8)
            .split(separator: "\n").map { String($0.split(separator: "\t").first ?? "").trimmingCharacters(in: .whitespaces) }
            .filter { $0.contains(" › ") }
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.repo.appending(path: "App/Localizable.xcstrings"))) as? [String: Any]
        let strings = catalog?["strings"] as? [String: [String: Any]] ?? [:]
        func value(_ entry: [String: Any], _ lang: String) -> String? {
            ((entry["localizations"] as? [String: Any])?[lang] as? [String: Any]).flatMap { ($0["stringUnit"] as? [String: Any])?["value"] as? String }
        }
        // An English title's Swedish one: the first key (by name) whose English is that title.
        var swedish: [String: String] = [:]
        for key in strings.keys.sorted() {
            guard let e = strings[key], let en = value(e, "en"), let sv = value(e, "sv"), en.count < 60, swedish[en] == nil else { continue }
            swedish[en] = sv
        }
        // Each menu and the items directly in it, without a trailing ellipsis; the app menu (Jämmer › Settings…) is left
        // out, since texts name the settings' tabs after it.
        var items: [String: Set<String>] = ["en": [], "sv": []]
        var tops: [String: Set<String>] = ["en": [], "sv": []]
        for path in menus {
            let parts = path.components(separatedBy: " › ")
            guard parts.count >= 2, parts[0] != "Jämmer" else { continue }
            for (lang, tr) in [("en", { (s: String) in s }), ("sv", { (s: String) in swedish[s] ?? s })] {
                tops[lang]!.insert(tr(parts[0]))
                items[lang]!.insert(tr(parts[0]) + " › " + tr(parts[1]).replacingOccurrences(of: "…", with: ""))
            }
        }
        #expect(items["en"]!.contains("Speech › Find Speakers") && items["sv"]!.contains("Tal › Hitta talare"), "the menus were read")
        var checked = 0
        for (key, entry) in strings {
            for lang in ["en", "sv"] {
                guard let text = value(entry, lang), text.contains(" › ") else { continue }
                for top in tops[lang]! {
                    var rest = text[...]
                    while let r = rest.range(of: top + " › ") {
                        // Only a menu's title as a word of its own ("Speech ›", not "Text-to-Speech ›").
                        let before = r.lowerBound == text.startIndex ? nil : text[text.index(before: r.lowerBound)]
                        let after = String(text[r.lowerBound...])
                        // Nor one deeper in a path that starts elsewhere ("System Settings › Sound › Input").
                        let deeper = text[..<r.lowerBound].hasSuffix("› ")
                        if !deeper, before == nil || !(before!.isLetter || before! == "-") {
                            checked += 1
                            #expect(items[lang]!.contains { after.hasPrefix($0) },
                                    "\(key) (\(lang)): \"\(after.prefix(60))\" names no item of the \(top) menu")
                        }
                        rest = text[r.upperBound...]
                    }
                }
            }
        }
        #expect(checked > 20, "the texts' menu paths were found (\(checked))")
    }

    /// The omnibar's last row runs View › Ask the Assistant, so VoiceOver and the eye read the command's own name there:
    /// "Ask the assistant: …" was a name no menu had (the accessibility pass, 2026-12-01, after Glimmer's 5d5cd28).
    /// The menu item changes its title with the panel, so the kept menus can't hold it; the catalogue can.
    @Test("The omnibar's row that asks the assistant starts with the menu item's name, in English and Swedish")
    func omnibarAsk() throws {
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.repo.appending(path: "App/Localizable.xcstrings"))) as? [String: Any]
        let strings = catalog?["strings"] as? [String: [String: Any]] ?? [:]
        func value(_ key: String, _ lang: String) -> String? {
            ((strings[key]?["localizations"] as? [String: Any])?[lang] as? [String: Any]).flatMap { ($0["stringUnit"] as? [String: Any])?["value"] as? String }
        }
        for lang in ["en", "sv"] {
            let item = try #require(value("view.askAssistant", lang)), row = try #require(value("omnibar.ask", lang))
            #expect(row.hasPrefix(item + ":"), "omnibar.ask (\(lang)) \"\(row)\" doesn't start with the menu item \"\(item)\"")
        }
    }
}

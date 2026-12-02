import Foundation
import Testing

/// Jämmer's accent is the icon's turquoise, #2ef2d8, wherever a control is accented: set as the app's AccentColor, so a
/// standard control (a default button, a focus ring, a selection, a checkbox, a slider, a link) never falls back to the
/// system's blue, and never written as the system's colours in the app's own code. The pictures are checked by
/// scripts/accent-shots.sh (build/tools/bluescan); this holds the sources to it.
@Suite("The accent colour")
struct AccentColorTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardized

    /// The relative luminance of an sRGB colour (WCAG 2).
    static func luminance(_ c: (Double, Double, Double)) -> Double {
        func ch(_ v: Double) -> Double { v <= 0.039_28 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.212_6 * ch(c.0) + 0.715_2 * ch(c.1) + 0.072_2 * ch(c.2)
    }

    @Test("AccentColor is #2ef2d8 in a dark appearance and a darker turquoise that reads on white (at least 4.5:1) in a light one, and the app is built with it as its accent")
    func asset() throws {
        let url = Self.repo.appending(path: "App/Assets.xcassets/AccentColor.colorset/Contents.json")
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let colors = try #require(json["colors"] as? [[String: Any]])
        /// "0x2E" and the like, as 0…255; -1 for what isn't one.
        func rgb(_ entry: [String: Any]) -> [Int] {
            let c = (entry["color"] as? [String: Any])?["components"] as? [String: String] ?? [:]
            return ["red", "green", "blue"].map { k in c[k].flatMap { Int($0.dropFirst(2), radix: 16) } ?? -1 }
        }
        let dark = try #require(colors.first { ($0["appearances"] as? [[String: String]])?.contains { $0["value"] == "dark" } == true })
        let light = try #require(colors.first { $0["appearances"] == nil })
        let d: [Int] = rgb(dark), l: [Int] = rgb(light)
        #expect(d == [0x2E, 0xF2, 0xD8], "the dark appearance is the icon's turquoise")
        let lum: Double = Self.luminance((Double(l[0]) / 255, Double(l[1]) / 255, Double(l[2]) / 255))
        let contrast: Double = 1.05 / (lum + 0.05)
        #expect(contrast >= 4.5, "the light shade on white: \(contrast):1")
        let project = try String(contentsOf: Self.repo.appending(path: "project.yml"), encoding: .utf8)
        #expect(project.contains("ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME: AccentColor"))
        let theme = try String(contentsOf: Self.repo.appending(path: "App/Theme.swift"), encoding: .utf8)
        #expect(theme.contains("NSColor(srgbRed: 0x2E / 255, green: 0xF2 / 255, blue: 0xD8 / 255, alpha: 1)"), "Theme.neon is the same turquoise")
    }

    @Test("No code in the app writes the system's blue or its accent where Jämmer's colour belongs")
    func sources() throws {
        let app = Self.repo.appending(path: "App")
        let files = try #require(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(files.count > 50)
        // The system's colours by name, a button styled as a link (drawn in the system's link colour, which is blue
        // whatever the accent: the mixer's "Add Plugin…" was, found by bluescan), and a Link not given Jämmer's colour.
        let pattern = try Regex(#"\.(systemBlue|blue|controlAccentColor|linkColor|keyboardFocusIndicatorColor)\b|buttonStyle\(\.link\)|\bLink\((?!.*foregroundStyle\(Theme\.neonColor\))"#)
        var found: [String] = []
        for f in files {
            for (n, line) in try String(contentsOf: f, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") && line.contains(pattern) {
                found.append("\(f.lastPathComponent):\(n + 1): \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        #expect(found.isEmpty, "the system's blue or accent, where Theme.neon or the AccentColor belongs:\n\(found.joined(separator: "\n"))")
    }

    /// macOS gives the app's AccentColor only while the system accent is Multicolor; with the user's own choice, the
    /// system's colour wins wherever the app sets none. So every SwiftUI root is tinted where it is hosted (Accent), and
    /// AppKit's windows and sheets as they appear (Accent.watchWindows). scripts/accent-shots.sh checks it in pictures with
    /// a purple system accent.
    @Test("Every SwiftUI root is hosted through Accent (tinted with Jämmer's colour), and AppKit's windows are tinted from launch")
    func roots() throws {
        let app = Self.repo.appending(path: "App")
        let files = try #require(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "Accent.swift" }
        let pattern = try Regex(#"NSHostingController\(rootView:|NSHostingView\(rootView:|\.rootView\s*=[^=]"#)
        var found: [String] = []
        for f in files {
            for (n, line) in try String(contentsOf: f, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") && line.contains(pattern) {
                found.append("\(f.lastPathComponent):\(n + 1): \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        #expect(found.isEmpty, "SwiftUI hosted without Jämmer's tint (use Accent.hosting, Accent.hostingView or TintedHost):\n\(found.joined(separator: "\n"))")
        // The one hosting view of its own type: its content tints itself.
        let headers = try String(contentsOf: app.appending(path: "TrackHeaders.swift"), encoding: .utf8)
        #expect(headers.contains("headers.tint(Theme.neonColor)"))
        let launch = try String(contentsOf: app.appending(path: "JammerApp.swift"), encoding: .utf8)
        #expect(launch.contains("Accent.watchWindows()"))
        let slider = try String(contentsOf: app.appending(path: "ResettableSlider.swift"), encoding: .utf8)
        #expect(slider.contains("s.trackFillColor = Theme.neon"))
    }

    /// AppKit draws an NSAlert's default button in the system accent whatever the app asks, so every question is a
    /// JammerAlert (App/JammerAlert.swift), with NSAlert's interface and Jämmer's buttons.
    @Test("No question in the app is an NSAlert: every one is a JammerAlert")
    func alerts() throws {
        let app = Self.repo.appending(path: "App")
        let files = try #require(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "JammerAlert.swift" }
        var found: [String] = [], uses = 0
        for f in files {
            for (n, line) in try String(contentsOf: f, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                if line.contains("NSAlert(") { found.append("\(f.lastPathComponent):\(n + 1): \(line.trimmingCharacters(in: .whitespaces))") }
                if line.contains("JammerAlert()") { uses += 1 }
            }
        }
        #expect(found.isEmpty, "an NSAlert, whose default button takes the system accent:\n\(found.joined(separator: "\n"))")
        #expect(uses >= 30, "the questions were read (\(uses))")
    }
}

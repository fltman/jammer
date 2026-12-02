import AppKit
import SwiftUI
import Testing
@testable import JammerControls

/// A text field's binding follows a text an assistive app sets as its AXValue (`AXValueFollower`, COMFORT 83: in the
/// Mixer, a bus name set by Voice Control showed in the field and Add Bus stayed off). Off-screen: a SwiftUI field in a
/// window that is never shown, given a text the way an AX write leaves it, through the cell's accessibility setter.
@MainActor
@Suite("A value set through accessibility reaches the field's binding")
struct AXValueFollowerTests {
    final class Box: ObservableObject { @Published var text = "" }

    enum Kind { case plain, secure, vertical }

    /// A field as the Mixer's name field is built (a bordered field beside a button), and another below it that the
    /// follower must not take for its own.
    struct Row: View {
        @ObservedObject var box: Box
        let kind: Kind
        let follows: Bool
        var body: some View {
            VStack {
                HStack {
                    Group {
                        switch (kind, follows) {
                        case (.plain, true): TextField("Name", text: $box.text).followsAccessibilityValue($box.text)
                        case (.plain, false): TextField("Name", text: $box.text)
                        case (.secure, true): SecureField("Key", text: $box.text).followsAccessibilityValue($box.text)
                        case (.secure, false): SecureField("Key", text: $box.text)
                        case (.vertical, true): TextField("Ask", text: $box.text, axis: .vertical).followsAccessibilityValue($box.text)
                        case (.vertical, false): TextField("Ask", text: $box.text, axis: .vertical)
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    Button("Add Bus") {}.disabled(box.text.isEmpty)
                }
                TextField("Other", text: .constant("other")).frame(width: 200)
            }
            .padding()
        }
    }

    static func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }

    /// The window (kept by the caller), the field's NSTextField and the follower, if any.
    static func host(_ box: Box, _ kind: Kind = .plain, follows: Bool) throws -> (NSWindow, NSTextField, AXValueFollowerView?) {
        let host = NSHostingView(rootView: Row(box: box, kind: kind, follows: follows))
        host.frame = NSRect(x: 0, y: 0, width: 420, height: 140)
        // Titled, so that the field can be made first responder (edited) as in a window or sheet.
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let field = all(host).compactMap { $0 as? NSTextField }.first { $0.isEditable && $0.stringValue != "other" }
        return (window, try #require(field), all(host).compactMap { $0 as? AXValueFollowerView }.first)
    }

    /// One turn of the main queue: what was queued before it has run (no timer waited for).
    static func oneTurn() async { await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } } }

    /// What an assistive app talks to is the field's CELL: AppKit answers AXValue and sets it there.
    static func setAXValue(_ text: String, of field: NSTextField) throws {
        try #require(field.cell).setAccessibilityValue(text)
    }

    @Test("The decision takes only the field's own change, never the app's text in the binding")
    func decision() {
        var follow = TextFieldFollow("")
        #expect(follow.adopt(shown: "", bound: "") == nil)
        #expect(follow.adopt(shown: "Strings", bound: "") == "Strings", "set through AX: the field shows it, the binding doesn't")
        #expect(follow.adopt(shown: "Strings", bound: "Strings") == nil)
        #expect(follow.adopt(shown: "Strings", bound: "Brass") == nil, "the field didn't change: the binding's new text stays")
        #expect(follow.adopt(shown: "Brass", bound: "Brass") == nil)
        #expect(follow.adopt(shown: "Brass bus", bound: "Brass bus") == nil, "typing: the editor told the binding")
        #expect(follow.adopt(shown: "", bound: "Brass bus") == "", "emptied through AX")
    }

    @Test("The cell is the element an assistive app sets; the control isn't one")
    func cellIsTheElement() throws {
        let (window, field, _) = try Self.host(Box(), follows: false)
        defer { window.close() }
        let cell = try #require(field.cell)
        #expect(cell.isAccessibilityElement() && cell.accessibilityRole() == .textField)
        #expect(cell.isAccessibilitySelectorAllowed(#selector(NSCell.setAccessibilityValue(_:))), "AXValue is settable on the cell")
        #expect(!field.isAccessibilityElement())
    }

    @Test("Without the follower a value set through the cell never reaches the binding (the fault)", arguments: [Kind.plain, .secure, .vertical])
    func fault(_ kind: Kind) async throws {
        let box = Box()
        let (window, field, follower) = try Self.host(box, kind, follows: false)
        defer { window.close() }
        #expect(follower == nil)
        await Self.oneTurn()
        try Self.setAXValue("Strings", of: field)
        #expect(field.stringValue == "Strings", "the field shows it")
        try? await Task.sleep(for: .milliseconds(700))
        #expect(box.text == "", "no field editor, no controlTextDidChange: the binding keeps the old text")
    }

    @Test("With the follower the binding has it after one turn of the main queue; cleared clears it; the app's text stays", arguments: [Kind.plain, .secure, .vertical])
    func follows(_ kind: Kind) async throws {
        let box = Box()
        let (window, field, follower) = try Self.host(box, kind, follows: true)
        defer { window.close() }
        let view = try #require(follower)
        #expect(AXValueFollowerView.field(under: view) === field, "its own field, not the other one")
        await Self.oneTurn()   // it finds its field
        try Self.setAXValue("Strings", of: field)
        await Self.oneTurn()   // no half-second check waited for
        #expect(box.text == "Strings", "an Add Bus or Save pressed right after the AX set already has it")
        try Self.setAXValue("", of: field)
        await Self.oneTurn()
        #expect(box.text == "")
        box.text = "Brass"
        try? await Task.sleep(for: .milliseconds(100))
        await Self.oneTurn()
        #expect(box.text == "Brass" && view.check() == nil, "the app's own text isn't undone")
    }

    /// While the field is edited, `-[NSCell stringValue]` brings the cell up to date by calling its own setter; an
    /// observer that asked for the new value would set it again without end (Flimmer's crash). Reading the edited
    /// field's text must stay a plain read, and typing and the end of editing still reach the binding.
    @Test("An edited field with the follower is read without recursion, typing reaches the binding, and an AX set afterwards too")
    func editedField() async throws {
        let box = Box()
        let (window, field, _) = try Self.host(box, follows: true)
        defer { window.close() }
        await Self.oneTurn()
        #expect(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText("Voice", replacementRange: NSRange(location: 0, length: 0))
        for _ in 0..<3 {
            #expect(field.stringValue == "Voice")
            #expect(field.cell?.stringValue == "Voice")
        }
        await Self.oneTurn()
        #expect(box.text == "Voice")
        #expect(window.makeFirstResponder(nil))
        await Self.oneTurn()
        #expect(box.text == "Voice" && field.stringValue == "Voice")
        try Self.setAXValue("Strings", of: field)
        await Self.oneTurn()
        #expect(box.text == "Strings")
    }

    @Test("Never in the way: no clicks, no element of its own, a look at least every half second")
    func neverInTheWay() throws {
        let (window, _, follower) = try Self.host(Box(), follows: true)
        defer { window.close() }
        let view = try #require(follower)
        #expect(view.hitTest(NSPoint(x: 5, y: 5)) == nil)
        #expect(!view.isAccessibilityElement())
        #expect(AXValueFollowerView.interval <= 0.5)
    }

    // MARK: The app's fields

    nonisolated static let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../../App").standardizedFileURL

    /// Every SwiftUI `TextField(` or `SecureField(` in `text` (not AppKit's NSTextField, not in a comment) whose own
    /// modifier chain lacks `.followsAccessibilityValue(`: "file:line" for each.
    nonisolated static func unfollowed(in text: String, file: String) -> [String] {
        // Comments out, lines kept, so that line numbers stay.
        let code = Array(text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            guard let r = line.range(of: "//") else { return String(line) }
            return String(line[..<r.lowerBound])
        }.joined(separator: "\n"))
        func closing(_ open: Int) -> Int {
            let pairs: [Character: Character] = ["(": ")", "{": "}", "[": "]"]
            guard let close = pairs[code[open]] else { return open }
            var depth = 0, j = open
            while j < code.count {
                if code[j] == code[open] { depth += 1 } else if code[j] == close { depth -= 1; if depth == 0 { return j } }
                j += 1
            }
            return code.count - 1
        }
        func skipSpace(_ j: inout Int) { while j < code.count, code[j].isWhitespace { j += 1 } }
        var found: [String] = []
        var i = 0
        while i < code.count {
            let rest = code[i...]
            guard let name = ["SecureField(", "TextField("].first(where: { rest.starts(with: $0) }) else { i += 1; continue }
            let before = i > 0 ? code[i - 1] : " "
            if before.isLetter || before.isNumber || before == "." || before == "\"" { i += name.count; continue }
            var j = closing(i + name.count - 1) + 1
            var follows = false
            while true {
                skipSpace(&j)
                guard j < code.count, code[j] == "." else { break }
                j += 1
                var word = ""
                while j < code.count, code[j].isLetter || code[j].isNumber { word.append(code[j]); j += 1 }
                if word == "followsAccessibilityValue" { follows = true; break }
                skipSpace(&j)
                while j < code.count, code[j] == "(" || code[j] == "{" { j = closing(j) + 1; skipSpace(&j) }
            }
            if !follows { found.append("\(file):\(code[..<i].filter { $0 == "\n" }.count + 1)") }
            i += name.count
        }
        return found
    }

    @Test("The reader finds a field without the follower and nothing else")
    nonisolated func reader() {
        let text = """
        TextField("a", text: $a).followsAccessibilityValue($a)
        TextField("b", text: $b)
            .labelsHidden()
            .onSubmit { save() }
            .followsAccessibilityValue($b)
        TextField("c", text: Binding(get: { c }, set: { c = $0 }), axis: .vertical)
            .textFieldStyle(.plain)
        let field = NSTextField(string: "d")
        // TextField("e", text: $e)
        SecureField("f", text: $f)
        SecureField(saved ? "g" : "h", text: $g).accessibilityLabel("g").followsAccessibilityValue($g)
        TextField("i", text: $i).frame(width: 10).onKeyPress(.tab) { .handled }.followsAccessibilityValue($i)
        """
        #expect(Self.unfollowed(in: text, file: "x") == ["x:6", "x:10"])
    }

    @Test("Every SwiftUI TextField and SecureField in App/ follows its AXValue (the Mixer's bus name, the omnibar, the keys, the voice profile's name)")
    nonisolated func everyField() throws {
        var missing: [String] = [], fields = 0
        for name in try FileManager.default.contentsOfDirectory(atPath: Self.app.path).sorted() where name.hasSuffix(".swift") {
            let text = try String(contentsOf: Self.app.appending(path: name), encoding: .utf8)
            missing += Self.unfollowed(in: text, file: name)
            fields += text.components(separatedBy: ".followsAccessibilityValue(").count - 1
        }
        #expect(missing.isEmpty, "a SwiftUI field without .followsAccessibilityValue: \(missing)")
        #expect(fields >= 8, "the reader found the app's fields (\(fields))")
        let mixer = try String(contentsOf: Self.app.appending(path: "MixerView.swift"), encoding: .utf8)
        #expect(mixer.contains("TextField(L10n.text(\"mixer.new.name\"), text: $newBus)\n                    .followsAccessibilityValue($newBus)"),
                "the Mixer's name field, where it was seen, follows the binding Add Bus reads")
    }
}

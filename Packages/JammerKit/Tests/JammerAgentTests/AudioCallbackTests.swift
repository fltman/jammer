import Foundation
import Testing

/// Drömmer crashed on 2026-11-30 (EXC_BREAKPOINT in _dispatch_assert_queue_fail ← swift_task_isCurrentExecutor): a
/// CoreAudio listener written as a closure in a @MainActor class became a main-actor closure, CoreAudio called it on a
/// utility queue when the output changed, and Swift 6's runtime check stopped the app. Every closure Jämmer hands to the
/// audio system or a plugin for a callback is @Sendable (or a C function), so no such check is in it.
@Suite("Callbacks from the audio system are never main-actor closures")
struct AudioCallbackTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardized

    /// The calls whose closure the audio system or a plugin calls on a thread of its own.
    static let calls = ["AudioObjectPropertyListenerBlock = {", "AudioObjectAddPropertyListenerBlock(", "token(byAddingParameterObserver:",
                        "requestViewController {", "requestViewController(completionHandler:", "installTap(onBus:",
                        "AudioDeviceCreateIOProcIDWithBlock(", "MIDIInputPortCreateWithProtocol(", "MIDIClientCreateWithBlock(",
                        "AVAudioSinkNode(", "AVAudioSourceNode(", "AudioQueueNewInputWithDispatchQueue(", "AudioQueueNewOutputWithDispatchQueue("]

    func swiftFiles() -> [URL] {
        let dirs = ["App", "Packages/JammerKit/Sources"].map { Self.repo.appending(path: $0) }
        return dirs.flatMap { d -> [URL] in
            let e = FileManager.default.enumerator(at: d, includingPropertiesForKeys: nil)
            return (e?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" }
        }
    }

    @Test("Each closure given to a CoreAudio listener, an Audio Unit's observer or view, a tap or a MIDI port is @Sendable")
    func sendable() throws {
        var seen = 0
        for file in swiftFiles() {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (i, line) in lines.enumerated() where Self.calls.contains(where: line.contains) {
                if line.trimmingCharacters(in: .whitespaces).hasPrefix("//") { continue }
                // The call that registers a block declared just above (Output's listener) is that block's: checked there.
                if let r = line.range(of: "AudioObjectAddPropertyListenerBlock("), !line[r.upperBound...].prefix(while: { $0 != ")" }).contains("{") { continue }
                seen += 1
                #expect(line.contains("@Sendable") || line.contains("nonisolated"),
                        "\(file.lastPathComponent):\(i + 1): a callback closure without @Sendable: \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        #expect(seen >= 3, "the plugin window's view and observer and the output's listener are found (\(seen))")
    }
}

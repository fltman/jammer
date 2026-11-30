import Foundation
import JammerCore
import Testing
@testable import JammerSpeech

/// A stand-in provider that holds each request until the test lets it answer (`answerHeld`), so nothing in the tests
/// waits for a time: they wait for what happened (`until(.arrived, n)`, `until(.stopped, n)`). The coordinator,
/// 2026-11-30: the version that answered after two seconds, and waited at most four for a request, failed under load.
final class SlowProvider: URLProtocol, @unchecked Sendable {
    /// `stopped`: a request stopped before it was answered (the cancel reaching the provider).
    enum Event { case arrived, stopped }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var arrived = 0, stopped = 0, answered = 0
    /// How many requests, from the first, are answered at once ("early words") instead of being held.
    nonisolated(unsafe) static var answeredAtOnce = 0
    nonisolated(unsafe) private static var held: [SlowProvider] = []
    nonisolated(unsafe) private static var waiters: [(id: UUID, event: Event, count: Int, go: CheckedContinuation<Bool, Never>)] = []

    static func reset() { lock.withLock { arrived = 0; stopped = 0; answered = 0; answeredAtOnce = 0; held = [] } }
    static var counts: (arrived: Int, stopped: Int, answered: Int) { lock.withLock { (arrived, stopped, answered) } }
    static var session: URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [SlowProvider.self]
        return URLSession(configuration: c)
    }

    /// True once `count` requests have arrived, or been stopped: an event, with no time limit of its own. The suite's
    /// limit is the backstop: it cancels the test, and a wait for what never happened then answers false, so the test
    /// fails rather than hangs.
    @discardableResult
    static func until(_ event: Event, _ count: Int) async -> Bool {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (go: CheckedContinuation<Bool, Never>) in
                let now = lock.withLock { () -> Bool in
                    if (event == .arrived ? arrived : stopped) >= count { return true }
                    if Task.isCancelled { return false }
                    waiters.append((id, event, count, go))
                    return false
                }
                if now { go.resume(returning: true) } else if Task.isCancelled, !lock.withLock({ waiters.contains { $0.id == id } }) { go.resume(returning: false) }
            }
        } onCancel: {
            let w = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
                guard let i = waiters.firstIndex(where: { $0.id == id }) else { return nil }
                return waiters.remove(at: i).go
            }
            w?.resume(returning: false)
        }
    }

    private static func signal() {
        let ready = lock.withLock { () -> [CheckedContinuation<Bool, Never>] in
            var out: [CheckedContinuation<Bool, Never>] = []
            waiters.removeAll { w in
                guard (w.event == .arrived ? arrived : stopped) >= w.count else { return false }
                out.append(w.go)
                return true
            }
            return out
        }
        for go in ready { go.resume(returning: true) }
    }

    /// The provider answers what it holds now: a late answer, after the stop. One that was stopped is not answered.
    static func answerHeld() {
        let now = lock.withLock { () -> [SlowProvider] in defer { held = [] }; return held }
        for p in now { p.answer("late words") }
    }

    private var cancelled = false, finished = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let early = Self.lock.withLock { () -> Bool in
            Self.arrived += 1
            if Self.arrived <= Self.answeredAtOnce { return true }
            Self.held.append(self)
            return false
        }
        if early { answer("early words") }
        Self.signal()
    }
    private func answer(_ text: String) {
        guard Self.lock.withLock({ () -> Bool in guard !cancelled else { return false }; finished = true; Self.answered += 1; return true }) else { return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"text":"\#(text)"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    /// URLSession calls this for every request when it ends, answered or not: only one stopped before its answer counts.
    override func stopLoading() {
        Self.lock.withLock { cancelled = true; if !finished { Self.stopped += 1 } }
        Self.signal()
    }
}

@Suite("A paid request canceled after it left the app (SIBLINGS.md §2)", .serialized, .timeLimit(.minutes(1)))
struct PaidCancelTests {
    @Test("Canceled while the stand-in provider holds the request: the request had arrived, it is stopped, the late answer is refused, and the transcription throws instead of returning words")
    func transcriptionCanceled() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "jammer-paidcancel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = try OpenAITranscriptionTests.source(dir)
        SlowProvider.reset()
        let engine = OpenAITranscription(endpoint: URL(string: "https://stand-in.invalid/v1")!, model: "m", key: { "test-key" }, session: SlowProvider.session)
        let task = Task { try await engine.transcribe(src, pool: SourcePool(), locale: Locale(identifier: "sv-SE")) { _ in } }
        // The request has reached the provider (it has left the app): then cancel.
        #expect(await SlowProvider.until(.arrived, 1), "the request never reached the provider")
        task.cancel()
        // The request is stopped at the provider; then its late answer, which is refused (and which lets a request that
        // wasn't stopped finish, so that a failure here is said instead of hanging).
        let stopped = await SlowProvider.until(.stopped, 1)
        SlowProvider.answerHeld()
        let outcome = await task.result
        #expect(stopped, "the cancel never stopped the request at the provider")
        let c = SlowProvider.counts
        #expect(c.stopped >= 1 && c.answered == 0, "stopped \(c.stopped), answered \(c.answered)")
        if case .success(let t) = outcome { Issue.record("words came back: \(t.words.map(\.text))") }
    }

    @Test("Canceled in the second piece, after the first was answered: the first piece's words, paid for, come back with the stop; the second's answer is not fetched")
    func stoppedAfterAPiece() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "jammer-paidcancel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = try OpenAITranscriptionTests.source(dir)
        SlowProvider.reset()
        SlowProvider.answeredAtOnce = 1
        var engine = OpenAITranscription(endpoint: URL(string: "https://stand-in.invalid/v1")!, model: "m", key: { "test-key" }, session: SlowProvider.session)
        engine.maxSeconds = 20
        let e = engine
        let task = Task { try await e.transcribe(src, pool: SourcePool(), locale: Locale(identifier: "sv-SE")) { _ in } }
        // The first piece answered, the second has left: then cancel.
        #expect(await SlowProvider.until(.arrived, 2), "the second piece never left")
        task.cancel()
        let stoppedThere = await SlowProvider.until(.stopped, 1)
        SlowProvider.answerHeld()
        let outcome = await task.result
        #expect(stoppedThere, "the cancel never stopped the second piece at the provider")
        guard case .failure(let error) = outcome, let stopped = error as? TranscriptionStopped else {
            Issue.record("expected the stop with the first piece's words, got \(outcome)")
            return
        }
        #expect(stopped.partial.words.map(\.text) == ["early", "words"] && stopped.partial.sourceID == src.id)
        #expect(stopped.covers.lowerBound == 0 && stopped.covers.upperBound > 0 && stopped.covers.upperBound < src.info.frames, "the first piece only")
        #expect(SlowProvider.counts.answered == 1, "the second answer is never fetched")
    }
}

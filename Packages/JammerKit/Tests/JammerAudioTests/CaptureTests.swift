import Foundation
import Testing
@testable import JammerAudio
import JammerCore
import JammerEngine

/// Recording's two halves without a device: the capture's rings fed synthetic blocks as the device thread would,
/// and the writer draining them into files (bit-exact), plus what happens when the writer falls behind, when the disk
/// fills, and after a crash.
@Suite("Recording: capture and writing", .serialized)
struct CaptureTests {
    let rate = 48_000.0

    func folder() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appending(path: "jammer-capture-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// Two device channels, a different sine in each, `blocks` blocks of 512 frames.
    func feed(_ c: OpaquePointer, blocks: Int, from start: Int = 0) -> [Float] {
        var all: [Float] = []
        for b in 0..<blocks {
            var block = [Float](repeating: 0, count: 512 * 2)
            for f in 0..<512 {
                let n = Double(start + b * 512 + f)
                block[f * 2] = Float(0.5 * sin(2 * .pi * 440 * n / rate))
                block[f * 2 + 1] = Float(0.25 * sin(2 * .pi * 1_000 * n / rate))
            }
            block.withUnsafeBufferPointer { jm_capture_push(c, $0.baseAddress!, 512) }
            all += block
        }
        return all
    }

    func samples(_ url: URL) throws -> [Float] {
        let info = try AudioFileReader.info(at: url)
        let src = SourceRef(name: "r", path: url.path, info: info)
        return SourcePool().read(src, from: 0, count: Int(info.frames))
    }

    @Test("Two armed tracks from two input channels: each file holds its channel, bit for bit; nothing dropped")
    func bitExact() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let first: [Int32] = [0, 1], count: [Int32] = [1, 1]
        let made = jm_capture_create(2, 2, first, count, rate, 2)
        let c = try #require(made, "created: \(String(describing: made))")
        defer { jm_capture_release(c) }
        jm_capture_set_recording(c, true)
        let w = try CaptureWriter(capture: c, tracks: [.init(url: dir.appending(path: "a.wav"), channels: 1), .init(url: dir.appending(path: "b.wav"), channels: 1)],
                                  sampleRate: rate, freeSpace: { .max })
        w.start()
        var fed: [Float] = []
        for i in 0..<40 { fed += feed(c, blocks: 10, from: i * 5_120); Thread.sleep(forTimeInterval: 0.005) }
        let r = w.stop()
        #expect(r.ending == .stopped && r.dropped == [0, 0] && r.frames == [204_800, 204_800])
        #expect(jm_capture_frames(c) == 204_800)
        let a = try samples(dir.appending(path: "a.wav")), b = try samples(dir.appending(path: "b.wav"))
        #expect(a == stride(from: 0, to: fed.count, by: 2).map { fed[$0] })
        #expect(b == stride(from: 1, to: fed.count, by: 2).map { fed[$0] })
    }

    @Test("Armed but not recording: the meters see the input, nothing goes into the rings")
    func armedOnly() {
        let c = jm_capture_create(2, 1, [0], [2], rate, 1)!
        defer { jm_capture_release(c) }
        _ = feed(c, blocks: 4)
        #expect(abs(jm_capture_take_peak(c, 0) - 0.5) < 0.001 && jm_capture_take_peak(c, 0) == 0, "the peak, then reset by the reading")
        var out = [Float](repeating: 0, count: 4_096)
        #expect(jm_capture_pull(c, 0, &out, 2_048) == 0 && jm_capture_frames(c) == 0)
    }

    @Test("A writer that falls behind: the ring takes what it holds and counts the rest as dropped, never silently")
    func dropsCounted() {
        let c = jm_capture_create(2, 1, [0], [1], rate, 0.01)!   // 480 frames → a ring of 512
        defer { jm_capture_release(c) }
        jm_capture_set_recording(c, true)
        _ = feed(c, blocks: 3)
        #expect(jm_capture_dropped(c, 0) == 1_024)
        var out = [Float](repeating: 0, count: 2_048)
        #expect(jm_capture_pull(c, 0, &out, 2_048) == 512)
    }

    @Test("Bad tracks are refused: a channel past the device's, three channels, none")
    func refuses() {
        #expect(jm_capture_create(2, 1, [1], [2], rate, 1) == nil)
        #expect(jm_capture_create(4, 1, [0], [3], rate, 1) == nil)
        #expect(jm_capture_create(2, 0, [], [], rate, 1) == nil)
    }

    @Test("At the disk's reserve the recording stops by itself, and the file holds what was written, readable", .timeLimit(.minutes(1)))
    func diskFull() async throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let c = jm_capture_create(2, 1, [0], [1], rate, 4)!
        defer { jm_capture_release(c) }
        jm_capture_set_recording(c, true)
        let asked = Counter()
        let w = try CaptureWriter(capture: c, tracks: [.init(url: dir.appending(path: "a.wav"), channels: 1)], sampleRate: rate,
                                  freeSpace: { asked.next() < 5 ? 10 << 30 : 1 << 30 })
        let ended = Counter()
        w.endedByItself = { if $0 == .diskFull { _ = ended.next() } }
        _ = feed(c, blocks: 20)
        w.start()
        // Until it has ended by itself (an event, not a time; the test's limit ends a wait for one that never comes).
        while ended.value == 0 { try await Task.sleep(for: .milliseconds(5)) }
        let r = w.stop()
        #expect(r.ending == .diskFull && ended.value == 1)
        #expect(try AudioFileReader.info(at: dir.appending(path: "a.wav")).frames == r.frames[0] && r.frames[0] == 10_240)
        #expect(CaptureWriter.secondsLeft(free: (2 << 30) + 48_000 * 4 * 2 * 60, channels: 2, sampleRate: rate) == 60)
    }

    @Test("A recording cut off by a crash: the checkpointed file reads, and recover takes it to its last whole frame")
    func recovers() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "cut.wav")
        do {
            let w = try WAVWriter(url: url, options: .init(encoding: .float32, channels: 2, sampleRate: rate))
            try w.write([Float](repeating: 0.25, count: 2_000 * 2))
            try w.checkpoint()
            #expect(try AudioFileReader.info(at: url).frames == 2_000, "readable at the checkpoint")
            try w.write([Float](repeating: 0.5, count: 500 * 2))
            // No finish: the app stopped here. Half a frame more, as a write cut in the middle would leave.
        }
        let h = try FileHandle(forWritingTo: url); try h.seekToEnd(); try h.write(contentsOf: Data([1, 2, 3])); try h.close()
        #expect(try WAVWriter.recover(url) == 2_500)
        let back = try samples(url)
        #expect(back.count == 5_000 && back.last == 0.5 && back[3_999] == 0.25)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.withLock { n } }
    func next() -> Int { lock.withLock { defer { n += 1 }; return n } }
}

/// The recorder with the test input (`-testInput`, Debug only): a whole arm, record and stop with no device at all.
@Suite("Recording with the test input", .serialized, .timeLimit(.minutes(1)))
struct RecorderTests {
    @Test("Armed with the sine test input the meters move, a take is written, and the device is never asked for (no microphone question)")
    func sineNeverAsksTheDevice() async throws {
        let before = Recorder.deviceRequests
        let dir = FileManager.default.temporaryDirectory.appending(path: "jammer-rec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = UUID(), b = UUID()
        let r = Recorder(source: .sine, deviceChannels: 2, sampleRate: 48_000)
        try r.arm([.init(track: a, first: 0, channels: 1), .init(track: b, first: 0, channels: 2)])
        // What the test input has made, waited for rather than slept on (the coordinator, 2026-11-30: a loaded Mac makes
        // less of it in a given time). The suite's limit ends a wait for what never comes.
        // The meter is read once per look (a read takes the peak since the last one).
        var seen = r.peak(a)
        while abs(seen - 0.25) >= 0.01 { try await Task.sleep(for: .milliseconds(5)); seen = r.peak(a) }
        #expect(abs(seen - 0.25) < 0.01, "the input meter sees the sine before recording")
        try r.record(into: dir, name: { $0 == a ? "a.wav" : "b.wav" }, freeSpace: { .max }) { _ in }
        while r.recordedFrames < 12_500 { try await Task.sleep(for: .milliseconds(5)) }
        let (takes, ending) = try #require(r.stopRecording())
        r.disarm()
        #expect(ending == .stopped && takes.count == 2 && takes.allSatisfy { $0.dropped == 0 && $0.frames > 12_000 })
        let info = try AudioFileReader.info(at: dir.appending(path: "b.wav"))
        #expect(info.channels == 2 && info.frames == takes[1].frames && info.sampleFormat == .float32)
        #expect(Recorder.deviceRequests == before, "no microphone question, no device input")
    }

    @Test("Two recordings without disarming: each counts its frames from its own start (a punch's end is found in each)")
    func secondRecordingCountsFromItsStart() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "jammer-rec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let t = UUID()
        let r = Recorder(source: .sine, deviceChannels: 1, sampleRate: 48_000)
        try r.arm([.init(track: t, first: 0, channels: 1)])
        defer { r.disarm() }
        try r.record(into: dir, name: { _ in "one.wav" }, freeSpace: { .max }) { _ in }
        while r.recordedFrames < 14_500 { try await Task.sleep(for: .milliseconds(5)) }
        let first = try #require(r.stopRecording()).takes[0].frames
        try r.record(into: dir, name: { _ in "two.wav" }, freeSpace: { .max }) { _ in }
        #expect(r.recordedFrames < 4_800, "the second starts from nothing, not from where the first ended")
        while r.recordedFrames <= 4_800 { try await Task.sleep(for: .milliseconds(5)) }
        let second = try #require(r.stopRecording()).takes[0].frames
        #expect(first > 14_000 && second > 4_800 && second < first)
    }

    @Test("The silence test input: a take of digital silence, and still no device")
    func silence() async throws {
        let before = Recorder.deviceRequests
        let dir = FileManager.default.temporaryDirectory.appending(path: "jammer-rec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let t = UUID()
        let r = Recorder(source: .silence, deviceChannels: 1, sampleRate: 48_000)
        try r.arm([.init(track: t, first: 0, channels: 1)])
        try r.record(into: dir, name: { _ in "s.wav" }, freeSpace: { .max }) { _ in }
        while r.recordedFrames < 4_800 { try await Task.sleep(for: .milliseconds(5)) }
        let (takes, _) = try #require(r.stopRecording())
        r.disarm()
        let url = dir.appending(path: "s.wav")
        let info = try AudioFileReader.info(at: url)
        let samples = SourcePool().read(SourceRef(name: "s", path: url.path, info: info), from: 0, count: Int(info.frames))
        #expect(takes[0].frames > 0 && samples.allSatisfy { $0 == 0 })
        #expect(Recorder.deviceRequests == before)
    }

    @Test("Inputs that aren't on the device are refused before anything starts")
    func badInput() {
        let r = Recorder(source: .silence, deviceChannels: 1, sampleRate: 48_000)
        #expect(throws: RecordingError.badInput) { try r.arm([.init(track: UUID(), first: 1, channels: 1)]) }
    }
}

@Suite("The recording's journal: found under the document's id, the takes made whole")
struct RecordingJournalTests {
    @Test("A crash before the document was ever saved: the journal is found among those left, and a new document gets the takes back")
    func untitled() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "jammer-journal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "Voice 2026-11-26 10.00.00.wav")
        do {
            // The recording as the writer leaves it at a crash: checkpointed, then more, never finished.
            let w = try WAVWriter(url: url, options: .init(encoding: .float32, channels: 1, sampleRate: 48_000))
            try w.write([Float](repeating: 0.25, count: 48_000))
            try w.checkpoint()
            try w.write([Float](repeating: 0.25, count: 24_000))
        }
        // An untitled document: no path, an id no saved file carries.
        let j = RecordingJournal(documentID: UUID(), documentPath: nil, takes: [.init(track: UUID(), path: url.path, channels: 1)],
                                 at: 480_000, sourceStart: 1_000, length: nil, sampleRate: 48_000, started: Date(timeIntervalSince1970: 1_800_000_000))
        try j.write(in: dir)
        let left = RecordingJournal.all(in: dir)
        #expect(left == [j])
        let p = try #require(left[0].recoveredProject())
        #expect(p.sampleRate == 48_000 && p.tracks.count == 1 && p.tracks[0].name == "Voice 2026-11-26 10.00.00")
        let c = try #require(p.tracks[0].clips.first)
        #expect(c.start == 0 && c.sourceStart == 1_000 && c.length == 72_000 - 1_000, "all of it, the part after the checkpoint too")
        #expect(p.tracks[0].takes.count == 1, "kept as a take")
    }

    @Test("Written, found again by the id alone, the files recovered to what goes on the timeline, removed")
    func roundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "jammer-journal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appending(path: "a.wav"), b = dir.appending(path: "b.wav")
        do {
            let w = try WAVWriter(url: a, options: .init(encoding: .float32, channels: 1, sampleRate: 48_000))
            try w.write([Float](repeating: 0.25, count: 3_000))
            try w.checkpoint()
            try w.write([Float](repeating: 0.25, count: 1_000))
            // Cut off here: no finish.
        }
        do {
            let w = try WAVWriter(url: b, options: .init(encoding: .float32, channels: 1, sampleRate: 48_000))
            try w.write([Float](repeating: 0.5, count: 100))
            try w.checkpoint()
        }
        let doc = UUID(), track = UUID()
        let j = RecordingJournal(documentID: doc, documentPath: "/somewhere/else.jammer",
                                 takes: [.init(track: track, path: a.path, channels: 1), .init(track: UUID(), path: b.path, channels: 1),
                                         .init(track: UUID(), path: dir.appending(path: "gone.wav").path, channels: 1)],
                                 at: 96_000, sourceStart: 500, length: 2_000, sampleRate: 48_000, started: Date(timeIntervalSince1970: 1_800_000_000))
        try j.write(in: dir)
        #expect(RecordingJournal.left(by: UUID(), in: dir) == nil)
        let back = try #require(RecordingJournal.left(by: doc, in: dir))
        #expect(back == j)
        let found = back.recover()
        #expect(found.map(\.take.track) == [track], "b holds nothing past the pre-roll; the gone file is left out")
        #expect(found.first?.frames == 2_000, "the punch-out holds it to its length")
        #expect(try AudioFileReader.info(at: a).frames == 4_000, "the file itself made whole")
        RecordingJournal.remove(doc, in: dir)
        #expect(RecordingJournal.left(by: doc, in: dir) == nil)
    }
}

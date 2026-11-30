import Foundation
import Testing

/// Anders, 2026-11-30: a song being made with Suno said "Repairing… 70 %" in the status bar, because every job kind
/// without words of its own fell through to the repair's. Each kind the app starts has its own case in the job line
/// (JobLine.label), and the fallback names nothing.
@Suite("Every job says what it is doing")
struct JobLabelTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardized

    func source(_ path: String) throws -> String { try String(contentsOf: Self.repo.appending(path: path), encoding: .utf8) }

    @Test("Each job kind started in App has its own case in JobLine.label, and the fallback is the plain \"Working…\"")
    func labels() throws {
        let jobs = try source("App/Jobs.swift")
        // Job(kind: "…") and the Suno kinds chosen as kind = "…".
        let pattern = try NSRegularExpression(pattern: #"(?:Job\(kind: |kind = )"([a-z_]+)""#)
        let kinds = Set(pattern.matches(in: jobs, range: NSRange(jobs.startIndex..., in: jobs)).compactMap { m in
            Range(m.range(at: 1), in: jobs).map { String(jobs[$0]) }
        })
        #expect(kinds.count >= 10 && kinds.contains("suno_generate") && kinds.contains("restore"), "\(kinds.sorted())")
        let window = try source("App/EditorWindowController.swift")
        guard let start = window.range(of: "static func label(_ job: Job) -> String {"),
              let end = window.range(of: "\n    }\n", range: start.upperBound..<window.endIndex) else {
            Issue.record("JobLine.label wasn't found"); return
        }
        let body = window[start.upperBound..<end.lowerBound]
        // Jobs for another app or with no document (a batch, the plug-in scan) show elsewhere, not in a document's line.
        for kind in kinds.subtracting(["batch", "plugin_scan"]) {
            #expect(body.contains("case \"\(kind)\""), "\(kind) has no words of its own in the job line")
        }
        #expect(body.contains("default: L10n.text(\"status.job.working\""), "the fallback says only that something is working")
    }
}

import Foundation

/// Transport › Play Around Selection: the join a delete of the selection would make, heard before it is made. The
/// document as Delete would leave it (on every track, the join's fades too), from `seconds` before the selection to
/// `seconds` after where it would be cut out; the document itself is not changed.
public struct PlayAround: Sendable {
    /// How much is heard on each side of the join.
    public static let seconds = 2.0

    /// What is played: the stretch around the join, starting at its frame 0.
    public let preview: Project
    /// Where the preview starts on the document's timeline.
    public let start: Frame
    /// How far into the preview the join is.
    public let join: Frame
    /// The selection's length: what the playhead jumps over at the join.
    public let removed: Frame

    /// nil when there is nothing to delete (an empty selection, or one outside the document).
    public init?(_ project: Project, selection: Range<Frame>, seconds: Double = PlayAround.seconds) {
        let selection = selection.clamped(to: 0..<project.length)
        guard !selection.isEmpty else { return nil }
        var p = project
        guard (try? p.delete(selection)) != nil else { return nil }
        let side = Frame((seconds * project.sampleRate).rounded())
        let from = max(0, selection.lowerBound - side), to = min(p.length, selection.lowerBound + side)
        guard to > from else { return nil }
        if from > 0 || to < p.length { guard (try? p.crop(to: from..<to)) != nil else { return nil } }
        preview = p
        start = from
        join = selection.lowerBound - from
        removed = Frame(selection.count)
    }

    /// Where a frame of the preview is on the document's timeline: before the join where it is, after it past the
    /// selection.
    public func documentFrame(_ f: Frame) -> Frame { start + f + (f >= join ? removed : 0) }
}

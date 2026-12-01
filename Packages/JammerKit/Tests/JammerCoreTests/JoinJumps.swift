import Foundation
@testable import JammerCore

/// How hard the mix jumps at a join, for the tests and docs/PERFORMANCE.md that hold `Project.delete`'s join fades:
/// the largest step between two samples at the join, as a multiple of the steps' RMS just before it (from 1 024
/// frames before the join to a little before where a fade would start). A cut through a low tone or pink noise away
/// from zero steps several times that; a join that fades steps no more than the sound around it.
enum JoinJumps {
    /// A join steps this many times the steps around it or more: a click.
    static let click = 6.0

    /// The ratio at each join in `joins` (frames of `mix`, interleaved with `channels`).
    static func ratios(_ mix: [Float], channels: Int, joins: [Frame], guardFrames: Frame = 480) -> [Double] {
        let frames = mix.count / channels
        return joins.compactMap { j -> Double? in
            let j = Int(j)
            let to = j - Int(guardFrames), from = to - 1_024
            guard from >= 1, j + 1 < frames else { return nil }
            func step(_ f: Int) -> Double {
                var m: Float = 0
                for c in 0..<channels { m = max(m, abs(mix[f * channels + c] - mix[(f - 1) * channels + c])) }
                return Double(m)
            }
            var sum = 0.0
            for f in from..<to { let s = step(f); sum += s * s }
            let rms = (sum / Double(to - from)).squareRoot()
            guard rms > 1e-9 else { return nil }
            // The step into the join's first sample, and the one after (a fade's first sample is 0, so the step is there).
            return max(step(j), step(j + 1)) / rms
        }
    }
}

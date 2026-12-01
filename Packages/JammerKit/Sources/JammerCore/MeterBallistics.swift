import Foundation

/// How a peak meter's bar moves (the window's meters; COMFORT 28): up at once, held, then down 20 dB a second. The bar
/// stays up at least 0.4 s after it rose before it falls, so no part of it (the red top above all) can light and go
/// out more than two and a half times a second, whatever the signal does: under the three of WCAG 2.3.1 (SIBLINGS
/// 9d56b54) with room to spare at any tick rate (a third of a second came to 2.9 a second at fast ticks).
public enum MeterBallistics {
    public static let floor = -60.0
    public static let fall = 20.0         // dB a second
    public static let hold = 1.5          // seconds, the held peak's line
    public static let minimumOn = 0.4     // seconds the bar stays up after it rose

    public struct Level: Equatable, Sendable {
        public var db = -Double.infinity
        public var held = -Double.infinity
        public var heldAt = Date.distantPast
        /// When the bar last rose.
        public var roseAt = Date.distantPast
        public var clipped = false
        public init() {}
    }

    /// Where a level is drawn on a bar `length` long, counted from the bar's start (left, or bottom): how far it is lit,
    /// and where the held peak's line of one point starts (nil when nothing is held). The window draws its meters from
    /// this (layers of their own, outside SwiftUI; the performance pass, 2026-12-01).
    public struct Drawn: Equatable, Sendable {
        public var lit: Double
        public var heldLine: Double?
    }

    /// −60 dBFS and below (and silence) is 0, full scale and above is 1, linear in dB between.
    public static func fraction(_ db: Double) -> Double {
        db == -.infinity ? 0 : max(0, min(1, (db - floor) / -floor))
    }

    public static func drawn(_ l: Level, length: Double) -> Drawn {
        let len = max(0, length)
        return Drawn(lit: len * fraction(l.db), heldLine: l.held > floor ? min(max(0, len * fraction(l.held) - 1), max(0, len - 1)) : nil)
    }

    /// The level after `dt` seconds in which the peak was `db` (dBFS), at `now`.
    public static func next(_ l: Level, peak db: Double, dt: Double, now: Date) -> Level {
        var l = l
        if db >= l.db {
            l.db = db
            l.roseAt = now
        } else if now.timeIntervalSince(l.roseAt) >= minimumOn {
            let fallen = l.db - fall * dt
            l.db = max(db, fallen < floor ? -.infinity : fallen)
        }
        if db >= l.held || now.timeIntervalSince(l.heldAt) > hold { l.held = db; l.heldAt = now }
        if db >= 0 { l.clipped = true }
        return l
    }
}

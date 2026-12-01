import Foundation
import JammerEngine
import Testing
@testable import JammerCore

/// The peak meters (the comfort block, step 4) against a known reference: squares of known amplitude, whose sample
/// peak is exact, and the master checked against the highest sample of the render itself.
@Suite("Meters: post-fader sample peaks per track, bus and master")
struct MeterTests {
    static let n = 48_000
    /// Mono or stereo tracks playing squares of the given amplitudes (100 Hz), all in phase.
    static func document(_ amplitudes: [Float], channels: Int = 1) -> (Project, SourcePool) {
        let info = AudioFileInfo(container: .wav, sampleFormat: .float32, bigEndian: false, channels: channels, sampleRate: 48_000,
                                 channelMask: nil, dataOffset: 0, frames: Int64(n), chunks: [], bext: nil, ixml: nil, markers: [])
        let pool = SourcePool()
        var p: Project?
        for (k, a) in amplitudes.enumerated() {
            let src = SourceRef(name: "s\(k)", path: "/dev/null", info: info)
            pool.register(src.id, memory: (0..<n).flatMap { i -> [Float] in
                let v: Float = (i / 240) % 2 == 0 ? a : -a
                return Array(repeating: v, count: channels)
            }, channels: channels)
            if p == nil { p = Project(source: src) } else { _ = p!.addTrack(source: src, name: "t\(k)") }
        }
        return (p!, pool)
    }

    @Test("Each track's peak is its own after its fader, and the master's is the highest sample of what leaves")
    func plain() throws {
        var (p, pool) = Self.document([0.1, 0.2, 0.3])
        p.tracks[1].gainDB = 20 * log10(0.5)
        let plan = PlanCompiler.compile(p, pool: pool)
        let tracks = plan.peaks(0..<Frame(Self.n), kind: 0, count: 3)
        #expect(abs(tracks[0] - 0.1) < 1e-6 && abs(tracks[1] - 0.1) < 1e-6 && abs(tracks[2] - 0.3) < 1e-6, "\(tracks)")
        let master = plan.peaks(0..<Frame(Self.n), kind: 2, count: 1)[0]
        let rendered = plan.render(from: 0, frames: Self.n).map(abs).max() ?? 0
        #expect(abs(master - 0.5) < 1e-6 && master == rendered, "master \(master), render \(rendered)")
    }

    @Test("A muted track reads nothing; the track's own pan doesn't change its meter (it is before the pan)")
    func muteAndPan() throws {
        var (p, pool) = Self.document([0.4, 0.2], channels: 2)
        p.tracks[1].isMuted = true
        try p.setTrackRoute(p.tracks[0].id, pan: -1)
        let peaks = PlanCompiler.compile(p, pool: pool).peaks(0..<Frame(Self.n), kind: 0, count: 2)
        #expect(abs(peaks[0] - 0.4) < 1e-6 && peaks[1] == 0, "\(peaks)")
    }

    @Test("A bus reads the sum of what goes to it, after its own fader; the track before it reads its own")
    func bus() throws {
        var (p, pool) = Self.document([0.2, 0.3])
        let bus = try p.addBus(name: "B")
        try p.setTrackRoute(p.tracks[0].id, output: .some(bus.id))
        try p.setTrackRoute(p.tracks[1].id, output: .some(bus.id))
        if let i = p.buses.firstIndex(where: { $0.id == bus.id }) { p.buses[i].gainDB = 20 * log10(0.5) }
        let plan = PlanCompiler.compile(p, pool: pool)
        let tracks = plan.peaks(0..<Frame(Self.n), kind: 0, count: 2), buses = plan.peaks(0..<Frame(Self.n), kind: 1, count: 1)
        #expect(abs(tracks[0] - 0.2) < 1e-6 && abs(tracks[1] - 0.3) < 1e-6, "\(tracks)")
        #expect(abs(buses[0] - 0.25) < 1e-6, "\(buses)")
        #expect(abs(plan.peaks(0..<Frame(Self.n), kind: 2, count: 1)[0] - 0.25) < 1e-6)
    }

    @Test("Above full scale reads above 1 (the clip light's case): nothing is clamped")
    func overFullScale() {
        var (p, pool) = Self.document([0.8, 0.7])
        p.tracks[0].gainDB = 0
        let master = PlanCompiler.compile(p, pool: pool).peaks(0..<Frame(Self.n), kind: 2, count: 1)[0]
        #expect(abs(master - 1.5) < 1e-6)
    }

    @Test("Metering doesn't change a sample: a render with meters is the render without them")
    func bitExact() {
        let (p, pool) = Self.document([0.1, 0.2, 0.3])
        let plan = PlanCompiler.compile(p, pool: pool)
        let before = plan.render(from: 0, frames: Self.n)
        _ = plan.peaks(0..<Frame(Self.n), kind: 0, count: 3)
        #expect(PlanCompiler.compile(p, pool: pool).render(from: 0, frames: Self.n) == before)
    }
}

/// The timeline's clip light: where the mix first reaches full scale, found without playing.
@Suite("Meters: the first sample at full scale on the timeline")
struct FirstOverTests {
    @Test("Two tracks that only sum over full scale from 0.5 s on: found at the first such sample; under full scale: none")
    func finds() {
        let (base, pool) = MeterTests.document([0.6, 0.6])
        var p = base
        // The second track starts half a second in: before that the mix is 0.6, after it 1.2.
        let half = Frame(24_000)
        p.tracks[1].clips[0].start = half
        let plan = PlanCompiler.compile(p, pool: pool)
        #expect(plan.firstOver(0..<p.length) == half)
        p.tracks[1].isMuted = true
        #expect(PlanCompiler.compile(p, pool: pool).firstOver(0..<p.length) == nil)
    }

    @Test("Asked to stop, it stops and says nothing")
    func cancels() {
        let (p, pool) = MeterTests.document([0.6, 0.6])
        #expect(PlanCompiler.compile(p, pool: pool).firstOver(0..<p.length, cancelled: { true }) == nil)
    }
}

@Suite("Meters flash no faster than 3 Hz")
struct MeterFlashTests {
    /// How often the red top (−3 dBFS and up) lights in `seconds` of a signal that is `on` for `duty` of each period.
    func lightings(hz: Double, duty: Double, seconds: Double = 4) -> Int {
        var l = MeterBallistics.Level()
        let t0 = Date(timeIntervalSince1970: 0), dt = 1.0 / 30
        var lit = false, count = 0
        for n in 0..<Int(seconds / dt) {
            let t = Double(n) * dt
            let on = (t * hz).truncatingRemainder(dividingBy: 1) < duty
            l = MeterBallistics.next(l, peak: on ? -1 : -40, dt: dt, now: t0.addingTimeInterval(t))
            let red = l.db >= -3
            if red, !lit { count += 1 }
            lit = red
        }
        return count
    }

    @Test("A 6 Hz and a 10 Hz pulse near full scale light the red top at most three times a second")
    func noFastFlash() {
        for hz in [4.0, 6.0, 10.0] {
            #expect(lightings(hz: hz, duty: 0.2) <= 3 * 4, "\(hz) Hz: \(lightings(hz: hz, duty: 0.2)) in 4 s")
        }
    }

    @Test("A single peak still shows: up at once, held 0.4 s, then falling 20 dB a second")
    func singlePeak() {
        let t0 = Date(timeIntervalSince1970: 0)
        var l = MeterBallistics.next(.init(), peak: -6, dt: 1.0 / 30, now: t0)
        #expect(l.db == -6)
        l = MeterBallistics.next(l, peak: -60, dt: 0.35, now: t0.addingTimeInterval(0.35))
        #expect(l.db == -6, "still up within 0.4 s")
        l = MeterBallistics.next(l, peak: -60, dt: 0.1, now: t0.addingTimeInterval(0.45))
        #expect(abs(l.db - -8) < 1e-9, "then down 20 dB a second")
    }

    /// The meter driven at `tickHz` (with up to ±5 ms of jitter on its clock) by a signal between `high` dBFS and
    /// silence, `hz` times a second; the zone from `zone` dBFS up as brightness, sampled at every tick.
    func zoneSeries(hz: Double, high: Double, zone: Double, tickHz: Double, seconds: Double = 6) -> [Double] {
        var l = MeterBallistics.Level()
        var rng = SystemRandomNumberGenerator()
        let t0 = Date(timeIntervalSince1970: 0)
        return (0..<Int(seconds * tickHz)).map { n in
            let t = Double(n) / tickHz + Double.random(in: -0.005...0.005, using: &rng)
            let on = (t * hz).truncatingRemainder(dividingBy: 1) < 0.5
            l = MeterBallistics.next(l, peak: on ? high : -120, dt: 1 / tickHz, now: t0.addingTimeInterval(t))
            return l.db >= zone ? 0.9 : 0.05
        }
    }

    @Test("Densely: pulses of 4, 6, 10 and 25 Hz, a sliver over the red and the yellow line, at 30 and 120 ticks a second: no zone flashes more than three times in any second; the clip light still latches")
    func zonesDensely() {
        for tickHz in [30.0, 120] {
            for hz in [4.0, 6, 10, 25] {
                for (high, zone) in [(-2.9, -3.0), (-11.9, -12.0), (-1.0, -3.0)] {
                    let n = FlashCounter.maxPerSecond(zoneSeries(hz: hz, high: high, zone: zone, tickHz: tickHz), rate: tickHz)
                    #expect(n <= 3, "\(hz) Hz at \(high) dBFS, zone \(zone), \(tickHz) ticks: \(n) in a second")
                }
            }
        }
        var l = MeterBallistics.Level()
        let t0 = Date(timeIntervalSince1970: 0)
        l = MeterBallistics.next(l, peak: 0.2, dt: 1.0 / 30, now: t0)
        for n in 1..<300 { l = MeterBallistics.next(l, peak: -120, dt: 1.0 / 30, now: t0.addingTimeInterval(Double(n) / 30)) }
        #expect(l.clipped, "the clip light stays lit until it is clicked")
    }
}

@Suite("Meters: where a level is drawn")
struct MeterDrawnTests {
    func level(_ db: Double, held: Double = -.infinity) -> MeterBallistics.Level {
        var l = MeterBallistics.Level(); l.db = db; l.held = held; return l
    }

    @Test("Lit from the start in proportion to the dB between −60 and 0, clamped at both ends; the held line one point wide, inside the bar")
    func drawn() {
        let d = MeterBallistics.drawn
        #expect(d(level(-.infinity), 100) == .init(lit: 0, heldLine: nil))
        #expect(d(level(-80), 100) == .init(lit: 0, heldLine: nil))
        #expect(d(level(-60), 100).lit == 0)
        #expect(d(level(-30), 100).lit == 50)
        #expect(d(level(-12), 110).lit == 88)
        #expect(d(level(0), 100).lit == 100)
        #expect(d(level(6), 100).lit == 100, "above full scale still fills the bar, no more")
        #expect(d(level(-30, held: -6), 100).heldLine == 89)
        #expect(d(level(-30, held: 3), 100).heldLine == 99, "a held peak over full scale stays inside the bar")
        #expect(d(level(-30, held: -59.9), 100).heldLine == 0, "and one at the floor's edge too")
        #expect(d(level(-30, held: -60), 100).heldLine == nil, "at the floor nothing is held")
        #expect(d(level(0, held: 0), 0) == .init(lit: 0, heldLine: 0), "a bar of no length draws nothing outside it")
    }
}

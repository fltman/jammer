import AudioToolbox
import Foundation

/// Bass and Treble (`tone`): Apple's AUNBandEQ, which every Mac has, on a track, a bus or the master, with its first
/// band a low shelf for the bass and its second a high shelf for the treble; the other six stay bypassed. Jämmer finds
/// its own by the plugin and the name, so a second "more bass" turns the same one further up instead of adding another,
/// and a tone brought back to 0 dB on both takes the plugin away again (the strip is then bit for bit what it was).
/// The values are read from the plugin's own settings, so a change made in its window is what the next step starts from.
/// (macOS 27 has no AULowShelfFilter or AUHighShelfFilter any more; AUNBandEQ is the one EQ it ships.)
public enum ToneEQ {
    public static let plugin = PluginID("aufx/nbeq/appl")!
    /// The insert's name in the mixer. Stored in the document, so not translated.
    public static let name = "Bass and Treble"

    /// The most either shelf is turned up or down, in dB. AUNBandEQ takes ±24 dB a band; past ±18 dB a shelf is a
    /// different sound rather than more bass, and the peaks it brings are more than a limiter should be asked to hold.
    public static let maxGain = 18.0
    public static let defaultBassFrequency = 100.0
    public static let defaultTrebleFrequency = 8_000.0
    public static let bassFrequencies = 40.0...300.0
    public static let trebleFrequencies = 2_000.0...16_000.0

    /// AUNBandEQ's parameters by number: band n's bypass is 1000 + n, its filter type 2000 + n, its frequency 3000 + n,
    /// its gain 4000 + n (kAUNBandEQParam_*). Types 7 and 8 are the low and high shelf (kAUNBandEQFilterType_LowShelf,
    /// _HighShelf).
    static func bypass(_ band: Int) -> String { "\(1000 + band)" }
    static func type(_ band: Int) -> String { "\(2000 + band)" }
    static func frequency(_ band: Int) -> String { "\(3000 + band)" }
    static func gain(_ band: Int) -> String { "\(4000 + band)" }
    static let lowShelf = 7.0, highShelf = 8.0
    static let bass = 0, treble = 1

    public struct Setting: Sendable, Equatable {
        public var bass: Double
        public var treble: Double
        public var bassFrequency: Double
        public var trebleFrequency: Double
        public init(bass: Double = 0, treble: Double = 0, bassFrequency: Double = ToneEQ.defaultBassFrequency, trebleFrequency: Double = ToneEQ.defaultTrebleFrequency) {
            self.bass = bass
            self.treble = treble
            self.bassFrequency = bassFrequency
            self.trebleFrequency = trebleFrequency
        }
        /// Both shelves at 0 dB: no plugin is needed.
        public var isFlat: Bool { bass == 0 && treble == 0 }
    }

    /// Jämmer's own tone plugin among a strip's plugins.
    public static func index(in inserts: [Insert]) -> Int? {
        inserts.firstIndex { $0.plugin == plugin && $0.name == name }
    }

    /// AUNBandEQ, started, with its parameters read and set by their numbers through the Audio Unit's own calls. Not through
    /// its parameter tree: setting a band's filter type makes it build the tree again, so a parameter looked up a moment
    /// before can be gone ("no parameter global.clump_1.3000", under the suite's load) or set where it no longer counts
    /// (band 1's frequency stayed at 40 Hz). The numbers stay. Starts the unit: never on the main thread.
    private static func unit(_ state: Data?, channels: Int, sampleRate: Double) throws -> PluginInstance {
        let unit = try InsertUnits.makeBlocking(plugin, channels: channels, sampleRate: sampleRate, state: state)
        guard let au = unit as? PluginInstance else { throw PluginError.failed(Said("error.plugin.toneNotAU", "Bass and Treble needs Apple's AUNBandEQ as an Audio Unit.")) }
        return au
    }
    private static func get(_ unit: PluginInstance, _ number: String) -> Double? {
        guard let id = AudioUnitParameterID(number) else { return nil }
        var v: AudioUnitParameterValue = 0
        return AudioUnitGetParameter(unit.audioUnit, id, kAudioUnitScope_Global, 0, &v) == noErr ? PluginInstance.decimal(v) : nil
    }
    private static func put(_ unit: PluginInstance, _ number: String, _ value: Double) throws {
        guard let id = AudioUnitParameterID(number),
              AudioUnitSetParameter(unit.audioUnit, id, kAudioUnitScope_Global, 0, AudioUnitParameterValue(value), 0) == noErr,
              let back = get(unit, number), abs(back - value) < 0.01 else {
            throw PluginError.failed(Said("error.plugin.toneNotSet", "AUNBandEQ didn't take the value %1$@ for its parameter %2$@.", values: [Said.n(value), .text(number)]))
        }
    }

    /// What a tone plugin is set to now (from its saved settings). Starts the unit: never on the main thread.
    public static func read(_ insert: Insert, channels: Int, sampleRate: Double) throws -> Setting {
        let unit = try unit(insert.state, channels: channels, sampleRate: sampleRate)
        func on(_ band: Int) -> Bool { (get(unit, bypass(band)) ?? 1) == 0 }
        return Setting(bass: on(bass) ? get(unit, gain(bass)) ?? 0 : 0,
                       treble: on(treble) ? get(unit, gain(treble)) ?? 0 : 0,
                       bassFrequency: get(unit, frequency(bass)).flatMap { bassFrequencies.contains($0) ? $0 : nil } ?? defaultBassFrequency,
                       trebleFrequency: get(unit, frequency(treble)).flatMap { trebleFrequencies.contains($0) ? $0 : nil } ?? defaultTrebleFrequency)
    }

    /// The plugin's settings for a tone, from the ones it has (or a new unit's). Starts the unit: never on the main thread.
    public static func state(_ s: Setting, from existing: Data?, channels: Int, sampleRate: Double) throws -> Data? {
        let unit = try unit(existing, channels: channels, sampleRate: sampleRate)
        // The types first, then what goes with them.
        try put(unit, type(bass), lowShelf)
        try put(unit, type(treble), highShelf)
        try put(unit, "0", 0)   // the global gain
        try put(unit, bypass(bass), s.bass == 0 ? 1 : 0)
        try put(unit, frequency(bass), s.bassFrequency)
        try put(unit, gain(bass), s.bass)
        try put(unit, bypass(treble), s.treble == 0 ? 1 : 0)
        try put(unit, frequency(treble), s.trebleFrequency)
        try put(unit, gain(treble), s.treble)
        return unit.captureState()
    }

    /// The strip's plugins with the tone set: the tone plugin made, changed, or (flat) taken away. Last in the chain when
    /// it is new, so it shapes what the other plugins made; where it already is when it is changed.
    public static func applying(_ s: Setting, to inserts: [Insert], channels: Int, sampleRate: Double) throws -> [Insert] {
        var list = inserts
        if let i = index(in: list) {
            if s.isFlat { list.remove(at: i); return list }
            list[i].state = try state(s, from: list[i].state, channels: channels, sampleRate: sampleRate)
            list[i].bypass = false
            return list
        }
        if s.isFlat { return list }
        list.append(Insert(plugin: plugin, name: name, state: try state(s, from: nil, channels: channels, sampleRate: sampleRate)))
        return list
    }
}

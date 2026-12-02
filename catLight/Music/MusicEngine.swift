import Foundation
import TuyaLocal

/// Deterministic random numbers for the color choices (SplitMix64), so tests can replay a song.
struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Turns analysis frames into the color the light should show and the moments it should change.
///
/// The engine has no I/O and no clock of its own: the caller passes frame times and `now` on one timeline.
/// Colour changes are planned on the beat grid of the latest frame and start `lead` seconds before the beat, so
/// the light (after its network delay) changes on the beat. `step(now:)` returns the colour to send for `now`.
struct MusicEngine {
    enum Status: Equatable, Sendable {
        /// Music plays but no tempo is known yet.
        case detecting
        case playing(bpm: Int)
        /// Silence or pause: the light is held, dimmed.
        case waiting
    }

    /// Colour in degrees and saturation (0–1). Brightness is handled separately.
    struct Colour: Equatable, Sendable {
        var hue: Double
        var saturation: Double
    }

    static let glideSeconds = 3.0
    static let bandHoldSeconds = 4.0
    static let detectingIntervalSeconds = 4.0
    static let silentDimming = 0.8
    /// Brightness moves this many points either side of the base level, driven by loudness.
    static let brightnessSwing = 15.0
    static let brightnessRange = 10.0...100.0
    static let defaultLead = 0.06
    static let leadRange = 0.02...0.3

    private struct Fade {
        var start: TimeInterval
        var end: TimeInterval
        var from: Colour
        var to: Colour
    }

    private struct Grid {
        /// A beat, on the engine's timeline.
        var anchor: TimeInterval
        var period: TimeInterval
    }

    private(set) var status: Status = .detecting
    /// Seconds the light's network delay is compensated by starting changes early.
    private(set) var lead = defaultLead
    /// Start of the next colour change, when one is planned.
    private(set) var nextChangeTime: TimeInterval?
    /// Index into `MusicBands.table` while a tempo is known.
    private(set) var bandIndex: Int?

    private let baseBrightness: Double
    private var rng: SplitMix64
    private var fade: Fade
    /// The colour picked most recently (the target of the current or upcoming interval).
    private(set) var lastColour: Colour
    private var candidate: (index: Int, since: TimeInterval)?
    private var grid: Grid?
    private var loudness = 0.5
    private var held: (colour: Colour, brightness: Double)?
    private var lastBrightness: Double

    /// - Parameters:
    ///   - baseBrightness: the light's brightness (1–100) when the mode started.
    ///   - start: the light's current colour, where the first fade begins.
    ///   - seed: seeds the color choices.
    init(baseBrightness: Double, start: HSV, seed: UInt64) {
        self.baseBrightness = min(100, max(1, baseBrightness))
        let colour = Colour(hue: Double(start.h), saturation: Double(start.s) / 1000)
        lastColour = colour
        fade = Fade(start: 0, end: 0, from: colour, to: colour)
        rng = SplitMix64(seed: seed)
        lastBrightness = self.baseBrightness
    }

    /// Sets how far ahead of each beat a change is sent (the light's measured send-to-ack time).
    mutating func setLead(_ seconds: TimeInterval) {
        lead = min(Self.leadRange.upperBound, max(Self.leadRange.lowerBound, seconds))
    }

    // MARK: Inputs

    mutating func ingest(_ frame: AnalysisFrame) {
        let now = frame.time
        loudness = frame.loudness
        if frame.isSilent {
            enterSilence(at: now)
            return
        }
        if let held {  // audio is back: carry on from the held colour
            self.held = nil
            fade = Fade(start: now, end: now, from: held.colour, to: held.colour)
            nextChangeTime = nil
        }

        guard let tempo = frame.tempoBPM else {
            status = .detecting
            if bandIndex != nil {
                bandIndex = nil
                candidate = nil
                grid = nil
                nextChangeTime = nil
            }
            if nextChangeTime == nil { planNextChange(from: now) }
            return
        }

        status = .playing(bpm: Int(tempo.rounded()))
        let wanted = MusicBands.index(forBPM: tempo)
        if bandIndex == nil {
            switchBand(to: wanted, at: now)
        } else if wanted != bandIndex {
            if candidate?.index != wanted { candidate = (wanted, now) }
            if let candidate, now - candidate.since >= Self.bandHoldSeconds {
                switchBand(to: candidate.index, at: now)
            }
        } else {
            candidate = nil
        }

        if let beat = frame.nextBeatTime {
            grid = Grid(anchor: beat, period: 60 / tempo)
        }
        if nextChangeTime == nil { planNextChange(from: now) }
    }

    /// Advances to `now` and returns the colour and brightness the light should show `lead` seconds later.
    /// Call it at every planned change (see `nextChangeTime`) and at least every `sampleInterval` seconds.
    mutating func step(now: TimeInterval) -> HSV {
        let target = now + lead
        if held == nil {
            while let change = nextChangeTime, change <= target {
                commitChange(at: change)
            }
        }
        let shown: Colour
        let brightness: Double
        if let held {
            shown = held.colour
            brightness = held.brightness
        } else {
            shown = colour(at: target)
            brightness = min(
                Self.brightnessRange.upperBound,
                max(Self.brightnessRange.lowerBound, baseBrightness + (loudness - 0.5) * 2 * Self.brightnessSwing))
        }
        lastBrightness = brightness
        return HSV(
            h: Int(shown.hue.rounded()) % 360,
            s: Int((shown.saturation * 1000).rounded()),
            v: Int((brightness * 10).rounded()))
    }

    // MARK: State changes

    private mutating func switchBand(to index: Int, at now: TimeInterval) {
        let from = colour(at: now)
        let target = pickColour(band: index)
        bandIndex = index
        candidate = nil
        fade = Fade(start: now, end: now + Self.glideSeconds, from: from, to: target)
        nextChangeTime = nil
    }

    private mutating func enterSilence(at now: TimeInterval) {
        status = .waiting
        guard held == nil else { return }
        let current = colour(at: now)
        held = (current, max(Self.brightnessRange.lowerBound, lastBrightness * Self.silentDimming))
        fade = Fade(start: now, end: now, from: current, to: current)
        bandIndex = nil
        candidate = nil
        grid = nil
        nextChangeTime = nil
    }

    /// The first change at or after `from`, on a beat that starts a colour interval. Changes never start during a glide.
    private mutating func planNextChange(from now: TimeInterval) {
        let earliest = max(now, fade.end)
        guard let bandIndex else {
            nextChangeTime = earliest
            return
        }
        guard let grid else {
            nextChangeTime = nil
            return
        }
        let beatsPerColour = Double(MusicBands.table[bandIndex].beatsPerColor)
        var beats = ((earliest - grid.anchor) / grid.period).rounded(.up)
        beats = (beats / beatsPerColour).rounded(.up) * beatsPerColour
        var change = grid.anchor + beats * grid.period
        if change < earliest { change += beatsPerColour * grid.period }
        nextChangeTime = change
    }

    /// Starts the colour change planned at `time`.
    private mutating func commitChange(at time: TimeInterval) {
        let from = colour(at: time)
        let interval: TimeInterval
        let fadeLength: TimeInterval
        if let bandIndex, let grid {
            let band = MusicBands.table[bandIndex]
            interval = Double(band.beatsPerColor) * grid.period
            fadeLength = interval * band.fadeFraction
        } else {
            interval = Self.detectingIntervalSeconds
            fadeLength = interval
        }
        let target = pickColour(band: bandIndex ?? 0)
        fade = Fade(start: time, end: time + fadeLength, from: from, to: target)
        nextChangeTime = time + interval
    }

    // MARK: Colours

    private func colour(at time: TimeInterval) -> Colour {
        if time >= fade.end { return fade.to }
        if time <= fade.start { return fade.from }
        let f = (time - fade.start) / (fade.end - fade.start)
        return Colour(
            hue: Self.interpolateHue(fade.from.hue, fade.to.hue, f),
            saturation: fade.from.saturation + (fade.to.saturation - fade.from.saturation) * f)
    }

    /// A new colour from the band's hue and saturation ranges, at least the band's minimum hue step from the last one.
    private mutating func pickColour(band index: Int) -> Colour {
        let band = MusicBands.table[index]
        var hue = lastColour.hue
        for _ in 0..<32 {
            let offset = Double.random(in: 0..<band.hueSpan, using: &rng)
            hue = (band.hues.lowerBound + offset).truncatingRemainder(dividingBy: 360)
            if Self.circularDistance(hue, lastColour.hue) >= band.minimumHueStep { break }
        }
        let colour = Colour(hue: hue, saturation: Double.random(in: band.saturation, using: &rng))
        lastColour = colour
        return colour
    }

    /// Hue interpolation along the shorter arc of the colour wheel.
    static func interpolateHue(_ from: Double, _ to: Double, _ fraction: Double) -> Double {
        let delta = (to - from + 540).truncatingRemainder(dividingBy: 360) - 180
        let hue = (from + delta * fraction).truncatingRemainder(dividingBy: 360)
        return hue < 0 ? hue + 360 : hue
    }

    static func circularDistance(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360)
        return min(d, 360 - d)
    }
}

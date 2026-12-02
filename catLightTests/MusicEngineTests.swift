import Foundation
import Testing
import TuyaLocal

@testable import catLight

/// A song as the analyzer would report it: a tempo over time (nil = no steady beat), a beat grid and loudness.
struct SimulatedSong {
    var anchor = 0.5
    var tempo: (Double) -> Double?
    var loudness: (Double) -> Double = { _ in 0.5 }
    var silent: (Double) -> Bool = { _ in false }

    func frame(at time: Double) -> AnalysisFrame {
        let bpm = tempo(time)
        var next: Double?
        if let bpm {
            let period = 60 / bpm
            next = anchor + (((time - anchor) / period).rounded(.down) + 1) * period
        }
        return AnalysisFrame(
            time: time, tempoBPM: bpm, nextBeatTime: next, loudness: loudness(time), isSilent: silent(time))
    }
}

/// Runs the engine like the controller does: frames at 50 Hz, colour steps every `tick` seconds.
func drive(_ engine: inout MusicEngine, song: SimulatedSong, to end: Double, tick: Double = 0.1, from start: Double = 0)
    -> [(time: Double, hsv: HSV)]
{
    var outputs: [(time: Double, hsv: HSV)] = []
    var nextFrame = start
    var time = start
    while time <= end + 1e-9 {
        while nextFrame <= time + 1e-9 {
            engine.ingest(song.frame(at: nextFrame))
            nextFrame += 0.02
        }
        outputs.append((time, engine.step(now: time)))
        time += tick
    }
    return outputs
}

@Suite("Music band table")
struct MusicBandTableTests {
    @Test func bandsMatchTheSpecTable() {
        let table = MusicBands.table
        #expect(table.count == 4)
        #expect(table[0].beatsPerColor == 4 && table[0].fadeFraction == 1.0)
        #expect(table[0].hues == 15...45 && table[0].saturation == 0.55...0.70)
        #expect(table[1].beatsPerColor == 2 && table[1].fadeFraction == 0.7)
        #expect(table[1].hues == 330...375 && table[1].saturation == 0.70...0.85)
        #expect(table[2].beatsPerColor == 1 && table[2].fadeFraction == 0.3)
        #expect(table[2].hues == 220...300 && table[2].saturation == 0.85...0.95)
        #expect(table[3].beatsPerColor == 1 && table[3].fadeFraction == 0.0)
        #expect(table[3].hues == 120...200 && table[3].saturation == 0.95...1.0)
    }

    @Test func tempoThresholdsSelectTheBand() {
        #expect(MusicBands.index(forBPM: 79.9) == 0)
        #expect(MusicBands.index(forBPM: 80) == 1)
        #expect(MusicBands.index(forBPM: 109.9) == 1)
        #expect(MusicBands.index(forBPM: 110) == 2)
        #expect(MusicBands.index(forBPM: 135) == 2)
        #expect(MusicBands.index(forBPM: 135.1) == 3)
    }
}

@Suite("Music engine states")
struct MusicEngineStateTests {
    @Test func stableTimingBandIgnoresAShortPassage() {
        var engine = MusicEngine(baseBrightness: 60, start: HSV(h: 30, s: 600, v: 600), seed: 1)
        let song = SimulatedSong { t in
            if t < 8 { return 108 }
            if t < 10 { return 115 }  // a drum fill: read as a faster tempo for 2 s
            if t < 14 { return 108 }
            return 120
        }
        _ = drive(&engine, song: song, to: 17.5)
        #expect(engine.bandIndex == 1)  // 108 BPM: 2 beats per colour
        _ = drive(&engine, song: song, to: 18.5, from: 17.5)
        #expect(engine.bandIndex == 2)  // 120 BPM held for 4 s: 1 beat per colour
    }

    @Test func songChangeGlidesIntoTheNewBand() {
        var engine = MusicEngine(baseBrightness: 60, start: HSV(h: 30, s: 600, v: 600), seed: 2)
        let song = SimulatedSong { t in t < 6 ? 75 : 140 }
        _ = drive(&engine, song: song, to: 9.9)
        #expect(engine.bandIndex == 0)  // still the slow band: 140 BPM has not been held for 4 s
        let glide = drive(&engine, song: song, to: 13.5, from: 10)
        #expect(engine.bandIndex == 3)
        let midGlide = glide.first { $0.time >= 11.0 }!.hsv
        #expect(midGlide.h > 45 && midGlide.h < 120)  // in between amber and green-cyan
        let afterGlide = glide.first { $0.time >= 13.2 }!.hsv
        #expect(afterGlide.h >= 120 && afterGlide.h <= 200)
        #expect(afterGlide.s >= 950)
    }

    @Test func beforeTheBeatIsDetectedTheLightDriftsThroughAmber() {
        var engine = MusicEngine(baseBrightness: 60, start: HSV(h: 30, s: 600, v: 600), seed: 3)
        let song = SimulatedSong { _ in nil }
        let outputs = drive(&engine, song: song, to: 12)
        #expect(engine.status == .detecting)
        for output in outputs where output.time >= 1 {
            #expect(output.hsv.h >= 15 && output.hsv.h <= 45, "hue \(output.hsv.h) at \(output.time)")
            #expect(output.hsv.s >= 550 && output.hsv.s <= 700)
        }
    }

    @Test func silenceHoldsTheColourDimmedAndResumesOnItsOwn() {
        var engine = MusicEngine(baseBrightness: 60, start: HSV(h: 30, s: 600, v: 600), seed: 4)
        let song = SimulatedSong(tempo: { _ in 108 }, silent: { $0 >= 8 && $0 < 11 })
        let outputs = drive(&engine, song: song, to: 14)
        let before = outputs.last { $0.time < 7.9 }!.hsv
        let held = outputs.filter { $0.time >= 8.5 && $0.time < 10.9 }.map(\.hsv)
        #expect(held.allSatisfy { $0 == held[0] })  // the colour does not move during the pause
        #expect(held.first!.v == Int((Double(before.v) * 0.8).rounded()))  // dimmed by 20%
        #expect(engine.status == .playing(bpm: 108))  // picked up again after the pause
    }
}

@Suite("Music engine colours and timing")
struct MusicEngineColourTests {
    /// The light's colour before the song starts, inside each band's ranges so the first glide stays in range.
    static let cases: [(bpm: Double, start: HSV, band: Int)] = [
        (70, HSV(h: 30, s: 600, v: 600), 0),
        (100, HSV(h: 350, s: 800, v: 600), 1),
        (120, HSV(h: 260, s: 900, v: 600), 2),
        (150, HSV(h: 160, s: 990, v: 600), 3),
    ]

    @Test(arguments: cases)
    func colourStaysInTheBandRangesAndDiffersFromThePrevious(testCase: (bpm: Double, start: HSV, band: Int)) {
        var engine = MusicEngine(baseBrightness: 60, start: testCase.start, seed: 7)
        let band = MusicBands.table[testCase.band]
        let song = SimulatedSong(tempo: { _ in testCase.bpm }, loudness: { 0.5 + 0.5 * sin($0 * 2.3) })
        let sweep = sweepChanges(&engine, song: song, to: 60)

        for sample in sweep.samples where sample.time >= 6 {
            let hue = Double(sample.hsv.h)
            let inHues = band.hues.contains(hue) || band.hues.contains(hue + 360)
            #expect(inHues, "hue \(hue) outside \(band.hues)")
            #expect(Double(sample.hsv.s) / 1000 >= band.saturation.lowerBound - 0.01)
            #expect(Double(sample.hsv.s) / 1000 <= band.saturation.upperBound + 0.01)
        }
        // The colour on the light just before each change is the previous pick, within the integer rounding of HSV.
        let lead = MusicEngine.defaultLead
        for (index, change) in sweep.changes.enumerated().dropFirst() where change < 55 {
            let shown = sweep.samples.min { abs($0.time - (change - lead - 0.005)) < abs($1.time - (change - lead - 0.005)) }!
            let previous = sweep.picks[index].hue
            #expect(
                MusicEngine.circularDistance(Double(shown.hsv.h), previous) <= 1.5,
                "change \(change): shows \(shown.hsv.h), pick \(previous)")
        }
        // Every colour the engine picks differs from the one before by at least the band's minimum hue step.
        let picks = sweep.picks.dropFirst()
        #expect(picks.count >= 10)
        for (previous, next) in zip(picks, picks.dropFirst()) {
            #expect(MusicEngine.circularDistance(previous.hue, next.hue) >= band.minimumHueStep)
        }
    }

    @Test func brightnessFollowsLoudnessWithinTheSwingAndAboveTheFloor() {
        var engine = MusicEngine(baseBrightness: 12, start: HSV(h: 30, s: 600, v: 120), seed: 9)
        let song = SimulatedSong(tempo: { _ in 100 }, loudness: { 0.5 + 0.5 * sin($0 * 3.1) })
        let outputs = drive(&engine, song: song, to: 30)
        #expect(outputs.allSatisfy { $0.hsv.v >= 100 })  // never below 10%: quiet music does not turn the light off
        #expect(outputs.allSatisfy { $0.hsv.v <= 270 })  // base 12 + 15
        var loud = MusicEngine(baseBrightness: 60, start: HSV(h: 30, s: 600, v: 600), seed: 9)
        let loudOutputs = drive(&loud, song: SimulatedSong(tempo: { _ in 100 }, loudness: { _ in 1 }), to: 3)
        #expect(loudOutputs.last!.hsv.v == 750)  // 60 + 15 at full loudness
        var quiet = MusicEngine(baseBrightness: 60, start: HSV(h: 30, s: 600, v: 600), seed: 9)
        let quietOutputs = drive(&quiet, song: SimulatedSong(tempo: { _ in 100 }, loudness: { _ in 0 }), to: 3)
        #expect(quietOutputs.last!.hsv.v == 450)  // 60 − 15 at silence-level loudness
    }

    @Test func slowSongChangesEveryFourBeatsAndFadesContinuously() {
        var engine = MusicEngine(baseBrightness: 60, start: HSV(h: 30, s: 600, v: 600), seed: 11)
        let sweep = sweepChanges(&engine, song: SimulatedSong(tempo: { _ in 70 }), to: 40)
        let changes = sweep.changes.filter { $0 >= 10 }
        let gaps = zip(changes, changes.dropFirst()).map { $1 - $0 }
        #expect(gaps.count >= 5)
        #expect(gaps.allSatisfy { abs($0 - 4 * 60 / 70) < 0.01 })  // about every 3.43 s
        let late = sweep.samples.filter { $0.time >= 10 }
        let steps = zip(late, late.dropFirst()).map { abs($1.hsv.h - $0.hsv.h) }
        #expect(steps.max()! <= 2)  // no snaps: every 5 ms step moves a little
    }

    @Test func fastSongSnapsOnEveryBeatLeadBeforeTheBeat() {
        var engine = MusicEngine(baseBrightness: 60, start: HSV(h: 160, s: 990, v: 600), seed: 12)
        engine.setLead(0.06)
        let sweep = sweepChanges(&engine, song: SimulatedSong(anchor: 0.5, tempo: { _ in 150 }), to: 20)
        let changes = sweep.changes.filter { $0 >= 10 }
        let gaps = zip(changes, changes.dropFirst()).map { $1 - $0 }
        #expect(gaps.count >= 8)
        #expect(gaps.allSatisfy { abs($0 - 0.4) < 0.01 })  // every beat at 150 BPM, a snap every 0.4 s

        // The change is visible `lead` ahead of the beat, so the light lands on it after its network delay.
        let jumps = visibleJumps(sweep.samples).filter { $0 >= 10 }
        #expect(jumps.count >= 8)
        for jump in jumps {
            let nearest = changes.min { abs($0 - engine.lead - jump) < abs($1 - engine.lead - jump) }!
            #expect(abs(nearest - engine.lead - jump) <= 0.006, "jump at \(jump), change at \(nearest)")
        }
    }

    /// Steps a fresh engine every 5 ms. Returns the planned change starts and the colour shown at each step.
    private func sweepChanges(_ engine: inout MusicEngine, song: SimulatedSong, to end: Double)
        -> (changes: [Double], samples: [(time: Double, hsv: HSV)], picks: [MusicEngine.Colour])
    {
        var changes: [Double] = []
        var picks: [MusicEngine.Colour] = []
        var samples: [(time: Double, hsv: HSV)] = []
        var nextFrame = 0.0
        var time = 0.0
        while time <= end {
            while nextFrame <= time + 1e-9 {
                engine.ingest(song.frame(at: nextFrame))
                nextFrame += 0.02
            }
            samples.append((time, engine.step(now: time)))
            if let planned = engine.nextChangeTime, changes.last != planned {
                changes.append(planned)
                picks.append(engine.lastColour)
            }
            time += 0.005
        }
        return (changes, samples, picks)
    }

    /// Times where the shown hue jumps by 5° or more between two 5 ms steps (snaps).
    private func visibleJumps(_ samples: [(time: Double, hsv: HSV)]) -> [Double] {
        zip(samples, samples.dropFirst()).compactMap { previous, next in
            MusicEngine.circularDistance(Double(previous.hsv.h), Double(next.hsv.h)) >= 5 ? next.time : nil
        }
    }
}

import Foundation
import Testing
import TuyaLocal

@testable import catLight

/// A song as the analyzer would report it: tempo, beat grid, loudness, mood, and energy events over time.
struct SimulatedSong {
    var anchor = 0.5
    var tempo: (Double) -> Double?
    var loudness: (Double) -> Double = { _ in 0.5 }
    var silent: (Double) -> Bool = { _ in false }
    var mood: (Double) -> Mood? = { _ in nil }
    var energyEvent: (Double) -> EnergyEvent = { _ in .none }

    func frame(at time: Double) -> AnalysisFrame {
        let bpm = tempo(time)
        var next: Double?
        if let bpm {
            let period = 60 / bpm
            next = anchor + (((time - anchor) / period).rounded(.down) + 1) * period
        }
        return AnalysisFrame(
            time: time, tempoBPM: bpm, nextBeatTime: next,
            loudness: loudness(time), isSilent: silent(time),
            mood: mood(time), energyEvent: energyEvent(time))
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
    @Test func bandsMatchTheSpecTimingTable() {
        let table = MusicBands.table
        #expect(table.count == 4)
        #expect(table[0].beatsPerColor == 4 && table[0].fadeFraction == 1.0)
        #expect(table[1].beatsPerColor == 2 && table[1].fadeFraction == 0.7)
        #expect(table[2].beatsPerColor == 1 && table[2].fadeFraction == 0.3)
        #expect(table[3].beatsPerColor == 1 && table[3].fadeFraction == 0.0)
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

@Suite("Mood palette")
struct MoodPaletteTests {
    @Test func quadrantCornersReturnExactAnchorRanges() {
        let calmBright = MoodPalette.palette(for: Mood(arousal: -0.7, valence: 0.7))
        #expect(calmBright.dominantAnchor == .calmBright)
        #expect(calmBright.hues == 25...55)
        #expect(calmBright.saturation == 0.50...0.70)

        let party = MoodPalette.palette(for: Mood(arousal: 0.8, valence: 0.8))
        #expect(party.dominantAnchor == .energeticBright)
        #expect(party.hues == 280...330)
        #expect(party.saturation == 0.90...1.00)

        let sad = MoodPalette.palette(for: Mood(arousal: -0.7, valence: -0.6))
        #expect(sad.dominantAnchor == .calmDark)
        #expect(sad.hues == 190...240)
        #expect(sad.saturation == 0.55...0.75)

        let aggressive = MoodPalette.palette(for: Mood(arousal: 0.8, valence: -0.7))
        #expect(aggressive.dominantAnchor == .energeticDark)
        #expect(aggressive.hues == 345...375)
        #expect(aggressive.saturation == 0.95...1.00)
    }

    @Test func oppositeAnchorsFallBackToDominant() {
        // calmBright (40°) and calmDark (215°) are ~175° apart -> resultant vector length < 0.3
        let blended = MoodPalette.blend(weights: [(.calmBright, 0.51), (.calmDark, 0.49)])
        #expect(blended.dominantAnchor == .calmBright)
        #expect(blended.hues == MoodPalette.Anchor.calmBright.hues)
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

    @Test func nextSongIsFasterAndBrighterGlidesIntoMagenta() {
        var engine = MusicEngine(baseBrightness: 60, start: HSV(h: 215, s: 650, v: 600), seed: 2)
        let song = SimulatedSong(
            tempo: { t in t < 6 ? 75 : 140 },
            mood: { t in t < 6 ? .calmDark : .energeticBright })
        _ = drive(&engine, song: song, to: 5.9)
        #expect(engine.bandIndex == 0)
        let glide = drive(&engine, song: song, to: 13.5, from: 6.0)
        #expect(engine.bandIndex == 3)
        // After the 3 s glide into energetic-bright, hues are in magenta (280-330) with high saturation
        let afterGlide = glide.first { $0.time >= 13.2 }!.hsv
        #expect(afterGlide.h >= 280 && afterGlide.h <= 330)
        #expect(afterGlide.s >= 900)
    }

    @Test func beforeTheBeatIsDetectedTheLightDriftsThroughAmber() {
        var engine = MusicEngine(baseBrightness: 60, start: HSV(h: 40, s: 600, v: 600), seed: 3)
        let song = SimulatedSong { _ in nil }
        let outputs = drive(&engine, song: song, to: 12)
        #expect(engine.status == .detecting)
        for output in outputs where output.time >= 1 {
            #expect(output.hsv.h >= 25 && output.hsv.h <= 55, "hue \(output.hsv.h) at \(output.time)")
            #expect(output.hsv.s >= 500 && output.hsv.s <= 700)
        }
    }

    @Test func silenceHoldsTheColourDimmedAndResumesOnItsOwn() {
        var engine = MusicEngine(baseBrightness: 60, start: HSV(h: 40, s: 600, v: 600), seed: 4)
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
    @Test func sadBalladIsBlueAndAggressiveTrackIsRed() {
        // Sad ballad: arousal -0.7, valence -0.6 -> 190-240°, sat 55-75%
        var sadEngine = MusicEngine(baseBrightness: 60, start: HSV(h: 215, s: 650, v: 600), seed: 7)
        let sadSong = SimulatedSong(tempo: { _ in 75 }, mood: { _ in Mood(arousal: -0.7, valence: -0.6) })
        let sadOut = drive(&sadEngine, song: sadSong, to: 60)
        for s in sadOut where s.time >= 5 {
            #expect(s.hsv.h >= 190 && s.hsv.h <= 240)
            #expect(s.hsv.s >= 550 && s.hsv.s <= 750)
        }

        // Aggressive track: arousal 0.8, valence -0.7 -> 345-15°, sat >= 95%
        var aggEngine = MusicEngine(baseBrightness: 60, start: HSV(h: 0, s: 980, v: 600), seed: 8)
        let aggSong = SimulatedSong(tempo: { _ in 140 }, mood: { _ in Mood(arousal: 0.8, valence: -0.7) })
        let aggOut = drive(&aggEngine, song: aggSong, to: 60)
        for s in aggOut where s.time >= 5 {
            let inRed = s.hsv.h >= 345 || s.hsv.h <= 15
            #expect(inRed, "hue \(s.hsv.h) not in red range")
            #expect(s.hsv.s >= 950)
        }
    }

    @Test func sameTempoDifferentMood() {
        var calmEngine = MusicEngine(baseBrightness: 60, start: HSV(h: 40, s: 600, v: 600), seed: 10)
        var darkEngine = MusicEngine(baseBrightness: 60, start: HSV(h: 0, s: 980, v: 600), seed: 10)
        let calmSong = SimulatedSong(tempo: { _ in 120 }, mood: { _ in .calmBright })
        let darkSong = SimulatedSong(tempo: { _ in 120 }, mood: { _ in .energeticDark })
        let calmOut = drive(&calmEngine, song: calmSong, to: 30)
        let darkOut = drive(&darkEngine, song: darkSong, to: 30)
        #expect(calmEngine.bandIndex == darkEngine.bandIndex)
        for s in calmOut where s.time >= 5 { #expect(s.hsv.h >= 25 && s.hsv.h <= 55) }
        for s in darkOut where s.time >= 5 { #expect(s.hsv.h >= 345 || s.hsv.h <= 15) }
    }

    @Test func verseToChorusMovesFromBlueToMagenta() {
        var engine = MusicEngine(baseBrightness: 60, start: HSV(h: 215, s: 650, v: 600), seed: 15)
        let song = SimulatedSong(
            tempo: { _ in 115 },
            mood: { t in t < 10 ? .calmDark : .energeticBright })
        let out = drive(&engine, song: song, to: 25)
        let verse = out.first { $0.time >= 8.0 }!.hsv
        #expect(verse.h >= 190 && verse.h <= 240)
        let chorus = out.first { $0.time >= 19.0 }!.hsv
        #expect(chorus.h >= 280 && chorus.h <= 330)
    }

    @Test func brightnessSwingFollowsArousalAndStaysAboveFloor() {
        // Chorus is brighter: base 60, arousal 0.8 -> swing = 27.5, max ~87.5 (never > 90)
        var energetic = MusicEngine(baseBrightness: 60, start: HSV(h: 300, s: 950, v: 600), seed: 9)
        let loudChorus = drive(
            &energetic,
            song: SimulatedSong(tempo: { _ in 120 }, loudness: { _ in 1.0 }, mood: { _ in Mood(arousal: 0.8, valence: 0.5) }),
            to: 3)
        #expect(loudChorus.last!.hsv.v >= 850 && loudChorus.last!.hsv.v <= 900)

        // Calm song stays steady: base 60, arousal -0.8 -> swing = 7.5 -> 52.5..67.5
        var calm = MusicEngine(baseBrightness: 60, start: HSV(h: 40, s: 600, v: 600), seed: 9)
        let calmOut = drive(
            &calm,
            song: SimulatedSong(
                tempo: { _ in 80 }, loudness: { 0.5 + 0.5 * sin($0 * 3.0) },
                mood: { _ in Mood(arousal: -0.8, valence: 0.5) }),
            to: 10)
        #expect(calmOut.allSatisfy { $0.hsv.v >= 520 && $0.hsv.v <= 680 })

        // Quiet passage: base 15, very quiet -> stays >= 10% (v >= 100)
        var quiet = MusicEngine(baseBrightness: 15, start: HSV(h: 40, s: 600, v: 150), seed: 9)
        let quietOut = drive(
            &quiet,
            song: SimulatedSong(tempo: { _ in 100 }, loudness: { _ in 0.0 }, mood: { _ in Mood(arousal: 0.8, valence: 0.0) }),
            to: 3)
        #expect(quietOut.allSatisfy { $0.hsv.v >= 100 })
    }

    @Test func energyEventsBuildDropAndBreakdown() {
        // 1. Build ramps up saturation and brightness
        var buildEngine = MusicEngine(baseBrightness: 60, start: HSV(h: 40, s: 600, v: 600), seed: 20)
        let buildSong = SimulatedSong(
            tempo: { _ in 128 },
            loudness: { _ in 0.5 },
            mood: { _ in .calmBright },
            energyEvent: { t in .build(progress: min(1.0, t / 8.0)) })
        let buildOut = drive(&buildEngine, song: buildSong, to: 8.0)
        let early = buildOut.first { $0.time >= 1.0 }!.hsv
        let late = buildOut.last!.hsv
        #expect(late.v > early.v)

        // 2. Drop snaps on next beat (lead before the beat) at top brightness
        var dropEngine = MusicEngine(baseBrightness: 60, start: HSV(h: 215, s: 650, v: 600), seed: 21)
        dropEngine.setLead(0.06)
        let dropSong = SimulatedSong(
            anchor: 0.5,
            tempo: { _ in 120 },  // beat every 0.5 s
            loudness: { _ in 0.5 },
            mood: { _ in Mood(arousal: 0.8, valence: 0.8) },
            energyEvent: { t in (t >= 4.0 && t < 4.05) ? .drop : .none })
        let dropOut = drive(&dropEngine, song: dropSong, to: 5.0, tick: 0.02)
        // Next beat after 4.0 is 4.5, so with lead=0.06 it lands at 4.44
        let atDrop = dropOut.first { $0.time >= 4.45 }!.hsv
        #expect(atDrop.v >= 850)  // base 60 + swing 27.5 = 87.5 -> 875
        #expect(atDrop.s >= 990)

        // 3. Breakdown slows 140 BPM song to >= 4 beats per color with full fades
        var bdEngine = MusicEngine(baseBrightness: 60, start: HSV(h: 300, s: 950, v: 600), seed: 22)
        let bdSong = SimulatedSong(
            tempo: { _ in 140 },
            mood: { _ in .energeticBright },
            energyEvent: { t in t >= 5.0 ? .breakdown : .none })
        let sweep = sweepChanges(&bdEngine, song: bdSong, to: 18.0)
        let bdChanges = sweep.changes.filter { $0 >= 8.0 }
        let bdGaps = zip(bdChanges, bdChanges.dropFirst()).map { $1 - $0 }
        #expect(bdGaps.count >= 2)
        let fourBeats = 4.0 * 60.0 / 140.0
        #expect(bdGaps.allSatisfy { $0 >= fourBeats - 0.02 })
    }

    @Test func slowSongChangesEveryFourBeatsAndFadesContinuously() {
        var engine = MusicEngine(baseBrightness: 60, start: HSV(h: 40, s: 600, v: 600), seed: 11)
        let sweep = sweepChanges(&engine, song: SimulatedSong(tempo: { _ in 70 }, mood: { _ in .calmBright }), to: 40)
        let changes = sweep.changes.filter { $0 >= 10 }
        let gaps = zip(changes, changes.dropFirst()).map { $1 - $0 }
        #expect(gaps.count >= 5)
        #expect(gaps.allSatisfy { abs($0 - 4 * 60 / 70) < 0.01 })  // about every 3.43 s
        let late = sweep.samples.filter { $0.time >= 10 }
        let steps = zip(late, late.dropFirst()).map { abs($1.hsv.h - $0.hsv.h) }
        #expect(steps.max()! <= 2)  // no snaps: every 5 ms step moves a little
    }

    @Test func fastSongSnapsOnEveryBeatLeadBeforeTheBeat() {
        var engine = MusicEngine(baseBrightness: 60, start: HSV(h: 300, s: 950, v: 600), seed: 12)
        engine.setLead(0.06)
        let sweep = sweepChanges(&engine, song: SimulatedSong(anchor: 0.5, tempo: { _ in 150 }, mood: { _ in .energeticBright }), to: 20)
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

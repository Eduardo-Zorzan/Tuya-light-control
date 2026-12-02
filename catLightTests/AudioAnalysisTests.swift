import Foundation
import Testing

@testable import catLight

/// Synthetic audio with known ground truth, so the analysis can be checked without a real song.
enum Signal {
    static let sampleRate = 44_100.0

    /// A 1 kHz burst (12 ms, exponentially decaying) at every beat of a steady tempo, starting at `start` seconds.
    static func clicks(bpm: Double, seconds: Double, start: Double = 0.5, amplitude: Float = 0.8) -> (samples: [Float], beats: [Double]) {
        var samples = [Float](repeating: 0, count: Int(seconds * sampleRate))
        var beats: [Double] = []
        let burst = Int(0.012 * sampleRate)
        var beat = start
        while beat < seconds - 0.05 {
            beats.append(beat)
            let first = Int(beat * sampleRate)
            for n in 0..<burst where first + n < samples.count {
                let t = Double(n) / sampleRate
                let envelope = exp(-t * 400)
                samples[first + n] += amplitude * Float(envelope * sin(2 * Double.pi * 1000 * t))
            }
            beat += 60 / bpm
        }
        return (samples, beats)
    }

    static func sine(hz: Double, amplitude: Float, seconds: Double) -> [Float] {
        let count = Int(seconds * sampleRate)
        return (0..<count).map { (n: Int) -> Float in
            let phase = 2 * Double.pi * hz * Double(n) / sampleRate
            return amplitude * Float(sin(phase))
        }
    }

    static func silence(seconds: Double) -> [Float] {
        [Float](repeating: 0, count: Int(seconds * sampleRate))
    }

    /// Runs the analyzer over `samples` in 1024-sample chunks, like the analysis task does.
    static func analyze(_ samples: [Float]) -> [AnalysisFrame] {
        var analyzer = AudioAnalyzer(sampleRate: sampleRate)
        var frames: [AnalysisFrame] = []
        var index = 0
        while index < samples.count {
            let end = min(samples.count, index + 1024)
            frames += analyzer.feed(Array(samples[index..<end]))
            index = end
        }
        return frames
    }
}

@Suite("Onset envelope and loudness")
struct OnsetAndLoudnessTests {
    /// Flux per hop, computed the same way the analyzer does.
    private func flux(of samples: [Float]) -> [Float] {
        let flux = SpectralFlux()
        let hop = AudioAnalyzer.hopSize
        let padded = [Float](repeating: 0, count: hop) + samples
        var values: [Float] = []
        var start = 0
        while start + 2 * hop <= padded.count {
            values.append(padded.withUnsafeBufferPointer { flux.flux(of: $0.baseAddress! + start) })
            start += hop
        }
        return values
    }

    @Test func clickTrackGivesOnsetPeaksAtTheClicks() {
        let (samples, beats) = Signal.clicks(bpm: 120, seconds: 6)
        let values = flux(of: samples)
        let hopSeconds = Double(AudioAnalyzer.hopSize) / Signal.sampleRate
        let median = values.sorted()[values.count / 2]
        for beat in beats where beat > 1 {
            // Frame k is centred on sample k·hop, so its time is k·hop/sr (the same convention as the analyzer).
            let window = Int((beat - 0.03) / hopSeconds)...Int((beat + 0.03) / hopSeconds)
            let peak = window.max { values[$0] < values[$1] }!
            #expect(values[peak] > 5 * median)
            #expect(abs(Double(peak) * hopSeconds - beat) <= 0.012)
        }
    }

    @Test func loudPassageReadsLouderThanQuietOne() {
        let loud = Signal.sine(hz: 220, amplitude: 0.5, seconds: 4)
        let quiet = Signal.sine(hz: 220, amplitude: 0.05, seconds: 4)
        let frames = Signal.analyze(quiet + loud + quiet)
        func average(from start: Double, to end: Double) -> Double {
            let selected = frames.filter { $0.time >= start && $0.time < end }.map(\.loudness)
            return selected.reduce(0, +) / Double(selected.count)
        }
        #expect(average(from: 7, to: 8) > 0.8)  // end of the loud part
        #expect(average(from: 11, to: 12) < 0.2)  // end of the second quiet part
    }

    @Test func digitalSilenceIsFlaggedAfterTwoSeconds() {
        let frames = Signal.analyze(Signal.sine(hz: 440, amplitude: 0.3, seconds: 2) + Signal.silence(seconds: 4))
        #expect(frames.filter { $0.time < 2.0 }.allSatisfy { !$0.isSilent })
        #expect(frames.filter { $0.time < 3.5 }.last?.isSilent == false)
        #expect(frames.filter { $0.time >= 4.3 }.allSatisfy { $0.isSilent })
    }
}

@Suite("Tempo and beat phase")
struct TempoTests {
    private func tempo(at time: TimeInterval, in frames: [AnalysisFrame]) -> Double? {
        frames.last { $0.time <= time }?.tempoBPM
    }

    @Test(arguments: [(60.0, 120.0), (75.0, 75.0), (90.0, 90.0), (120.0, 120.0), (140.0, 140.0), (180.0, 90.0)])
    func steadyTempoIsFoldedAndDetectedWithinEightSeconds(input: Double, expected: Double) {
        let frames = Signal.analyze(Signal.clicks(bpm: input, seconds: 14).samples)
        let detected = tempo(at: 14, in: frames)
        #expect(detected != nil)
        #expect(abs((detected ?? 0) - expected) <= 2)
        let early = frames.first { $0.time <= 8 && $0.tempoBPM != nil }
        #expect(early != nil)
        #expect(abs((early?.tempoBPM ?? 0) - expected) <= 2)
    }

    @Test func predictedBeatsLandOnTheClicks() {
        let (samples, beats) = Signal.clicks(bpm: 120, seconds: 14)
        let frames = Signal.analyze(samples)
        var checked = 0
        for time in stride(from: 9.0, through: 12.0, by: 0.37) {
            guard let predicted = frames.last(where: { $0.time <= time })?.nextBeatTime else {
                Issue.record("no beat prediction at \(time) s")
                continue
            }
            let nearest = beats.min { abs($0 - predicted) < abs($1 - predicted) }!
            #expect(abs(nearest - predicted) <= 0.020, "prediction \(predicted) vs click \(nearest)")
            checked += 1
        }
        #expect(checked > 5)
    }

    @Test func relocksWithinFourSecondsAfterATempoStep() {
        let first = Signal.clicks(bpm: 100, seconds: 12)
        let second = Signal.clicks(bpm: 130, seconds: 12)
        let frames = Signal.analyze(first.samples + second.samples)
        let newBeats = second.beats.map { $0 + 12 }
        var lockedAt: Double?
        for time in stride(from: 12.0, through: 18.0, by: 0.25) {
            guard let frame = frames.last(where: { $0.time <= time }), let predicted = frame.nextBeatTime,
                let nearest = newBeats.min(by: { abs($0 - predicted) < abs($1 - predicted) })
            else { continue }
            if abs(nearest - predicted) <= 0.020, abs((frame.tempoBPM ?? 0) - 130) <= 2 {
                lockedAt = time
                break
            }
        }
        #expect(lockedAt != nil)
        #expect((lockedAt ?? .infinity) - 12 <= 4)
    }
}

@Suite("Analyzer fed through the ring buffer")
struct RingFedAnalysisTests {
    @Test func tempoAndSilenceComeOutOfTheRingBufferPipeline() {
        let audio = Signal.clicks(bpm: 120, seconds: 12).samples + Signal.silence(seconds: 3)
        let ring = SampleRingBuffer(capacity: 8192)
        var analyzer = AudioAnalyzer(sampleRate: Signal.sampleRate)
        var frames: [AnalysisFrame] = []
        var dropped = 0
        var scratch = [Float](repeating: 0, count: 4096)
        var index = 0
        while index < audio.count {
            let end = min(audio.count, index + 1024)  // one audio callback
            audio[index..<end].withUnsafeBufferPointer { ring.write($0) }
            index = end
            // The analysis task drains the ring after every callback.
            let result = scratch.withUnsafeMutableBufferPointer { ring.read(into: $0) }
            dropped += result.dropped
            frames += analyzer.feed(Array(scratch[0..<result.count]))
        }
        #expect(dropped == 0)
        #expect(ring.available == 0)
        #expect(abs((frames.last { $0.time <= 10 }?.tempoBPM ?? 0) - 120) <= 2)
        #expect(frames.last { $0.time <= 14.5 }?.isSilent == true)
        #expect(frames.last { $0.time <= 14.5 }?.tempoBPM == nil)
    }
}

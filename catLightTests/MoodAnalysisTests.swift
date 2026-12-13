import Foundation
import Testing

@testable import catLight

struct MoodAnalysisTests {
    private let sampleRate = 44100.0

    // MARK: - 2.1 SpectralFlux shared spectrum

    @Test func spectralFluxSharedSpectrumMatchesDirect() {
        let fluxA = SpectralFlux()
        let fluxB = SpectralFlux()
        let n = SpectralFlux.windowSize
        var signal = [Float](repeating: 0, count: n * 4)
        for i in 0..<signal.count {
            let t = Double(i) / sampleRate
            signal[i] = Float(0.5 * sin(2 * .pi * 220 * t) + 0.3 * sin(2 * .pi * 880 * t))
        }

        for hop in 0..<6 {
            let offset = hop * (n / 2)
            let direct = signal.withUnsafeBufferPointer { fluxA.flux(of: $0.baseAddress! + offset) }
            let shared = fluxB.flux(from: fluxA.magnitudes)
            #expect(abs(direct - shared) < 1e-6)
        }
    }

    // MARK: - 2.2 SpectralFeatures

    @Test func spectralFeaturesSineAndNoise() {
        let hopsPerSec = sampleRate / Double(AudioAnalyzer.hopSize)
        var features = SpectralFeatures(sampleRate: sampleRate, hopsPerSecond: hopsPerSec)
        let flux = SpectralFlux()

        // 100 Hz sine for 2 seconds -> bass dominance and low centroid
        let totalHops = Int(2.0 * hopsPerSec)
        var lastReading = SpectralFeatures.Reading(centroidHz: 0, bassDB: -100, midDB: -100, highDB: -100, onsetDensity: 0)
        for h in 0..<totalHops {
            let start = h * AudioAnalyzer.hopSize
            var win = [Float](repeating: 0, count: SpectralFlux.windowSize)
            for i in 0..<win.count {
                let t = Double(start + i) / sampleRate
                win[i] = Float(0.5 * sin(2 * .pi * 100.0 * t))
            }
            let f = win.withUnsafeBufferPointer { flux.flux(of: $0.baseAddress!) }
            lastReading = features.update(magnitudes: flux.magnitudes, flux: f)
        }
        #expect(lastReading.bassDB > lastReading.midDB + 10)
        #expect(lastReading.bassDB > lastReading.highDB + 10)
        #expect(lastReading.centroidHz < 300)

        // Deterministic white noise for 2 seconds -> high centroid
        var featuresNoise = SpectralFeatures(sampleRate: sampleRate, hopsPerSecond: hopsPerSec)
        let fluxNoise = SpectralFlux()
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        for _ in 0..<totalHops {
            var win = [Float](repeating: 0, count: SpectralFlux.windowSize)
            for i in 0..<win.count {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                let u = Float(Double(state >> 33) / Double(UInt32.max)) * 2 - 1
                win[i] = u * 0.5
            }
            let f = win.withUnsafeBufferPointer { fluxNoise.flux(of: $0.baseAddress!) }
            lastReading = featuresNoise.update(magnitudes: fluxNoise.magnitudes, flux: f)
        }
        #expect(lastReading.centroidHz > 3000)
    }

    @Test func spectralFeaturesClickTrackOnsetDensity() {
        let hopsPerSec = sampleRate / Double(AudioAnalyzer.hopSize)
        var features = SpectralFeatures(sampleRate: sampleRate, hopsPerSecond: hopsPerSec)
        let flux = SpectralFlux()
        let clickPeriodSamples = Int(sampleRate / 4.0)  // 4 clicks/s
        let totalSamples = Int(sampleRate * 5.0)
        var signal = [Float](repeating: 0, count: totalSamples)
        var idx = clickPeriodSamples / 2
        while idx + 200 < totalSamples {
            for k in 0..<200 {
                let env = Float(exp(-Double(k) / 40.0))
                signal[idx + k] = env * Float(sin(2 * .pi * 1000.0 * Double(k) / sampleRate))
            }
            idx += clickPeriodSamples
        }

        var reading = SpectralFeatures.Reading(centroidHz: 0, bassDB: -100, midDB: -100, highDB: -100, onsetDensity: 0)
        var pos = 0
        while pos + SpectralFlux.windowSize <= totalSamples {
            let f = signal.withUnsafeBufferPointer { flux.flux(of: $0.baseAddress! + pos) }
            reading = features.update(magnitudes: flux.magnitudes, flux: f)
            pos += AudioAnalyzer.hopSize
        }
        #expect(reading.onsetDensity >= 3.0 && reading.onsetDensity <= 5.0)
    }

    // MARK: - 2.3 Chroma and KeyMode

    @Test func keyModeMajorMinorAndNoise() {
        let chromaFreq = (sampleRate / Double(AudioAnalyzer.hopSize)) / Double(ChromaExtractor.hopStride)

        // C major progression: C - F - G - C
        let cMajorChords: [[Double]] = [
            [261.63, 329.63, 392.00, 523.25],  // C
            [349.23, 440.00, 523.25, 698.46],  // F
            [392.00, 493.88, 587.33, 783.99],  // G
            [261.63, 329.63, 392.00, 523.25],  // C
        ]
        let majorReading = analyzeChords(cMajorChords, secondsPerChord: 2.0, chromaFreq: chromaFreq)
        #expect(majorReading.modeScore > 0.3)
        #expect(majorReading.confidence > 0.3)

        // A minor progression with raised leading tone (E major: E-G#-B)
        let aMinorChords: [[Double]] = [
            [220.00, 261.63, 329.63, 440.00],  // Am
            [293.66, 349.23, 440.00, 587.33],  // Dm
            [329.63, 415.30, 493.88, 659.25],  // E (G# leading tone)
            [220.00, 261.63, 329.63, 440.00],  // Am
        ]
        let minorReading = analyzeChords(aMinorChords, secondsPerChord: 2.0, chromaFreq: chromaFreq)
        #expect(minorReading.modeScore < -0.3)
        #expect(minorReading.confidence > 0.3)

        // White noise -> confidence < 0.2
        let extractor = ChromaExtractor(sampleRate: sampleRate)
        var keyMode = KeyMode(framesPerSecond: chromaFreq)
        var state: UInt64 = 0xCAFE_BABE_1234_5678
        var noiseReading = KeyMode.Reading(modeScore: 0, confidence: 1)
        let totalHops = Int(6.0 * sampleRate / Double(AudioAnalyzer.hopSize))
        for _ in 0..<totalHops {
            var hop = [Float](repeating: 0, count: AudioAnalyzer.hopSize)
            for i in 0..<hop.count {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                hop[i] = Float(Double(state >> 33) / Double(UInt32.max)) * 2 - 1
            }
            if let c = extractor.push(hop: hop[...]) {
                noiseReading = keyMode.update(chroma: c)
            }
        }
        #expect(noiseReading.confidence < 0.2)
    }

    private func analyzeChords(_ chords: [[Double]], secondsPerChord: Double, chromaFreq: Double) -> KeyMode.Reading {
        let extractor = ChromaExtractor(sampleRate: sampleRate)
        var keyMode = KeyMode(framesPerSecond: chromaFreq)
        var reading = KeyMode.Reading(modeScore: 0, confidence: 0)
        let hopsPerChord = Int(secondsPerChord * sampleRate / Double(AudioAnalyzer.hopSize))
        var sampleIdx = 0
        for chord in chords {
            for _ in 0..<hopsPerChord {
                var hop = [Float](repeating: 0, count: AudioAnalyzer.hopSize)
                for i in 0..<hop.count {
                    let t = Double(sampleIdx + i) / sampleRate
                    var s = 0.0
                    for f in chord { s += sin(2 * .pi * f * t) }
                    hop[i] = Float(s / Double(chord.count) * 0.5)
                }
                sampleIdx += AudioAnalyzer.hopSize
                if let c = extractor.push(hop: hop[...]) {
                    reading = keyMode.update(chroma: c)
                }
            }
        }
        return reading
    }

    // MARK: - 2.4 EnergyTracker

    @Test func energyTrackerBuildDropBreakdownAndBurst() {
        let hopsPerSec = 86.0

        // 1. 8 s ramp of +1 dB/s -> build
        var tracker1 = EnergyTracker(hopsPerSecond: hopsPerSec)
        var sawBuild = false
        for h in 0..<Int(9.0 * hopsPerSec) {
            let t = Double(h) / hopsPerSec
            let db = -24.0 + 1.0 * t
            let rms = Float(pow(10.0, db / 20.0))
            let ev = tracker1.update(rms: rms, bassDB: -25.0, highDB: -30.0 + 1.0 * t)
            if case .build = ev { sawBuild = true }
        }
        #expect(sawBuild)

        // 2. Steady 5 s then +8 dB step with +8 dB bass -> exactly one drop
        var tracker2 = EnergyTracker(hopsPerSecond: hopsPerSec)
        var dropCount = 0
        for h in 0..<Int(10.0 * hopsPerSec) {
            let t = Double(h) / hopsPerSec
            let db = t < 5.0 ? -22.0 : -14.0
            let bass = t < 5.0 ? -28.0 : -20.0
            let rms = Float(pow(10.0, db / 20.0))
            let ev = tracker2.update(rms: rms, bassDB: bass, highDB: -25.0)
            if ev == .drop { dropCount += 1 }
        }
        #expect(dropCount == 1)

        // 3. Steady 8 s then -8 dB step held 6 s -> breakdown
        var tracker3 = EnergyTracker(hopsPerSecond: hopsPerSec)
        var sawBreakdown = false
        for h in 0..<Int(18.0 * hopsPerSec) {
            let t = Double(h) / hopsPerSec
            let db = t < 8.0 ? -14.0 : -22.0
            let rms = Float(pow(10.0, db / 20.0))
            let ev = tracker3.update(rms: rms, bassDB: -25.0, highDB: -25.0)
            if ev == .breakdown { sawBreakdown = true }
        }
        #expect(sawBreakdown)

        // 4. 2 s burst (without bass rise) -> reports nothing
        var tracker4 = EnergyTracker(hopsPerSecond: hopsPerSec)
        var anyEvent = false
        for h in 0..<Int(10.0 * hopsPerSec) {
            let t = Double(h) / hopsPerSec
            let db = (t >= 5.0 && t < 7.0) ? -18.0 : -22.0
            let rms = Float(pow(10.0, db / 20.0))
            let ev = tracker4.update(rms: rms, bassDB: -25.0, highDB: -25.0)
            if ev != .none { anyEvent = true }
        }
        #expect(!anyEvent)
    }

    // MARK: - 2.5 FeatureMood and MoodSmoother

    @Test func featureMoodCalmMinorAndLoudBright() {
        let model = FeatureMood()
        // Calm minor song
        let calmMinor = MoodFeatureSnapshot(
            absoluteDB: -30.0, onsetDensity: 1.0, tempoBPM: 76.0,
            bassDB: -38.0, midDB: -30.0, highDB: -45.0,
            centroidHz: 800.0, modeScore: -0.6, modeConfidence: 0.8)
        let calmMood = model.estimate(from: calmMinor)!
        #expect(calmMood.arousal < 0)
        #expect(calmMood.valence < 0)

        // Loud bright song
        let loudBright = MoodFeatureSnapshot(
            absoluteDB: -10.0, onsetDensity: 6.0, tempoBPM: 138.0,
            bassDB: -12.0, midDB: -14.0, highDB: -16.0,
            centroidHz: 3800.0, modeScore: 0.7, modeConfidence: 0.8)
        let brightMood = model.estimate(from: loudBright)!
        #expect(brightMood.arousal > 0)
        #expect(brightMood.valence > 0)
    }

    @Test func moodSmootherIgnoresShortFillAndFollowsLastingStep() {
        var smoother = MoodSmoother(rateHz: 2.0)
        let calm = Mood(arousal: -0.6, valence: -0.5)
        let loud = Mood(arousal: 0.8, valence: 0.7)

        // Settle on calm for 6 seconds (12 ticks)
        for _ in 0..<12 { _ = smoother.update(with: calm) }
        let beforeFill = smoother.current!

        // 2-second fill (4 ticks at 2 Hz)
        for _ in 0..<4 { _ = smoother.update(with: loud) }
        let afterFill = smoother.current!
        #expect(abs(afterFill.arousal - beforeFill.arousal) < 1e-6)
        #expect(abs(afterFill.valence - beforeFill.valence) < 1e-6)

        // Lasting step to loud for 10 seconds (20 ticks) -> >90% of the way
        for _ in 0..<20 { _ = smoother.update(with: loud) }
        let afterStep = smoother.current!
        let arousalProgress = (afterStep.arousal - beforeFill.arousal) / (loud.arousal - beforeFill.arousal)
        let valenceProgress = (afterStep.valence - beforeFill.valence) / (loud.valence - beforeFill.valence)
        #expect(arousalProgress > 0.90)
        #expect(valenceProgress > 0.90)
    }

    // MARK: - 2.6 AudioAnalyzer end-to-end

    @Test func audioAnalyzerProducesMoodThroughRingBuffer() {
        let ring = SampleRingBuffer(capacity: 65536)
        var analyzer = AudioAnalyzer(sampleRate: sampleRate)

        // Feed 4 s of quiet low-frequency tone -> calm mood (arousal < 0)
        var quiet = [Float](repeating: 0, count: Int(sampleRate * 4.0))
        for i in 0..<quiet.count {
            quiet[i] = Float(0.02 * sin(2 * .pi * 150.0 * Double(i) / sampleRate))
        }
        var lastCalmMood: Mood?
        for chunkStart in stride(from: 0, to: quiet.count, by: 2048) {
            let end = min(quiet.count, chunkStart + 2048)
            quiet[chunkStart..<end].withUnsafeBufferPointer { ring.write($0) }
            var buf = [Float](repeating: 0, count: 2048)
            let result = buf.withUnsafeMutableBufferPointer { ring.read(into: $0) }
            for frame in analyzer.feed(Array(buf.prefix(result.count))) {
                if let m = frame.mood { lastCalmMood = m }
            }
        }
        #expect(lastCalmMood != nil)
        #expect(lastCalmMood!.arousal < 0)
    }
}

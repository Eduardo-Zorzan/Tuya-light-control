import Accelerate
import Foundation

/// 4096-point FFT chroma extractor (100 Hz–5 kHz folded into 12 pitch classes, C = 0 ... B = 11)
/// running every 8 hops, paired with Krumhansl–Schmuckler major/minor key-mode estimation over ~12 s.
final class ChromaExtractor {
    static let windowSize = 4096
    static let bins = windowSize / 2
    static let hopStride = 8
    static let minFrequency = 100.0
    static let maxFrequency = 5000.0

    private let log2Size = vDSP_Length(12)
    private let setup: FFTSetup
    private let window: UnsafeMutablePointer<Float>
    private let windowed: UnsafeMutablePointer<Float>
    private let realPart: UnsafeMutablePointer<Float>
    private let imagPart: UnsafeMutablePointer<Float>
    private let magnitudes: UnsafeMutablePointer<Float>
    private let binToPitchClass: [Int]
    private let pitchClassBinCounts: [Double]

    let sampleRate: Double
    private var ring = [Float](repeating: 0, count: ChromaExtractor.windowSize)
    private var hopsSinceCompute = 0

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        guard let setup = vDSP_create_fftsetup(log2Size, FFTRadix(kFFTRadix2)) else {
            preconditionFailure("vDSP could not create a 4096-point FFT setup")
        }
        self.setup = setup
        window = .allocate(capacity: Self.windowSize)
        vDSP_hann_window(window, vDSP_Length(Self.windowSize), Int32(vDSP_HANN_NORM))
        windowed = .allocate(capacity: Self.windowSize)
        realPart = .allocate(capacity: Self.bins)
        imagPart = .allocate(capacity: Self.bins)
        magnitudes = .allocate(capacity: Self.bins)
        windowed.initialize(repeating: 0, count: Self.windowSize)
        realPart.initialize(repeating: 0, count: Self.bins)
        imagPart.initialize(repeating: 0, count: Self.bins)
        magnitudes.initialize(repeating: 0, count: Self.bins)

        let binHz = sampleRate / Double(Self.windowSize)
        var mapping = [Int](repeating: -1, count: Self.bins)
        var counts = [Double](repeating: 0, count: 12)
        for k in 1..<Self.bins {
            let freq = Double(k) * binHz
            guard freq >= Self.minFrequency && freq <= Self.maxFrequency else { continue }
            // MIDI note: A4 = 440 Hz = 69; C = 0 mod 12
            let midi = 69.0 + 12.0 * log2(freq / 440.0)
            let pc = ((Int(midi.rounded()) % 12) + 12) % 12
            mapping[k] = pc
            counts[pc] += 1
        }
        self.binToPitchClass = mapping
        self.pitchClassBinCounts = counts.map { max(1, $0) }
    }

    deinit {
        vDSP_destroy_fftsetup(setup)
        window.deallocate()
        windowed.deallocate()
        realPart.deallocate()
        imagPart.deallocate()
        magnitudes.deallocate()
    }

    /// Appends one hop (512 samples). Every `hopStride` (8) hops, computes and returns a 12-element chroma vector.
    func push(hop: ArraySlice<Float>) -> [Double]? {
        let count = hop.count
        if count >= Self.windowSize {
            ring = Array(hop.suffix(Self.windowSize))
        } else {
            ring.removeFirst(count)
            ring.append(contentsOf: hop)
        }
        hopsSinceCompute += 1
        guard hopsSinceCompute >= Self.hopStride else { return nil }
        hopsSinceCompute = 0
        return computeChroma()
    }

    private func computeChroma() -> [Double] {
        ring.withUnsafeBufferPointer { src in
            vDSP_vmul(src.baseAddress!, 1, window, 1, windowed, 1, vDSP_Length(Self.windowSize))
        }
        var split = DSPSplitComplex(realp: realPart, imagp: imagPart)
        windowed.withMemoryRebound(to: DSPComplex.self, capacity: Self.bins) {
            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(Self.bins))
        }
        vDSP_fft_zrip(setup, &split, 1, log2Size, FFTDirection(kFFTDirection_Forward))
        vDSP_zvabs(&split, 1, magnitudes, 1, vDSP_Length(Self.bins))

        var chroma = [Double](repeating: 0, count: 12)
        for k in 1..<Self.bins {
            let pc = binToPitchClass[k]
            guard pc >= 0 else { continue }
            let m = Double(magnitudes[k])
            chroma[pc] += m * m
        }
        for i in 0..<12 { chroma[i] /= pitchClassBinCounts[i] }
        let sum = chroma.reduce(0, +)
        if sum > 1e-12 {
            for i in 0..<12 { chroma[i] /= sum }
        }
        return chroma
    }
}

/// Krumhansl–Schmuckler major/minor mode estimator accumulated over ~12 seconds of chroma frames.
struct KeyMode {
    static let accumulationSeconds = 12.0

    // Krumhansl–Schmuckler key profiles (C = index 0)
    static let majorProfile: [Double] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    static let minorProfile: [Double] = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]

    struct Reading: Equatable, Sendable {
        /// Positive = major, negative = minor, in -1...1.
        var modeScore: Double
        /// 0 (no tonal clarity, e.g. noise) to 1 (clear tonal key).
        var confidence: Double
    }

    private let alpha: Double
    private var accumulated = [Double](repeating: 0, count: 12)
    private var hasData = false

    /// `framesPerSecond` is the rate at which chroma frames arrive (~10.8 Hz at 44.1 kHz / 8 hops).
    init(framesPerSecond: Double) {
        self.alpha = 1.0 - exp(-1.0 / max(1.0, Self.accumulationSeconds * framesPerSecond))
    }

    mutating func update(chroma: [Double]) -> Reading {
        guard chroma.count == 12 else { return Reading(modeScore: 0, confidence: 0) }
        if !hasData {
            accumulated = chroma
            hasData = true
        } else {
            for i in 0..<12 {
                accumulated[i] += alpha * (chroma[i] - accumulated[i])
            }
        }
        return Self.evaluate(chroma: accumulated)
    }

    mutating func reset() {
        accumulated = [Double](repeating: 0, count: 12)
        hasData = false
    }

    static func evaluate(chroma: [Double]) -> Reading {
        let mean = chroma.reduce(0, +) / 12.0
        guard mean > 1e-12 else { return Reading(modeScore: 0, confidence: 0) }
        let variance = chroma.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / 12.0
        let std = sqrt(variance)
        // Contrast factor: flat noise has very low std/mean, tonal chords have high std/mean
        let contrast = min(1.0, (std / mean) / 0.6)
        guard std > 1e-12 else { return Reading(modeScore: 0, confidence: 0) }

        var bestMajor = -1.0
        var bestMinor = -1.0
        for root in 0..<12 {
            let rMaj = pearson(chroma, rotated: majorProfile, by: root)
            let rMin = pearson(chroma, rotated: minorProfile, by: root)
            if rMaj > bestMajor { bestMajor = rMaj }
            if rMin > bestMinor { bestMinor = rMin }
        }

        let rawScore = bestMajor - bestMinor
        let modeScore = min(1.0, max(-1.0, rawScore * 2.5))
        let bestCorr = max(0.0, max(bestMajor, bestMinor))
        let confidence = min(1.0, max(0.0, bestCorr * contrast))
        return Reading(modeScore: modeScore, confidence: confidence)
    }

    private static func pearson(_ x: [Double], rotated profile: [Double], by root: Int) -> Double {
        let meanX = x.reduce(0, +) / 12.0
        let meanY = profile.reduce(0, +) / 12.0
        var num = 0.0
        var denX = 0.0
        var denY = 0.0
        for i in 0..<12 {
            let dx = x[(i + root) % 12] - meanX
            let dy = profile[i] - meanY
            num += dx * dy
            denX += dx * dx
            denY += dy * dy
        }
        let den = sqrt(denX * denY)
        return den > 1e-12 ? num / den : 0.0
    }
}

import Foundation

/// Per-hop spectral features derived from `SpectralFlux`'s shared 1024-point FFT magnitudes:
/// spectral centroid (Hz), 1 s mean bass (< 150 Hz) / mid (150 Hz–2 kHz) / high (> 4 kHz) energy in dB,
/// and onset density (onset peaks per second over the last 4 s).
struct SpectralFeatures {
    static let floorDB = -100.0
    static let bandMeanSeconds = 1.0
    static let onsetWindowSeconds = 4.0
    /// Minimum local-peak prominence above recent mean flux to count as an onset peak.
    static let onsetPeakMultiplier: Float = 1.5
    static let onsetPeakMinFlux: Float = 1.0

    struct Reading: Equatable, Sendable {
        var centroidHz: Double
        var bassDB: Double
        var midDB: Double
        var highDB: Double
        var onsetDensity: Double
    }

    let sampleRate: Double
    let hopsPerSecond: Double
    private let binHz: Double
    private let bassEndBin: Int
    private let midEndBin: Int
    private let highStartBin: Int

    private let bandAlpha: Double
    private var bassMean: Double = 0
    private var midMean: Double = 0
    private var highMean: Double = 0
    private var centroidMean: Double = 1000
    private var initialized = false

    // Onset peak tracking over last 4 s
    private let onsetWindowHops: Int
    private var onsetRing: [UInt8]
    private var onsetCursor = 0
    private var onsetCount = 0
    private var onsetSum = 0

    // Local flux peak detection (3-point peak + running mean)
    private var prevFlux2: Float = 0
    private var prevFlux1: Float = 0
    private var fluxMean: Float = 0
    private var hopsSinceLastPeak = 0
    private let minPeakGapHops: Int

    init(sampleRate: Double, hopsPerSecond: Double) {
        self.sampleRate = sampleRate
        self.hopsPerSecond = hopsPerSecond
        self.binHz = sampleRate / Double(SpectralFlux.windowSize)
        self.bassEndBin = max(1, Int((150.0 / binHz).rounded(.up)))
        self.midEndBin = max(bassEndBin + 1, Int((2000.0 / binHz).rounded()))
        self.highStartBin = min(SpectralFlux.bins - 1, Int((4000.0 / binHz).rounded()))

        // 1 s exponential moving average
        self.bandAlpha = 1.0 - exp(-1.0 / max(1.0, Self.bandMeanSeconds * hopsPerSecond))

        self.onsetWindowHops = max(1, Int((Self.onsetWindowSeconds * hopsPerSecond).rounded()))
        self.onsetRing = [UInt8](repeating: 0, count: onsetWindowHops)
        // At least ~60 ms between distinct onset peaks
        self.minPeakGapHops = max(1, Int((0.06 * hopsPerSecond).rounded()))
    }

    /// Consumes the shared FFT magnitudes (`SpectralFlux.bins` values) and the hop's spectral flux.
    mutating func update(magnitudes: UnsafeBufferPointer<Float>, flux: Float) -> Reading {
        let bins = min(magnitudes.count, SpectralFlux.bins)
        var weightedFreqSum = 0.0
        var magSum = 0.0
        var bassEnergy = 0.0
        var midEnergy = 0.0
        var highEnergy = 0.0

        for k in 1..<bins {
            let m = Double(magnitudes[k])
            let power = m * m
            let freq = Double(k) * binHz
            weightedFreqSum += freq * m
            magSum += m
            if k < bassEndBin {
                bassEnergy += power
            } else if k < midEndBin {
                midEnergy += power
            }
            if k >= highStartBin {
                highEnergy += power
            }
        }

        // Normalize power by FFT size squared so dB values are comparable across bins
        let norm = Double(SpectralFlux.windowSize * SpectralFlux.windowSize)
        let bassP = bassEnergy / norm
        let midP = midEnergy / norm
        let highP = highEnergy / norm
        let centroid = magSum > 1e-9 ? weightedFreqSum / magSum : 0.0

        if !initialized {
            bassMean = bassP
            midMean = midP
            highMean = highP
            centroidMean = centroid
            initialized = true
        } else {
            bassMean += bandAlpha * (bassP - bassMean)
            midMean += bandAlpha * (midP - midMean)
            highMean += bandAlpha * (highP - highMean)
            centroidMean += bandAlpha * (centroid - centroidMean)
        }

        // Detect onset peak at prevFlux1
        hopsSinceLastPeak += 1
        let isPeak: UInt8
        let threshold = max(Self.onsetPeakMinFlux, fluxMean * Self.onsetPeakMultiplier)
        if prevFlux1 > prevFlux2 && prevFlux1 >= flux && prevFlux1 > threshold && hopsSinceLastPeak >= minPeakGapHops {
            isPeak = 1
            hopsSinceLastPeak = 0
        } else {
            isPeak = 0
        }
        fluxMean += Float(bandAlpha) * (flux - fluxMean)
        prevFlux2 = prevFlux1
        prevFlux1 = flux

        onsetSum -= Int(onsetRing[onsetCursor])
        onsetRing[onsetCursor] = isPeak
        onsetSum += Int(isPeak)
        onsetCursor = (onsetCursor + 1) % onsetWindowHops
        onsetCount = min(onsetCount + 1, onsetWindowHops)

        let windowSec = max(0.5, Double(onsetCount) / hopsPerSecond)
        let density = Double(onsetSum) / windowSec

        return Reading(
            centroidHz: centroidMean,
            bassDB: Self.powerToDB(bassMean),
            midDB: Self.powerToDB(midMean),
            highDB: Self.powerToDB(highMean),
            onsetDensity: density)
    }

    private static func powerToDB(_ power: Double) -> Double {
        guard power > 1e-12 else { return floorDB }
        return max(floorDB, 10.0 * log10(power))
    }
}

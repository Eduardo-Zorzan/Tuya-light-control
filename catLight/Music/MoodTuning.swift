import Foundation

/// Central table of tunable constants for Phase A mood estimation, energy events, and smoothing.
enum MoodTuning {
    /// Fixed normalization ranges and linear weights for `FeatureMood` (design D2).
    enum featureWeights {
        /// Absolute energy (dBFS) range mapped to -1...1.
        static let energyDBRange: ClosedRange<Double> = -36.0...(-8.0)
        /// Onset density (peaks/s) range mapped to -1...1.
        static let onsetDensityRange: ClosedRange<Double> = 0.5...7.0
        /// Tempo (BPM) range mapped to -1...1.
        static let tempoBPMRange: ClosedRange<Double> = 70.0...155.0
        /// Bass band energy (dB) range mapped to -1...1.
        static let bassDBRange: ClosedRange<Double> = -45.0...(-5.0)
        /// Spectral centroid (Hz) range mapped to -1...1.
        static let centroidHzRange: ClosedRange<Double> = 500.0...4500.0

        // Arousal weights (sum ≈ 1.0)
        static let arousalEnergy = 0.35
        static let arousalOnsetDensity = 0.25
        static let arousalTempo = 0.20
        static let arousalBass = 0.10
        static let arousalCentroid = 0.10

        // Valence weights
        static let valenceMode = 0.55
        static let valenceCentroid = 0.35
        static let valenceTempo = 0.10
    }

    /// Thresholds for `EnergyTracker` (design D5).
    enum energy {
        /// Minimum upward slope (dB/s) of 1 s mean level to count as a build.
        static let buildMinSlopeDBPerSec = 0.75
        /// Window over which the build slope is fitted (seconds).
        static let buildMinSeconds = 4.0
        static let buildMaxSeconds = 8.0
        /// Minimum high-band rise (dB) over the build window.
        static let buildMinHighRiseDB = 1.0

        /// Short-term (0.5 s) level rise above previous 4 s mean to trigger a drop (dB).
        static let dropLevelRiseDB = 4.0
        /// Short-term bass rise above previous 4 s bass mean to trigger a drop (dB).
        static let dropBassRiseDB = 6.0
        /// Cooldown after a drop before another drop can fire (seconds).
        static let dropCooldownSeconds = 8.0

        /// 4 s mean drop below previous 16 s mean to enter a breakdown (dB).
        static let breakdownDropDB = 6.0
        /// How long the 4 s mean must stay low to confirm a breakdown (seconds).
        static let breakdownHoldSeconds = 4.0
        /// Breakdown ends when 4 s mean is back within this many dB of the baseline.
        static let breakdownExitDB = 3.0
    }

    /// Smoothing parameters for `MoodSmoother` (design D3).
    enum smoothing {
        /// Median window duration (seconds) to reject fills shorter than 3 s.
        static let medianSeconds = 3.0
        /// EMA time constant (seconds): ~63% in 4 s, >90% in 10 s.
        static let emaTauSeconds = 4.0
        /// Mood update rate (Hz).
        static let updateRateHz = 2.0
    }
}

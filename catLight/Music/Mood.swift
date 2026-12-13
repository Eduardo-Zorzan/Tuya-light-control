import Foundation

/// Continuous mood estimate: arousal (calm to energetic) and valence (dark to bright), each in -1...1.
struct Mood: Equatable, Codable, Sendable {
    var arousal: Double
    var valence: Double

    init(arousal: Double, valence: Double) {
        self.arousal = min(1.0, max(-1.0, arousal))
        self.valence = min(1.0, max(-1.0, valence))
    }

    static let calmBright = Mood(arousal: -0.7, valence: 0.7)
    static let energeticBright = Mood(arousal: 0.8, valence: 0.8)
    static let calmDark = Mood(arousal: -0.7, valence: -0.6)
    static let energeticDark = Mood(arousal: 0.8, valence: -0.7)
}

/// Phase A audio features captured at one mood-estimation tick (2 Hz).
struct MoodFeatureSnapshot: Equatable, Codable, Sendable {
    var absoluteDB: Double
    var onsetDensity: Double
    var tempoBPM: Double?
    var bassDB: Double
    var midDB: Double
    var highDB: Double
    var centroidHz: Double
    var modeScore: Double
    var modeConfidence: Double
}

/// Interchangeable mood estimator (Phase A `FeatureMood`, Phase B `ModelMood`).
protocol MoodSource: Sendable {
    func estimate(from snapshot: MoodFeatureSnapshot) -> Mood?
}

/// Phase A formula-based mood estimator using fixed normalization ranges and `MoodTuning.featureWeights`.
struct FeatureMood: MoodSource, Sendable {
    func estimate(from snapshot: MoodFeatureSnapshot) -> Mood? {
        let w = MoodTuning.featureWeights.self
        let fEnergy = Self.normalize(snapshot.absoluteDB, range: w.energyDBRange)
        let fOnset = Self.normalize(snapshot.onsetDensity, range: w.onsetDensityRange)
        let fTempo = snapshot.tempoBPM.map { Self.normalize($0, range: w.tempoBPMRange) } ?? 0.0
        let fBass = Self.normalize(snapshot.bassDB, range: w.bassDBRange)
        let fCentroid = Self.normalize(snapshot.centroidHz, range: w.centroidHzRange)
        let fMode = min(1.0, max(-1.0, snapshot.modeScore * snapshot.modeConfidence))

        let arousal =
            w.arousalEnergy * fEnergy
            + w.arousalOnsetDensity * fOnset
            + w.arousalTempo * fTempo
            + w.arousalBass * fBass
            + w.arousalCentroid * fCentroid

        let valence =
            w.valenceMode * fMode
            + w.valenceCentroid * fCentroid
            + w.valenceTempo * fTempo

        return Mood(arousal: arousal, valence: valence)
    }

    /// Maps `value` linearly from `range` to `-1...1`, clamped.
    static func normalize(_ value: Double, range: ClosedRange<Double>) -> Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        let t = (value - range.lowerBound) / span
        return min(1.0, max(-1.0, t * 2.0 - 1.0))
    }
}

/// Smooths raw 2 Hz mood readings: a median filter rejects fills shorter than 3 s, followed by an EMA
/// that moves >90% of the way to a lasting change within 10 s. Drops reset the smoother immediately.
struct MoodSmoother: Sendable {
    private let medianCapacity: Int
    private let emaAlpha: Double
    private var arousalWindow: [Double] = []
    private var valenceWindow: [Double] = []
    private(set) var current: Mood?

    /// `rateHz` is the mood update rate (default 2 Hz).
    init(
        rateHz: Double = MoodTuning.smoothing.updateRateHz,
        medianSeconds: Double = MoodTuning.smoothing.medianSeconds,
        emaTauSeconds: Double = MoodTuning.smoothing.emaTauSeconds
    ) {
        // Odd window of at least 9 samples at 2 Hz (~4.5 s) guarantees any <= 2 s fill (<= 4 samples)
        // is strictly a minority and produces zero shift in the median.
        let baseCount = max(5, Int((medianSeconds * rateHz).rounded()))
        let needed = max(baseCount, Int((4.5 * rateHz).rounded()))
        self.medianCapacity = needed.isMultiple(of: 2) ? needed + 1 : needed
        // Effective EMA tau slightly faster than raw 4 s to account for the ~2 s median delay so a
        // lasting step still reaches >90% within 10 s.
        let effectiveTau = max(0.5, emaTauSeconds * 0.78)
        self.emaAlpha = 1.0 - exp(-1.0 / (effectiveTau * rateHz))
    }

    mutating func update(with raw: Mood) -> Mood {
        arousalWindow.append(raw.arousal)
        valenceWindow.append(raw.valence)
        if arousalWindow.count > medianCapacity {
            arousalWindow.removeFirst()
            valenceWindow.removeFirst()
        }

        let medA = Self.median(arousalWindow)
        let medV = Self.median(valenceWindow)

        guard let prev = current else {
            let initial = Mood(arousal: medA, valence: medV)
            current = initial
            return initial
        }

        let next = Mood(
            arousal: prev.arousal + emaAlpha * (medA - prev.arousal),
            valence: prev.valence + emaAlpha * (medV - prev.valence))
        current = next
        return next
    }

    /// Resets the smoother immediately toward `raw` (used on drops).
    mutating func reset(to raw: Mood) {
        arousalWindow = [Double](repeating: raw.arousal, count: medianCapacity)
        valenceWindow = [Double](repeating: raw.valence, count: medianCapacity)
        current = raw
    }

    mutating func clear() {
        arousalWindow.removeAll()
        valenceWindow.removeAll()
        current = nil
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2.0 : sorted[mid]
    }
}

import Foundation

/// Tempo and beat-phase estimation from the onset envelope.
///
/// Tempo: autocorrelation of the last 8 s of onsets. Among the local peaks, the lag is picked by correlation times
/// a log-normal prior centred on 110 BPM (this chooses between a beat and its double or half), refined to a
/// fraction of a frame, folded into 70–160 BPM and smoothed with the median of the last five estimates.
///
/// Phase: a comb search over the last 4 s picks the beat grid that collects the most onset energy. The grid is
/// anchored on the latest beat, so `nextBeat(after:)` predicts the following beats.
///
/// Times are frame indices divided by `framesPerSecond`; frame `k` covers the window centred on sample `k × hop`.
struct BeatTracker {
    static let searchBPM = 40.0...200.0
    static let foldBPM = 70.0...160.0
    static let priorCentreBPM = 110.0
    /// Width of the log-normal prior, in natural-log units (about ±0.8 octave at one sigma).
    static let priorSigma = 0.8
    /// Smallest normalized autocorrelation peak that counts as a steady beat.
    static let minimumCorrelation = 0.2
    static let analysisSeconds = 8.0
    /// Time constant of the recency weighting applied to the onsets before correlating them.
    static let recencySeconds = 3.0
    static let phaseSeconds = 4.0
    static let updateSeconds = 0.5
    static let medianCount = 5
    static let minimumSeconds = 4.0

    let framesPerSecond: Double
    private let capacity: Int
    private var onsets: [Float]
    private var count = 0
    private var framesSinceUpdate = 0
    private var estimates: [Double] = []
    private var anchor: Double?
    private(set) var tempoBPM: Double?

    init(framesPerSecond: Double) {
        self.framesPerSecond = framesPerSecond
        capacity = Int((Self.analysisSeconds * framesPerSecond).rounded(.up)) + 1
        onsets = [Float](repeating: 0, count: capacity)
    }

    /// Appends the onset strength of the next frame and refreshes the estimates twice a second.
    mutating func add(onset: Float) {
        onsets[count % capacity] = onset
        count += 1
        framesSinceUpdate += 1
        guard framesSinceUpdate >= Int((Self.updateSeconds * framesPerSecond).rounded()),
            Double(count) >= Self.minimumSeconds * framesPerSecond
        else { return }
        framesSinceUpdate = 0
        update()
    }

    /// Forgets the tempo, for example during silence. The next song is detected from scratch.
    mutating func clear() {
        estimates = []
        tempoBPM = nil
        anchor = nil
        framesSinceUpdate = 0
    }

    /// Time of the first beat after `time`, on the same timeline as the frames.
    func nextBeat(after time: TimeInterval) -> TimeInterval? {
        guard let anchor, let tempoBPM else { return nil }
        let period = framesPerBeat(tempoBPM)
        let frame = time * framesPerSecond
        let steps = ((frame - anchor) / period).rounded(.down) + 1
        return (anchor + steps * period) / framesPerSecond
    }

    // MARK: Estimation

    private func framesPerBeat(_ bpm: Double) -> Double { 60 * framesPerSecond / bpm }

    private mutating func update() {
        let length = min(count, capacity)
        let window = recentOnsets(length)
        guard let bpm = estimateTempo(window) else { return }
        estimates.append(bpm)
        if estimates.count > Self.medianCount { estimates.removeFirst() }
        let smoothed = median(estimates)
        tempoBPM = smoothed
        updatePhase(window: window, bpm: smoothed)
    }

    /// The last `length` onsets, oldest first.
    private func recentOnsets(_ length: Int) -> [Float] {
        (count - length..<count).map { onsets[$0 % capacity] }
    }

    private func estimateTempo(_ window: [Float]) -> Double? {
        let n = window.count
        guard n > 0 else { return nil }
        let mean = window.reduce(0, +) / Float(n)
        // Newer onsets weigh more, so a tempo change takes over within a few seconds instead of after 8.
        let decay = exp(-1 / (Self.recencySeconds * framesPerSecond))
        var weight = 1.0
        var x = [Double](repeating: 0, count: n)
        for i in stride(from: n - 1, through: 0, by: -1) {
            x[i] = Double(window[i] - mean) * weight
            weight *= decay
        }
        let energy = x.reduce(0) { $0 + $1 * $1 }
        guard energy > 0 else { return nil }

        let minLag = Int((60 * framesPerSecond / Self.searchBPM.upperBound).rounded(.down))
        let maxLag = Int((60 * framesPerSecond / Self.searchBPM.lowerBound).rounded(.up))
        guard minLag >= 2, maxLag + 2 < n else { return nil }
        var correlation = [Double](repeating: 0, count: maxLag + 2)
        for lag in (minLag - 1)...(maxLag + 1) {
            var sum = 0.0
            for i in 0..<(n - lag) { sum += x[i] * x[i + lag] }
            correlation[lag] = sum / energy
        }

        var best: (lag: Int, score: Double)?
        for lag in minLag...maxLag {
            let rho = correlation[lag]
            guard rho >= correlation[lag - 1], rho >= correlation[lag + 1] else { continue }
            let score = rho * Self.prior(bpm: 60 * framesPerSecond / Double(lag))
            if best == nil || score > best!.score { best = (lag, score) }
        }
        guard let best, correlation[best.lag] >= Self.minimumCorrelation else { return nil }

        let a = correlation[best.lag - 1]
        let b = correlation[best.lag]
        let c = correlation[best.lag + 1]
        let curvature = a - 2 * b + c
        let offset = curvature != 0 ? 0.5 * (a - c) / curvature : 0
        var bpm = 60 * framesPerSecond / (Double(best.lag) + offset)
        while bpm < Self.foldBPM.lowerBound { bpm *= 2 }
        while bpm > Self.foldBPM.upperBound { bpm /= 2 }
        return bpm
    }

    static func prior(bpm: Double) -> Double {
        let z = log(bpm / priorCentreBPM) / priorSigma
        return exp(-0.5 * z * z)
    }

    /// Chooses the beat grid (period from `bpm`) with the most onset energy in the last 4 s.
    private mutating func updatePhase(window: [Float], bpm: Double) {
        let period = framesPerBeat(bpm)
        let length = min(window.count, Int((Self.phaseSeconds * framesPerSecond).rounded()))
        guard length > 0 else { return }
        let segment = Array(window.suffix(length))
        let step = 0.25
        var bestPhase = 0.0
        var bestScore = -Double.infinity
        var phase = 0.0
        while phase < period {
            var score = 0.0
            var position = phase
            while position < Double(length) {
                score += Double(segment[min(length - 1, Int(position.rounded()))])
                position += period
            }
            if score > bestScore {
                bestScore = score
                bestPhase = phase
            }
            phase += step
        }
        let beats = ((Double(length) - 1 - bestPhase) / period).rounded(.down)
        let firstFrame = Double(count - length)
        anchor = firstFrame + bestPhase + beats * period
    }

    private func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}

import Foundation

/// High-level energy event detected from absolute loudness and frequency bands (design D5).
enum EnergyEvent: Equatable, Sendable {
    case none
    /// Rising energy trend over 4–8 s; `progress` is in 0...1.
    case build(progress: Double)
    /// Sudden energy + bass rise (with 8 s cooldown).
    case drop
    /// Sustained drop of 6+ dB below recent baseline for 4+ s.
    case breakdown
}

/// Tracks absolute dBFS, bass, and high-band energy to detect builds, drops, and breakdowns.
struct EnergyTracker {
    static let floorDB = -120.0

    let hopsPerSecond: Double
    private let sampleInterval: Double  // 0.25 s buckets (4 Hz)
    private let hopsPerBucket: Int
    private var bucketHopCount = 0
    private var bucketLevelSum = 0.0
    private var bucketBassSum = 0.0
    private var bucketHighSum = 0.0

    // History at 4 Hz (up to 24 s = 96 buckets)
    private let maxBuckets = 96
    private var levelHistory: [Double] = []
    private var bassHistory: [Double] = []
    private var highHistory: [Double] = []

    private var currentTime: TimeInterval = 0
    private var lastDropTime: TimeInterval = -100
    private var breakdownLowSeconds: Double = 0
    private var inBreakdown = false
    private var breakdownBaselineDB: Double = -20.0
    private(set) var currentEvent: EnergyEvent = .none
    private(set) var absoluteDB: Double = floorDB

    init(hopsPerSecond: Double) {
        self.hopsPerSecond = hopsPerSecond
        self.sampleInterval = 0.25
        self.hopsPerBucket = max(1, Int((sampleInterval * hopsPerSecond).rounded()))
    }

    /// Consumes one hop's linear RMS, bass energy (dB), and high-band energy (dB).
    mutating func update(rms: Float, bassDB: Double, highDB: Double) -> EnergyEvent {
        let db = rms > 1e-6 ? max(Self.floorDB, 20.0 * log10(Double(rms))) : Self.floorDB
        absoluteDB = db
        bucketLevelSum += db
        bucketBassSum += bassDB
        bucketHighSum += highDB
        bucketHopCount += 1

        guard bucketHopCount >= hopsPerBucket else {
            // Drop is a one-shot pulse on the bucket where it fires; otherwise return current state
            if currentEvent == .drop { currentEvent = .none }
            return currentEvent
        }

        let n = Double(bucketHopCount)
        let avgLevel = bucketLevelSum / n
        let avgBass = bucketBassSum / n
        let avgHigh = bucketHighSum / n
        bucketLevelSum = 0
        bucketBassSum = 0
        bucketHighSum = 0
        bucketHopCount = 0
        currentTime += sampleInterval

        levelHistory.append(avgLevel)
        bassHistory.append(avgBass)
        highHistory.append(avgHigh)
        if levelHistory.count > maxBuckets {
            levelHistory.removeFirst()
            bassHistory.removeFirst()
            highHistory.removeFirst()
        }

        currentEvent = evaluate()
        return currentEvent
    }

    private mutating func evaluate() -> EnergyEvent {
        let count = levelHistory.count
        // 1. Drop check: 0.5 s (2 buckets) vs previous 4 s (16 buckets)
        if count >= 18 && (currentTime - lastDropTime) >= MoodTuning.energy.dropCooldownSeconds {
            let shortLevel = mean(levelHistory, suffix: 2)
            let prevLevel = mean(levelHistory, range: (count - 18)..<(count - 2))
            let shortBass = mean(bassHistory, suffix: 2)
            let prevBass = mean(bassHistory, range: (count - 18)..<(count - 2))

            if (shortLevel - prevLevel) >= MoodTuning.energy.dropLevelRiseDB
                && (shortBass - prevBass) >= MoodTuning.energy.dropBassRiseDB
            {
                lastDropTime = currentTime
                inBreakdown = false
                breakdownLowSeconds = 0
                return .drop
            }
        }

        // 2. Breakdown check: 1 s mean (4 buckets) >= 6 dB below previous 16 s mean (64 buckets), held for 4 s
        if count >= 20 {
            let recent1s = mean(levelHistory, suffix: 4)
            if inBreakdown {
                if recent1s >= breakdownBaselineDB - MoodTuning.energy.breakdownExitDB {
                    inBreakdown = false
                    breakdownLowSeconds = 0
                } else {
                    return .breakdown
                }
            } else {
                let prevEnd = max(4, count - Int(breakdownLowSeconds / sampleInterval) - 4)
                let prevStart = max(0, prevEnd - 64)
                let baseline = mean(levelHistory, range: prevStart..<prevEnd)
                if (baseline - recent1s) >= MoodTuning.energy.breakdownDropDB {
                    breakdownLowSeconds += sampleInterval
                    if breakdownLowSeconds >= MoodTuning.energy.breakdownHoldSeconds {
                        inBreakdown = true
                        breakdownBaselineDB = baseline
                        return .breakdown
                    }
                } else {
                    breakdownLowSeconds = 0
                }
            }
        }

        // 3. Build check: 1 s mean level rising >= 0.75 dB/s over last 4-8 s, with high-band rising
        let minBuckets = Int(MoodTuning.energy.buildMinSeconds / sampleInterval)  // 16
        let maxWinBuckets = Int(MoodTuning.energy.buildMaxSeconds / sampleInterval)  // 32
        if count >= minBuckets {
            let win = min(count, maxWinBuckets)
            let startIdx = count - win
            // Compute linear regression slope of level over [startIdx..<count]
            let slope = linearSlope(levelHistory, from: startIdx, count: win) / sampleInterval
            let highStart = mean(highHistory, range: startIdx..<min(count, startIdx + 4))
            let highEnd = mean(highHistory, suffix: 4)
            let highRise = highEnd - highStart

            if slope >= MoodTuning.energy.buildMinSlopeDBPerSec && highRise >= MoodTuning.energy.buildMinHighRiseDB {
                let totalRise = slope * (Double(win) * sampleInterval)
                let progress = min(1.0, max(0.0, (totalRise - 2.0) / 6.0))
                return .build(progress: progress)
            }
        }

        return .none
    }

    private func mean(_ arr: [Double], suffix k: Int) -> Double {
        let start = max(0, arr.count - k)
        return mean(arr, range: start..<arr.count)
    }

    private func mean(_ arr: [Double], range: Range<Int>) -> Double {
        guard !range.isEmpty else { return Self.floorDB }
        var sum = 0.0
        for i in range { sum += arr[i] }
        return sum / Double(range.count)
    }

    /// Least-squares slope (change per bucket index) over `arr[from..<(from+count)]`.
    private func linearSlope(_ arr: [Double], from start: Int, count n: Int) -> Double {
        guard n >= 2 else { return 0 }
        let dn = Double(n)
        let meanX = (dn - 1.0) / 2.0
        var sumY = 0.0
        for i in 0..<n { sumY += arr[start + i] }
        let meanY = sumY / dn
        var num = 0.0
        var den = 0.0
        for i in 0..<n {
            let dx = Double(i) - meanX
            let dy = arr[start + i] - meanY
            num += dx * dy
            den += dx * dx
        }
        return den > 1e-12 ? num / den : 0
    }
}

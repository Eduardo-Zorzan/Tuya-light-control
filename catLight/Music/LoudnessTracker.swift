import Foundation

/// Level of the music, per hop: RMS in dBFS with a fast attack and a 1 s release, normalized against the last
/// 10 s so that quiet and loud masters both use the full range. Also detects silence (below −60 dBFS for 2 s).
struct LoudnessTracker {
    static let silenceThresholdDB = -60.0
    static let silenceHoldSeconds = 2.0
    static let rangeHistorySeconds = 10.0
    /// The normalization range never shrinks below this, so steady sound does not amplify its own noise.
    static let minimumSpanDB = 6.0
    static let floorDB = -120.0

    struct Reading: Equatable, Sendable {
        /// 0 (quietest of the last 10 s) to 1 (loudest); 0.5 when the level is steady.
        var loudness: Double
        var isSilent: Bool
    }

    private let releaseCoefficient: Double
    private let attackCoefficient = 0.5
    private let silentHops: Int
    private var history: [Double]
    private var filled = 0
    private var cursor = 0
    private var envelope = floorDB
    private var quietHops = 0

    init(hopsPerSecond: Double) {
        releaseCoefficient = exp(-1 / hopsPerSecond)
        silentHops = Int((Self.silenceHoldSeconds * hopsPerSecond).rounded(.up))
        history = [Double](repeating: Self.floorDB, count: max(1, Int((Self.rangeHistorySeconds * hopsPerSecond).rounded())))
    }

    /// Consumes the RMS of one hop (linear, full scale = 1).
    mutating func update(rms: Float) -> Reading {
        let level = max(Self.floorDB, 20 * log10(Double(rms)))
        if level > envelope {
            envelope += attackCoefficient * (level - envelope)
        } else {
            envelope = releaseCoefficient * envelope + (1 - releaseCoefficient) * level
        }
        history[cursor] = envelope
        cursor = (cursor + 1) % history.count
        filled = min(filled + 1, history.count)

        quietHops = level < Self.silenceThresholdDB ? quietHops + 1 : 0
        return Reading(loudness: normalized(envelope), isSilent: quietHops >= silentHops)
    }

    private func normalized(_ value: Double) -> Double {
        var low = Double.infinity
        var high = -Double.infinity
        for i in 0..<filled {
            low = min(low, history[i])
            high = max(high, history[i])
        }
        let span = max(high - low, Self.minimumSpanDB)
        let middle = (high + low) / 2
        return min(1, max(0, 0.5 + (value - middle) / span))
    }
}

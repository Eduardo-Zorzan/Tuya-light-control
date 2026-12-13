import Foundation

/// Maps a continuous `Mood` (arousal, valence in −1...1) to a hue/saturation palette by blending
/// four quadrant anchors using a weighted circular mean with dominant-anchor fallback (design D4).
struct MoodPalette: Equatable, Sendable {
    enum Anchor: String, CaseIterable, Equatable, Sendable {
        case calmBright
        case energeticBright
        case calmDark
        case energeticDark

        /// Hue range in degrees (may exceed 360 to represent wrapping through 0°, e.g. 345...375).
        var hues: ClosedRange<Double> {
            switch self {
            case .calmBright: 25...55
            case .energeticBright: 280...330
            case .calmDark: 190...240
            case .energeticDark: 345...375
            }
        }

        var saturation: ClosedRange<Double> {
            switch self {
            case .calmBright: 0.50...0.70
            case .energeticBright: 0.90...1.00
            case .calmDark: 0.55...0.75
            case .energeticDark: 0.95...1.00
            }
        }

        var hueCenter: Double {
            ((hues.lowerBound + hues.upperBound) / 2.0).truncatingRemainder(dividingBy: 360.0)
        }

        var hueSpan: Double {
            hues.upperBound - hues.lowerBound
        }

        var minimumHueStep: Double {
            switch self {
            case .calmBright, .calmDark: 8.0
            case .energeticBright, .energeticDark: 15.0
            }
        }
    }

    var hueCenter: Double
    var hueSpan: Double
    var saturation: ClosedRange<Double>
    var minimumHueStep: Double
    var dominantAnchor: Anchor

    var hues: ClosedRange<Double> {
        let half = hueSpan / 2.0
        var low = (hueCenter - half).truncatingRemainder(dividingBy: 360.0)
        if low < 0 { low += 360.0 }
        return low...(low + hueSpan)
    }

    /// Returns the blended palette for a mood point.
    static func palette(for mood: Mood) -> MoodPalette {
        // Clamp transition band to [-0.6, 0.6] so points deep inside a quadrant (like ±0.7, ±0.8)
        // land cleanly inside their anchor's exact range, while the interior blends smoothly.
        let u = min(1.0, max(0.0, (mood.arousal / 0.6 + 1.0) / 2.0))
        let v = min(1.0, max(0.0, (mood.valence / 0.6 + 1.0) / 2.0))

        let weights: [(Anchor, Double)] = [
            (.calmBright, (1.0 - u) * v),
            (.energeticBright, u * v),
            (.calmDark, (1.0 - u) * (1.0 - v)),
            (.energeticDark, u * (1.0 - v)),
        ]
        return blend(weights: weights)
    }

    /// Blends anchor palettes using weighted circular mean of hue centers.
    /// Falls back to the dominant anchor if the resultant vector length is < 0.3 (opposite anchors cancelling).
    static func blend(weights: [(Anchor, Double)]) -> MoodPalette {
        let total = weights.reduce(0.0) { $0 + max(0.0, $1.1) }
        let dominant = weights.max(by: { $0.1 < $1.1 })?.0 ?? .calmBright
        guard total > 1e-9 else {
            return exact(for: dominant)
        }
        if let maxEntry = weights.max(by: { $0.1 < $1.1 }), maxEntry.1 / total >= 0.9999 {
            return exact(for: maxEntry.0)
        }

        var sinSum = 0.0
        var cosSum = 0.0
        var span = 0.0
        var satLow = 0.0
        var satHigh = 0.0
        var minStep = 0.0

        for (anchor, rawW) in weights {
            let w = max(0.0, rawW) / total
            let rad = anchor.hueCenter * .pi / 180.0
            sinSum += w * sin(rad)
            cosSum += w * cos(rad)
            span += w * anchor.hueSpan
            satLow += w * anchor.saturation.lowerBound
            satHigh += w * anchor.saturation.upperBound
            minStep += w * anchor.minimumHueStep
        }

        let r = hypot(cosSum, sinSum)
        if r < 0.3 {
            return exact(for: dominant)
        }

        var center = atan2(sinSum, cosSum) * 180.0 / .pi
        if center < 0 { center += 360.0 }
        return MoodPalette(
            hueCenter: center,
            hueSpan: span,
            saturation: satLow...satHigh,
            minimumHueStep: minStep,
            dominantAnchor: dominant)
    }

    static func exact(for anchor: Anchor) -> MoodPalette {
        MoodPalette(
            hueCenter: anchor.hueCenter,
            hueSpan: anchor.hueSpan,
            saturation: anchor.saturation,
            minimumHueStep: anchor.minimumHueStep,
            dominantAnchor: anchor)
    }
}

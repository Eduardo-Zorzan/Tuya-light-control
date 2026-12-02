/// One row of the music mode's band table: how the tempo sets the timing and the colors.
///
/// This table is the only place to tune the look (see openspec `music-reactive-lighting`, "Tempo sets change
/// timing" and "Tempo sets the colors").
struct MusicBand: Equatable, Sendable {
    /// Colors last this many beats.
    let beatsPerColor: Int
    /// Part of each color interval spent fading into the next color. 0 means every change is a snap.
    let fadeFraction: Double
    /// Hue range in degrees. An end below the start wraps through 0° (330°–15° is stored as 330...375).
    let hues: ClosedRange<Double>
    /// Saturation range, 0–1.
    let saturation: ClosedRange<Double>
    /// Smallest hue distance between two consecutive colors, in degrees.
    let minimumHueStep: Double

    var hueSpan: Double { hues.upperBound - hues.lowerBound }
}

enum MusicBands {
    /// Tempo thresholds in BPM: below `slowBelow` is band 0, below `mediumBelow` band 1, up to `fastThrough` band 2.
    static let slowBelow = 80.0
    static let mediumBelow = 110.0
    static let fastThrough = 135.0

    /// Slowest to fastest. Slow bands use small hue steps; fast bands use 40% of their hue range.
    static let table: [MusicBand] = [
        MusicBand(beatsPerColor: 4, fadeFraction: 1.0, hues: 15...45, saturation: 0.55...0.70, minimumHueStep: 8),
        MusicBand(beatsPerColor: 2, fadeFraction: 0.7, hues: 330...375, saturation: 0.70...0.85, minimumHueStep: 8),
        MusicBand(beatsPerColor: 1, fadeFraction: 0.3, hues: 220...300, saturation: 0.85...0.95, minimumHueStep: 32),
        MusicBand(beatsPerColor: 1, fadeFraction: 0.0, hues: 120...200, saturation: 0.95...1.0, minimumHueStep: 32),
    ]

    /// Index into `table` for a tempo in BPM.
    static func index(forBPM bpm: Double) -> Int {
        if bpm < slowBelow { return 0 }
        if bpm < mediumBelow { return 1 }
        if bpm <= fastThrough { return 2 }
        return 3
    }
}

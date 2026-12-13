/// One row of the music mode's timing band table: how the tempo sets change timing.
///
/// Colors are now chosen by `MoodPalette` (see openspec `music-reactive-lighting`,
/// "Tempo sets change timing" and "Mood sets the colors").
struct MusicBand: Equatable, Sendable {
    /// Colors last this many beats.
    let beatsPerColor: Int
    /// Part of each color interval spent fading into the next color. 0 means every change is a snap.
    let fadeFraction: Double
}

enum MusicBands {
    /// Tempo thresholds in BPM: below `slowBelow` is band 0, below `mediumBelow` band 1, up to `fastThrough` band 2.
    static let slowBelow = 80.0
    static let mediumBelow = 110.0
    static let fastThrough = 135.0

    /// Slowest to fastest.
    static let table: [MusicBand] = [
        MusicBand(beatsPerColor: 4, fadeFraction: 1.0),
        MusicBand(beatsPerColor: 2, fadeFraction: 0.7),
        MusicBand(beatsPerColor: 1, fadeFraction: 0.3),
        MusicBand(beatsPerColor: 1, fadeFraction: 0.0),
    ]

    /// Index into `table` for a tempo in BPM.
    static func index(forBPM bpm: Double) -> Int {
        if bpm < slowBelow { return 0 }
        if bpm < mediumBelow { return 1 }
        if bpm <= fastThrough { return 2 }
        return 3
    }
}

import Accelerate
import Foundation

/// What the music engine needs to know about the audio at one moment.
struct AnalysisFrame: Equatable, Sendable {
    /// Centre of the analysed window, in seconds since the analyzer started.
    var time: TimeInterval
    /// Tempo in beats per minute, folded into 70–160. `nil` until a steady beat is found.
    var tempoBPM: Double?
    /// Predicted time of the next beat, on the same timeline. `nil` while no tempo is known.
    var nextBeatTime: TimeInterval?
    /// Loudness relative to the last 10 s: 0 (quietest) to 1 (loudest).
    var loudness: Double
    /// True after 2 s below −60 dBFS.
    var isSilent: Bool
    /// Smoothed mood estimate (arousal and valence in −1...1). `nil` until enough audio has been seen.
    var mood: Mood? = nil
    /// Detected energy event (build, drop, breakdown, or none).
    var energyEvent: EnergyEvent = .none
}

/// Turns mono audio into `AnalysisFrame`s, one per hop of 512 samples (about 86 per second at 44.1 kHz).
///
/// Runs on an ordinary task, never on the audio thread. Feed it the samples read from `SampleRingBuffer`.
struct AudioAnalyzer {
    static let hopSize = SpectralFlux.windowSize / 2

    let sampleRate: Double
    private let flux = SpectralFlux()
    private var loudness: LoudnessTracker
    private var beats: BeatTracker
    private var spectralFeatures: SpectralFeatures
    private let chroma: ChromaExtractor
    private var keyMode: KeyMode
    private var energyTracker: EnergyTracker
    private var moodSmoother: MoodSmoother
    private var moodSource: any MoodSource
    private let hopsPerMoodUpdate: Int
    private var hopsSinceMoodUpdate = 0
    private var lastKeyReading = KeyMode.Reading(modeScore: 0, confidence: 0)
    private(set) var lastFeatureSnapshot: MoodFeatureSnapshot?
    private(set) var lastRawMood: Mood?
    private var window = [Float](repeating: 0, count: SpectralFlux.windowSize)
    private var pending: [Float] = []
    private var frameIndex = 0

    init(sampleRate: Double, moodSource: any MoodSource = FeatureMood()) {
        self.sampleRate = sampleRate
        self.moodSource = moodSource
        let framesPerSecond = sampleRate / Double(Self.hopSize)
        loudness = LoudnessTracker(hopsPerSecond: framesPerSecond)
        beats = BeatTracker(framesPerSecond: framesPerSecond)
        spectralFeatures = SpectralFeatures(sampleRate: sampleRate, hopsPerSecond: framesPerSecond)
        chroma = ChromaExtractor(sampleRate: sampleRate)
        keyMode = KeyMode(framesPerSecond: framesPerSecond / Double(ChromaExtractor.hopStride))
        energyTracker = EnergyTracker(hopsPerSecond: framesPerSecond)
        moodSmoother = MoodSmoother(rateHz: MoodTuning.smoothing.updateRateHz)
        hopsPerMoodUpdate = max(1, Int((framesPerSecond / MoodTuning.smoothing.updateRateHz).rounded()))
    }

    /// Swaps the active mood source without interrupting analysis.
    mutating func setMoodSource(_ source: any MoodSource) {
        moodSource = source
    }

    /// Appends samples and returns one frame for each complete hop.
    mutating func feed(_ samples: [Float]) -> [AnalysisFrame] {
        pending.append(contentsOf: samples)
        var frames: [AnalysisFrame] = []
        var consumed = 0
        while pending.count - consumed >= Self.hopSize {
            frames.append(process(pending[consumed..<(consumed + Self.hopSize)]))
            consumed += Self.hopSize
        }
        pending.removeFirst(consumed)
        return frames
    }

    private mutating func process(_ hop: ArraySlice<Float>) -> AnalysisFrame {
        window = Array(window[Self.hopSize...]) + hop
        let onset = window.withUnsafeBufferPointer { flux.flux(of: $0.baseAddress!) }
        let spec = spectralFeatures.update(magnitudes: flux.magnitudes, flux: onset)
        if let chromaVec = chroma.push(hop: hop) {
            lastKeyReading = keyMode.update(chroma: chromaVec)
        }

        var rms: Float = 0
        hop.withUnsafeBufferPointer { vDSP_rmsqv($0.baseAddress!, 1, &rms, vDSP_Length(Self.hopSize)) }

        let time = Double(frameIndex) * Double(Self.hopSize) / sampleRate
        frameIndex += 1
        let level = loudness.update(rms: rms)
        let energyEvent = energyTracker.update(rms: rms, bassDB: spec.bassDB, highDB: spec.highDB)
        beats.add(onset: onset)  // every hop, so the tracker's frame count stays aligned with `time`

        if level.isSilent {
            beats.clear()
            keyMode.reset()
            moodSmoother.clear()
            lastRawMood = nil
        } else {
            hopsSinceMoodUpdate += 1
            if hopsSinceMoodUpdate >= hopsPerMoodUpdate {
                hopsSinceMoodUpdate = 0
                let snapshot = MoodFeatureSnapshot(
                    absoluteDB: energyTracker.absoluteDB,
                    onsetDensity: spec.onsetDensity,
                    tempoBPM: beats.tempoBPM,
                    bassDB: spec.bassDB,
                    midDB: spec.midDB,
                    highDB: spec.highDB,
                    centroidHz: spec.centroidHz,
                    modeScore: lastKeyReading.modeScore,
                    modeConfidence: lastKeyReading.confidence)
                lastFeatureSnapshot = snapshot
                if let raw = moodSource.estimate(from: snapshot) {
                    lastRawMood = raw
                    _ = moodSmoother.update(with: raw)
                }
            }
            if energyEvent == .drop, let raw = lastRawMood {
                moodSmoother.reset(to: raw)
            }
        }

        return AnalysisFrame(
            time: time,
            tempoBPM: beats.tempoBPM,
            nextBeatTime: level.isSilent ? nil : beats.nextBeat(after: time),
            loudness: level.loudness,
            isSilent: level.isSilent,
            mood: level.isSilent ? nil : moodSmoother.current,
            energyEvent: level.isSilent ? .none : energyEvent)
    }
}

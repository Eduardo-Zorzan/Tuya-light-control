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
    private var window = [Float](repeating: 0, count: SpectralFlux.windowSize)
    private var pending: [Float] = []
    private var frameIndex = 0

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        let framesPerSecond = sampleRate / Double(Self.hopSize)
        loudness = LoudnessTracker(hopsPerSecond: framesPerSecond)
        beats = BeatTracker(framesPerSecond: framesPerSecond)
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
        var rms: Float = 0
        hop.withUnsafeBufferPointer { vDSP_rmsqv($0.baseAddress!, 1, &rms, vDSP_Length(Self.hopSize)) }

        let time = Double(frameIndex) * Double(Self.hopSize) / sampleRate
        frameIndex += 1
        let level = loudness.update(rms: rms)
        beats.add(onset: onset)  // every hop, so the tracker's frame count stays aligned with `time`
        if level.isSilent { beats.clear() }
        return AnalysisFrame(
            time: time,
            tempoBPM: beats.tempoBPM,
            nextBeatTime: level.isSilent ? nil : beats.nextBeat(after: time),
            loudness: level.loudness,
            isSilent: level.isSilent)
    }
}

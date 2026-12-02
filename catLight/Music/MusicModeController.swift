import Foundation
import TuyaLocal

/// What the Modo Música card shows.
enum MusicModeStatus: Equatable, Sendable {
    /// Music plays but no tempo is known yet.
    case detecting
    case playing(bpm: Int)
    /// Nothing is playing (or the audio is paused).
    case waiting
    /// macOS did not allow audio capture; the lights are not driven.
    case permissionNeeded
}

/// Where the music comes from. `SystemAudioTap` is the real source; tests use a fake one.
protocol MusicAudioSource: AnyObject {
    var ring: SampleRingBuffer { get }
    var sampleRate: Double { get }
    func start() throws(SystemAudioTap.Failure)
    func stop()
}

extension SystemAudioTap: MusicAudioSource {}

/// Runs the music mode: audio → analysis → engine → one colour per tick, handed to `apply`.
///
/// Two background loops do the work: the analysis reads the ring buffer every 20 ms, and the tick sends the
/// engine's colour at 10 Hz and again at each planned colour change (which is `lead` ahead of the beat). Host
/// time comes from `clock`; analysis times are shifted onto it with a smoothed offset.
@MainActor
final class MusicModeController {
    typealias SourceFactory = (SampleRingBuffer) -> MusicAudioSource

    static let tickSeconds = 0.1
    static let readSeconds = 0.02
    /// Enough for about 0.7 s of audio at 44.1 kHz: the analysis reads every 20 ms.
    static let ringCapacity = 1 << 15
    /// Smoothing for the analysis-to-host clock offset (the capture latency is roughly constant).
    static let offsetSmoothing = 0.05

    private let makeSource: SourceFactory
    private let clock: () -> TimeInterval
    private let apply: (HSV) -> Void
    private let onStatus: (MusicModeStatus) -> Void
    private let seed: () -> UInt64

    private var source: MusicAudioSource?
    private var ring: SampleRingBuffer?
    private var engine: MusicEngine?
    private var offset: TimeInterval?
    private var analysisTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    private var lastStatus: MusicModeStatus?
    /// The last colour handed to `apply`, so unchanged colours are not sent twice.
    private(set) var lastApplied: HSV?

    init(
        makeSource: @escaping SourceFactory,
        clock: @escaping () -> TimeInterval,
        apply: @escaping (HSV) -> Void,
        onStatus: @escaping (MusicModeStatus) -> Void,
        seed: @escaping () -> UInt64 = { UInt64.random(in: .min ... .max) }
    ) {
        self.makeSource = makeSource
        self.clock = clock
        self.apply = apply
        self.onStatus = onStatus
        self.seed = seed
    }

    var isRunning: Bool { source != nil }

    /// Starts capture and the loops. Throws (and leaves nothing running) when capture cannot start.
    func start(baseBrightness: Double, current: HSV) throws(SystemAudioTap.Failure) {
        guard !isRunning else { return }
        let ring = SampleRingBuffer(capacity: Self.ringCapacity)
        let source = makeSource(ring)
        try source.start()
        self.ring = ring
        self.source = source
        engine = MusicEngine(baseBrightness: baseBrightness, start: current, seed: seed())
        offset = nil
        lastApplied = nil
        lastStatus = nil
        startLoops(ring: ring, sampleRate: source.sampleRate)
        publishStatus()
    }

    /// Stops capture and both loops. Returns the last colour that was sent, if any.
    @discardableResult
    func stop() -> HSV? {
        analysisTask?.cancel()
        tickTask?.cancel()
        analysisTask = nil
        tickTask = nil
        source?.stop()
        source = nil
        ring = nil
        engine = nil
        offset = nil
        lastStatus = nil
        let last = lastApplied
        lastApplied = nil
        return last
    }

    /// Re-creates the audio capture (after sleep, or when the default output changes) and keeps the engine state.
    func restartCapture() {
        guard isRunning else { return }
        analysisTask?.cancel()
        source?.stop()
        let ring = SampleRingBuffer(capacity: Self.ringCapacity)
        let source = makeSource(ring)
        do {
            try source.start()
        } catch {
            stop()
            onStatus(error == .permissionDenied ? .permissionNeeded : .waiting)
            return
        }
        self.ring = ring
        self.source = source
        offset = nil
        startAnalysis(ring: ring, sampleRate: source.sampleRate)
    }

    // MARK: Inputs

    /// Frames from the analysis, on the analysis timeline. Shifted onto host time before the engine sees them.
    func receive(_ frames: [AnalysisFrame]) {
        guard engine != nil else { return }
        for frame in frames {
            let sample = clock() - frame.time
            offset = offset.map { $0 + Self.offsetSmoothing * (sample - $0) } ?? sample
            guard let offset else { continue }
            engine?.ingest(
                AnalysisFrame(
                    time: frame.time + offset,
                    tempoBPM: frame.tempoBPM,
                    nextBeatTime: frame.nextBeatTime.map { $0 + offset },
                    loudness: frame.loudness,
                    isSilent: frame.isSilent))
        }
        publishStatus()
    }

    /// How far ahead of each beat the colour is sent (see `MusicEngine.setLead`). Kept until the mode stops.
    func setLead(_ seconds: TimeInterval) {
        engine?.setLead(seconds)
    }

    /// The lead in use right now, or `nil` while the mode is off.
    var lead: TimeInterval? { engine?.lead }

    /// One tick: sends the colour for now (if it changed) and returns when the next tick is due.
    @discardableResult
    func tick() -> TimeInterval? {
        guard var engine else { return nil }
        let now = clock()
        let hsv = engine.step(now: now)
        self.engine = engine
        if hsv != lastApplied {
            lastApplied = hsv
            apply(hsv)
        }
        let regular = now + Self.tickSeconds
        guard let change = engine.nextChangeTime else { return regular }
        return min(regular, max(now, change - engine.lead))
    }

    // MARK: Loops

    private func startLoops(ring: SampleRingBuffer, sampleRate: Double) {
        startAnalysis(ring: ring, sampleRate: sampleRate)
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let wake = self.tick() else { return }
                let delay = max(0.002, wake - self.clock())
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    private func startAnalysis(ring: SampleRingBuffer, sampleRate: Double) {
        analysisTask?.cancel()
        analysisTask = Task.detached(priority: .userInitiated) { [weak self] in
            var analyzer = AudioAnalyzer(sampleRate: sampleRate)
            var scratch = [Float](repeating: 0, count: 4096)
            while !Task.isCancelled {
                let read = scratch.withUnsafeMutableBufferPointer { ring.read(into: $0) }
                if read.count > 0 {
                    let frames = analyzer.feed(Array(scratch[0..<read.count]))
                    if !frames.isEmpty {
                        await MainActor.run { self?.receive(frames) }
                    }
                }
                try? await Task.sleep(for: .seconds(Self.readSeconds))
            }
        }
    }

    private func publishStatus() {
        guard let engine else { return }
        let status: MusicModeStatus
        switch engine.status {
        case .detecting: status = .detecting
        case .playing(let bpm): status = .playing(bpm: bpm)
        case .waiting: status = .waiting
        }
        guard status != lastStatus else { return }
        lastStatus = status
        onStatus(status)
    }
}

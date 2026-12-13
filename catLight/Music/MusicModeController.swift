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

/// Which mood source drives the music palette.
enum MoodSourceChoice: String, CaseIterable, Codable, Sendable {
    case builtin
    case personal

    var displayName: String {
        switch self {
        case .builtin: "Integrado"
        case .personal: "Meu modelo"
        }
    }
}

/// Thread-safe holder so `MusicModeController` can swap the active `MoodSource` on the live analysis task
/// without interrupting audio capture or the tick loop.
final class MoodSourceBox: MoodSource, @unchecked Sendable {
    private let lock = NSLock()
    private var current: any MoodSource

    init(_ initial: any MoodSource) {
        self.current = initial
    }

    func set(_ next: any MoodSource) {
        lock.withLock { current = next }
    }

    func estimate(from snapshot: MoodFeatureSnapshot) -> Mood? {
        let source = lock.withLock { current }
        return source.estimate(from: snapshot)
    }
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
@MainActor
final class MusicModeController {
    typealias SourceFactory = (SampleRingBuffer) -> MusicAudioSource

    static let tickSeconds = 0.1
    static let readSeconds = 0.02
    static let ringCapacity = 1 << 15
    static let offsetSmoothing = 0.05

    private static let sourceChoiceKey = "catLight.music.moodSourceChoice"
    private static let modelImportedAtKey = "catLight.music.personalModelImportedAt"

    private let makeSource: SourceFactory
    private let clock: () -> TimeInterval
    private let apply: (HSV) -> Void
    private let onStatus: (MusicModeStatus) -> Void
    private let onMoodUpdate: ((Mood?) -> Void)?
    private let seed: () -> UInt64
    private let defaults: UserDefaults
    let modelURL: URL
    let exampleStore: MoodExampleStore

    private var source: MusicAudioSource?
    private var ring: SampleRingBuffer?
    private var engine: MusicEngine?
    private var offset: TimeInterval?
    private var analysisTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    private var lastStatus: MusicModeStatus?
    private(set) var lastApplied: HSV?

    private let moodSourceBox = MoodSourceBox(FeatureMood())
    private(set) var embeddingProvider: EmbeddingProvider?
    private(set) var personalModel: ModelMood?
    private(set) var moodSourceChoice: MoodSourceChoice
    private(set) var personalModelImportedAt: Date?
    private(set) var modelFallbackMessage: String?
    private(set) var isTuningWindowOpen = false

    private(set) var currentMood: Mood?
    private(set) var lastFeatureSnapshot: MoodFeatureSnapshot?
    private(set) var lastBuiltinMood: Mood?

    init(
        makeSource: @escaping SourceFactory,
        clock: @escaping () -> TimeInterval,
        apply: @escaping (HSV) -> Void,
        onStatus: @escaping (MusicModeStatus) -> Void,
        onMoodUpdate: ((Mood?) -> Void)? = nil,
        seed: @escaping () -> UInt64 = { UInt64.random(in: .min ... .max) },
        defaults: UserDefaults = .standard,
        modelURL: URL = MoodExampleStore.defaultModelURL(),
        exampleStore: MoodExampleStore = MoodExampleStore()
    ) {
        self.makeSource = makeSource
        self.clock = clock
        self.apply = apply
        self.onStatus = onStatus
        self.onMoodUpdate = onMoodUpdate
        self.seed = seed
        self.defaults = defaults
        self.modelURL = modelURL
        self.exampleStore = exampleStore

        let rawChoice = defaults.string(forKey: Self.sourceChoiceKey)
        self.moodSourceChoice = rawChoice.flatMap(MoodSourceChoice.init(rawValue:)) ?? .builtin
        self.personalModelImportedAt = defaults.object(forKey: Self.modelImportedAtKey) as? Date
    }

    var isRunning: Bool { source != nil }

    var hasPersonalModel: Bool {
        FileManager.default.fileExists(atPath: modelURL.path)
    }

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
        currentMood = nil

        let provider = EmbeddingProvider(sampleRate: source.sampleRate)
        self.embeddingProvider = provider
        configureMoodSource()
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
        currentMood = nil
        embeddingProvider?.isActive = false
        embeddingProvider = nil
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

    // MARK: Mood source & tuning

    func setMoodSource(_ choice: MoodSourceChoice) {
        moodSourceChoice = choice
        defaults.set(choice.rawValue, forKey: Self.sourceChoiceKey)
        configureMoodSource()
    }

    func setTuningWindowOpen(_ open: Bool) {
        isTuningWindowOpen = open
        updateEmbeddingActive()
    }

    func importPersonalModel(from sourceURL: URL) throws(ModelMood.LoadError) {
        try ModelMood.importModel(from: sourceURL, to: modelURL)
        let now = Date()
        personalModelImportedAt = now
        defaults.set(now, forKey: Self.modelImportedAtKey)
        modelFallbackMessage = nil
        configureMoodSource()
    }

    private func configureMoodSource() {
        if moodSourceChoice == .personal {
            let loaded = ModelMood(compiledModelURL: modelURL, embeddingProvider: embeddingProvider)
            if loaded.isUsingFallback {
                personalModel = nil
                modelFallbackMessage = loaded.fallbackReason ?? "Modelo pessoal indisponível; usando o integrado."
                moodSourceBox.set(FeatureMood())
            } else {
                personalModel = loaded
                modelFallbackMessage = nil
                moodSourceBox.set(loaded)
            }
        } else {
            // Keep personalModel loaded if file exists so comparison can evaluate it
            if hasPersonalModel && personalModel == nil {
                let loaded = ModelMood(compiledModelURL: modelURL, embeddingProvider: embeddingProvider)
                personalModel = loaded.isUsingFallback ? nil : loaded
            }
            modelFallbackMessage = nil
            moodSourceBox.set(FeatureMood())
        }
        updateEmbeddingActive()
    }

    private func updateEmbeddingActive() {
        let needsEmbedding = (moodSourceChoice == .personal && personalModel != nil) || isTuningWindowOpen
        embeddingProvider?.isActive = needsEmbedding
    }

    // MARK: Inputs

    /// Frames from the analysis, on the analysis timeline. Shifted onto host time before the engine sees them.
    func receive(
        _ frames: [AnalysisFrame],
        snapshot: MoodFeatureSnapshot? = nil,
        builtinMood: Mood? = nil
    ) {
        guard engine != nil else { return }
        if let snapshot { lastFeatureSnapshot = snapshot }
        if let builtinMood { lastBuiltinMood = builtinMood }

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
                    isSilent: frame.isSilent,
                    mood: frame.mood,
                    energyEvent: frame.energyEvent))
            if let mood = frame.mood {
                currentMood = mood
                onMoodUpdate?(mood)
            } else if frame.isSilent {
                currentMood = nil
                onMoodUpdate?(nil)
            }
        }
        publishStatus()
    }

    func setLead(_ seconds: TimeInterval) {
        engine?.setLead(seconds)
    }

    var lead: TimeInterval? { engine?.lead }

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
        let box = self.moodSourceBox
        let provider = self.embeddingProvider
        analysisTask = Task.detached(priority: .userInitiated) { [weak self] in
            var analyzer = AudioAnalyzer(sampleRate: sampleRate, moodSource: box)
            let builtin = FeatureMood()
            var scratch = [Float](repeating: 0, count: 4096)
            while !Task.isCancelled {
                let read = scratch.withUnsafeMutableBufferPointer { ring.read(into: $0) }
                if read.count > 0 {
                    let chunk = Array(scratch[0..<read.count])
                    provider?.feed(chunk)
                    let frames = analyzer.feed(chunk)
                    let snapshot = analyzer.lastFeatureSnapshot
                    let builtinMood = snapshot.flatMap { builtin.estimate(from: $0) }
                    if !frames.isEmpty {
                        await MainActor.run {
                            self?.receive(frames, snapshot: snapshot, builtinMood: builtinMood)
                        }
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

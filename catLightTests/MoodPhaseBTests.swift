import Foundation
import Testing
import TuyaLocal

@testable import catLight

struct MoodPhaseBTests {
    private func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("catLight-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeExample(
        label: Mood,
        builtin: Mood = Mood(arousal: 0, valence: 0),
        markedAt: Date = Date(),
        emb0: Float = 0.5
    ) -> MoodExample {
        var emb = [Float](repeating: 0, count: EmbeddingProvider.embeddingDimension)
        emb[0] = emb0
        let tags = [Float](repeating: 0, count: EmbeddingProvider.tagDimension)
        let features = MoodFeatureSnapshot(
            absoluteDB: -20, onsetDensity: 2, tempoBPM: 110,
            bassDB: -25, midDB: -25, highDB: -30,
            centroidHz: 1500, modeScore: 0.2, modeConfidence: 0.6)
        return MoodExample(
            markedAt: markedAt, label: label, embedding: emb, tags: tags,
            features: features, builtinMood: builtin)
    }

    // MARK: - 5.2 MelFrontEnd

    @Test func melFrontEndProduces187x96Patch() {
        let frontEnd = MelFrontEnd(inputSampleRate: 16000)
        var wave = [Float](repeating: 0, count: 16000 * 3 + 1024)
        for i in 0..<wave.count {
            wave[i] = Float(0.3 * sin(2 * .pi * 440.0 * Double(i) / 16000.0))
        }
        let patch = frontEnd.computePatch(from16k: wave)
        #expect(patch.count == MelFrontEnd.patchFrames * MelFrontEnd.melBands)
        #expect(patch.allSatisfy { $0.isFinite && $0 >= 0 })
        #expect(patch.max()! > 0.1)
    }

    // MARK: - 5.3 EmbeddingProvider inactive does zero inference

    @Test func embeddingProviderDoesNotRunWhenInactive() {
        let provider = EmbeddingProvider(sampleRate: 44100, modelURL: nil)
        provider.isActive = false
        let samples = [Float](repeating: 0.1, count: 44100 * 4)
        provider.feed(samples)
        #expect(provider.inferenceCount == 0)
        #expect(provider.latest == nil)
    }

    // MARK: - 5.4 ModelMood fallback

    @Test func modelMoodMissingFileFallsBackAndReportsReason() {
        let missing = makeTempDir().appendingPathComponent("does-not-exist.mlmodelc")
        let model = ModelMood(compiledModelURL: missing, embeddingProvider: nil)
        #expect(model.isUsingFallback)
        #expect(model.fallbackReason != nil)
        let snap = MoodFeatureSnapshot(
            absoluteDB: -12, onsetDensity: 5, tempoBPM: 135,
            bassDB: -15, midDB: -16, highDB: -18,
            centroidHz: 3500, modeScore: 0.6, modeConfidence: 0.8)
        let mood = model.estimate(from: snap)
        #expect(mood != nil)
        #expect(mood!.arousal > 0)
    }

    // MARK: - 6.1 & 6.2 MoodExampleStore

    @Test func exampleStoreAddUndoDeleteAndExportRoundTrip() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("mood-examples.jsonl")
        let store = MoodExampleStore(fileURL: file)

        for i in 0..<12 {
            try store.add(makeExample(label: Mood(arousal: Double(i) / 12.0 - 0.5, valence: 0.2)))
        }
        #expect(store.loadAll().count == 12)

        // Undo a wrong mark
        let undone = try store.undoLast()
        #expect(undone)
        #expect(store.loadAll().count == 11)

        // Survives relaunch (new store instance pointing to same file)
        let reloaded = MoodExampleStore(fileURL: file)
        #expect(reloaded.loadAll().count == 11)

        // Export round-trips through parser
        let exported = dir.appendingPathComponent("exported.jsonl")
        try reloaded.export(to: exported)
        let exportedText = try String(contentsOf: exported, encoding: .utf8)
        #expect(MoodExampleStore.parseJSONL(exportedText).count == 11)

        // Delete all
        try reloaded.deleteAll()
        #expect(MoodExampleStore(fileURL: file).loadAll().isEmpty)
    }

    // MARK: - 6.3 Privacy rule

    @Test func nothingStoredWithoutAMark() {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var analyzer = AudioAnalyzer(sampleRate: 44100)
        var engine = MusicEngine(baseBrightness: 60, start: HSV(h: 40, s: 600, v: 600), seed: 1)

        // Simulate audio flowing through analyzer & engine without any user marks
        var chunk = [Float](repeating: 0, count: 4096)
        for i in 0..<chunk.count { chunk[i] = Float(0.2 * sin(2 * .pi * 220 * Double(i) / 44100.0)) }
        for _ in 0..<50 {
            for frame in analyzer.feed(chunk) {
                engine.ingest(frame)
                _ = engine.step(now: frame.time)
            }
        }
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        #expect(contents.isEmpty)
    }

    // MARK: - 8.1 Model import rejects wrong file

    @Test func importRejectsNonModelFile() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let badFile = dir.appendingPathComponent("not-a-model.txt")
        try "hello".write(to: badFile, atomically: true, encoding: .utf8)
        let dest = dir.appendingPathComponent("MoodHead.mlmodelc")
        #expect(throws: ModelMood.LoadError.self) {
            try ModelMood.importModel(from: badFile, to: dest)
        }
        #expect(!FileManager.default.fileExists(atPath: dest.path))
    }

    // MARK: - 8.3 Comparison

    @Test func moodComparisonEvaluatesBuiltinAndHeldOut() {
        let importDate = Date(timeIntervalSince1970: 1_700_000_000)
        var examples: [MoodExample] = []
        // 10 examples before import
        for _ in 0..<10 {
            examples.append(
                makeExample(
                    label: Mood(arousal: 0.5, valence: 0.5),
                    builtin: Mood(arousal: 0.0, valence: 0.0),
                    markedAt: importDate.addingTimeInterval(-100)))
        }
        // 25 held-out examples after import
        for _ in 0..<25 {
            examples.append(
                makeExample(
                    label: Mood(arousal: 0.5, valence: 0.5),
                    builtin: Mood(arousal: 0.0, valence: 0.0),
                    markedAt: importDate.addingTimeInterval(100)))
        }
        let cmp = MoodComparison.evaluate(
            examples: examples,
            predictModel: { _ in Mood(arousal: 0.4, valence: 0.4) },
            importedAt: importDate)
        #expect(cmp.totalExamples == 35)
        #expect(abs(cmp.builtinMAE! - 0.5) < 1e-6)
        #expect(cmp.heldOutCount == 25)
        #expect(abs(cmp.modelHeldOutMAE! - 0.1) < 1e-6)
        #expect(abs(cmp.modelAllMAE! - 0.1) < 1e-6)
    }

    // MARK: - 9.2 Tuning ViewModel & Pad preview

    @Test @MainActor func tuningViewModelMarkAndWaitingRejection() {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = MoodExampleStore(fileURL: dir.appendingPathComponent("examples.jsonl"))
        let defaults = UserDefaults(suiteName: "catLight.test.\(UUID().uuidString)")!
        let controller = MusicModeController(
            makeSource: { ring in DummyAudioSource(ring: ring) },
            clock: { 0 },
            apply: { _ in },
            onStatus: { _ in },
            defaults: defaults,
            modelURL: dir.appendingPathComponent("MoodHead.mlmodelc"),
            exampleStore: store)

        let vm = MoodTuningViewModel(controller: controller)
        // Waiting for music -> refused
        vm.musicStatus = .waiting
        #expect(!vm.mark(mood: .calmDark))
        #expect(vm.examples.isEmpty)
        #expect(vm.statusMessage != nil)

        // Playing -> stored
        vm.musicStatus = .playing(bpm: 90)
        #expect(vm.mark(mood: .calmDark))
        #expect(vm.examples.count == 1)
        #expect(vm.examples[0].label == .calmDark)

        // Pad previews red/crimson at energetic-dark corner
        let palette = MoodPalette.palette(for: Mood(arousal: 0.9, valence: -0.9))
        #expect(palette.dominantAnchor == .energeticDark)
    }
}

private final class DummyAudioSource: MusicAudioSource {
    let ring: SampleRingBuffer
    let sampleRate: Double = 44100
    init(ring: SampleRingBuffer) { self.ring = ring }
    func start() throws(SystemAudioTap.Failure) {}
    func stop() {}
}

import CoreML
import Foundation

/// Runs the bundled `MSD_musicnn` Core ML embedding model at 2 Hz on overlapping 3 s mel patches,
/// **only** when `isActive` is true (i.e. when "Meu modelo" is selected or the tuning window is open).
final class EmbeddingProvider: @unchecked Sendable {
    static let embeddingId = "msd-musicnn-v1"
    static let embeddingDimension = 200
    static let tagDimension = 50

    struct Output: Equatable, Sendable {
        var embedding: [Float]
        var tags: [Float]
    }

    private let lock = NSLock()
    private var model: MLModel?
    private var frontEnd: MelFrontEnd
    private var _isActive = false
    private var _latest: Output?
    private var _inferenceCount = 0
    private var _totalInferenceSeconds: Double = 0

    var isActive: Bool {
        get { lock.withLock { _isActive } }
        set { lock.withLock { _isActive = newValue } }
    }

    var latest: Output? {
        lock.withLock { _latest }
    }

    var inferenceCount: Int {
        lock.withLock { _inferenceCount }
    }

    var averageInferenceMs: Double {
        lock.withLock {
            _inferenceCount > 0 ? (_totalInferenceSeconds / Double(_inferenceCount)) * 1000.0 : 0
        }
    }

    var isModelLoaded: Bool {
        lock.withLock { model != nil }
    }

    init(sampleRate: Double, modelURL: URL? = nil) {
        self.frontEnd = MelFrontEnd(inputSampleRate: sampleRate)
        if let url = modelURL ?? Bundle.main.url(forResource: "MSD_musicnn", withExtension: "mlmodelc") {
            let config = MLModelConfiguration()
            config.computeUnits = .all
            self.model = try? MLModel(contentsOf: url, configuration: config)
        }
    }

    /// Feeds audio samples. Does zero work (no resampling, no STFT, no Core ML) while `isActive == false`.
    func feed(_ samples: [Float]) {
        guard isActive else { return }
        let patches = frontEnd.push(samples)
        guard let lastPatch = patches.last else { return }
        _ = predict(melPatch: lastPatch)
    }

    /// Runs inference directly on a 187×96 log-mel patch (used by tests and `feed`).
    @discardableResult
    func predict(melPatch: [Float]) -> Output? {
        guard let model = lock.withLock({ self.model }) else { return nil }
        guard melPatch.count == MelFrontEnd.patchFrames * MelFrontEnd.melBands else { return nil }

        let start = CFAbsoluteTimeGetCurrent()
        guard
            let inputArray = try? MLMultiArray(
                shape: [1, NSNumber(value: MelFrontEnd.patchFrames), NSNumber(value: MelFrontEnd.melBands)],
                dataType: .float32)
        else { return nil }
        let ptr = inputArray.dataPointer.assumingMemoryBound(to: Float.self)
        melPatch.withUnsafeBufferPointer { src in
            ptr.update(from: src.baseAddress!, count: melPatch.count)
        }

        guard let provider = try? MLDictionaryFeatureProvider(dictionary: ["mel": inputArray]),
            let result = try? model.prediction(from: provider),
            let embArr = result.featureValue(for: "embedding")?.multiArrayValue,
            let tagArr = result.featureValue(for: "tags")?.multiArrayValue
        else { return nil }

        let emb = Self.toFloatArray(embArr, count: Self.embeddingDimension)
        let tags = Self.toFloatArray(tagArr, count: Self.tagDimension)
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        let out = Output(embedding: emb, tags: tags)

        lock.withLock {
            _latest = out
            _inferenceCount += 1
            _totalInferenceSeconds += elapsed
        }
        return out
    }

    private static func toFloatArray(_ array: MLMultiArray, count: Int) -> [Float] {
        let n = min(count, array.count)
        var out = [Float](repeating: 0, count: n)
        if array.dataType == .float32 {
            let ptr = array.dataPointer.assumingMemoryBound(to: Float.self)
            for i in 0..<n { out[i] = ptr[i] }
        } else {
            for i in 0..<n { out[i] = array[i].floatValue }
        }
        return out
    }
}

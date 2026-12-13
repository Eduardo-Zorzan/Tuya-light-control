import CoreML
import Foundation

/// Personal Core ML mood head (`embedding [200] -> mood [2]`) with automatic fallback to `FeatureMood`
/// if the model is missing, incompatible, or fails to predict (design D6 & D7).
final class ModelMood: MoodSource, @unchecked Sendable {
    static let embeddingIdMetadataKey = "catLight.mood.embeddingId"
    static let schemaVersionMetadataKey = "catLight.mood.schemaVersion"
    static let expectedSchemaVersion = "1"

    enum LoadError: Error, Equatable {
        case fileMissing
        case compileFailed(String)
        case invalidSchema(String)
        case incompatibleEmbedding(expected: String, found: String?)
        case predictionFailed
    }

    private let lock = NSLock()
    private var headModel: MLModel?
    private let embeddingProvider: EmbeddingProvider?
    private let fallback = FeatureMood()
    private var _fallbackReason: String?

    var isUsingFallback: Bool {
        lock.withLock { headModel == nil }
    }

    var fallbackReason: String? {
        lock.withLock { _fallbackReason }
    }

    init(compiledModelURL: URL?, embeddingProvider: EmbeddingProvider?) {
        self.embeddingProvider = embeddingProvider
        guard let url = compiledModelURL else {
            self._fallbackReason = "Modelo pessoal indisponível."
            return
        }
        do {
            self.headModel = try Self.loadAndValidate(compiledURL: url)
            self._fallbackReason = nil
        } catch {
            self.headModel = nil
            self._fallbackReason = "Modelo pessoal indisponível (\(error))."
        }
    }

    func estimate(from snapshot: MoodFeatureSnapshot) -> Mood? {
        guard let model = lock.withLock({ headModel }),
            let embedding = embeddingProvider?.latest?.embedding
        else {
            return fallback.estimate(from: snapshot)
        }
        if let mood = predict(embedding: embedding, using: model) {
            return mood
        }
        lock.withLock {
            headModel = nil
            _fallbackReason = "Falha ao executar o modelo pessoal; usando o modo integrado."
        }
        return fallback.estimate(from: snapshot)
    }

    /// Direct prediction from an embedding vector (used by tests and comparison error calculation).
    func predict(embedding: [Float]) -> Mood? {
        guard let model = lock.withLock({ headModel }) else { return nil }
        return predict(embedding: embedding, using: model)
    }

    private func predict(embedding: [Float], using model: MLModel) -> Mood? {
        guard embedding.count == EmbeddingProvider.embeddingDimension else { return nil }
        guard
            let arr = try? MLMultiArray(
                shape: [1, NSNumber(value: EmbeddingProvider.embeddingDimension)],
                dataType: .float32)
        else { return nil }
        let ptr = arr.dataPointer.assumingMemoryBound(to: Float.self)
        embedding.withUnsafeBufferPointer { src in
            ptr.update(from: src.baseAddress!, count: embedding.count)
        }
        guard let provider = try? MLDictionaryFeatureProvider(dictionary: ["embedding": arr]),
            let out = try? model.prediction(from: provider),
            let moodArr = out.featureValue(for: "mood")?.multiArrayValue,
            moodArr.count >= 2
        else { return nil }
        let arousal = moodArr[0].doubleValue
        let valence = moodArr[1].doubleValue
        guard arousal.isFinite, valence.isFinite else { return nil }
        return Mood(arousal: arousal, valence: valence)
    }

    /// Compiles a `.mlpackage` or `.mlmodel` at `sourceURL`, validates its schema and `embeddingId`,
    /// runs a zero-vector smoke prediction, and atomically copies the compiled `.mlmodelc` to `destinationURL`.
    static func importModel(from sourceURL: URL, to destinationURL: URL) throws(LoadError) {
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw .fileMissing
        }
        let compiledURL: URL
        do {
            compiledURL = try MLModel.compileModel(at: sourceURL)
        } catch {
            throw .compileFailed(error.localizedDescription)
        }
        defer { try? FileManager.default.removeItem(at: compiledURL) }

        _ = try loadAndValidate(compiledURL: compiledURL)

        let fm = FileManager.default
        let parent = destinationURL.deletingLastPathComponent()
        try? fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(".staging-\(UUID().uuidString).mlmodelc")
        do {
            try fm.copyItem(at: compiledURL, to: staging)
            if fm.fileExists(atPath: destinationURL.path) {
                _ = try fm.replaceItemAt(destinationURL, withItemAt: staging)
            } else {
                try fm.moveItem(at: staging, to: destinationURL)
            }
        } catch {
            try? fm.removeItem(at: staging)
            throw .compileFailed(error.localizedDescription)
        }
    }

    static func loadAndValidate(compiledURL: URL) throws(LoadError) -> MLModel {
        guard FileManager.default.fileExists(atPath: compiledURL.path) else {
            throw .fileMissing
        }
        let model: MLModel
        do {
            let config = MLModelConfiguration()
            config.computeUnits = .all
            model = try MLModel(contentsOf: compiledURL, configuration: config)
        } catch {
            throw .compileFailed(error.localizedDescription)
        }

        let desc = model.modelDescription
        guard let inDesc = desc.inputDescriptionsByName["embedding"],
            inDesc.type == .multiArray,
            let inConstraint = inDesc.multiArrayConstraint,
            inConstraint.shape.last?.intValue == EmbeddingProvider.embeddingDimension
        else {
            throw .invalidSchema("Entrada 'embedding' [200] ausente ou incompatível.")
        }

        guard let outDesc = desc.outputDescriptionsByName["mood"],
            outDesc.type == .multiArray
        else {
            throw .invalidSchema("Saída 'mood' [2] ausente ou incompatível.")
        }

        let userMeta = desc.metadata[.creatorDefinedKey] as? [String: String]
        let foundId = userMeta?[embeddingIdMetadataKey]
        guard foundId == EmbeddingProvider.embeddingId else {
            throw .incompatibleEmbedding(expected: EmbeddingProvider.embeddingId, found: foundId)
        }

        // Zero-vector smoke test
        guard let zeroArr = try? MLMultiArray(shape: [1, NSNumber(value: EmbeddingProvider.embeddingDimension)], dataType: .float32)
        else { throw .predictionFailed }
        let ptr = zeroArr.dataPointer.assumingMemoryBound(to: Float.self)
        ptr.initialize(repeating: 0, count: EmbeddingProvider.embeddingDimension)
        guard let provider = try? MLDictionaryFeatureProvider(dictionary: ["embedding": zeroArr]),
            let out = try? model.prediction(from: provider),
            let moodArr = out.featureValue(for: "mood")?.multiArrayValue,
            moodArr.count >= 2,
            moodArr[0].doubleValue.isFinite,
            moodArr[1].doubleValue.isFinite
        else {
            throw .predictionFailed
        }

        return model
    }
}

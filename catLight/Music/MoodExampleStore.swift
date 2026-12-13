import Foundation

/// One user-labeled mood example stored as a single JSON Lines record (design D7).
/// Contains only derived feature vectors and labels — never raw audio.
struct MoodExample: Identifiable, Equatable, Codable, Sendable {
    var id: UUID
    var markedAt: Date
    var label: Mood
    var embedding: [Float]
    var tags: [Float]
    var features: MoodFeatureSnapshot
    var builtinMood: Mood
    var embeddingId: String

    init(
        id: UUID = UUID(),
        markedAt: Date = Date(),
        label: Mood,
        embedding: [Float],
        tags: [Float],
        features: MoodFeatureSnapshot,
        builtinMood: Mood,
        embeddingId: String = EmbeddingProvider.embeddingId
    ) {
        self.id = id
        self.markedAt = markedAt
        self.label = label
        self.embedding = embedding
        self.tags = tags
        self.features = features
        self.builtinMood = builtinMood
        self.embeddingId = embeddingId
    }
}

/// Persists `MoodExample` records as JSON Lines in `Application Support/catLight/mood-examples.jsonl`.
final class MoodExampleStore: @unchecked Sendable {
    let fileURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let lock = NSLock()

    init(fileURL: URL = MoodExampleStore.defaultFileURL()) {
        self.fileURL = fileURL
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec
    }

    static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("catLight", isDirectory: true).appendingPathComponent("mood-examples.jsonl")
    }

    static func defaultModelURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("catLight", isDirectory: true).appendingPathComponent("MoodHead.mlmodelc")
    }

    func loadAll() -> [MoodExample] {
        lock.withLock {
            guard let data = try? Data(contentsOf: fileURL),
                let text = String(data: data, encoding: .utf8)
            else { return [] }
            return Self.parseJSONL(text, decoder: decoder)
        }
    }

    static func parseJSONL(_ text: String, decoder: JSONDecoder? = nil) -> [MoodExample] {
        let dec = decoder ?? {
            let d = JSONDecoder()
            d.dateDecodingStrategy = .iso8601
            return d
        }()
        return text
            .split(whereSeparator: \.isNewline)
            .compactMap { line in
                guard let lineData = String(line).data(using: .utf8) else { return nil }
                return try? dec.decode(MoodExample.self, from: lineData)
            }
    }

    func add(_ example: MoodExample) throws {
        try lock.withLock {
            let fm = FileManager.default
            let dir = fileURL.deletingLastPathComponent()
            if !fm.fileExists(atPath: dir.path) {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            var data = try encoder.encode(example)
            data.append(0x0A)  // '\n'
            if fm.fileExists(atPath: fileURL.path) {
                let handle = try FileHandle(forWritingTo: fileURL)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } else {
                try data.write(to: fileURL, options: .atomic)
            }
        }
    }

    @discardableResult
    func undoLast() throws -> Bool {
        try lock.withLock {
            guard let data = try? Data(contentsOf: fileURL),
                let text = String(data: data, encoding: .utf8)
            else { return false }
            var lines = text.split(whereSeparator: \.isNewline).map(String.init)
            guard !lines.isEmpty else { return false }
            lines.removeLast()
            if lines.isEmpty {
                try? FileManager.default.removeItem(at: fileURL)
            } else {
                let updated = lines.joined(separator: "\n") + "\n"
                try updated.write(to: fileURL, atomically: true, encoding: .utf8)
            }
            return true
        }
    }

    func deleteAll() throws {
        try lock.withLock {
            if FileManager.default.fileExists(atPath: fileURL.path) {
                try FileManager.default.removeItem(at: fileURL)
            }
        }
    }

    func export(to destinationURL: URL) throws {
        try lock.withLock {
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                try Data().write(to: destinationURL, options: .atomic)
                return
            }
            let data = try Data(contentsOf: fileURL)
            try data.write(to: destinationURL, options: .atomic)
        }
    }
}

/// Comparison metrics between the built-in mood source and the imported personal model (task 8.3).
struct MoodComparison: Equatable, Sendable {
    static let minimumHeldOutCount = 20

    var totalExamples: Int
    var builtinMAE: Double?
    var modelAllMAE: Double?
    var heldOutCount: Int
    var modelHeldOutMAE: Double?

    static func evaluate(
        examples: [MoodExample],
        predictModel: (([Float]) -> Mood?)?,
        importedAt: Date?
    ) -> MoodComparison {
        guard !examples.isEmpty else {
            return MoodComparison(
                totalExamples: 0, builtinMAE: nil, modelAllMAE: nil, heldOutCount: 0, modelHeldOutMAE: nil)
        }

        let builtinErr = examples.reduce(0.0) { $0 + mae($1.builtinMood, $1.label) } / Double(examples.count)

        guard let predictModel else {
            return MoodComparison(
                totalExamples: examples.count,
                builtinMAE: builtinErr,
                modelAllMAE: nil,
                heldOutCount: 0,
                modelHeldOutMAE: nil)
        }

        var allSum = 0.0
        var allCount = 0
        var heldOutSum = 0.0
        var heldOutCount = 0

        for ex in examples {
            guard let pred = predictModel(ex.embedding) else { continue }
            let err = mae(pred, ex.label)
            allSum += err
            allCount += 1
            if let importedAt, ex.markedAt > importedAt {
                heldOutSum += err
                heldOutCount += 1
            }
        }

        let modelAll = allCount > 0 ? allSum / Double(allCount) : nil
        let modelHeldOut = heldOutCount >= minimumHeldOutCount ? heldOutSum / Double(heldOutCount) : nil

        return MoodComparison(
            totalExamples: examples.count,
            builtinMAE: builtinErr,
            modelAllMAE: modelAll,
            heldOutCount: heldOutCount,
            modelHeldOutMAE: modelHeldOut)
    }

    static func mae(_ a: Mood, _ b: Mood) -> Double {
        (abs(a.arousal - b.arousal) + abs(a.valence - b.valence)) / 2.0
    }
}

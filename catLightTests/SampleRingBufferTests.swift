import Foundation
import Testing

@testable import catLight

@Suite("SampleRingBuffer")
struct SampleRingBufferTests {
    /// Writes `values` in one call.
    private func write(_ values: [Float], to ring: SampleRingBuffer) {
        values.withUnsafeBufferPointer { ring.write($0) }
    }

    /// Reads up to `count` samples, returning them with the dropped total.
    private func read(_ count: Int, from ring: SampleRingBuffer) -> (values: [Float], dropped: Int) {
        var out = [Float](repeating: -1, count: count)
        let result = out.withUnsafeMutableBufferPointer { ring.read(into: $0) }
        return (Array(out.prefix(result.count)), result.dropped)
    }

    @Test func readsBackWhatWasWrittenInOrder() {
        let ring = SampleRingBuffer(capacity: 16)
        write([1, 2, 3, 4], to: ring)
        #expect(ring.available == 4)
        #expect(read(10, from: ring).values == [1, 2, 3, 4])
        #expect(ring.available == 0)
    }

    @Test func wrapsAroundTheEndOfStorage() {
        let ring = SampleRingBuffer(capacity: 8)
        write([0, 1, 2, 3, 4, 5], to: ring)
        #expect(read(6, from: ring).values == [0, 1, 2, 3, 4, 5])
        // The next write starts at slot 6 and wraps into slots 0...3.
        write([6, 7, 8, 9, 10, 11], to: ring)
        #expect(read(6, from: ring).values == [6, 7, 8, 9, 10, 11])
    }

    @Test func partialReadsKeepTheOrder() {
        let ring = SampleRingBuffer(capacity: 16)
        write(Array(0..<10).map(Float.init), to: ring)
        #expect(read(4, from: ring).values == [0, 1, 2, 3])
        write([10, 11], to: ring)
        #expect(read(3, from: ring).values == [4, 5, 6])
        #expect(read(100, from: ring).values == [7, 8, 9, 10, 11])
    }

    @Test func overrunDropsTheOldestSamples() {
        let ring = SampleRingBuffer(capacity: 8)
        for chunk in 0..<5 {  // 20 samples into 8 slots
            write((0..<4).map { Float(chunk * 4 + $0) }, to: ring)
        }
        let result = read(100, from: ring)
        #expect(result.values == [12, 13, 14, 15, 16, 17, 18, 19])
        #expect(result.dropped == 12)
        #expect(ring.available == 0)
    }

    @Test func oversizedWriteKeepsOnlyItsNewestSamples() {
        let ring = SampleRingBuffer(capacity: 4)
        write(Array(0..<10).map(Float.init), to: ring)
        let result = read(10, from: ring)
        #expect(result.values == [6, 7, 8, 9])
        #expect(result.dropped == 6)
    }

    @Test func emptyReadReturnsNothing() {
        let ring = SampleRingBuffer(capacity: 4)
        let result = read(4, from: ring)
        #expect(result.values.isEmpty)
        #expect(result.dropped == 0)
    }

    /// One producer thread writes an ever-increasing sequence (each sample's value is its position) while the
    /// consumer reads. Every sample that comes back must hold its own position, and returned + dropped must
    /// account for every sample written, so nothing is corrupted or double-counted.
    @Test func singleProducerSingleConsumerStaysConsistent() async {
        let total = 400_000
        let chunk = 64
        let ring = SampleRingBuffer(capacity: 1024)
        let producerDone = DoneFlag(false)

        let producer = Task.detached {
            var next = 0
            var buffer = [Float](repeating: 0, count: chunk)
            while next < total {
                for i in 0..<chunk { buffer[i] = Float(next + i) }
                buffer.withUnsafeBufferPointer { ring.write($0) }
                next += chunk
                if next % (chunk * 64) == 0 { await Task.yield() }
            }
            producerDone.set(true)
        }

        var position = 0  // absolute position of the next sample the consumer expects
        var received = 0
        var out = [Float](repeating: 0, count: 256)
        var corrupted = false
        while true {
            let result = out.withUnsafeMutableBufferPointer { ring.read(into: $0) }
            position += result.dropped
            for i in 0..<result.count {
                if out[i] != Float(position) { corrupted = true }
                position += 1
            }
            received += result.count
            if result.count == 0 {
                if producerDone.value && ring.available == 0 { break }
                await Task.yield()
            }
        }
        await producer.value

        #expect(!corrupted)
        #expect(position == total)
        #expect(received <= total)
    }
}

/// Lock-protected flag shared between the test and its producer task.
private final class DoneFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool
    init(_ value: Bool) { stored = value }
    var value: Bool { lock.withLock { stored } }
    func set(_ newValue: Bool) { lock.withLock { stored = newValue } }
}

import Darwin

/// A single-producer, single-consumer ring of mono samples, allocated once and never resized.
///
/// The producer is the Core Audio IO thread: it only calls `write`, which takes no lock, allocates nothing
/// and never waits. The consumer (the analyzer) reads from an ordinary task. When the consumer falls behind,
/// the oldest samples are overwritten and reported as `dropped`.
///
/// Indices are monotonic sample counts; the slot of sample `p` is `p % capacity`. Each index is written by
/// exactly one side. Plain loads and stores are ordered with `OSMemoryBarrier`, because the `Synchronization`
/// atomics need macOS 15 and the app targets 14.2.
final class SampleRingBuffer: @unchecked Sendable {
    let capacity: Int
    private let storage: UnsafeMutablePointer<Float>
    /// Total samples the producer has published. Written only by the producer.
    private let written: UnsafeMutablePointer<Int>
    /// Position the consumer has read up to. Written only by the consumer.
    private let consumed: UnsafeMutablePointer<Int>

    init(capacity: Int) {
        precondition(capacity > 0, "capacity must be positive")
        self.capacity = capacity
        storage = .allocate(capacity: capacity)
        storage.initialize(repeating: 0, count: capacity)
        written = .allocate(capacity: 1)
        written.initialize(to: 0)
        consumed = .allocate(capacity: 1)
        consumed.initialize(to: 0)
    }

    deinit {
        storage.deinitialize(count: capacity)
        storage.deallocate()
        written.deallocate()
        consumed.deallocate()
    }

    // MARK: Producer (audio thread)

    /// Appends samples, overwriting the oldest ones when full. Never blocks or allocates.
    func write(_ samples: UnsafeBufferPointer<Float>) {
        guard let source = samples.baseAddress, !samples.isEmpty else { return }
        let start = written.pointee
        // Only the newest `capacity` samples of an oversized write can survive; the rest are skipped.
        let skipped = max(0, samples.count - capacity)
        let count = samples.count - skipped
        let position = (start + skipped) % capacity
        let head = min(count, capacity - position)
        (storage + position).update(from: source + skipped, count: head)
        if head < count {
            storage.update(from: source + skipped + head, count: count - head)
        }
        OSMemoryBarrier()  // samples are visible before the new write index is
        written.pointee = start + samples.count
    }

    // MARK: Consumer

    /// Samples currently available to `read` (at most `capacity`).
    var available: Int {
        OSMemoryBarrier()
        return min(capacity, written.pointee - consumed.pointee)
    }

    /// Copies the oldest unread samples into `out`, in order.
    ///
    /// Returns how many were copied and how many older samples were lost because the producer overran the
    /// consumer. The consumer re-checks the write index after copying, so samples that were overwritten
    /// while it was copying are discarded and counted as lost, never returned.
    func read(into out: UnsafeMutableBufferPointer<Float>) -> (count: Int, dropped: Int) {
        guard let destination = out.baseAddress, !out.isEmpty else { return (0, 0) }
        OSMemoryBarrier()
        let w = written.pointee
        var from = consumed.pointee
        var dropped = 0
        if w - from > capacity {
            dropped = w - capacity - from
            from = w - capacity
        }
        let n = min(out.count, w - from)
        guard n > 0 else {
            consumed.pointee = from
            return (0, dropped)
        }
        let position = from % capacity
        let head = min(n, capacity - position)
        destination.update(from: storage + position, count: head)
        if head < n {
            (destination + head).update(from: storage, count: n - head)
        }
        OSMemoryBarrier()
        // Positions below `safeFrom` may have been overwritten while we copied: drop them from the front.
        let safeFrom = max(from, written.pointee - capacity)
        let lost = min(n, safeFrom - from)
        let kept = n - lost
        if lost > 0 && kept > 0 {
            destination.update(from: destination + lost, count: kept)
        }
        consumed.pointee = from + n
        return (kept, dropped + lost)
    }
}

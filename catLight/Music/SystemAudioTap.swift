import AudioToolbox
import CoreAudio
import Foundation

/// Copies what the Mac plays (every process except catLight) into a `SampleRingBuffer`, downmixed to mono.
///
/// Built on a Core Audio process tap (macOS 14.2+): a global tap that excludes catLight, wrapped in a private
/// aggregate device whose IO proc runs on the real-time audio thread. `start()` creates the tap, the aggregate
/// device and the IO proc; `stop()` destroys all three, so nothing captures audio while the music mode is off.
/// The samples are only analysed in memory and are never written anywhere.
final class SystemAudioTap: @unchecked Sendable {
    enum Failure: Error, Equatable {
        /// macOS refused audio capture for catLight (the user has not allowed it, or denied it).
        case permissionDenied
        /// The tap or its device could not be created or started. `status` is the Core Audio error code.
        case unavailable(status: OSStatus)
    }

    /// Frames the IO proc may hand over in one call. Larger calls are cut to this size.
    static let scratchFrames = 8192

    let ring: SampleRingBuffer
    private(set) var sampleRate: Double = 0
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var scratch: UnsafeMutablePointer<Float>?
    private var tapUUID = ""
    private var channels = 0
    private var interleaved = true

    init(ring: SampleRingBuffer) {
        self.ring = ring
    }

    deinit { stop() }

    /// Starts capture. Throws without leaving anything behind.
    func start() throws(Failure) {
        stop()
        do {
            try createTap()
            try createAggregateDevice()
            try startIOProc()
        } catch {
            stop()
            throw error
        }
    }

    /// Stops capture and destroys the IO proc, the aggregate device and the tap. Safe to call more than once.
    func stop() {
        if let procID, aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        procID = nil
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
        scratch?.deallocate()
        scratch = nil
    }

    // MARK: Setup

    private func createTap() throws(Failure) {
        let ownProcess = try processObject(for: getpid())
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [ownProcess])
        description.uuid = UUID()
        description.muteBehavior = .unmuted  // the user keeps hearing the music
        description.isPrivate = true
        let status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr else { throw Self.failure(for: status) }
        let format = try tapFormat()
        sampleRate = format.mSampleRate
        channels = Int(format.mChannelsPerFrame)
        interleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        guard channels > 0, sampleRate > 0 else { throw Failure.unavailable(status: kAudioHardwareBadObjectError) }
        tapUUID = description.uuid.uuidString
    }

    private func createAggregateDevice() throws(Failure) {
        let outputUID = try defaultOutputUID()
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "catLight audio tap",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: tapUUID,
                ]
            ],
        ]
        let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID)
        guard status == noErr else { throw Self.failure(for: status) }
    }

    private func startIOProc() throws(Failure) {
        let capacity = Self.scratchFrames
        let buffer = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
        buffer.initialize(repeating: 0, count: capacity)
        scratch = buffer
        let ring = self.ring
        let channels = self.channels
        let interleaved = self.interleaved
        var status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, nil) { _, input, _, _, _ in
            Self.downmix(input, into: buffer, capacity: capacity, channels: channels, interleaved: interleaved, ring: ring)
        }
        guard status == noErr else { throw Self.failure(for: status) }
        status = AudioDeviceStart(aggregateID, procID)
        guard status == noErr else { throw Self.failure(for: status) }
    }

    // MARK: Real-time path

    /// Runs on the audio thread: no allocation, no locks, no Swift concurrency. Averages the channels to mono.
    private static func downmix(
        _ input: UnsafePointer<AudioBufferList>, into buffer: UnsafeMutablePointer<Float>, capacity: Int,
        channels: Int, interleaved: Bool, ring: SampleRingBuffer
    ) {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard channels > 0, list.count > 0, let first = list[0].mData else { return }
        let scale = 1 / Float(channels)
        if interleaved {
            let frames = min(capacity, Int(list[0].mDataByteSize) / (MemoryLayout<Float>.size * channels))
            let samples = first.assumingMemoryBound(to: Float.self)
            for frame in 0..<frames {
                var sum: Float = 0
                for channel in 0..<channels { sum += samples[frame * channels + channel] }
                buffer[frame] = sum * scale
            }
            ring.write(UnsafeBufferPointer(start: buffer, count: frames))
        } else {
            let frames = min(capacity, Int(list[0].mDataByteSize) / MemoryLayout<Float>.size)
            for frame in 0..<frames {
                var sum: Float = 0
                for channel in 0..<min(channels, list.count) {
                    if let data = list[channel].mData { sum += data.assumingMemoryBound(to: Float.self)[frame] }
                }
                buffer[frame] = sum * scale
            }
            ring.write(UnsafeBufferPointer(start: buffer, count: frames))
        }
    }

    // MARK: Core Audio queries

    private func processObject(for pid: pid_t) throws(Failure) -> AudioObjectID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var process = AudioObjectID(kAudioObjectUnknown)
        var pidValue = pid
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<pid_t>.size), &pidValue, &size, &process)
        guard status == noErr else { throw Self.failure(for: status) }
        return process
    }

    private func tapFormat() throws(Failure) -> AudioStreamBasicDescription {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &format)
        guard status == noErr else { throw Self.failure(for: status) }
        return format
    }

    private func defaultOutputUID() throws(Failure) -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        guard status == noErr else { throw Self.failure(for: status) }

        address.mSelector = kAudioDevicePropertyDeviceUID
        var uid: CFString = "" as CFString
        size = UInt32(MemoryLayout<CFString>.size)
        status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid)
        guard status == noErr else { throw Self.failure(for: status) }
        return uid as String
    }

    /// Maps a Core Audio status to a typed failure. Which status means "not permitted" is still to be recorded
    /// from the spike (tasks 1.1–1.2), so every failure is `unavailable` until then.
    static func failure(for status: OSStatus) -> Failure {
        .unavailable(status: status)
    }
}

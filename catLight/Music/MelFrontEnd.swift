import AVFoundation
import Accelerate
import Foundation

/// Resamples mono audio to 16 kHz and computes musicnn-compatible log-mel spectrogram patches:
/// 512-point STFT (Hann window), 256-sample hop, 96 Slaney mel bands (0–8 kHz),
/// `log10(10000 * power + 1)` compression, emitting 187-frame (3 s) patches every 0.5 s (31 frames).
final class MelFrontEnd {
    static let targetSampleRate = 16000.0
    static let fftSize = 512
    static let bins = fftSize / 2 + 1  // 257 (DC through Nyquist)
    static let hopSize = 256
    static let melBands = 96
    static let patchFrames = 187
    static let patchStrideFrames = 31  // ~0.496 s at 62.5 frames/s

    let inputSampleRate: Double
    private let converter: AVAudioConverter?
    private let inputFormat: AVAudioFormat
    private let outputFormat: AVAudioFormat

    private let log2Size = vDSP_Length(9)
    private let fftSetup: FFTSetup
    private let window: [Float]
    private let melFilterbank: [[Float]]  // [melBands][bins]

    private var pcm16k: [Float] = []
    private var melFrames: [[Float]] = []
    private var framesSinceLastPatch = 0

    init(inputSampleRate: Double) {
        self.inputSampleRate = inputSampleRate
        self.inputFormat = AVAudioFormat(standardFormatWithSampleRate: inputSampleRate, channels: 1)!
        self.outputFormat = AVAudioFormat(standardFormatWithSampleRate: Self.targetSampleRate, channels: 1)!
        self.converter =
            abs(inputSampleRate - Self.targetSampleRate) > 1.0
            ? AVAudioConverter(from: inputFormat, to: outputFormat)
            : nil

        guard let setup = vDSP_create_fftsetup(log2Size, FFTRadix(kFFTRadix2)) else {
            preconditionFailure("vDSP could not create a 512-point FFT setup")
        }
        self.fftSetup = setup

        var win = [Float](repeating: 0, count: Self.fftSize)
        vDSP_hann_window(&win, vDSP_Length(Self.fftSize), Int32(vDSP_HANN_NORM))
        self.window = win
        self.melFilterbank = Self.makeSlaneyMelFilterbank(
            sampleRate: Self.targetSampleRate, fftSize: Self.fftSize, melBands: Self.melBands)
    }

    deinit {
        vDSP_destroy_fftsetup(fftSetup)
    }

    /// Feeds mono samples at `inputSampleRate`. Returns any newly completed 187×96 log-mel patches (row-major).
    func push(_ samples: [Float]) -> [[Float]] {
        let resampled = resampleTo16k(samples)
        pcm16k.append(contentsOf: resampled)

        var patches: [[Float]] = []
        var offset = 0
        while pcm16k.count - offset >= Self.fftSize {
            let frame = computeMelFrame(pcm16k, offset: offset)
            melFrames.append(frame)
            if melFrames.count > Self.patchFrames {
                melFrames.removeFirst()
            }
            framesSinceLastPatch += 1
            if melFrames.count == Self.patchFrames && framesSinceLastPatch >= Self.patchStrideFrames {
                framesSinceLastPatch = 0
                var flat = [Float]()
                flat.reserveCapacity(Self.patchFrames * Self.melBands)
                for row in melFrames { flat.append(contentsOf: row) }
                patches.append(flat)
            }
            offset += Self.hopSize
        }
        if offset > 0 { pcm16k.removeFirst(offset) }
        return patches
    }

    /// Computes a single 187×96 log-mel patch directly from a 16 kHz mono buffer (for parity testing).
    func computePatch(from16k samples: [Float]) -> [Float] {
        var flat = [Float]()
        flat.reserveCapacity(Self.patchFrames * Self.melBands)
        for f in 0..<Self.patchFrames {
            let offset = f * Self.hopSize
            if offset + Self.fftSize <= samples.count {
                flat.append(contentsOf: computeMelFrame(samples, offset: offset))
            } else {
                flat.append(contentsOf: [Float](repeating: 0, count: Self.melBands))
            }
        }
        return flat
    }

    private func resampleTo16k(_ samples: [Float]) -> [Float] {
        guard let converter, !samples.isEmpty else { return samples }
        let inCount = AVAudioFrameCount(samples.count)
        guard let inBuf = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: inCount) else { return [] }
        inBuf.frameLength = inCount
        samples.withUnsafeBufferPointer { src in
            inBuf.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
        }

        let ratio = Self.targetSampleRate / inputSampleRate
        let outCap = AVAudioFrameCount(ceil(Double(samples.count) * ratio) + 32)
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: outCap) else { return [] }

        var provided = false
        var error: NSError?
        converter.convert(to: outBuf, error: &error) { _, outStatus in
            if provided {
                outStatus.pointee = .noDataNow
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return inBuf
        }
        let n = Int(outBuf.frameLength)
        guard n > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: outBuf.floatChannelData![0], count: n))
    }

    private func computeMelFrame(_ samples: [Float], offset: Int) -> [Float] {
        var windowed = [Float](repeating: 0, count: Self.fftSize)
        samples.withUnsafeBufferPointer { src in
            vDSP_vmul(src.baseAddress! + offset, 1, window, 1, &windowed, 1, vDSP_Length(Self.fftSize))
        }
        let half = Self.fftSize / 2
        var real = [Float](repeating: 0, count: half)
        var imag = [Float](repeating: 0, count: half)
        real.withUnsafeMutableBufferPointer { rBuf in
            imag.withUnsafeMutableBufferPointer { iBuf in
                var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                windowed.withUnsafeBufferPointer { wBuf in
                    wBuf.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(fftSetup, &split, 1, log2Size, FFTDirection(kFFTDirection_Forward))
            }
        }

        // Power spectrum (257 bins, scaling vDSP's 2x forward FFT factor -> /4 for power)
        var power = [Float](repeating: 0, count: Self.bins)
        power[0] = (real[0] * real[0]) * 0.25
        power[half] = (imag[0] * imag[0]) * 0.25
        for k in 1..<half {
            power[k] = (real[k] * real[k] + imag[k] * imag[k]) * 0.25
        }

        // Apply Slaney mel filterbank and log10(10000 * x + 1)
        var mel = [Float](repeating: 0, count: Self.melBands)
        for m in 0..<Self.melBands {
            var sum: Float = 0
            vDSP_dotpr(power, 1, melFilterbank[m], 1, &sum, vDSP_Length(Self.bins))
            mel[m] = log10f(10000.0 * max(0, sum) + 1.0)
        }
        return mel
    }

    /// Librosa-compatible Slaney mel filterbank (0 Hz to Nyquist).
    static func makeSlaneyMelFilterbank(sampleRate: Double, fftSize: Int, melBands: Int) -> [[Float]] {
        let bins = fftSize / 2 + 1
        let fMin = 0.0
        let fMax = sampleRate / 2.0

        func hzToMel(_ f: Double) -> Double {
            let fSp = 200.0 / 3.0
            let minLogHz = 1000.0
            let minLogMel = minLogHz / fSp
            let logStep = log(6.4) / 27.0
            return f >= minLogHz ? minLogMel + log(f / minLogHz) / logStep : f / fSp
        }

        func melToHz(_ m: Double) -> Double {
            let fSp = 200.0 / 3.0
            let minLogHz = 1000.0
            let minLogMel = minLogHz / fSp
            let logStep = log(6.4) / 27.0
            return m >= minLogMel ? minLogHz * exp(logStep * (m - minLogMel)) : m * fSp
        }

        let melMin = hzToMel(fMin)
        let melMax = hzToMel(fMax)
        let melPoints = (0...(melBands + 1)).map { i in
            melMin + Double(i) * (melMax - melMin) / Double(melBands + 1)
        }
        let hzPoints = melPoints.map(melToHz)
        let fftFreqs = (0..<bins).map { Double($0) * sampleRate / Double(fftSize) }

        var weights = [[Float]](repeating: [Float](repeating: 0, count: bins), count: melBands)
        for m in 0..<melBands {
            let fLeft = hzPoints[m]
            let fCenter = hzPoints[m + 1]
            let fRight = hzPoints[m + 2]
            let enorm = 2.0 / max(1e-12, fRight - fLeft)
            for k in 0..<bins {
                let f = fftFreqs[k]
                let lower = (f - fLeft) / max(1e-12, fCenter - fLeft)
                let upper = (fRight - f) / max(1e-12, fRight - fCenter)
                let w = max(0.0, min(lower, upper)) * enorm
                weights[m][k] = Float(w)
            }
        }
        return weights
    }
}

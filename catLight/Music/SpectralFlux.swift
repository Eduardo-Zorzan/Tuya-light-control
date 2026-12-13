import Accelerate
import Foundation

/// Onset strength per hop: Hann window of 1024 samples, vDSP real FFT, log-compressed magnitudes and
/// half-wave-rectified spectral flux (only rises count). Flux peaks when a transient sits near the window centre,
/// so a frame's centre time is the onset time to within half a hop (about 6 ms at 44.1 kHz).
///
/// Owned by one analysis task. It keeps FFT buffers and the previous spectrum, so it is not shareable.
final class SpectralFlux {
    static let windowSize = 1024
    static let bins = windowSize / 2
    /// Magnitude scale before the logarithm: small magnitudes stay linear, loud ones are compressed.
    static let compression: Float = 100

    private let log2Size = vDSP_Length(10)
    private let setup: FFTSetup
    private let window: UnsafeMutablePointer<Float>
    private let windowed: UnsafeMutablePointer<Float>
    private let realPart: UnsafeMutablePointer<Float>
    private let imagPart: UnsafeMutablePointer<Float>
    private let levels: UnsafeMutablePointer<Float>
    private let previous: UnsafeMutablePointer<Float>

    init() {
        guard let setup = vDSP_create_fftsetup(log2Size, FFTRadix(kFFTRadix2)) else {
            preconditionFailure("vDSP could not create a 1024-point FFT setup")
        }
        self.setup = setup
        window = .allocate(capacity: Self.windowSize)
        vDSP_hann_window(window, vDSP_Length(Self.windowSize), Int32(vDSP_HANN_NORM))
        windowed = .allocate(capacity: Self.windowSize)
        realPart = .allocate(capacity: Self.bins)
        imagPart = .allocate(capacity: Self.bins)
        levels = .allocate(capacity: Self.bins)
        previous = .allocate(capacity: Self.bins)
        realPart.initialize(repeating: 0, count: Self.bins)
        imagPart.initialize(repeating: 0, count: Self.bins)
        levels.initialize(repeating: 0, count: Self.bins)
        previous.initialize(repeating: 0, count: Self.bins)
        windowed.initialize(repeating: 0, count: Self.windowSize)
    }

    deinit {
        vDSP_destroy_fftsetup(setup)
        window.deallocate()
        windowed.deallocate()
        realPart.deallocate()
        imagPart.deallocate()
        levels.deallocate()
        previous.deallocate()
    }

    /// Magnitudes of the most recent 1024-point FFT (`bins` = 512 values, valid until the next `flux(of:)` call).
    var magnitudes: UnsafeBufferPointer<Float> {
        UnsafeBufferPointer(start: levels, count: Self.bins)
    }

    /// Runs the 1024-point FFT once, updates `magnitudes`, and returns the spectral flux from the previous window.
    /// `samples` must hold `windowSize` values.
    func flux(of samples: UnsafePointer<Float>) -> Float {
        let n = vDSP_Length(Self.windowSize)
        vDSP_vmul(samples, 1, window, 1, windowed, 1, n)
        var split = DSPSplitComplex(realp: realPart, imagp: imagPart)
        windowed.withMemoryRebound(to: DSPComplex.self, capacity: Self.bins) {
            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(Self.bins))
        }
        vDSP_fft_zrip(setup, &split, 1, log2Size, FFTDirection(kFFTDirection_Forward))
        vDSP_zvabs(&split, 1, levels, 1, vDSP_Length(Self.bins))
        return flux(from: magnitudes)
    }

    /// Half-wave-rectified log-compressed spectral flux from precomputed FFT magnitudes (`bins` values).
    func flux(from mags: UnsafeBufferPointer<Float>) -> Float {
        var flux: Float = 0
        for k in 0..<Self.bins {
            let level = logf(1 + Self.compression * mags[k])
            let rise = level - previous[k]
            if rise > 0 { flux += rise }
            previous[k] = level
        }
        return flux
    }
}

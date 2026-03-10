//
//  FFTPitchDetector.swift
//  PianoTranscriber
//
//  Pure Apple-framework pitch detector using vDSP (Accelerate).
//
//  Pipeline
//  ────────
//  1. Hann window           — vDSP_hann_window / vDSP_vmul
//  2. Real FFT              — vDSP_fft_zrip (in-place, O(n log n))
//  3. Magnitude spectrum    — vDSP_zvabs
//  4. Harmonic Product      — multiply spectrum with 2×/3×/4×/5× downsampled
//     Spectrum (HPS)          versions → the bin with the most energy across
//                             harmonics is the fundamental
//  5. Parabolic interpolation for sub-bin frequency accuracy
//
//  Why HPS instead of YIN?
//  ───────────────────────
//  • HPS is O(n log n) thanks to the FFT; YIN was O(n²).
//  • All maths delegate to Accelerate SIMD intrinsics → runs on the Neural
//    Engine / AMX units on Apple Silicon with essentially zero CPU load.
//  • Works great for pitched instruments like piano.
//
//  Why a 4 096-sample window?
//  ──────────────────────────
//  Frequency resolution = sampleRate / fftSize = 44 100 / 4 096 ≈ 10.8 Hz.
//  Piano A0 = 27.5 Hz, so we need ~10 Hz resolution to tell A0 from B♭0.
//  A 2 048-sample window gives only 21.5 Hz resolution (too coarse for the
//  bottom octave).  With a hop of 512 samples the latency is still just 12 ms.
//

import AVFoundation
import Accelerate

final class FFTPitchDetector: PitchDetector, @unchecked Sendable {

    // MARK: - Constants (set once in init, then read-only)

    private let fftSize:      Int
    private let halfSize:     Int
    private let log2n:        vDSP_Length
    // FFTSetup is OpaquePointer — not Sendable — so it gets @MainActor isolation
    // by default (SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor).  Mark it
    // nonisolated(unsafe) so nonisolated func detectPitch can use it.
    // Safety: written once in init, never mutated afterwards.
    nonisolated(unsafe) private let fftSetup:  FFTSetup
    private let hannWindow:   [Float]           // [Float] is Sendable — no annotation needed
    private let minFrequency: Double
    private let maxFrequency: Double

    // MARK: - Init

    init(
        fftSize:      Int    = 4096,
        minFrequency: Double = 27.5,    // A0
        maxFrequency: Double = 4200.0   // just above C8
    ) {
        precondition(fftSize > 0 && (fftSize & (fftSize - 1)) == 0,
                     "fftSize must be a power of two")

        self.fftSize      = fftSize
        self.halfSize     = fftSize / 2
        self.log2n        = vDSP_Length(log2(Double(fftSize)))
        self.fftSetup     = vDSP_create_fftsetup(vDSP_Length(log2(Double(fftSize))),
                                                  FFTRadix(kFFTRadix2))!
        self.minFrequency = minFrequency
        self.maxFrequency = maxFrequency

        // Precompute normalised Hann window
        var win = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&win, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        self.hannWindow = win
    }

    deinit {
        vDSP_destroy_fftsetup(fftSetup)
    }

    // MARK: - PitchDetector

    nonisolated func detectPitch(from buffer: AVAudioPCMBuffer) -> Double? {
        guard let channelData = buffer.floatChannelData?[0] else { return nil }

        let frameCount = Int(buffer.frameLength)
        let sampleRate = buffer.format.sampleRate

        guard frameCount >= fftSize else { return nil }

        // ── 1. Apply Hann window ─────────────────────────────────────────────
        var windowed = [Float](repeating: 0, count: fftSize)
        vDSP_vmul(channelData, 1, hannWindow, 1, &windowed, 1, vDSP_Length(fftSize))

        // Gate on RMS — filter near-silence (finger noise, room hum)
        var rms: Float = 0
        vDSP_rmsqv(windowed, 1, &rms, vDSP_Length(fftSize))
        guard rms > 0.003 else { return nil }

        // ── 2. Real FFT via vDSP_fft_zrip ───────────────────────────────────
        // vDSP_fft_zrip expects N/2 complex interleaved from the N real samples.
        var realp     = [Float](repeating: 0, count: halfSize)
        var imagp     = [Float](repeating: 0, count: halfSize)
        var magnitude = [Float](repeating: 0, count: halfSize)

        realp.withUnsafeMutableBufferPointer { rBuf in
            imagp.withUnsafeMutableBufferPointer { iBuf in
                var sc = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)

                // Pack real samples → split-complex (every 2 floats = 1 complex)
                windowed.withUnsafeBytes { raw in
                    vDSP_ctoz(raw.bindMemory(to: DSPComplex.self).baseAddress!,
                              2, &sc, 1, vDSP_Length(halfSize))
                }

                vDSP_fft_zrip(fftSetup, &sc, 1, log2n, FFTDirection(FFT_FORWARD))

                // ── 3. Magnitude spectrum ────────────────────────────────────
                vDSP_zvabs(&sc, 1, &magnitude, 1, vDSP_Length(halfSize))
            }
        }

        // Normalise (vDSP_fft_zrip output is scaled by 2)
        var scale: Float = 0.5 / Float(fftSize)
        vDSP_vsmul(magnitude, 1, &scale, &magnitude, 1, vDSP_Length(halfSize))

        // ── 4. Harmonic Product Spectrum (HPS) ───────────────────────────────
        // Frequency-bin bounds
        let minBin = max(1, Int(minFrequency * Double(fftSize) / sampleRate))
        let maxBin = min(halfSize - 2,
                         Int(maxFrequency * Double(fftSize) / sampleRate))
        guard minBin < maxBin else { return nil }

        // Build HPS: multiply each bin with the same bin in 2×, 3×, 4×, 5×
        // downsampled spectra.  Use a fresh copy so we don't corrupt `magnitude`.
        var hps = [Float](repeating: 0, count: halfSize)
        for bin in minBin...maxBin { hps[bin] = magnitude[bin] }

        for h in 2...5 {
            for bin in minBin...maxBin {
                let upBin = bin * h
                guard upBin < halfSize else { break }
                hps[bin] *= magnitude[upBin]
            }
        }

        // ── Peak search ──────────────────────────────────────────────────────
        var peakBin = minBin
        var peakVal: Float = 0
        for bin in minBin...maxBin {
            if hps[bin] > peakVal {
                peakVal = hps[bin]
                peakBin = bin
            }
        }
        guard peakVal > 0, peakBin > minBin, peakBin < maxBin else { return nil }

        // ── 5. Parabolic interpolation for sub-bin accuracy ──────────────────
        let refinedBin = parabolicInterp(hps, bin: peakBin)
        let frequency  = refinedBin * sampleRate / Double(fftSize)

        guard frequency >= minFrequency, frequency <= maxFrequency,
              frequency.isFinite else { return nil }

        return frequency
    }

    // MARK: - Private

    private nonisolated func parabolicInterp(_ v: [Float], bin: Int) -> Double {
        let s0 = Double(v[bin - 1])
        let s1 = Double(v[bin])
        let s2 = Double(v[bin + 1])
        let denom = s0 - 2.0 * s1 + s2
        guard abs(denom) > 1e-15 else { return Double(bin) }
        return Double(bin) - 0.5 * (s2 - s0) / denom
    }
}

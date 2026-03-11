//
//  YINPitchDetector.swift
//  PianoTranscriber
//
//  YIN algorithm for fundamental frequency estimation, accelerated with vDSP.
//  Based on: de Cheveigné, A. & Kawahara, H. (2002).
//  "YIN, a fundamental frequency estimator for speech and music."
//
//  Performance notes
//  ─────────────────
//  The naive YIN difference function is O(n²) in pure Swift.  Here the inner
//  loop is replaced with two vDSP calls (vDSP_vsub + vDSP_svesq), giving
//  ~10-20× speedup on Apple Silicon for a 2048-sample window.
//  All arithmetic stays in Float (32-bit) — plenty of precision for pitch
//  detection and half the data bandwidth of Double.
//

import AVFoundation
import Accelerate

final class YINPitchDetector: PitchDetector, @unchecked Sendable {

    // MARK: - Configuration

    /// Absolute threshold for the cumulative mean normalized difference function.
    /// Lower = stricter detection. 0.12 catches piano notes well.
    private let threshold: Float

    /// Minimum detectable frequency (piano A0 = 27.5 Hz).
    private let minFrequency: Double

    /// Maximum detectable frequency (piano C8 = 4186 Hz).
    private let maxFrequency: Double

    // MARK: - Init

    init(
        threshold: Float  = 0.12,
        minFrequency: Double = 27.5,
        maxFrequency: Double = 4200.0
    ) {
        self.threshold    = threshold
        self.minFrequency = minFrequency
        self.maxFrequency = maxFrequency
    }

    // MARK: - PitchDetector

    nonisolated func detectPitch(from buffer: AVAudioPCMBuffer) -> Double? {
        guard let channelData = buffer.floatChannelData?[0] else { return nil }

        let frameCount = Int(buffer.frameLength)
        let sampleRate = buffer.format.sampleRate

        // Need at least enough samples for the lowest frequency
        let minRequiredFrames = Int(sampleRate / minFrequency) * 2
        guard frameCount >= minRequiredFrames else { return nil }

        let halfLength = frameCount / 2
        let samples    = Array(UnsafeBufferPointer(start: channelData, count: frameCount))

        // Gate on RMS — allow quieter playing while still filtering silence.
        let rms = computeRMS(samples, count: halfLength)
        guard rms > 0.002 else { return nil }

        // Lag bounds
        let minLag = max(2, Int(sampleRate / maxFrequency))
        let maxLag = min(halfLength - 1, Int(sampleRate / minFrequency))
        guard minLag < maxLag else { return nil }

        // ── Step 1: Difference function d(τ) via vDSP ────────────────────────
        // d(τ) = Σ (x[j] − x[j+τ])²  for j = 0 …  halfLength-1
        // Per-tau: subtract shifted slice, then dot-product-with-self.
        var difference = [Float](repeating: 0.0, count: halfLength)
        var diffBuf    = [Float](repeating: 0.0, count: halfLength)

        for tau in 1 ..< maxLag {
            // diffBuf = samples[0..<half] - samples[tau..<tau+half]
            vDSP_vsub(samples, 1, samples.withUnsafeBufferPointer { $0.baseAddress! + tau }, 1,
                      &diffBuf, 1, vDSP_Length(halfLength))
            vDSP_svesq(diffBuf, 1, &difference[tau], vDSP_Length(halfLength))
        }

        // ── Step 2: Cumulative mean normalised difference function (CMNDF) ───
        var cmndf = [Float](repeating: 0.0, count: halfLength)
        cmndf[0]  = 1.0

        var runningSum: Float = 0.0
        for tau in 1 ..< halfLength {
            runningSum += difference[tau]
            cmndf[tau]  = runningSum > 0
                ? difference[tau] * Float(tau) / runningSum
                : 1.0
        }

        // ── Step 3: Absolute threshold ───────────────────────────────────────
        var bestTau = -1

        for tau in minLag ..< maxLag {
            if cmndf[tau] < threshold {
                // Walk forward to find the bottom of this dip
                var localMin    = tau
                var localMinVal = cmndf[tau]
                var t = tau + 1
                while t < maxLag, cmndf[t] < localMinVal {
                    localMinVal = cmndf[t]
                    localMin    = t
                    t += 1
                }
                bestTau = localMin
                break
            }
        }

        guard bestTau > 0 else { return nil }

        // ── Step 4: Octave correction ────────────────────────────────────────
        // YIN can lock on the 2nd period → pitch sounds one octave too low.
        // If tau/2 is also a valid dip, the fundamental is at the shorter lag.
        let halfTau = bestTau / 2
        if halfTau >= minLag, halfTau < cmndf.count,
           cmndf[halfTau] < threshold * 1.8 {
            bestTau = halfTau
        }

        // ── Step 5: Parabolic interpolation for sub-sample accuracy ──────────
        let refinedTau = parabolicInterp(cmndf, tau: bestTau)
        let frequency  = sampleRate / refinedTau

        guard frequency >= minFrequency, frequency <= maxFrequency,
              frequency.isFinite else { return nil }

        return frequency
    }

    // MARK: - Private helpers

    private nonisolated func computeRMS(_ samples: [Float], count: Int) -> Float {
        guard count > 0 else { return 0 }
        var sumSq: Float = 0
        vDSP_svesq(samples, 1, &sumSq, vDSP_Length(count))
        return sqrt(sumSq / Float(count))
    }

    private nonisolated func parabolicInterp(_ values: [Float], tau: Int) -> Double {
        guard tau > 0, tau < values.count - 1 else { return Double(tau) }
        let s0 = Double(values[tau - 1])
        let s1 = Double(values[tau])
        let s2 = Double(values[tau + 1])
        let denom = 2.0 * s1 - s2 - s0
        guard abs(denom) > 1e-12 else { return Double(tau) }
        return Double(tau) + (s2 - s0) / (2.0 * denom)
    }
}

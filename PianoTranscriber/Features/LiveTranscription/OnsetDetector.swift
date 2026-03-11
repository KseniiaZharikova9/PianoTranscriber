//
//  OnsetDetector.swift
//  PianoTranscriber
//
//  Onset detection using spectral flux and high-frequency content (HFC).
//  Based on Magenta's onsets-and-frames approach for accurate note timing.
//
//  Algorithm:
//  1. Compute magnitude spectrum via FFT
//  2. Calculate spectral flux (change between frames)
//  3. Calculate HFC (weighted by frequency)
//  4. Combine both metrics with adaptive thresholding
//  5. Peak picking to identify actual onset moments
//

import AVFoundation
import Accelerate

/// Represents a detected note onset (attack).
struct OnsetEvent: Sendable {
    let timestamp: TimeInterval
    let spectralFlux: Float
    let hfc: Float
    let confidence: Double
}

/// Detects note onsets (attack moments) in audio signal.
final class OnsetDetector: @unchecked Sendable {
    
    // MARK: - Configuration
    
    /// Spectral flux threshold (adaptive, scales with signal level).
    private let fluxThreshold: Float = 0.15
    
    /// HFC threshold multiplier.
    private let hfcThreshold: Float = 0.2
    
    /// Minimum time between consecutive onsets (seconds) to prevent duplicates.
    private let minOnsetInterval: TimeInterval = 0.03  // 30 ms
    
    /// Number of frames to keep for median filtering.
    private let historySize = 5
    
    // MARK: - State
    
    private var previousSpectrum: [Float] = []
    private var fluxHistory: [Float] = []
    private var hfcHistory: [Float] = []
    private var lastOnsetTime: TimeInterval = 0
    
    // MARK: - FFT setup
    
    private var fftSetup: vDSP_DFT_Setup?
    private let fftSize = 2048
    private var window: [Float] = []
    
    init() {
        fftSetup = vDSP_DFT_zop_CreateSetup(
            nil,
            vDSP_Length(fftSize),
            .FORWARD
        )
        
        // Hann window for better frequency resolution
        window = [Float](unsafeUninitializedCapacity: fftSize) { buffer, count in
            if let windowPtr = buffer.baseAddress {
                vDSP_hann_window(windowPtr, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
            }
            count = fftSize
        }
    }
    
    deinit {
        if let setup = fftSetup {
            vDSP_DFT_DestroySetup(setup)
        }
    }
    
    // MARK: - Onset Detection
    
    /// Process audio buffer and return onset timestamp if detected.
    /// Returns nil if no onset detected in this frame.
    nonisolated func detectOnset(
        from buffer: AVAudioPCMBuffer,
        at timestamp: TimeInterval
    ) -> OnsetEvent? {
        guard let channelData = buffer.floatChannelData?[0] else { return nil }
        
        let frameCount = Int(buffer.frameLength)
        guard frameCount >= fftSize else { return nil }
        
        // Use most recent fftSize samples
        let samples = Array(UnsafeBufferPointer(
            start: channelData,
            count: min(frameCount, fftSize)
        ))
        
        // Compute magnitude spectrum
        let spectrum = computeMagnitudeSpectrum(samples)
        
        // Calculate onset detection metrics
        let flux = computeSpectralFlux(spectrum)
        let hfc = computeHFC(spectrum)
        
        // Update history
        fluxHistory.append(flux)
        hfcHistory.append(hfc)
        
        if fluxHistory.count > historySize {
            fluxHistory.removeFirst()
            hfcHistory.removeFirst()
        }
        
        // Adaptive thresholding
        let medianFlux = median(fluxHistory)
        let medianHFC = median(hfcHistory)
        
        let fluxThresh = medianFlux * (1.0 + fluxThreshold)
        let hfcThresh = medianHFC * (1.0 + hfcThreshold)
        
        // Combined onset detection
        let isFluxOnset = flux > fluxThresh
        let isHFCOnset = hfc > hfcThresh
        
        // Time gate to prevent duplicate onsets
        let timeSinceLastOnset = timestamp - lastOnsetTime
        let allowOnset = timeSinceLastOnset >= minOnsetInterval
        
        if (isFluxOnset || isHFCOnset) && allowOnset {
            lastOnsetTime = timestamp
            
            // Combined confidence metric
            let fluxConfidence = flux / max(fluxThresh, 1e-6)
            let hfcConfidence = hfc / max(hfcThresh, 1e-6)
            let confidence = min((fluxConfidence + hfcConfidence) / 2.0, 1.0)
            
            return OnsetEvent(
                timestamp: timestamp,
                spectralFlux: flux,
                hfc: hfc,
                confidence: Double(confidence)
            )
        }
        
        previousSpectrum = spectrum
        return nil
    }
    
    // MARK: - Spectral Analysis
    
    private nonisolated func computeMagnitudeSpectrum(_ samples: [Float]) -> [Float] {
        guard let setup = fftSetup else { return [] }
        
        var input = samples
        if input.count < fftSize {
            input.append(contentsOf: [Float](repeating: 0, count: fftSize - input.count))
        }
        
        // Apply window
        var windowed = [Float](repeating: 0, count: fftSize)
        vDSP_vmul(input, 1, window, 1, &windowed, 1, vDSP_Length(fftSize))
        
        // Split into real and imaginary
        var realIn = [Float](repeating: 0, count: fftSize)
        var imagIn = [Float](repeating: 0, count: fftSize)
        
        // Copy windowed samples to real input
        for i in 0..<fftSize {
            realIn[i] = windowed[i]
        }
        
        // FFT output buffers
        var realOut = [Float](repeating: 0, count: fftSize)
        var imagOut = [Float](repeating: 0, count: fftSize)
        
        // Execute DFT
        realIn.withUnsafeBufferPointer { realInPtr in
            imagIn.withUnsafeBufferPointer { imagInPtr in
                realOut.withUnsafeMutableBufferPointer { realOutPtr in
                    imagOut.withUnsafeMutableBufferPointer { imagOutPtr in
                        vDSP_DFT_Execute(setup, realInPtr.baseAddress!, imagInPtr.baseAddress!, realOutPtr.baseAddress!, imagOutPtr.baseAddress!)
                    }
                }
            }
        }
        
        // Compute magnitude
        var magnitude = [Float](repeating: 0, count: fftSize / 2)
        
        for i in 0..<(fftSize / 2) {
            magnitude[i] = sqrt(realOut[i] * realOut[i] + imagOut[i] * imagOut[i])
        }
        
        return magnitude
    }
    
    private nonisolated func computeSpectralFlux(_ spectrum: [Float]) -> Float {
        guard !previousSpectrum.isEmpty, previousSpectrum.count == spectrum.count else {
            return 0
        }
        
        var flux: Float = 0
        
        // Sum of positive differences (rectified flux)
        for i in 0..<spectrum.count {
            let diff = spectrum[i] - previousSpectrum[i]
            if diff > 0 {
                flux += diff
            }
        }
        
        return flux / Float(spectrum.count)
    }
    
    private nonisolated func computeHFC(_ spectrum: [Float]) -> Float {
        var hfc: Float = 0
        
        // High-frequency content: magnitude weighted by bin number
        for (i, mag) in spectrum.enumerated() {
            hfc += mag * Float(i + 1)
        }
        
        return hfc / Float(spectrum.count)
    }
    
    private nonisolated func median(_ values: [Float]) -> Float {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 0
            ? (sorted[mid - 1] + sorted[mid]) / 2.0
            : sorted[mid]
    }
    
    func reset() {
        previousSpectrum.removeAll()
        fluxHistory.removeAll()
        hfcHistory.removeAll()
        lastOnsetTime = 0
    }
}

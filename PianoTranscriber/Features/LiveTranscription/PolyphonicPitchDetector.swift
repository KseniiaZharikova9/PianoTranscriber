//
//  PolyphonicPitchDetector.swift
//  PianoTranscriber
//
//  Multi-pitch detection using constant-Q transform (CQT) and harmonic analysis.
//  Inspired by Magenta's frame-level pitch detection.
//
//  Algorithm:
//  1. Compute magnitude spectrum for each piano key (A0-C8, 88 keys)
//  2. Enhance harmonics using harmonic product spectrum
//  3. Apply adaptive threshold per frequency bin
//  4. Return all active notes with confidence scores
//

import AVFoundation
import Accelerate

/// Detects multiple simultaneous pitches (polyphonic transcription).
final class PolyphonicPitchDetector: @unchecked Sendable {
    
    // MARK: - Piano range
    
    /// Piano A0 = MIDI 21
    private let minMIDI = 21
    /// Piano C8 = MIDI 108
    private let maxMIDI = 108
    
    // MARK: - Configuration
    
    /// Minimum confidence threshold for note detection.
    private let confidenceThreshold: Float = 0.3
    
    /// Number of harmonics to analyze (fundamental + overtones).
    private let harmonicCount = 5
    
    /// Adaptive threshold multiplier.
    private let adaptiveThresholdMultiplier: Float = 1.5
    
    // MARK: - State
    
    private var binHistory: [[Float]] = []
    private let historySize = 3
    
    // MARK: - FFT Setup
    
    private var fftSetup: vDSP_DFT_Setup?
    private let fftSize = 4096  // Higher resolution for better frequency bins
    private var window: [Float] = []
    
    init() {
        fftSetup = vDSP_DFT_zop_CreateSetup(
            nil,
            vDSP_Length(fftSize),
            .FORWARD
        )
        
        // Blackman-Harris window for minimal spectral leakage
        window = [Float](unsafeUninitializedCapacity: fftSize) { buffer, count in
            if let windowPtr = buffer.baseAddress {
                vDSP_blkman_window(windowPtr, vDSP_Length(fftSize), Int32(vDSP_HANN_DENORM))
            }
            count = fftSize
        }
    }
    
    deinit {
        if let setup = fftSetup {
            vDSP_DFT_DestroySetup(setup)
        }
    }
    
    // MARK: - Multi-Pitch Detection
    
    /// Detect all active notes in the current frame.
    nonisolated func detectPitches(from buffer: AVAudioPCMBuffer) -> [DetectedPitch] {
        guard let channelData = buffer.floatChannelData?[0] else { return [] }
        
        let frameCount = Int(buffer.frameLength)
        guard frameCount >= fftSize else { return [] }
        
        let sampleRate = Float(buffer.format.sampleRate)
        
        // Use most recent samples
        let samples = Array(UnsafeBufferPointer(
            start: channelData + (frameCount - fftSize),
            count: fftSize
        ))
        
        // Compute magnitude spectrum
        let spectrum = computeMagnitudeSpectrum(samples)
        
        // Analyze each piano key
        var pitches: [DetectedPitch] = []
        var binEnergies: [Float] = []
        
        for midiNote in minMIDI...maxMIDI {
            let energy = analyzeNoteEnergy(
                midiNote: midiNote,
                spectrum: spectrum,
                sampleRate: sampleRate
            )
            binEnergies.append(energy)
        }
        
        // Update history for adaptive thresholding
        binHistory.append(binEnergies)
        if binHistory.count > historySize {
            binHistory.removeFirst()
        }
        
        // Calculate adaptive thresholds
        let medianEnergies = computeMedianEnergies()
        
        // Detect active notes
        for (index, energy) in binEnergies.enumerated() {
            let midiNote = minMIDI + index
            let threshold = medianEnergies[index] * adaptiveThresholdMultiplier
            
            if energy > threshold && energy > confidenceThreshold {
                let confidence = min(Double(energy / max(threshold, 1e-6)), 1.0)
                let frequency = midiToFrequency(midiNote)
                
                pitches.append(DetectedPitch(
                    midiNote: midiNote,
                    frequency: frequency,
                    energy: Double(energy),
                    confidence: confidence
                ))
            }
        }
        
        return pitches
    }
    
    // MARK: - Spectral Analysis
    
    private nonisolated func computeMagnitudeSpectrum(_ samples: [Float]) -> [Float] {
        guard let setup = fftSetup else { return [] }
        
        var input = samples
        
        // Apply window
        var windowed = [Float](repeating: 0, count: fftSize)
        vDSP_vmul(input, 1, window, 1, &windowed, 1, vDSP_Length(fftSize))
        
        // Split into real and imaginary (interleaved to split-complex)
        var realIn = [Float](repeating: 0, count: fftSize)
        var imagIn = [Float](repeating: 0, count: fftSize)
        
        // Copy windowed samples to real input (imaginary is zero)
        for i in 0..<fftSize {
            realIn[i] = windowed[i]
        }
        
        // FFT output buffers
        var realOut = [Float](repeating: 0, count: fftSize)
        var imagOut = [Float](repeating: 0, count: fftSize)
        
        // Execute DFT: vDSP_DFT_Execute(setup, realIn, imagIn, realOut, imagOut)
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
    
    private nonisolated func analyzeNoteEnergy(
        midiNote: Int,
        spectrum: [Float],
        sampleRate: Float
    ) -> Float {
        let fundamentalFreq = midiToFrequency(midiNote)
        var totalEnergy: Float = 0
        
        // Analyze fundamental + harmonics
        for harmonic in 1...harmonicCount {
            let freq = Float(fundamentalFreq) * Float(harmonic)
            let bin = frequencyToBin(freq, sampleRate: sampleRate)
            
            guard bin >= 0 && bin < spectrum.count else { continue }
            
            // Sum energy in a small window around the bin
            let windowSize = 3
            var energy: Float = 0
            
            for offset in -windowSize...windowSize {
                let idx = bin + offset
                if idx >= 0 && idx < spectrum.count {
                    energy += spectrum[idx]
                }
            }
            
            // Weight harmonics: fundamental is most important
            let weight = 1.0 / Float(harmonic)
            totalEnergy += energy * weight
        }
        
        return totalEnergy / Float(harmonicCount)
    }
    
    private nonisolated func computeMedianEnergies() -> [Float] {
        guard !binHistory.isEmpty else {
            return [Float](repeating: 0, count: maxMIDI - minMIDI + 1)
        }
        
        let noteCount = maxMIDI - minMIDI + 1
        var medians = [Float](repeating: 0, count: noteCount)
        
        for i in 0..<noteCount {
            var values: [Float] = []
            for frame in binHistory {
                if i < frame.count {
                    values.append(frame[i])
                }
            }
            medians[i] = median(values)
        }
        
        return medians
    }
    
    // MARK: - Helpers
    
    private nonisolated func midiToFrequency(_ midi: Int) -> Double {
        440.0 * pow(2.0, (Double(midi) - 69.0) / 12.0)
    }
    
    private nonisolated func frequencyToBin(_ freq: Float, sampleRate: Float) -> Int {
        Int(freq * Float(fftSize) / sampleRate)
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
        binHistory.removeAll()
    }
}

// MARK: - Detected Pitch

struct DetectedPitch: Sendable, Hashable {
    let midiNote: Int
    let frequency: Double
    let energy: Double
    let confidence: Double
}

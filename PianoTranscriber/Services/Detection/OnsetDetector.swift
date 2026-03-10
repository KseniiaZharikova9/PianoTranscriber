//
//  OnsetDetector.swift
//  PianoTranscriber
//
//  Placeholder for future spectral-flux based onset detection.
//  For v1, onset detection is handled by NoteSegmentationEngine.
//

import AVFoundation

protocol OnsetDetector: Sendable {
    func detectOnset(from buffer: AVAudioPCMBuffer) -> Bool
}

/// Simple energy-based onset detector for v1.
final class EnergyOnsetDetector: OnsetDetector, @unchecked Sendable {
    // Mutated only from the audio tap thread via detectOnset.
    nonisolated(unsafe) private var previousRMS: Float = 0
    private let onsetThresholdRatio: Float = 3.0

    nonisolated func detectOnset(from buffer: AVAudioPCMBuffer) -> Bool {
        guard let channelData = buffer.floatChannelData?[0] else { return false }

        let frameCount = Int(buffer.frameLength)
        let samples = UnsafeBufferPointer(start: channelData, count: frameCount)

        var sum: Float = 0
        for sample in samples {
            sum += sample * sample
        }
        let rms = sqrt(sum / Float(frameCount))

        let isOnset = previousRMS > 0.001
            && rms > previousRMS * onsetThresholdRatio
            && rms > 0.02

        previousRMS = rms
        return isOnset
    }
}

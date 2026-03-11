//
//  TranscriptionSettings.swift
//  PianoTranscriber
//
//  Centralized configuration for note detection algorithms.
//  Allows fine-tuning detection parameters for different scenarios.
//

import Foundation

/// Configuration presets for different use cases.
enum TranscriptionPreset: String, CaseIterable, Sendable {
    case standard    = "Standard"
    case sensitive   = "High Sensitivity"
    case performance = "Live Performance"
    case practice    = "Practice Mode"
    case custom      = "Custom"
    
    var description: String {
        switch self {
        case .standard:
            return "Balanced accuracy and responsiveness"
        case .sensitive:
            return "Catches quiet notes, may have false positives"
        case .performance:
            return "Optimized for concert recordings"
        case .practice:
            return "Best for learning and slow practice"
        case .custom:
            return "Manual configuration"
        }
    }
}

/// Global settings for transcription engine.
@Observable
final class TranscriptionSettings {
    
    // MARK: - Preset
    
    var currentPreset: TranscriptionPreset = .standard {
        didSet {
            if currentPreset != .custom {
                applyPreset(currentPreset)
            }
        }
    }
    
    // MARK: - Onset Detection Settings
    
    var onsetFluxThreshold: Float = 0.15
    var onsetHFCThreshold: Float = 0.2
    var minOnsetInterval: TimeInterval = 0.03
    
    // MARK: - Polyphonic Detection Settings
    
    var polyConfidenceThreshold: Float = 0.3
    var harmonicCount: Int = 5
    var fftSize: Int = 4096
    
    // MARK: - Segmentation Settings
    
    var minNoteDuration: TimeInterval = 0.05
    var maxGapDuration: TimeInterval = 0.15
    var energyDecayThreshold: Double = 0.4
    
    // MARK: - Quantization Settings
    
    var chordThreshold: TimeInterval = 0.05
    var quantizationGrid: QuantizationGrid = .sixteenth
    var enableAutoQuantization: Bool = true
    
    // MARK: - Preset Application
    
    func applyPreset(_ preset: TranscriptionPreset) {
        switch preset {
        case .standard:
            applyStandardSettings()
        case .sensitive:
            applySensitiveSettings()
        case .performance:
            applyPerformanceSettings()
        case .practice:
            applyPracticeSettings()
        case .custom:
            break  // Keep current settings
        }
    }
    
    private func applyStandardSettings() {
        // Balanced settings
        onsetFluxThreshold = 0.15
        onsetHFCThreshold = 0.2
        minOnsetInterval = 0.03
        
        polyConfidenceThreshold = 0.3
        harmonicCount = 5
        fftSize = 4096
        
        minNoteDuration = 0.05
        maxGapDuration = 0.15
        energyDecayThreshold = 0.4
        
        chordThreshold = 0.05
        quantizationGrid = .sixteenth
        enableAutoQuantization = true
    }
    
    private func applySensitiveSettings() {
        // Lower thresholds for quiet playing
        onsetFluxThreshold = 0.10
        onsetHFCThreshold = 0.15
        minOnsetInterval = 0.025
        
        polyConfidenceThreshold = 0.2
        harmonicCount = 6
        fftSize = 4096
        
        minNoteDuration = 0.04
        maxGapDuration = 0.12
        energyDecayThreshold = 0.35
        
        chordThreshold = 0.06
        quantizationGrid = .sixteenth
        enableAutoQuantization = true
    }
    
    private func applyPerformanceSettings() {
        // Stricter thresholds for clean recordings
        onsetFluxThreshold = 0.20
        onsetHFCThreshold = 0.25
        minOnsetInterval = 0.03
        
        polyConfidenceThreshold = 0.35
        harmonicCount = 5
        fftSize = 8192  // Higher resolution
        
        minNoteDuration = 0.06
        maxGapDuration = 0.18
        energyDecayThreshold = 0.45
        
        chordThreshold = 0.04
        quantizationGrid = .thirtySecond
        enableAutoQuantization = true
    }
    
    private func applyPracticeSettings() {
        // Optimized for learning (more forgiving)
        onsetFluxThreshold = 0.12
        onsetHFCThreshold = 0.18
        minOnsetInterval = 0.04
        
        polyConfidenceThreshold = 0.25
        harmonicCount = 5
        fftSize = 4096
        
        minNoteDuration = 0.08  // Longer minimum
        maxGapDuration = 0.20
        energyDecayThreshold = 0.35
        
        chordThreshold = 0.08
        quantizationGrid = .eighth
        enableAutoQuantization = true
    }
    
    // MARK: - Validation
    
    func validateSettings() -> [String] {
        var warnings: [String] = []
        
        if fftSize < 2048 || fftSize > 16384 {
            warnings.append("FFT size should be between 2048 and 16384")
        }
        
        if harmonicCount < 1 || harmonicCount > 8 {
            warnings.append("Harmonic count should be between 1 and 8")
        }
        
        if minNoteDuration < 0.01 {
            warnings.append("Minimum note duration too short (< 10ms)")
        }
        
        if polyConfidenceThreshold < 0.1 || polyConfidenceThreshold > 0.9 {
            warnings.append("Confidence threshold should be between 0.1 and 0.9")
        }
        
        return warnings
    }
}

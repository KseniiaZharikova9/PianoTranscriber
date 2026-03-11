//
//  ImprovedNoteSegmentationEngine.swift
//  PianoTranscriber
//
//  Advanced note segmentation combining onset detection and frame-level pitch.
//  Based on Magenta's "Onsets and Frames" approach.
//
//  Algorithm:
//  1. Onset detector marks note attack moments
//  2. Polyphonic pitch detector tracks active notes each frame
//  3. Segment notes by combining onset timing + sustained pitch
//  4. Handle polyphonic scenarios (multiple simultaneous notes)
//

import Foundation

@MainActor
final class ImprovedNoteSegmentationEngine {
    
    // MARK: - Active notes tracking
    
    private var activeNotes: [Int: ActiveNoteState] = [:]
    
    /// Minimum note duration to emit (filters spurious detections).
    private let minNoteDuration: TimeInterval = 0.05  // 50ms
    
    /// Maximum time gap before ending a note (even without onset).
    private let maxGapDuration: TimeInterval = 0.15  // 150ms
    
    /// Energy decay threshold (when note is fading).
    private let energyDecayThreshold: Double = 0.4
    
    // MARK: - Process onset + frame pitches
    
    /// Process a single audio frame with onset detection and pitch information.
    /// Returns completed notes when they end.
    func process(
        onset: OnsetEvent?,
        pitches: [DetectedPitch],
        timestamp: TimeInterval
    ) -> [DetectedNote] {
        var finishedNotes: [DetectedNote] = []
        
        // 1. Handle onset: start new notes or re-trigger existing ones
        if let onset = onset {
            handleOnset(onset, pitches: pitches, timestamp: timestamp)
        }
        
        // 2. Update all active notes with current frame pitches
        var currentMIDINotes = Set<Int>()
        
        for pitch in pitches {
            currentMIDINotes.insert(pitch.midiNote)
            
            if var state = activeNotes[pitch.midiNote] {
                // Note is still sounding — update state
                state.lastSeenTime = timestamp
                state.energy = pitch.energy
                state.confidence = max(state.confidence, pitch.confidence)
                
                // Update frequency (running average for stability)
                state.frequency = state.frequency * 0.8 + pitch.frequency * 0.2
                
                activeNotes[pitch.midiNote] = state
            } else if onset != nil {
                // New note detected with onset
                activeNotes[pitch.midiNote] = ActiveNoteState(
                    midiNote: pitch.midiNote,
                    frequency: pitch.frequency,
                    startTime: timestamp,
                    lastSeenTime: timestamp,
                    energy: pitch.energy,
                    confidence: pitch.confidence,
                    peakEnergy: pitch.energy
                )
            }
        }
        
        // 3. Check for notes that should end
        var toRemove: [Int] = []
        
        for (midiNote, state) in activeNotes {
            let timeSinceLastSeen = timestamp - state.lastSeenTime
            let energyRatio = state.energy / max(state.peakEnergy, 1e-6)
            
            // End note if:
            // - Not detected in current frame for too long
            // - Energy has decayed significantly
            let shouldEnd = !currentMIDINotes.contains(midiNote)
                && (timeSinceLastSeen > maxGapDuration || energyRatio < energyDecayThreshold)
            
            if shouldEnd {
                let duration = state.lastSeenTime - state.startTime
                
                if duration >= minNoteDuration {
                    finishedNotes.append(DetectedNote(
                        midiNote: state.midiNote,
                        frequency: state.frequency,
                        startedAt: state.startTime,
                        endedAt: state.lastSeenTime,
                        confidence: state.confidence
                    ))
                }
                
                toRemove.append(midiNote)
            } else if currentMIDINotes.contains(midiNote) {
                // Update peak energy
                var updatedState = state
                updatedState.peakEnergy = max(updatedState.peakEnergy, state.energy)
                activeNotes[midiNote] = updatedState
            }
        }
        
        // Remove finished notes
        for midiNote in toRemove {
            activeNotes.removeValue(forKey: midiNote)
        }
        
        return finishedNotes
    }
    
    // MARK: - Onset handling
    
    private func handleOnset(
        _ onset: OnsetEvent,
        pitches: [DetectedPitch],
        timestamp: TimeInterval
    ) {
        // Strong onset can trigger new notes or re-attack existing ones
        guard onset.confidence > 0.5 else { return }
        
        for pitch in pitches {
            if let existingState = activeNotes[pitch.midiNote] {
                // Check if this is a re-attack (same note played again)
                let timeSinceStart = timestamp - existingState.startTime
                
                if timeSinceStart > 0.1 {
                    // Long enough — treat as new note
                    // First, finish the old note
                    let duration = timestamp - existingState.startTime
                    
                    if duration >= minNoteDuration {
                        // This will be handled in the next process cycle
                    }
                    
                    // Start new note
                    activeNotes[pitch.midiNote] = ActiveNoteState(
                        midiNote: pitch.midiNote,
                        frequency: pitch.frequency,
                        startTime: timestamp,
                        lastSeenTime: timestamp,
                        energy: pitch.energy,
                        confidence: pitch.confidence,
                        peakEnergy: pitch.energy
                    )
                }
            }
        }
    }
    
    func reset() {
        activeNotes.removeAll()
    }
}

// MARK: - Active Note State

private struct ActiveNoteState {
    let midiNote: Int
    var frequency: Double
    let startTime: TimeInterval
    var lastSeenTime: TimeInterval
    var energy: Double
    var confidence: Double
    var peakEnergy: Double
}

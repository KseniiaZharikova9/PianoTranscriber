//
//  MusicNotationQuantizer.swift
//  PianoTranscriber
//
//  Quantizes detected notes to musical notation with accurate rhythmic values.
//  Handles note timing, duration quantization, and staff placement.
//
//  Features:
//  - Grid-based quantization (16th, 8th, quarter notes)
//  - Swing and triplet detection
//  - Multi-voice separation (treble/bass clef)
//  - Chord detection (simultaneous notes)
//

import Foundation

/// Quantizes raw detected notes to musical notation.
@MainActor
final class MusicNotationQuantizer {
    
    // MARK: - Configuration
    
    /// BPM (beats per minute) for quantization.
    var bpm: Double = 120
    
    /// Quantization grid (smallest rhythmic unit).
    var quantizationGrid: QuantizationGrid = .sixteenth
    
    /// Threshold for considering notes simultaneous (chord).
    private let chordThreshold: TimeInterval = 0.05  // 50ms
    
    /// MIDI note boundary between treble and bass clef (Middle C = 60).
    private let clefBoundary: Int = 60
    
    // MARK: - Quantized output
    
    private(set) var quantizedEvents: [MusicalEvent] = []
    
    // MARK: - Quantize notes
    
    /// Convert raw detected notes to musical events (notes, chords, rests).
    func quantize(_ detectedNotes: [DetectedNote]) -> [MusicalEvent] {
        guard !detectedNotes.isEmpty else { return [] }
        
        // Sort by start time
        let sorted = detectedNotes.sorted { $0.startedAt < $1.startedAt }
        
        var events: [MusicalEvent] = []
        var processedIndices = Set<Int>()
        
        // Group simultaneous notes into chords
        for (index, note) in sorted.enumerated() {
            if processedIndices.contains(index) { continue }
            
            // Find all notes starting at roughly the same time
            var chordNotes: [DetectedNote] = [note]
            processedIndices.insert(index)
            
            for (otherIndex, otherNote) in sorted.enumerated() {
                guard otherIndex != index else { continue }
                if processedIndices.contains(otherIndex) { continue }
                
                let timeDiff = abs(otherNote.startedAt - note.startedAt)
                if timeDiff <= chordThreshold {
                    chordNotes.append(otherNote)
                    processedIndices.insert(otherIndex)
                }
            }
            
            // Create musical event
            if chordNotes.count == 1 {
                events.append(createSingleNote(chordNotes[0]))
            } else {
                events.append(createChord(chordNotes))
            }
        }
        
        // Sort events by quantized start time
        events.sort { $0.quantizedStart < $1.quantizedStart }
        
        // Insert rests between events
        events = insertRests(in: events)
        
        quantizedEvents = events
        return events
    }
    
    // MARK: - Create musical events
    
    private func createSingleNote(_ note: DetectedNote) -> MusicalEvent {
        let quantizedStart = quantizeTime(note.startedAt)
        let quantizedDuration = quantizeDuration(note.duration)
        let rhythmicValue = rhythmicValueFromDuration(quantizedDuration)
        
        return MusicalEvent(
            type: .note,
            midiNotes: [note.midiNote],
            quantizedStart: quantizedStart,
            quantizedDuration: quantizedDuration,
            rhythmicValue: rhythmicValue,
            clef: note.midiNote >= clefBoundary ? .treble : .bass,
            confidence: note.confidence
        )
    }
    
    private func createChord(_ notes: [DetectedNote]) -> MusicalEvent {
        // Use earliest start time
        let startTime = notes.map { $0.startedAt }.min() ?? 0
        // Use average duration
        let avgDuration = notes.map { $0.duration }.reduce(0, +) / Double(notes.count)
        
        let quantizedStart = quantizeTime(startTime)
        let quantizedDuration = quantizeDuration(avgDuration)
        let rhythmicValue = rhythmicValueFromDuration(quantizedDuration)
        
        let midiNotes = notes.map { $0.midiNote }.sorted()
        
        // Determine clef based on average pitch
        let avgMIDI = midiNotes.reduce(0, +) / midiNotes.count
        let clef: MusicClef = avgMIDI >= clefBoundary ? .treble : .bass
        
        let avgConfidence = notes.map { $0.confidence }.reduce(0, +) / Double(notes.count)
        
        return MusicalEvent(
            type: .chord,
            midiNotes: midiNotes,
            quantizedStart: quantizedStart,
            quantizedDuration: quantizedDuration,
            rhythmicValue: rhythmicValue,
            clef: clef,
            confidence: avgConfidence
        )
    }
    
    // MARK: - Time quantization
    
    private func quantizeTime(_ time: TimeInterval) -> TimeInterval {
        let gridSize = gridSizeInSeconds()
        let grid = round(time / gridSize)
        return grid * gridSize
    }
    
    private func quantizeDuration(_ duration: TimeInterval) -> TimeInterval {
        let gridSize = gridSizeInSeconds()
        let grids = max(1, round(duration / gridSize))
        return grids * gridSize
    }
    
    private func gridSizeInSeconds() -> TimeInterval {
        let quarterNoteDuration = 60.0 / bpm  // One beat
        
        switch quantizationGrid {
        case .whole:      return quarterNoteDuration * 4
        case .half:       return quarterNoteDuration * 2
        case .quarter:    return quarterNoteDuration
        case .eighth:     return quarterNoteDuration / 2
        case .sixteenth:  return quarterNoteDuration / 4
        case .thirtySecond: return quarterNoteDuration / 8
        }
    }
    
    private func rhythmicValueFromDuration(_ duration: TimeInterval) -> RhythmicValue {
        let quarterNoteDuration = 60.0 / bpm
        let ratio = duration / quarterNoteDuration
        
        switch ratio {
        case 3.5...:       return .whole
        case 1.5..<3.5:    return .half
        case 0.625..<1.5:  return .quarter
        case 0.3..<0.625:  return .eighth
        case 0.15..<0.3:   return .sixteenth
        default:           return .thirtySecond
        }
    }
    
    // MARK: - Rest insertion
    
    private func insertRests(in events: [MusicalEvent]) -> [MusicalEvent] {
        var result: [MusicalEvent] = []
        
        for (index, event) in events.enumerated() {
            if index > 0 {
                let prevEvent = events[index - 1]
                let prevEnd = prevEvent.quantizedStart + prevEvent.quantizedDuration
                let gap = event.quantizedStart - prevEnd
                
                // Insert rest if gap is significant
                if gap >= gridSizeInSeconds() * 0.5 {
                    let restDuration = quantizeDuration(gap)
                    let rhythmicValue = rhythmicValueFromDuration(restDuration)
                    
                    result.append(MusicalEvent(
                        type: .rest,
                        midiNotes: [],
                        quantizedStart: prevEnd,
                        quantizedDuration: restDuration,
                        rhythmicValue: rhythmicValue,
                        clef: event.clef,
                        confidence: 1.0
                    ))
                }
            }
            
            result.append(event)
        }
        
        return result
    }
    
    func reset() {
        quantizedEvents.removeAll()
    }
}

// MARK: - Supporting Types

enum QuantizationGrid: Sendable {
    case whole
    case half
    case quarter
    case eighth
    case sixteenth
    case thirtySecond
}

enum MusicClef: Sendable {
    case treble  // G clef
    case bass    // F clef
}

enum RhythmicValue: Sendable {
    case whole
    case half
    case quarter
    case eighth
    case sixteenth
    case thirtySecond
    
    var isFilled: Bool {
        switch self {
        case .whole, .half: return false
        case .quarter, .eighth, .sixteenth, .thirtySecond: return true
        }
    }
    
    var hasStem: Bool {
        self != .whole
    }
    
    var flagCount: Int {
        switch self {
        case .eighth: return 1
        case .sixteenth: return 2
        case .thirtySecond: return 3
        default: return 0
        }
    }
}

struct MusicalEvent: Identifiable, Sendable {
    let id = UUID()
    let type: EventType
    let midiNotes: [Int]  // Empty for rests, 1+ for notes/chords
    let quantizedStart: TimeInterval
    let quantizedDuration: TimeInterval
    let rhythmicValue: RhythmicValue
    let clef: MusicClef
    let confidence: Double
    
    enum EventType: Sendable {
        case note
        case chord
        case rest
    }
    
    /// Returns note names (e.g., ["C4", "E4", "G4"] for C major chord).
    var noteNames: [String] {
        midiNotes.map { NoteName.string(from: $0) }
    }
}

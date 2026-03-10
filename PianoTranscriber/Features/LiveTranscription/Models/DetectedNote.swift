//
//  DetectedNote.swift
//  PianoTranscriber
//

import Foundation

// MARK: - Note value (rhythmic duration)

enum NoteValue: CaseIterable, Sendable {
    case whole       // 4 beats — open head, no stem
    case half        // 2 beats — open head, stem
    case quarter     // 1 beat  — filled head, stem
    case eighth      // ½ beat  — filled head, stem + 1 flag
    case sixteenth   // ¼ beat  — filled head, stem + 2 flags

    /// Quantize a real duration (seconds) to the nearest note value given a tempo.
    nonisolated static func from(duration: TimeInterval, bpm: Double) -> NoteValue {
        let beats = duration * (bpm / 60.0)
        switch beats {
        case 3...:        return .whole
        case 1.5...:      return .half
        case 0.625...:    return .quarter
        case 0.3125...:   return .eighth
        default:          return .sixteenth
        }
    }

    /// True for note values drawn with a filled (black) head.
    var isFilled: Bool {
        switch self {
        case .whole, .half: return false
        case .quarter, .eighth, .sixteenth: return true
        }
    }

    /// True for note values that have a stem.
    var hasStem: Bool { self != .whole }

    /// Number of flags on the stem.
    var flagCount: Int {
        switch self {
        case .eighth:    return 1
        case .sixteenth: return 2
        default:         return 0
        }
    }
}

// MARK: - Detected note model

struct DetectedNote: Identifiable, Hashable, Sendable {
    let id        = UUID()
    let midiNote:  Int
    let frequency: Double
    let startedAt: TimeInterval
    let endedAt:   TimeInterval
    let confidence: Double

    nonisolated var duration: TimeInterval { endedAt - startedAt }

    /// Computed note value — call with the session BPM.
    nonisolated func noteValue(bpm: Double) -> NoteValue {
        NoteValue.from(duration: duration, bpm: bpm)
    }
}

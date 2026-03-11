//
//  DetectedNote.swift
//  PianoTranscriber
//

import Foundation

// MARK: - Note value (rhythmic duration)

enum NoteValue: CaseIterable, Sendable {
    // Basic durations (without dots)
    case doubleWhole    // 8 beats  — Double whole (Maxima)
    case whole          // 4 beats  — Whole note (Semibreve)
    case half           // 2 beats  — Half note (Minima)
    case quarter        // 1 beat   — Quarter note (Semiminima)
    case eighth         // 0.5 beat — Eighth note (Croma)
    case sixteenth      // 0.25 beat — Sixteenth note (Semicroma)
    case thirtySecond   // 0.125 beat — Thirty-second note (Biscroma)
    case sixtyFourth    // 0.0625 beat — Sixty-fourth note (Semibiscroma)
    
    // Dotted durations (dot adds 50% to duration)
    case dottedWhole    // 6 beats  — Dotted whole (4 + 2)
    case dottedHalf     // 3 beats  — Dotted half (2 + 1)
    case dottedQuarter  // 1.5 beat — Dotted quarter (1 + 0.5)
    case dottedEighth   // 0.75 beat — Dotted eighth (0.5 + 0.25)
    case dottedSixteenth // 0.375 beat — Dotted sixteenth (0.25 + 0.125)

    /// Quantize to core notation values used in this app:
    /// whole, half, quarter, eighth, sixteenth.
    nonisolated static func from(duration: TimeInterval, bpm: Double) -> NoteValue {
        let safeBPM = max(40.0, bpm)
        let beats = max(0.05, duration * (safeBPM / 60.0))

        let coreValues: [(value: NoteValue, beats: Double)] = [
            (.whole, 4.0),
            (.half, 2.0),
            (.quarter, 1.0),
            (.eighth, 0.5),
            (.sixteenth, 0.25)
        ]

        guard let closest = coreValues.min(by: { abs($0.beats - beats) < abs($1.beats - beats) }) else {
            return .quarter
        }

        return closest.value
    }
    
    /// Return the number of beats this note value represents in 4/4 time
    var beats: Double {
        switch self {
        case .doubleWhole:      return 8.0
        case .whole:            return 4.0
        case .dottedWhole:      return 6.0
        case .half:             return 2.0
        case .dottedHalf:       return 3.0
        case .quarter:          return 1.0
        case .dottedQuarter:    return 1.5
        case .eighth:           return 0.5
        case .dottedEighth:     return 0.75
        case .sixteenth:        return 0.25
        case .dottedSixteenth:  return 0.375
        case .thirtySecond:     return 0.125
        case .sixtyFourth:      return 0.0625
        }
    }

    /// True for note values drawn with a filled (black) head.
    var isFilled: Bool {
        switch self {
        case .doubleWhole, .whole, .dottedWhole, .half, .dottedHalf:
            return false
        default:
            return true
        }
    }

    /// True for note values that have a stem.
    var hasStem: Bool { 
        self != .doubleWhole && self != .whole && self != .dottedWhole
    }

    /// Number of flags on the stem.
    var flagCount: Int {
        switch self {
        case .eighth, .dottedEighth:           return 1
        case .sixteenth, .dottedSixteenth:     return 2
        case .thirtySecond:                    return 3
        case .sixtyFourth:                     return 4
        default:                               return 0
        }
    }
    
    /// True if this note has a dot (increases duration by 50%)
    var hasDot: Bool {
        switch self {
        case .dottedWhole, .dottedHalf, .dottedQuarter, .dottedEighth, .dottedSixteenth:
            return true
        default:
            return false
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

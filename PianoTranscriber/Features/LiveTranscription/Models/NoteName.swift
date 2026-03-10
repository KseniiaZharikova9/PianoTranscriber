//
//  NoteName.swift
//  PianoTranscriber
//

import Foundation

enum NoteName {
    nonisolated static func midiNote(from frequency: Double) -> Int? {
        guard frequency > 0 else { return nil }
        let note = 69.0 + 12.0 * log2(frequency / 440.0)
        let rounded = Int(note.rounded())
        guard rounded >= 0, rounded <= 127 else { return nil }
        return rounded
    }

    nonisolated static func string(from midiNote: Int) -> String {
        // Local constant — avoids @MainActor isolation on a static stored property.
        let names = ["C","C#","D","D#","E","F","F#","G","G#","A","A#","B"]
        let index  = ((midiNote % 12) + 12) % 12
        let octave = (midiNote / 12) - 1
        return "\(names[index])\(octave)"
    }
}

//
//  PianoNoteLabel.swift
//  PianoTranscriber
//
//  Converts Create ML class-label strings into MIDI note numbers.
//
//  ── Supported label formats ──────────────────────────────────────────────────
//
//  When you train a Sound Classifier in Create ML, each audio folder becomes a
//  class label. Use folder names in one of these formats:
//
//    "C4"   "D#3"  "Bb5"  "Ab2"  "F#7"      (note name + accidental + octave)
//
//  Sharps : #    Flats : b    (no enharmonic distinction needed)
//
//  Piano range: A0 (MIDI 21) … C8 (MIDI 108)
//
//  ── Create ML folder structure example ───────────────────────────────────────
//
//    TrainingData/
//      A0/    ← ~50 WAV clips of piano A0 (various velocities, pedal on/off)
//      A#0/
//      B0/
//      C1/
//      …
//      C8/
//
//  Each clip should be ~0.5–1.5 s, mono or stereo, 16 kHz+ sample rate.
//  For a good model: 30–100 clips per class, recorded from the target piano.
//  Create ML's Sound Classifier augments data automatically (time-stretch, noise).
//

import Foundation

enum PianoNoteLabel {

    // MARK: - Label → MIDI

    /// Parse a label string such as "C4", "D#3", "Bb5" → MIDI note number.
    /// Returns nil if the label cannot be parsed or falls outside piano range.
    nonisolated static func midiNote(from label: String) -> Int? {
        let trimmed = label.trimmingCharacters(in: .whitespaces)

        // Regex: note letter · optional accidental · signed octave integer
        // Matches: C4  D#3  Bb-1  Ab2  F#7
        guard let match = trimmed.wholeMatch(of: #/^([A-Ga-g])([#b]?)(-?\d+)$/#) else {
            return nil
        }

        let noteLetter = String(match.output.1).uppercased()
        let accidental = String(match.output.2)
        guard let octave = Int(match.output.3) else { return nil }

        let semitoneMap: [String: Int] = [
            "C": 0, "D": 2, "E": 4, "F": 5,
            "G": 7, "A": 9, "B": 11
        ]
        guard var semitone = semitoneMap[noteLetter] else { return nil }
        if accidental == "#" { semitone += 1 }
        if accidental == "b" { semitone -= 1 }

        // MIDI convention: C-1 = 0, C0 = 12, C4 = 60
        let midi = (octave + 1) * 12 + semitone
        guard (21...108).contains(midi) else { return nil }   // A0–C8
        return midi
    }

    // MARK: - MIDI → canonical label

    /// Return the canonical folder-name label for a given MIDI note,
    /// e.g. 60 → "C4", 61 → "C#4", 69 → "A4".
    nonisolated static func label(from midiNote: Int) -> String? {
        guard (21...108).contains(midiNote) else { return nil }
        let names = ["C","C#","D","D#","E","F","F#","G","G#","A","A#","B"]
        let semitone = midiNote % 12
        let octave   = midiNote / 12 - 1
        return "\(names[semitone])\(octave)"
    }
}

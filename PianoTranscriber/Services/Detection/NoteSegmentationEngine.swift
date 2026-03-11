//
//  NoteSegmentationEngine.swift
//  PianoTranscriber
//
//  Stabilizes raw pitch detections into discrete note events.
//  Prevents flickering by requiring a minimum number of stable frames
//  before committing a note, and tolerating brief silence gaps.
//

import Foundation

// Called exclusively from @MainActor context (inside Task { @MainActor in } in the ViewModel),
// so the implicit @MainActor isolation from SWIFT_DEFAULT_ACTOR_ISOLATION is correct here.
final class NoteSegmentationEngine {
    private(set) var activeMIDINote: Int?
    private var activeFrequency: Double = 0
    private var activeStartTime: TimeInterval = 0
    private var stableFrames = 0
    private var silenceFrames = 0
    private var candidateMIDINote: Int?
    private var candidateFrames = 0

    /// Minimum consecutive frames with the same MIDI note before it's considered stable.
    private let minStableFrames = 4  // Balance: still catches short notes, but more stable for long notes

    /// Maximum consecutive silent frames before the active note is ended.
    private let maxSilenceFrames = 9  // More tolerant for quiet sustain tails

    /// Minimum note duration in seconds to emit (filters spurious detections).
    private let minNoteDuration: TimeInterval = 0.12  // Filter micro-noise, keep musical durations

    /// Treat tiny pitch jitter as the same held note.
    private let pitchJitterTolerance: Int = 1

    /// Require several consecutive frames before switching to a new note.
    private let minChangeFrames = 3

    /// Process a single frame of pitch detection.
    /// Returns a finished `DetectedNote` when a note ends, or `nil` if the note is ongoing.
    func process(
        frequency: Double?,
        timestamp: TimeInterval
    ) -> DetectedNote? {
        guard let frequency, let midiNote = NoteName.midiNote(from: frequency) else {
            // No pitch detected — count silence
            silenceFrames += 1

            if let currentNote = activeMIDINote, silenceFrames >= maxSilenceFrames {
                let duration = timestamp - activeStartTime
                let note: DetectedNote? = duration >= minNoteDuration
                    ? DetectedNote(
                        midiNote: currentNote,
                        frequency: activeFrequency,
                        startedAt: activeStartTime,
                        endedAt: timestamp,
                        confidence: 0.8
                    )
                    : nil

                reset()
                return note
            }

            return nil
        }

        // Pitch detected — reset silence counter
        silenceFrames = 0

        // No active note — start tracking
        if activeMIDINote == nil {
            activeMIDINote = midiNote
            activeFrequency = frequency
            activeStartTime = timestamp
            stableFrames = 1
            return nil
        }

        // Same note or tiny semitone jitter — continue current note.
        if let current = activeMIDINote, abs(current - midiNote) <= pitchJitterTolerance {
            candidateMIDINote = nil
            candidateFrames = 0
            stableFrames += 1
            // Running average of frequency for better accuracy
            activeFrequency = activeFrequency * 0.85 + frequency * 0.15
            return nil
        }

        // Different pitch detected: require a short confirmation before switching.
        if candidateMIDINote == midiNote {
            candidateFrames += 1
        } else {
            candidateMIDINote = midiNote
            candidateFrames = 1
        }

        guard candidateFrames >= minChangeFrames else {
            return nil
        }

        candidateMIDINote = nil
        candidateFrames = 0

        // Confirmed note change — emit previous note if stable.
        if stableFrames >= minStableFrames, let currentNote = activeMIDINote {
            let duration = timestamp - activeStartTime
            let finishedNote: DetectedNote? = duration >= minNoteDuration
                ? DetectedNote(
                    midiNote: currentNote,
                    frequency: activeFrequency,
                    startedAt: activeStartTime,
                    endedAt: timestamp,
                    confidence: 0.8
                )
                : nil

            // Start tracking the new note
            activeMIDINote = midiNote
            activeFrequency = frequency
            activeStartTime = timestamp
            stableFrames = 1

            return finishedNote
        }

        // Previous note wasn't stable enough — replace it with the new one.
        activeMIDINote = midiNote
        activeFrequency = frequency
        activeStartTime = timestamp
        stableFrames = 1
        return nil
    }

    func reset() {
        activeMIDINote = nil
        activeFrequency = 0
        activeStartTime = 0
        stableFrames = 0
        silenceFrames = 0
        candidateMIDINote = nil
        candidateFrames = 0
    }
}

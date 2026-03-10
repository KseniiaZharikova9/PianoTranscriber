//
//  PitchDetector.swift
//  PianoTranscriber
//

import AVFoundation

protocol PitchDetector: Sendable {
    // nonisolated so implementations can be called from the audio tap thread
    // without crossing an actor boundary.
    nonisolated func detectPitch(from buffer: AVAudioPCMBuffer) -> Double?
}

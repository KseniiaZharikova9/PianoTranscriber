//
//  PianoGateDetector.swift
//  PianoTranscriber
//
//  Uses Apple's BUILT-IN sound classifier (SNClassifySoundRequest / .version1)
//  to decide whether the current audio frame contains piano (or any music).
//  No custom model, no training data — works out of the box on macOS 12+.
//
//  Role in the pipeline
//  ────────────────────
//  This is a GATE, not a pitch detector.  It answers one binary question:
//  "Is piano / music playing right now?"
//
//  When the gate is OPEN  → note segmentation runs → notes are recorded.
//  When the gate is CLOSED → segmentation is paused → background sounds,
//                            speech, etc. are silently ignored.
//
//  The gate stays open for `holdDuration` seconds after the last positive
//  detection, so the sustain tail of a note is never cut short.
//
//  Apple's built-in classifier categories we treat as "piano active"
//  ──────────────────────────────────────────────────────────────────
//  The SNClassifyingSoundRequest .version1 model has ~300 categories drawn
//  from the AudioSet taxonomy.  Piano / keyboard / music labels are all in
//  the `acceptedLabels` set below.  The `rejectedLabels` set short-circuits
//  speech and other clearly non-musical sounds for a faster decision.
//
//  If you want to tune sensitivity, adjust `minConfidence` (0–1).
//  0.25 is deliberately loose because piano sound can be mis-classified as
//  "music" or "plucked string" rather than "piano" at lower velocities.
//

import AVFoundation
import SoundAnalysis

final class PianoGateDetector: NSObject, @unchecked Sendable {

    // MARK: - Callback

    /// Called on the MainActor when the gate state changes or updates.
    /// Parameters: (isOpen, confidence)
    nonisolated(unsafe) var onGateChanged: (@MainActor (Bool, Double) -> Void)?

    // MARK: - Configuration

    // Moderate gate: filter non-piano while still letting real notes through.
    private let minConfidence: Double = 0.45

    /// Gate stays open this many seconds after the last positive detection.
    private let holdDuration: TimeInterval = 0.6

    /// Labels that vote FOR the gate being open.
    private let acceptedLabels: Set<String> = [
        "piano",
        "keyboard (musical)",
        "keyboard musical",
        "music"
    ]

    /// Labels that are explicitly piano/keyboard (stricter than generic "music").
    private let pianoOnlyLabels: Set<String> = [
        "piano",
        "keyboard (musical)",
        "keyboard musical"
    ]

    /// Labels that immediately vote AGAINST the gate (speech / noise / silence).
    private let rejectedLabels: Set<String> = [
        "speech",
        "narration, monologue",
        "crowd",
        "applause",
        "silence",
        "whispering",
        "laughter",
        "television",
        "radio",
        "microwave oven",
        "engine",
        "traffic noise, roadway noise",
        "wind"
    ]

    // MARK: - State

    private(set) var isConfigured = false
    private let analysisQueue = DispatchQueue(
        label: "com.pianotranscriber.gate",
        qos: .userInteractive
    )
    nonisolated(unsafe) private var streamAnalyzer: SNAudioStreamAnalyzer?

    /// Timestamp (CACurrentMediaTime) of the last positive piano detection.
    nonisolated(unsafe) private var lastPositiveTime: TimeInterval = 0

    /// Current gate state reported to the ViewModel.
    nonisolated(unsafe) private var gateOpen = false

    // MARK: - Setup

    func setup(format: AVAudioFormat) {
        guard !isConfigured else { return }
        do {
            let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
            // 0.5 s window, 75 % overlap → new result every ~125 ms.
            // Short enough to catch note onsets, long enough for good accuracy.
            request.windowDuration = CMTime(
                seconds: 0.5,
                preferredTimescale: CMTimeScale(format.sampleRate)
            )
            request.overlapFactor = 0.75

            let analyzer = SNAudioStreamAnalyzer(format: format)
            try analyzer.add(request, withObserver: self)
            streamAnalyzer = analyzer
            isConfigured = true
            print("[PianoGate] Apple built-in sound classifier ready.")
        } catch {
            // Classifier unavailable (shouldn't happen on supported OS).
            // Fall back to always-open gate so the app still works.
            print("[PianoGate] Setup failed — gate always open. Error: \(error)")
            isConfigured = true
            gateOpen = true
        }
    }

    // MARK: - Feed audio

    nonisolated func analyze(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) {
        guard let analyzer = streamAnalyzer else { return }
        let framePos = time.isSampleTimeValid ? time.sampleTime : 0
        analysisQueue.async {
            analyzer.analyze(buffer, atAudioFramePosition: framePos)
        }
    }
}

// MARK: - SNResultsObserving

extension PianoGateDetector: SNResultsObserving {

    nonisolated func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let classResult = result as? SNClassificationResult else { return }

        // Walk the top-N classifications and score them.
        var pianoScore: Double = 0
        var pianoOnlyScore: Double = 0
        var speechScore: Double = 0

        for c in classResult.classifications {
            let label = c.identifier.lowercased()
            if acceptedLabels.contains(label)  { pianoScore  = max(pianoScore,  c.confidence) }
            if pianoOnlyLabels.contains(label) { pianoOnlyScore = max(pianoOnlyScore, c.confidence) }
            if rejectedLabels.contains(label)  { speechScore = max(speechScore, c.confidence) }
        }

        let now = CACurrentMediaTime()

        // Open the gate when piano confidence beats the threshold AND speech
        // confidence is not dominant.
        let strongPiano = pianoOnlyScore >= 0.25
        let strongMusic = pianoScore >= minConfidence && pianoScore > speechScore * 1.5
        let positiveFrame = strongPiano || strongMusic
        if positiveFrame { lastPositiveTime = now }

        // Hold gate open for holdDuration after last positive frame.
        let shouldBeOpen = now - lastPositiveTime < holdDuration
        let changed = shouldBeOpen != gateOpen
        gateOpen = shouldBeOpen

        if changed || positiveFrame {
            let open = shouldBeOpen
            let confidence = pianoScore
            let cb = onGateChanged
            Task { @MainActor in cb?(open, confidence) }
        }
    }

    nonisolated func request(_ request: SNRequest, didFailWithError error: Error) {
        print("[PianoGate] Classifier error: \(error)")
    }

    nonisolated func requestDidComplete(_ request: SNRequest) {}
}

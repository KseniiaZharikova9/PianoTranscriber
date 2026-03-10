//
//  CoreMLNoteDetector.swift
//  PianoTranscriber
//
//  Runs a Create ML Sound Classifier model in real time using Apple's
//  SoundAnalysis framework (SNAudioStreamAnalyzer).
//
//  ── How it fits into the pipeline ────────────────────────────────────────────
//
//  AudioInputService (PCM tap)
//       │
//       ├─▶ FFTPitchDetector   ──▶ live note badge   (instant, ~12 ms)
//       │
//       └─▶ CoreMLNoteDetector ──▶ note list / record (accurate, ~100 ms)
//
//  The FFT path keeps the UI feeling like a hardware tuner (zero-wait).
//  The CoreML path drives the note list with higher accuracy once the model
//  has seen enough audio context.
//
//  ── What "setup" requires ────────────────────────────────────────────────────
//
//  1. Train a Sound Classifier in the Create ML app:
//       • New project → Sound Classifier
//       • Training data: one folder per piano note ("C4", "D#3", "Bb5", …)
//         – 88 folders, 30–100 WAV/AIFF clips each (0.5–1.5 s, various velocities)
//       • Train.  Takes ~5 min on Apple Silicon.
//       • Output → Get → Save as  "PianoNoteClassifier.mlpackage"
//
//  2. Drag PianoNoteClassifier.mlpackage into the Xcode project.
//     Make sure "Add to target: PianoTranscriber" is checked.
//
//  3. The app finds it automatically via Bundle.main at launch.
//     If the file isn't found the class sets isAvailable = false and the
//     app falls back to FFT-only mode silently.
//
//  ── Concurrency notes ────────────────────────────────────────────────────────
//
//  With SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor all stored properties are
//  implicitly @MainActor.  Properties accessed from the nonisolated audio tap
//  thread or SoundAnalysis callback thread are marked nonisolated(unsafe) and
//  written only from a single serial DispatchQueue to avoid races.
//

// @preconcurrency suppresses Sendable warnings for AVAudioPCMBuffer /
// SNAudioStreamAnalyzer — both are pre-Swift-concurrency types that Apple
// has not yet retroactively annotated as Sendable.
@preconcurrency import AVFoundation
import CoreML
@preconcurrency import SoundAnalysis

// MARK: - Result type

struct CoreMLNoteResult: Sendable {
    /// MIDI note number (21–108), or nil when silence / low-confidence frame.
    let midiNote: Int?
    /// Classification confidence 0…1 for the top label.
    let confidence: Double
    /// The raw label string returned by the model, e.g. "C#4".
    let label: String
}

// MARK: - Detector

final class CoreMLNoteDetector: NSObject, @unchecked Sendable {

    // MARK: - Public state

    /// True once the model is loaded and the analyzer is ready.
    private(set) var isAvailable = false

    /// Called on the MainActor every time a new classification result arrives.
    /// Assign this before calling `setup(format:)`.
    nonisolated(unsafe) var onResult: (@MainActor (CoreMLNoteResult) -> Void)?

    // MARK: - Private

    /// Serial queue for all SNAudioStreamAnalyzer calls (required by the API).
    /// DispatchQueue is Sendable, so no nonisolated(unsafe) annotation needed —
    /// a Sendable let is accessible from any isolation context.
    private let analysisQueue = DispatchQueue(
        label: "com.pianotranscriber.coreml",
        qos: .userInteractive
    )

    nonisolated(unsafe) private var streamAnalyzer: SNAudioStreamAnalyzer?

    // MARK: - Setup

    /// Load the model bundled as "PianoNoteClassifier.mlpackage" and prepare
    /// the stream analyzer for the given audio format.
    ///
    /// Call this once after you know the hardware sample rate / channel layout
    /// (i.e. on the first buffer received from AudioInputService).
    func setup(format: AVAudioFormat) {
        guard !isAvailable else { return }

        let modelURL = Bundle.main.url(
            forResource: "PianoNoteClassifier",
            withExtension: "mlmodel"
        ) ?? Bundle.main.url(
            forResource: "PianoNoteClassifier",
            withExtension: "mlpackage"
        )

        guard let modelURL else {
            print("[CoreML] PianoNoteClassifier model not found in bundle. " +
                  "Train a model in Create ML and add it to the Xcode target.")
            return
        }

        do {
            // Compile on first launch (result cached by the OS afterwards)
            let compiledURL = try MLModel.compileModel(at: modelURL)
            let mlModel     = try MLModel(contentsOf: compiledURL)
            try configure(format: format, mlModel: mlModel)
        } catch {
            print("[CoreML] Failed to load model: \(error)")
        }
    }

    /// Alternative entry point for unit tests — inject a pre-loaded MLModel.
    func setup(format: AVAudioFormat, mlModel: MLModel) {
        guard !isAvailable else { return }
        do { try configure(format: format, mlModel: mlModel) }
        catch { print("[CoreML] configure failed: \(error)") }
    }

    // MARK: - Feed audio

    /// Feed each buffer from AudioInputService into the stream analyzer.
    /// Safe to call even when isAvailable == false (no-ops immediately).
    nonisolated func analyze(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) {
        guard let analyzer = streamAnalyzer else { return }
        let framePos = time.isSampleTimeValid ? time.sampleTime : 0
        analysisQueue.async {
            analyzer.analyze(buffer, atAudioFramePosition: framePos)
        }
    }

    // MARK: - Private helpers

    private func configure(format: AVAudioFormat, mlModel: MLModel) throws {
        let request = try SNClassifySoundRequest(mlModel: mlModel)

        // Window: 0.15 s for lower latency in real-time playing.
        // overlapFactor 0.85 → new result every ~23 ms at 44.1 kHz.
        request.windowDuration = CMTime(
            seconds: 0.15,
            preferredTimescale: CMTimeScale(format.sampleRate)
        )
        request.overlapFactor = 0.85

        let analyzer = SNAudioStreamAnalyzer(format: format)
        try analyzer.add(request, withObserver: self)

        streamAnalyzer = analyzer
        isAvailable    = true
        print("[CoreML] PianoNoteClassifier ready. Window: 0.15 s, overlap: 85 %")
    }
}

// MARK: - SNResultsObserving

extension CoreMLNoteDetector: SNResultsObserving {

    nonisolated func request(_ request: SNRequest,
                             didProduce result: SNResult) {
        guard let classResult = result as? SNClassificationResult else { return }

        // Top-1 classification
        guard let top = classResult.classifications.first else { return }

        // Minimum confidence threshold — below this treat as silence
        // Moderate threshold to suppress non‑piano noise without killing notes.
        let minConfidence = 0.7
        let midiNote: Int?

        if top.confidence >= minConfidence {
            midiNote = PianoNoteLabel.midiNote(from: top.identifier)
        } else {
            midiNote = nil
        }

        let noteResult = CoreMLNoteResult(
            midiNote:   midiNote,
            confidence: top.confidence,
            label:      top.identifier
        )

        let callback = onResult
        Task { @MainActor in
            callback?(noteResult)
        }
    }

    nonisolated func request(_ request: SNRequest,
                             didFailWithError error: Error) {
        print("[CoreML] Stream analysis error: \(error)")
    }

    nonisolated func requestDidComplete(_ request: SNRequest) {
        print("[CoreML] Request completed.")
    }
}

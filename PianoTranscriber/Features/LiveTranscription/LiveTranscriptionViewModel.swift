//
//  LiveTranscriptionViewModel.swift
//  PianoTranscriber
//
//  Three-component audio pipeline:
//
//  ┌─ AudioInputService (PCM tap, every 12 ms) ──────────────────────────────┐
//  │                                                                         │
//  │  FFTPitchDetector        PianoGateDetector       CoreMLNoteDetector     │
//  │  ─────────────────       ────────────────        ──────────────────     │
//  │  vDSP HPS                SNClassifySound          SNAudioStreamAnalyzer │
//  │  ~12 ms latency          .version1 (built-in)    + PianoNoteClassifier  │
//  │  ↓                       ~125 ms latency          ~62 ms latency        │
//  │  Live badge              Piano/noise gate         Note list (accurate)  │
//  │  (always on)             (always on)              (if model in bundle)  │
//  └─────────────────────────────────────────────────────────────────────────┘
//
//  Gate logic
//  ──────────
//  PianoGateDetector uses Apple's built-in sound classifier to decide whether
//  the current audio contains piano / music.  When the gate is CLOSED
//  (speech, TV, traffic, etc.) the segmentation engine receives nil → it
//  treats that as silence and will NOT commit a note to the list.
//
//  The live badge still shows whatever FFT detects (tuner-style), but only
//  notes that pass the gate end up in the recorded list.
//

import Foundation
import AVFoundation
import Accelerate

@Observable
final class LiveTranscriptionViewModel {

    // MARK: - UI state

    private(set) var currentNoteText      = "-"
    private(set) var currentFrequencyText = "-"
    private(set) var currentMIDINote: Int? = nil
    private(set) var notes: [DetectedNote] = []
    private(set) var isRunning           = false
    private(set) var hasMicrophoneAccess = false
    private(set) var permissionDenied    = false

    /// 0…1 RMS level from the microphone.
    private(set) var signalLevel: Double = 0
    /// True when FFT finds any pitch this frame.
    private(set) var rawDetectionActive = false
    /// True when PianoGateDetector says "piano / music is playing".
    private(set) var pianoGateOpen = false
    /// True once PianoNoteClassifier.mlpackage is loaded and running.
    private(set) var coreMLActive = false

    /// Prefer FFT for real-time note list to minimize latency.
    private let useCoreMLForRecording = false


    // MARK: - Dependencies

    private let permissionService  = MicrophonePermissionService()
    private let audioInputService  = AudioInputService()
    // YIN has better octave accuracy than FFT HPS in noisy environments.
    private let fftDetector: any PitchDetector = YINPitchDetector()

    /// Segments FFT detections → note list (used when CoreML model is absent).
    private let segmentationEngine = NoteSegmentationEngine()
    /// Segments CoreML note results → note list (used when model is present).
    private let coreMLSegmentation = NoteSegmentationEngine()

    private let pianoGate      = PianoGateDetector()
    private let coreMLDetector = CoreMLNoteDetector()

    /// True after the SoundAnalysis analyzers are configured with the audio format.
    private var analysisConfigured = false

    // MARK: - FFT smoothing (fallback when CoreML model absent)

    private var recentMIDINotes: [Int] = []
    private let medianWindowSize = 3
    private let medianMinCount   = 1

    // MARK: - Tempo

    var bpm: Double = 60

    // MARK: - Init

    init() {
        audioInputService.delegate = self

        // Gate callback
        pianoGate.onGateChanged = { [weak self] isOpen, _ in
            guard let self else { return }
            self.pianoGateOpen = isOpen
        }

        // CoreML note callback
        coreMLDetector.onResult = { [weak self] result in
            guard let self else { return }
            self.handleCoreMLResult(result)
        }
    }

    // MARK: - Actions

    func requestPermission() async {
        let granted: Bool
        switch permissionService.currentState() {
        case .granted:      granted = true
        case .denied:       granted = false
        case .undetermined: granted = await permissionService.requestAccess()
        }
        hasMicrophoneAccess = granted
        permissionDenied    = !granted
    }

    func start() {
        guard hasMicrophoneAccess else { return }
        do {
            try audioInputService.start()
            isRunning = true
        } catch {
            print("[LiveTranscription] Failed to start audio: \(error)")
            isRunning = false
        }
    }

    func stop() {
        audioInputService.stop()
        segmentationEngine.reset()
        coreMLSegmentation.reset()
        isRunning            = false
        currentNoteText      = "-"
        currentFrequencyText = "-"
        currentMIDINote      = nil
        signalLevel          = 0
        rawDetectionActive   = false
        pianoGateOpen        = false
        recentMIDINotes.removeAll()
    }

    func clearNotes() { notes.removeAll() }

    // MARK: - CoreML note result handler (MainActor)

    private func handleCoreMLResult(_ result: CoreMLNoteResult) {
        guard useCoreMLForRecording else { return }
        guard pianoGateOpen else { return }   // ← gate check
        if !coreMLActive { coreMLActive = true }

        let freq: Double? = result.midiNote.map {
            440.0 * pow(2.0, (Double($0) - 69.0) / 12.0)
        }
        let finished = coreMLSegmentation.process(
            frequency: freq,
            timestamp: CACurrentMediaTime()
        )
        if let note = finished { notes.append(note) }
    }
}

// MARK: - AudioInputServiceDelegate

extension LiveTranscriptionViewModel: AudioInputServiceDelegate {

    nonisolated func audioInputService(
        _ service: AudioInputService,
        didReceive buffer: AVAudioPCMBuffer,
        time: AVAudioTime
    ) {
        // ── RMS level meter ──────────────────────────────────────────────────
        let rms = computeRMS(buffer)

        // ── FFT pitch (instant, always runs) ─────────────────────────────────
        let rawFrequency = fftDetector.detectPitch(from: buffer)
        let rawMIDI      = rawFrequency.flatMap { NoteName.midiNote(from: $0) }

        let timestamp = time.isSampleTimeValid
            ? Double(time.sampleTime) / buffer.format.sampleRate
            : CACurrentMediaTime()

        // ── SoundAnalysis lazy setup (once, on first buffer) ─────────────────
        Task { @MainActor in
            if !analysisConfigured {
                pianoGate.setup(format: buffer.format)
                coreMLDetector.setup(format: buffer.format)
                analysisConfigured = true
            }
        }
        pianoGate.analyze(buffer, at: time)
        coreMLDetector.analyze(buffer, at: time)

        // ── Main actor: UI + note segmentation ───────────────────────────────
        Task { @MainActor in
            signalLevel        = min(signalLevel * 0.7 + Double(rms) * 3.0, 1.0)
            rawDetectionActive = rawFrequency != nil

            // Live badge: raw FFT, no smoothing (tuner speed)
            currentFrequencyText = rawFrequency.map { String(format: "%.1f Hz", $0) } ?? "-"
            if let midi = rawMIDI {
                currentNoteText = NoteName.string(from: midi)
                currentMIDINote = midi
            } else {
                currentNoteText = "-"
                currentMIDINote = nil
            }

            // Note list: prefer gate, but allow recording when signal is clearly present.
            let allowRecording = pianoGateOpen || signalLevel > 0.02
            guard allowRecording else { return }

            // FFT always drives the note list for real-time response.

            if let midi = rawMIDI {
                recentMIDINotes.append(midi)
                if recentMIDINotes.count > medianWindowSize {
                    recentMIDINotes.removeFirst()
                }
            } else if !recentMIDINotes.isEmpty {
                recentMIDINotes.removeFirst()
            }

            let smoothedMIDI: Int? = recentMIDINotes.count >= medianMinCount
                ? median(of: recentMIDINotes) : nil

            let smoothedFreq = smoothedMIDI.map {
                440.0 * pow(2.0, (Double($0) - 69.0) / 12.0)
            }

            if let finished = segmentationEngine.process(
                frequency: smoothedFreq,
                timestamp: timestamp
            ) {
                notes.append(finished)
            }
        }
    }

    // MARK: - Helpers

    private nonisolated func computeRMS(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData?[0] else { return 0 }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0 }
        var sum: Float = 0
        vDSP_svesq(data, 1, &sum, vDSP_Length(count))
        return sqrt(sum / Float(count))
    }

    private func median(of values: [Int]) -> Int {
        let s = values.sorted()
        let m = s.count / 2
        return s.count % 2 == 0 ? (s[m - 1] + s[m]) / 2 : s[m]
    }
}

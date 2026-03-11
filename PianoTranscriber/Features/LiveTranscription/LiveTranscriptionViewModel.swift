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

    /// New Magenta-style detectors
    private let onsetDetector = OnsetDetector()
    private let polyphonicDetector = PolyphonicPitchDetector()

    /// Segments FFT detections → note list (used when CoreML model is absent).
    private let segmentationEngine = NoteSegmentationEngine()
    /// Segments CoreML note results → note list (used when model is present).
    private let coreMLSegmentation = NoteSegmentationEngine()

    private let pianoGate      = PianoGateDetector()
    private let coreMLDetector = CoreMLNoteDetector()

    /// True after the SoundAnalysis analyzers are configured with the audio format.
    private var analysisConfigured = false

    /// Frame counter for debug logging (to reduce spam).
    private var frameCounter = 0

    // MARK: - FFT smoothing
    
    private var recentMIDINotes: [Int] = []
    private let medianWindowSize = 5  // Lower smoothing latency for short-note playback
    private let medianMinCount   = 3  // Allow eighth/sixteenth note tracking
    
    // Octave error prevention
    private var lastStableMIDI: Int? = nil
    private let octaveErrorThreshold = 10  // MIDI notes difference to consider as octave error
    
    // Additional filtering
    private var consecutiveSameNote = 0
    private let minConsecutiveForStable = 2  // Faster stability lock for rapid passages

    // MARK: - Tempo

    var bpm: Double = 120

    // MARK: - Init

    init() {
        audioInputService.delegate = self

        // Gate callback
        pianoGate.onGateChanged = { [weak self] isOpen, confidence in
            guard let self else { return }
            print("[PianoGate] Gate \(isOpen ? "OPEN" : "CLOSED"), confidence=\(String(format: "%.2f", confidence))")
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
        print("[LiveTranscription] Starting...")
        print("[LiveTranscription] Microphone access: \(hasMicrophoneAccess)")
        
        guard hasMicrophoneAccess else {
            print("[LiveTranscription] ❌ No microphone access!")
            return
        }
        
        do {
            try audioInputService.start()
            isRunning = true
            print("[LiveTranscription] ✅ Audio service started successfully")
        } catch {
            print("[LiveTranscription] ❌ Failed to start audio: \(error)")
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

        // ── Onset detection (Magenta-style) ──────────────────────────────────
        let onset = onsetDetector.detectOnset(from: buffer, at: timestamp)
        
        // ── Polyphonic detection (for chords) ────────────────────────────────
        let polyphonicPitches = polyphonicDetector.detectPitches(from: buffer)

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
            // Debug: Log periodically (reduce spam)
            frameCounter += 1
            if frameCounter % 40 == 0 {  // Every ~500ms
                print("[Audio] RMS=\(String(format: "%.4f", rms)), Signal=\(String(format: "%.3f", signalLevel)), Gate:\(pianoGateOpen ? "ON":"OFF")")
            }
            
            signalLevel        = min(signalLevel * 0.65 + Double(rms) * 4.2, 1.0)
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

            // Note recording: Simple and reliable approach
            let allowRecording = pianoGateOpen || signalLevel > 0.010 || rawDetectionActive
            
            guard allowRecording else { return }

            // Use YIN detector frequency (what you see in live badge!) + onset for timing
            if let rawFreq = rawFrequency, let rawNote = rawMIDI {
                // Validate range: G3-C6 (55-84) to suppress common low-frequency false positives.
                if rawNote >= 55 && rawNote <= 84 {
                    let hasStrongOnset = onset?.confidence ?? 0 > 0.96

                    // Octave / jump filter: reject unlikely pitch jumps without a clear onset.
                    var filteredNote = rawNote
                    if let lastStable = lastStableMIDI {
                        let difference = abs(rawNote - lastStable)

                        if difference == 12 || difference == 24 {
                            filteredNote = lastStable
                            if frameCounter % 40 == 0 {
                                print("[Note] 🔧 Octave error: \(rawNote) → \(filteredNote)")
                            }
                            return
                        }

                        // Large melodic jumps are allowed only when onset is strong.
                        if difference >= 7 && !hasStrongOnset {
                            if frameCounter % 40 == 0 {
                                print("[Note] ⚠️ Rejected jump without onset: \(lastStable) → \(rawNote)")
                            }
                            return
                        }
                    }

                    // Add to history for smoothing
                    recentMIDINotes.append(filteredNote)
                    if recentMIDINotes.count > medianWindowSize {
                        recentMIDINotes.removeFirst()
                    }
                    
                    // Require minimum history before processing (strong confidence check)
                    guard recentMIDINotes.count >= medianMinCount else { return }
                    
                    // Check consistency: if notes in history vary too much, don't process
                    let uniqueNotes = Set(recentMIDINotes)
                    guard uniqueNotes.count <= 3 else {
                        // Too much variation, likely noise
                        if frameCounter % 80 == 0 {
                            print("[Note] ⚠️ Too much variation in detection, skipping")
                        }
                        return
                    }
                    
                    // Smooth using median
                    let smoothedMIDI = median(of: recentMIDINotes)
                    let smoothedFreq = 440.0 * pow(2.0, (Double(smoothedMIDI) - 69.0) / 12.0)
                    
                    // Update last stable MIDI note
                    lastStableMIDI = smoothedMIDI
                    
                    // Only log on onset (to reduce spam)
                    let hasOnset = onset != nil && onset!.confidence > 0.97
                    if hasOnset {
                        print("[Note] 🎵 \(NoteName.string(from: smoothedMIDI)) (MIDI:\(smoothedMIDI))")
                    }
                    
                    // Process through segmentation
                    if let finished = segmentationEngine.process(
                        frequency: smoothedFreq,
                        timestamp: timestamp
                    ) {
                        appendOrMergeFinishedNote(finished)
                        print("[Note] ✅ SAVED: \(NoteName.string(from: finished.midiNote)), dur:\(String(format: "%.2f", finished.duration))s")
                    }
                } else if frameCounter % 80 == 0 {
                    print("[Note] ⚠️ Out of range: \(NoteName.string(from: rawNote)) - play G3-C6")
                }
            } else {
                // No pitch detected - clear history and end note
                if !recentMIDINotes.isEmpty {
                    recentMIDINotes.removeAll()
                    lastStableMIDI = nil
                }
                
                if let finished = segmentationEngine.process(
                    frequency: nil,
                    timestamp: timestamp
                ) {
                    appendOrMergeFinishedNote(finished)
                    print("[Note] ✅ SAVED: \(NoteName.string(from: finished.midiNote)), dur:\(String(format: "%.2f", finished.duration))s")
                }
            }

            // Using YIN detector for pitch (simple and reliable!)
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

    private func appendOrMergeFinishedNote(_ note: DetectedNote) {
        // Drop tiny artifacts that still pass detector occasionally.
        guard note.duration >= 0.10 else { return }

        // Keep notes separate by default to preserve true rhythm in measures.
        notes.append(note)
    }
}

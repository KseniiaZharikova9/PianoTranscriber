# PianoTranscriber

Real-time piano transcription for macOS.
The app listens to microphone input, detects notes, quantizes rhythm in 4/4, renders notation on a staff, and exports MIDI.

## Highlights

- Real-time audio capture from microphone
- Pitch detection + piano/music gating
- Note segmentation into discrete events
- Duration quantization for notation (4/4)
- Multi-line staff rendering in SwiftUI
- MIDI export

## Tech Stack

- **Language:** Swift
- **UI:** SwiftUI (`Canvas`)
- **Audio I/O:** AVFoundation
- **DSP:** Accelerate / vDSP
- **ML / Classification:** SoundAnalysis + Core ML
- **Platform:** macOS

## Architecture

```mermaid
flowchart LR
    A[AudioInputService<br/>AVAudioEngine tap] --> B[Pitch Detector<br/>YIN or FFT]
    A --> C[PianoGateDetector<br/>SoundAnalysis]
    A --> D[CoreMLNoteDetector<br/>Optional]

    B --> E[NoteSegmentationEngine]
    C --> E
    D --> E

    E --> F[LiveTranscriptionViewModel]
    F --> G[StaffView<br/>Notation Rendering]
    F --> H[MIDIExportService]
```

## Project Structure

```text
PianoTranscriber/
├─ Features/
│  └─ LiveTranscription/
│     ├─ LiveTranscriptionView.swift
│     ├─ LiveTranscriptionViewModel.swift
│     ├─ StaffView.swift
│     ├─ MusicNotationQuantizer.swift
│     └─ Models/
├─ Services/
│  ├─ Audio/        (input + permissions)
│  ├─ Detection/    (pitch + segmentation)
│  ├─ ML/           (gate + note classifier)
│  └─ Export/       (MIDI)
└─ PianoTranscriberApp.swift
```

## Runtime Flow

1. `AudioInputService` streams PCM buffers from microphone.
2. Pitch, gate, and optional ML note detection run in parallel.
3. `NoteSegmentationEngine` converts frame-level detections into note events.
4. `LiveTranscriptionViewModel` maintains session state and note list.
5. `StaffView` renders notes by measures (4/4), and MIDI export is available.

## Notes

- Current notation workflow targets **4/4** measure logic.
- Detection sensitivity can be tuned in detection services and view-model thresholds.
- Core ML note path is optional and can be enabled/disabled in the view model.

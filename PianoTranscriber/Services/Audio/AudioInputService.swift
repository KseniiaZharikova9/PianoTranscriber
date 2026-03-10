//
//  AudioInputService.swift
//  PianoTranscriber
//
//  Captures microphone input via AVAudioEngine and emits analysis windows
//  of a fixed size (analysisWindowSize samples) to the delegate.
//
//  Why fixed-window accumulation?
//  AVAudioEngine's installTap delivers variable-sized buffers (typically 512–2048
//  samples depending on hardware). For piano's lowest note A0 (27.5 Hz) we need
//  at least one full period = 44100 / 27.5 ≈ 1604 samples in the analysis window.
//  A 4096-sample window covers ~93 ms and reliably detects frequencies down to ~22 Hz
//  while emitting a new window every hopSize samples (~46 ms) for responsive display.
//
//  Concurrency note (SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor)
//  All stored properties below are marked nonisolated(unsafe) because they are
//  accessed exclusively on the audio tap's background thread. start() and stop()
//  complete their setup/teardown before the tap fires or after it is removed,
//  so there is no data race despite the lack of a formal actor boundary.
//

import AVFoundation

protocol AudioInputServiceDelegate: AnyObject, Sendable {
    // nonisolated so the call from the audio tap thread (emitWindow) crosses no actor boundary.
    nonisolated func audioInputService(
        _ service: AudioInputService,
        didReceive buffer: AVAudioPCMBuffer,
        time: AVAudioTime
    )
}

final class AudioInputService: @unchecked Sendable {

    // MARK: - Configuration

    /// Analysis window size (samples).
    /// 4096 @ 44100 Hz ≈ 93 ms. Frequency resolution = 44100/4096 ≈ 10.8 Hz — fine enough
    /// to distinguish A0 (27.5 Hz) from adjacent notes. Required by FFTPitchDetector.
    private let analysisWindowSize = 4096

    /// Hop between successive windows.
    /// 512 @ 44100 Hz ≈ 12 ms — the window fills in ~93 ms on cold start,
    /// then a fresh result arrives every 12 ms.
    private let hopSize = 512

    // MARK: - State  (all nonisolated(unsafe) — see file header)

    nonisolated(unsafe) weak var delegate: AudioInputServiceDelegate?
    nonisolated(unsafe) private let engine = AVAudioEngine()
    nonisolated(unsafe) private var isRunning = false
    nonisolated(unsafe) private var sampleAccumulator: [Float] = []
    nonisolated(unsafe) private var accumulatedFormat: AVAudioFormat?

    // MARK: - Public API

    nonisolated func start() throws {
        guard !isRunning else { return }

        sampleAccumulator.removeAll()
        accumulatedFormat = nil

        let inputNode   = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        accumulatedFormat = inputFormat

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(
            onBus: 0,
            bufferSize: AVAudioFrameCount(hopSize),
            format: inputFormat
        ) { [weak self] buffer, time in
            self?.accumulate(buffer: buffer, time: time)
        }

        engine.prepare()
        try engine.start()
        isRunning = true
    }

    nonisolated func stop() {
        guard isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        sampleAccumulator.removeAll()
        isRunning = false
    }

    // MARK: - Sample accumulation

    private nonisolated func accumulate(buffer: AVAudioPCMBuffer, time: AVAudioTime) {
        guard let channelData = buffer.floatChannelData?[0] else { return }
        let frameCount = Int(buffer.frameLength)

        sampleAccumulator.append(
            contentsOf: UnsafeBufferPointer(start: channelData, count: frameCount)
        )

        while sampleAccumulator.count >= analysisWindowSize {
            emitWindow(time: time)
            let remove = min(hopSize, sampleAccumulator.count)
            sampleAccumulator.removeFirst(remove)
        }
    }

    private nonisolated func emitWindow(time: AVAudioTime) {
        guard
            let format = accumulatedFormat,
            let analysisBuffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(analysisWindowSize)
            )
        else { return }

        analysisBuffer.frameLength = AVAudioFrameCount(analysisWindowSize)

        // update(from:count:) is the Swift 5.9+ replacement for the deprecated assign(from:count:)
        sampleAccumulator.withUnsafeBufferPointer { ptr in
            analysisBuffer.floatChannelData?[0]
                .update(from: ptr.baseAddress!, count: analysisWindowSize)
        }

        delegate?.audioInputService(self, didReceive: analysisBuffer, time: time)
    }
}

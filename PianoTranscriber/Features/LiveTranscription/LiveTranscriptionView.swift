//
//  LiveTranscriptionView.swift
//  PianoTranscriber
//

import SwiftUI

struct LiveTranscriptionView: View {
    @State private var viewModel = LiveTranscriptionViewModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {

            // ── Top bar ──────────────────────────────────────────────────────
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Piano Transcriber")
                        .font(.title2.bold())
                    Text(viewModel.isRunning ? "Listening…" : "Stopped")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                // Mic level meter + detection status
                if viewModel.isRunning {
                    VStack(alignment: .trailing, spacing: 4) {
                        HStack(spacing: 6) {
                            // FFT detection dot
                            Circle()
                                .fill(viewModel.rawDetectionActive ? Color.green : Color.secondary.opacity(0.3))
                                .frame(width: 8, height: 8)
                                .animation(.easeInOut(duration: 0.05), value: viewModel.rawDetectionActive)

                            Text(viewModel.coreMLActive ? "FFT+ML" : "FFT")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(viewModel.coreMLActive ? Color.accentColor : .secondary)

                            // Level bar
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(Color.secondary.opacity(0.15))
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(levelColor(viewModel.signalLevel))
                                        .frame(width: geo.size.width * viewModel.signalLevel)
                                        .animation(.easeOut(duration: 0.05), value: viewModel.signalLevel)
                                }
                            }
                            .frame(width: 80, height: 8)
                        }

                        Text(viewModel.currentFrequencyText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 160)
                }

                // Live note badge
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(viewModel.currentMIDINote != nil
                              ? Color.accentColor.opacity(0.15)
                              : Color.secondary.opacity(0.08))
                        .frame(width: 100, height: 52)

                    VStack(spacing: 1) {
                        Text(viewModel.currentNoteText)
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                            .foregroundStyle(viewModel.currentMIDINote != nil ? .primary : .secondary)
                            .contentTransition(.numericText())
                            .animation(.easeInOut(duration: 0.1), value: viewModel.currentNoteText)

                        Text(viewModel.currentMIDINote != nil ? viewModel.currentFrequencyText : " ")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 12)

            // ── Staff ────────────────────────────────────────────────────────
            StaffView(notes: viewModel.notes,
                      currentMIDINote: viewModel.currentMIDINote,
                      bpm: viewModel.bpm)
                .padding(.horizontal, 12)

            // ── Controls ─────────────────────────────────────────────────────
            HStack(spacing: 10) {
                if !viewModel.hasMicrophoneAccess {
                    Button("Grant Microphone Access") {
                        Task { await viewModel.requestPermission() }
                    }
                    .buttonStyle(.borderedProminent)

                    if viewModel.permissionDenied {
                        Text("Access denied — open System Settings › Privacy & Security › Microphone")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } else {
                    Button(viewModel.isRunning ? "Stop" : "Start") {
                        viewModel.isRunning ? viewModel.stop() : viewModel.start()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(viewModel.isRunning ? .red : .accentColor)
                    .keyboardShortcut(.space, modifiers: [])

                    if !viewModel.notes.isEmpty {
                        Button("Clear") { viewModel.clearNotes() }
                            .buttonStyle(.bordered)
                    }

                    Spacer()

                    // BPM picker for note-value quantization
                    HStack(spacing: 6) {
                        Text("BPM")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Slider(value: $viewModel.bpm, in: 40...200, step: 1)
                            .frame(width: 100)
                        Text("\(Int(viewModel.bpm))")
                            .font(.subheadline.monospacedDigit())
                            .frame(width: 32)
                    }

                    Text("\(viewModel.notes.count) note\(viewModel.notes.count == 1 ? "" : "s")")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            Divider()

            // ── Note list ─────────────────────────────────────────────────────
            if viewModel.notes.isEmpty {
                ContentUnavailableView(
                    "No Notes Yet",
                    systemImage: "pianokeys",
                    description: Text("Press Start and play something.")
                )
                .frame(maxHeight: 180)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(viewModel.notes.reversed()) { note in
                            NoteRowView(note: note)
                            Divider().padding(.leading, 16)
                        }
                    }
                }
                .frame(maxHeight: 220)
            }
        }
        .frame(minWidth: 660, minHeight: 540)
        .task {
            await viewModel.requestPermission()
        }
    }
}

// MARK: - Helpers

private func levelColor(_ level: Double) -> Color {
    if level > 0.75 { return .red }
    if level > 0.45 { return .orange }
    return .green
}

// MARK: - Note row

private struct NoteRowView: View {
    let note: DetectedNote

    var body: some View {
        HStack(spacing: 0) {
            // Staff position indicator dot
            Circle()
                .fill(Color.accentColor.opacity(0.7))
                .frame(width: 6, height: 6)
                .padding(.leading, 16)
                .padding(.trailing, 10)

            Text(NoteName.string(from: note.midiNote))
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .frame(width: 48, alignment: .leading)

            Text(String(format: "%.1f Hz", note.frequency))
                .font(.body.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 90, alignment: .leading)

            Spacer()

            let dur = note.endedAt - note.startedAt
            Text(String(format: "%.2f s", dur))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
                .padding(.trailing, 16)
        }
        .padding(.vertical, 7)
    }
}

//
//  ExampleUsageView.swift
//  PianoTranscriber
//
//  Example view demonstrating the improved note detection system.
//

import SwiftUI

/// Complete example showing all features of the improved transcription system.
struct TranscriptionDemoView: View {
    @State private var viewModel = LiveTranscriptionViewModel()
    @State private var settings = TranscriptionSettings()
    @State private var showSettings = false
    
    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                // ── Live Detection Badge ─────────────────────────────────
                liveBadgeSection
                
                // ── Signal Meter ─────────────────────────────────────────
                signalMeterSection
                
                // ── Controls ─────────────────────────────────────────────
                controlSection
                
                // ── Tabs: Raw Notes vs Quantized ────────────────────────
                TabView {
                    rawNotesTab
                        .tabItem { Label("Raw Notes", systemImage: "list.bullet") }
                    
                    quantizedNotesTab
                        .tabItem { Label("Notation", systemImage: "music.note.list") }
                }
            }
            .padding()
            .navigationTitle("Piano Transcriber")
            .toolbar {
                #if os(iOS)
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gear")
                    }
                }
                #else
                ToolbarItem(placement: .automatic) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gear")
                    }
                }
                #endif
            }
            .sheet(isPresented: $showSettings) {
                settingsView
            }
        }
    }
    
    // MARK: - Live Badge
    
    private var liveBadgeSection: some View {
        VStack(spacing: 8) {
            Text(viewModel.currentNoteText)
                .font(.system(size: 72, weight: .bold, design: .rounded))
                .foregroundStyle(viewModel.rawDetectionActive ? .primary : .secondary)
            
            Text(viewModel.currentFrequencyText)
                .font(.caption)
                .foregroundStyle(.secondary)
            
            HStack(spacing: 12) {
                statusIndicator("Gate", isActive: viewModel.pianoGateOpen)
                statusIndicator("CoreML", isActive: viewModel.coreMLActive)
            }
            .font(.caption2)
        }
        .padding()
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
    
    private func statusIndicator(_ label: String, isActive: Bool) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(isActive ? Color.green : Color.gray.opacity(0.3))
                .frame(width: 8, height: 8)
            Text(label)
                .foregroundStyle(isActive ? .primary : .secondary)
        }
    }
    
    // MARK: - Signal Meter
    
    private var signalMeterSection: some View {
        VStack(spacing: 4) {
            Text("Signal Level")
                .font(.caption)
                .foregroundStyle(.secondary)
            
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    // Background
                    RoundedRectangle(cornerRadius: 4)
                        .fill(.gray.opacity(0.2))
                    
                    // Level
                    RoundedRectangle(cornerRadius: 4)
                        .fill(meterColor(for: viewModel.signalLevel))
                        .frame(width: geometry.size.width * viewModel.signalLevel)
                }
            }
            .frame(height: 12)
        }
        .padding(.horizontal)
    }
    
    private func meterColor(for level: Double) -> Color {
        switch level {
        case 0..<0.02: return .gray
        case 0.02..<0.5: return .green
        case 0.5..<0.8: return .yellow
        default: return .red
        }
    }
    
    // MARK: - Controls
    
    private var controlSection: some View {
        VStack(spacing: 12) {
            // BPM Control
            HStack {
                Text("BPM:")
                    .font(.headline)
                
                Slider(value: $viewModel.bpm, in: 40...240, step: 1)
                
                Text("\(Int(viewModel.bpm))")
                    .font(.headline)
                    .frame(width: 50)
            }
            
            // Main Controls
            HStack(spacing: 16) {
                if viewModel.isRunning {
                    Button("Stop", systemImage: "stop.fill") {
                        viewModel.stop()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                } else {
                    Button("Start", systemImage: "record.circle") {
                        Task {
                            await viewModel.requestPermission()
                            viewModel.start()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
                
                Button("Clear", systemImage: "trash") {
                    viewModel.clearNotes()
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.notes.isEmpty)
            }
            .font(.headline)
        }
        .padding()
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
    
    // MARK: - Raw Notes Tab
    
    private var rawNotesTab: some View {
        VStack {
            if viewModel.notes.isEmpty {
                emptyStateView(
                    icon: "music.note",
                    message: "No notes detected yet",
                    hint: "Press Start and play some piano notes"
                )
            } else {
                List {
                    Section {
                        Text("\(viewModel.notes.count) notes detected")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    
                    ForEach(viewModel.notes) { note in
                        rawNoteRow(note)
                    }
                }
            }
        }
    }
    
    private func rawNoteRow(_ note: DetectedNote) -> some View {
        HStack {
            // Note name
            Text(NoteName.string(from: note.midiNote))
                .font(.headline)
                .frame(width: 60, alignment: .leading)
            
            // Frequency
            Text(String(format: "%.1f Hz", note.frequency))
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 80, alignment: .leading)
            
            Spacer()
            
            // Duration
            Text(String(format: "%.3fs", note.duration))
                .font(.caption)
                .foregroundStyle(.secondary)
            
            // Confidence meter
            confidenceMeter(note.confidence)
        }
    }
    
    private func confidenceMeter(_ confidence: Double) -> some View {
        ZStack(alignment: .leading) {
            Capsule()
                .fill(.gray.opacity(0.2))
                .frame(width: 40, height: 8)
            
            Capsule()
                .fill(confidenceColor(confidence))
                .frame(width: 40 * confidence, height: 8)
        }
    }
    
    private func confidenceColor(_ confidence: Double) -> Color {
        switch confidence {
        case 0..<0.5: return .red
        case 0.5..<0.7: return .orange
        case 0.7..<0.9: return .yellow
        default: return .green
        }
    }
    
    // MARK: - Quantized Notes Tab
    
    private var quantizedNotesTab: some View {
        VStack {
            // TODO: Add musicalEvents property to LiveTranscriptionViewModel
            emptyStateView(
                icon: "music.note.list",
                message: "Quantization coming soon",
                hint: "Add MusicNotationQuantizer integration"
            )
            
            /*
            if viewModel.musicalEvents.isEmpty {
                emptyStateView(
                    icon: "music.note.list",
                    message: "No musical events yet",
                    hint: "Notes will be quantized automatically"
                )
            } else {
                List {
                    Section {
                        Text("\(viewModel.musicalEvents.count) musical events")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    
                    ForEach(viewModel.musicalEvents) { event in
                        musicalEventRow(event)
                    }
                }
            }
            */
        }
    }
    
    private func musicalEventRow(_ event: MusicalEvent) -> some View {
        HStack(spacing: 12) {
            // Event type icon
            eventTypeIcon(event.type)
                .frame(width: 30)
            
            // Notes
            VStack(alignment: .leading, spacing: 2) {
                Text(event.noteNames.joined(separator: " + "))
                    .font(.headline)
                
                Text(clefName(event.clef))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            
            Spacer()
            
            // Rhythmic value
            VStack(alignment: .trailing, spacing: 2) {
                Text(rhythmicSymbol(event.rhythmicValue))
                    .font(.title2)
                
                Text(rhythmicName(event.rhythmicValue))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
    
    private func eventTypeIcon(_ type: MusicalEvent.EventType) -> some View {
        Group {
            switch type {
            case .note:
                Image(systemName: "music.note")
                    .foregroundStyle(.blue)
            case .chord:
                Image(systemName: "music.note.list")
                    .foregroundStyle(.purple)
            case .rest:
                Image(systemName: "pause")
                    .foregroundStyle(.gray)
            }
        }
        .font(.title3)
    }
    
    private func rhythmicSymbol(_ value: RhythmicValue) -> String {
        switch value {
        case .whole: return "𝅝"
        case .half: return "𝅗𝅥"
        case .quarter: return "♩"
        case .eighth: return "♪"
        case .sixteenth: return "𝅘𝅥𝅯"
        case .thirtySecond: return "𝅘𝅥𝅰"
        }
    }
    
    private func rhythmicName(_ value: RhythmicValue) -> String {
        switch value {
        case .whole: return "Whole"
        case .half: return "Half"
        case .quarter: return "Quarter"
        case .eighth: return "Eighth"
        case .sixteenth: return "16th"
        case .thirtySecond: return "32nd"
        }
    }
    
    private func clefName(_ clef: MusicClef) -> String {
        switch clef {
        case .treble: return "Treble (𝄞)"
        case .bass: return "Bass (𝄢)"
        }
    }
    
    // MARK: - Empty State
    
    private func emptyStateView(icon: String, message: String, hint: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 60))
                .foregroundStyle(.secondary)
            
            Text(message)
                .font(.headline)
            
            Text(hint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
    }
    
    // MARK: - Settings View
    
    private var settingsView: some View {
        NavigationStack {
            Form {
                // Preset selection
                Section("Preset") {
                    Picker("Mode", selection: $settings.currentPreset) {
                        ForEach(TranscriptionPreset.allCases, id: \.self) { preset in
                            VStack(alignment: .leading) {
                                Text(preset.rawValue)
                                Text(preset.description)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .tag(preset)
                        }
                    }
                    .pickerStyle(.menu)
                }
                
                // Onset detection
                Section("Onset Detection") {
                    settingSlider(
                        "Flux Threshold",
                        value: $settings.onsetFluxThreshold,
                        range: 0.05...0.5
                    )
                    
                    settingSlider(
                        "HFC Threshold",
                        value: $settings.onsetHFCThreshold,
                        range: 0.05...0.5
                    )
                }
                
                // Polyphonic detection
                Section("Polyphonic Detection") {
                    settingSlider(
                        "Confidence",
                        value: $settings.polyConfidenceThreshold,
                        range: 0.1...0.9
                    )
                    
                    Stepper("Harmonics: \(settings.harmonicCount)",
                            value: $settings.harmonicCount,
                            in: 1...8)
                    
                    Picker("FFT Size", selection: $settings.fftSize) {
                        Text("2048").tag(2048)
                        Text("4096").tag(4096)
                        Text("8192").tag(8192)
                    }
                }
                
                // Quantization
                Section("Quantization") {
                    Picker("Grid", selection: $settings.quantizationGrid) {
                        Text("Whole").tag(QuantizationGrid.whole)
                        Text("Half").tag(QuantizationGrid.half)
                        Text("Quarter").tag(QuantizationGrid.quarter)
                        Text("Eighth").tag(QuantizationGrid.eighth)
                        Text("16th").tag(QuantizationGrid.sixteenth)
                        Text("32nd").tag(QuantizationGrid.thirtySecond)
                    }
                    
                    Toggle("Auto Quantization", isOn: $settings.enableAutoQuantization)
                }
            }
            .navigationTitle("Settings")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                #if os(iOS)
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") {
                        showSettings = false
                    }
                }
                #else
                ToolbarItem(placement: .automatic) {
                    Button("Done") {
                        showSettings = false
                    }
                }
                #endif
            }
        }
    }
    
    private func settingSlider(_ label: String, value: Binding<Float>, range: ClosedRange<Float>) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(String(format: "%.2f", value.wrappedValue))
                .foregroundStyle(.secondary)
                .frame(width: 50)
            Slider(value: value, in: range)
                .frame(width: 100)
        }
    }
}

#Preview {
    TranscriptionDemoView()
}

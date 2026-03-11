//
//  StaffView.swift
//  PianoTranscriber
//
//  Multi-line grand-staff renderer with automatic line breaks.
//  Displays 4 measures per line, automatically wrapping to new lines.
//  Supports scrolling for large numbers of notes.
//
//  Note value (whole / half / quarter / eighth / sixteenth) is derived from
//  the note's real duration quantized to the given BPM.
//
//  Note-head rules
//  ───────────────
//  whole    — open hollow head (slightly wider), no stem
//  half     — open hollow head, stem
//  quarter  — filled head, stem
//  eighth   — filled head, stem + 1 flag
//  sixteenth— filled head, stem + 2 flags
//
//  Staff position system: diatonic steps from middle C (C4 = 0).
//  Treble bottom line E4 = pos 2.  Bass bottom line G2 = pos −10.
//  Notes ≥ 0 → treble.  Notes < 0 → bass.
//

import SwiftUI

struct StaffView: View {
    let notes:           [DetectedNote]
    let currentMIDINote: Int?
    let bpm:             Double          // for note-value quantization

    // MARK: - Layout Constants

    private let lineSpacing: CGFloat = 13
    private var halfStep:    CGFloat  { lineSpacing / 2 }
    private let noteW:       CGFloat  = 6.2    // note head half-width (more compact)
    private let noteH:       CGFloat  = 4.8    // note head half-height (more compact)
    private let noteXStep:   CGFloat  = 48
    private let minNoteSpacing: CGFloat = 17   // Prevent visual overlap on dense passages
    private let clefWidth:   CGFloat  = 52
    private let leftMargin:  CGFloat  = 10
    private let rightMargin: CGFloat  = 20
    
    // Multi-line layout
    private let measuresPerLine: Int     = 4      // 4 measures per line
    private let beatsPerMeasure: Int     = 4      // 4/4 time signature (4 beats per measure)
    private let staffLineHeight: CGFloat = 180    // Height for one staff line
    private let staffLineSpacing: CGFloat = 30    // Vertical spacing between staff lines
    private let totalStaffLines: Int     = 10     // Always show 10 staff lines

    // Render all notes on the treble staff (single-staff mode).
    private let useBassStaff = false

    // MARK: - Body

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                let staffLines = organizeNotesIntoLines()

                // Always show 10 staff lines, fill with notes as available
                ForEach(0..<totalStaffLines, id: \.self) { lineIndex in
                    let lineNotes = lineIndex < staffLines.count ? staffLines[lineIndex] : []
                    let isLastLine = lineIndex == staffLines.count - 1

                    StaffLineView(
                        notes: lineNotes,
                        lineIndex: lineIndex,
                        currentMIDINote: isLastLine ? currentMIDINote : nil,
                        bpm: bpm,
                        lineSpacing: lineSpacing,
                        halfStep: halfStep,
                        noteW: noteW,
                        noteH: noteH,
                        noteXStep: noteXStep,
                        minNoteSpacing: minNoteSpacing,
                        clefWidth: clefWidth,
                        leftMargin: leftMargin,
                        rightMargin: rightMargin,
                        useBassStaff: useBassStaff,
                        measuresPerLine: measuresPerLine,
                        beatsPerMeasure: beatsPerMeasure
                    )
                    .frame(height: staffLineHeight)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal, 12)
                    .padding(.vertical, staffLineSpacing / 2)
                }
            }
            .padding(.vertical, 12)
        }
        .frame(minHeight: 200)
    }
    
    // MARK: - Organize Notes into Lines
    
    /// Groups notes strictly by meter: 4 beats per measure, 4 measures per line.
    private func organizeNotesIntoLines() -> [[DetectedNote]] {
        guard !notes.isEmpty else { return [] }

        var measures: [[DetectedNote]] = []
        var currentMeasure: [DetectedNote] = []
        var beatsInMeasure: Double = 0
        let beatsPerMeasureDouble = Double(beatsPerMeasure)

        for note in notes {
            let noteBeats = note.noteValue(bpm: bpm).beats

            if beatsInMeasure + noteBeats > beatsPerMeasureDouble && !currentMeasure.isEmpty {
                measures.append(currentMeasure)
                currentMeasure = [note]
                beatsInMeasure = noteBeats
            } else {
                currentMeasure.append(note)
                beatsInMeasure += noteBeats
            }

            if beatsInMeasure >= beatsPerMeasureDouble - 0.0001 {
                measures.append(currentMeasure)
                currentMeasure = []
                beatsInMeasure = 0
            }
        }

        if !currentMeasure.isEmpty {
            measures.append(currentMeasure)
        }

        var lines: [[DetectedNote]] = []
        var currentLine: [DetectedNote] = []
        var measureCount = 0

        for measure in measures {
            currentLine.append(contentsOf: measure)
            measureCount += 1

            if measureCount == measuresPerLine {
                lines.append(currentLine)
                currentLine = []
                measureCount = 0
            }
        }

        if !currentLine.isEmpty {
            lines.append(currentLine)
        }

        return lines
    }
}

// MARK: - StaffLineView (Single Line)

/// Renders a single line of the staff with up to 4 measures.
private struct StaffLineView: View {
    let notes: [DetectedNote]
    let lineIndex: Int
    let currentMIDINote: Int?
    let bpm: Double
    
    // Layout parameters passed from parent
    let lineSpacing: CGFloat
    let halfStep: CGFloat
    let noteW: CGFloat
    let noteH: CGFloat
    let noteXStep: CGFloat
    let minNoteSpacing: CGFloat
    let clefWidth: CGFloat
    let leftMargin: CGFloat
    let rightMargin: CGFloat
    let useBassStaff: Bool
    let measuresPerLine: Int
    let beatsPerMeasure: Int
    
    /// Y of treble bottom line (E4).
    private let trebleBottomY: CGFloat = 80
    /// Y of bass bottom line (G2)
    private var bassBottomY: CGFloat { trebleBottomY + 7 * lineSpacing }
    
    var body: some View {
        Canvas { context, size in
            // Draw staff lines
            drawStaffLines(context: context, size: size, bottomY: trebleBottomY)
            if useBassStaff {
                drawStaffLines(context: context, size: size, bottomY: bassBottomY)
                drawConnector(context: context, size: size)
            }
            
            // Draw clefs
            drawTrebleClef(context: context)
            if useBassStaff {
                drawBassClef(context: context)
            }
            
            // Draw bar lines (measure separators)
            drawBarLines(context: context, size: size)
            
            // Draw notes
            drawNotes(context: context, size: size)
            
            // Draw current note indicator (only on last line)
            if let midi = currentMIDINote {
                let x = size.width - rightMargin - noteXStep * 0.7
                drawNote(context: context, x: x, midiNote: midi,
                         value: .quarter, color: .blue)
            }
        }
    }
    
    // MARK: - Coordinate Helper
    
    private func yFor(_ pos: Int) -> CGFloat {
        trebleBottomY - CGFloat(pos - 2) * halfStep
    }
    
    // MARK: - Drawing Methods
    
    private func drawStaffLines(context: GraphicsContext, size: CGSize, bottomY: CGFloat) {
        let x0 = leftMargin + clefWidth
        let x1 = size.width - rightMargin
        for i in 0 ..< 5 {
            let y = bottomY - CGFloat(i) * lineSpacing
            var p = Path()
            p.move(to:    CGPoint(x: x0, y: y))
            p.addLine(to: CGPoint(x: x1, y: y))
            context.stroke(p, with: .color(.primary.opacity(0.5)), lineWidth: 1)
        }
    }
    
    private func drawConnector(context: GraphicsContext, size: CGSize) {
        let x = leftMargin + clefWidth
        var p = Path()
        p.move(to:    CGPoint(x: x, y: trebleBottomY - 4 * lineSpacing))
        p.addLine(to: CGPoint(x: x, y: bassBottomY))
        context.stroke(p, with: .color(.primary.opacity(0.5)), lineWidth: 1.5)
    }
    
    private func drawTrebleClef(context: GraphicsContext) {
        let fontSize = lineSpacing * 5.8
        context.draw(
            context.resolve(
                Text("𝄞").font(.system(size: fontSize)).foregroundColor(.primary)
            ),
            at: CGPoint(x: leftMargin + clefWidth * 0.55,
                        y: trebleBottomY - lineSpacing * 1.5)
        )
    }
    
    private func drawBassClef(context: GraphicsContext) {
        let fontSize = lineSpacing * 3.2
        context.draw(
            context.resolve(
                Text("𝄢").font(.system(size: fontSize)).foregroundColor(.primary)
            ),
            at: CGPoint(x: leftMargin + clefWidth * 0.5,
                        y: yFor(-4) + lineSpacing * 0.15)
        )
    }
    
    private func drawBarLines(context: GraphicsContext, size: CGSize) {
        let startX = leftMargin + clefWidth + 20
        let availableWidth = size.width - startX - rightMargin
        let measureWidth = availableWidth / CGFloat(measuresPerLine)

        // Draw all measure boundaries including the first one.
        for i in 0...measuresPerLine {
            let x = startX + CGFloat(i) * measureWidth
            var p = Path()
            p.move(to:    CGPoint(x: x, y: trebleBottomY - 4 * lineSpacing))
            p.addLine(to: CGPoint(x: x, y: trebleBottomY))
            context.stroke(p, with: .color(.primary.opacity(0.45)), lineWidth: 1.2)
        }
    }
    
    private func drawNotes(context: GraphicsContext, size: CGSize) {
        guard !notes.isEmpty else { return }

        let startX = leftMargin + clefWidth + 20
        let availableWidth = size.width - startX - rightMargin
        let measureWidth = availableWidth / CGFloat(measuresPerLine)

        // Keep noteheads away from barlines by using an inset inside each measure.
        let measureInset = max(8, noteW + 2)

        var currentBeats: Double = 0
        let beatsPerMeasureDouble = Double(beatsPerMeasure)

        for note in notes {
            let value = note.noteValue(bpm: bpm)
            let noteBeats = min(value.beats, beatsPerMeasureDouble)

            let currentMeasure = Int(currentBeats / beatsPerMeasureDouble)
            let beatInMeasure = currentBeats.truncatingRemainder(dividingBy: beatsPerMeasureDouble)

            // Keep strict rhythmic grouping: snap start position to 1/16 beat grid.
            let quantizedBeatInMeasure = (beatInMeasure * 4).rounded() / 4
            let positionInMeasure = quantizedBeatInMeasure / beatsPerMeasureDouble

            let measureStartX = startX + (CGFloat(currentMeasure) * measureWidth)
            let innerStartX = measureStartX + measureInset
            let innerWidth = max(1, measureWidth - measureInset * 2)
            let x = innerStartX + (innerWidth * CGFloat(positionInMeasure))

            drawNote(context: context, x: x, midiNote: note.midiNote,
                     value: value, color: .primary)

            currentBeats += noteBeats
        }
    }

    
    private func drawNote(context: GraphicsContext,
                          x: CGFloat,
                          midiNote: Int,
                          value: NoteValue,
                          color: Color) {
        let pos   = StaffView.staffPos(for: midiNote)
        let noteY = yFor(pos)
        let sharp = StaffView.isSharp(midiNote: midiNote)
        let treble = true

        // 1. Ledger lines (behind everything else)
        drawLedgerLines(context: context, x: x, staffPos: pos, treble: treble, color: color)

        // 2. Note head
        drawNoteHead(context: context, x: x, y: noteY, value: value, color: color)

        // 3. Stem + flags
        if value.hasStem {
            let stemUp = true
            drawStem(context: context, x: x, y: noteY, up: stemUp,
                     flagCount: value.flagCount, color: color)
        }

        // 4. Dot (if note has a dot, place it to the right of the note head)
        if value.hasDot {
            drawDot(context: context, x: x, y: noteY, color: color)
        }

        // 5. Sharp accidental
        if sharp {
            context.draw(
                context.resolve(
                    Text("♯")
                        .font(.system(size: noteH * 2.2, weight: .semibold))
                        .foregroundColor(color)
                ),
                at: CGPoint(x: x - noteW - noteH * 1.4, y: noteY)
            )
        }
    }
    
    private func drawDot(context: GraphicsContext,
                         x: CGFloat, y: CGFloat,
                         color: Color) {
        let dotRadius: CGFloat = 2.5
        let dotOffset: CGFloat = noteW + 6  // Place dot to the right of note head
        
        let dotCenter = CGPoint(x: x + dotOffset, y: y)
        let dotRect = CGRect(
            x: dotCenter.x - dotRadius,
            y: dotCenter.y - dotRadius,
            width: dotRadius * 2,
            height: dotRadius * 2
        )
        
        context.fill(Path(ellipseIn: dotRect), with: .color(color))
    }
    
    private func drawNoteHead(context: GraphicsContext,
                               x: CGFloat, y: CGFloat,
                               value: NoteValue,
                               color: Color) {
        let w = value == .whole ? noteW * 1.2 : noteW
        let h = noteH
        let rect = CGRect(x: x - w, y: y - h / 2, width: w * 2, height: h)

        if value.isFilled {
            context.fill(Path(ellipseIn: rect), with: .color(color))
        } else {
            context.fill(Path(ellipseIn: rect),   with: .color(Color(nsColor: .windowBackgroundColor)))
            context.stroke(Path(ellipseIn: rect), with: .color(color), lineWidth: 1.5)
        }
    }
    
    private func drawStem(context: GraphicsContext,
                          x: CGFloat, y: CGFloat,
                          up: Bool,
                          flagCount: Int,
                          color: Color) {
        let stemLen: CGFloat = lineSpacing * 3.2
        let stemX  = up ? x + noteW - 0.5 : x - noteW + 0.5
        let tipY   = up ? y - stemLen : y + stemLen

        var stem = Path()
        stem.move(to:    CGPoint(x: stemX, y: y))
        stem.addLine(to: CGPoint(x: stemX, y: tipY))
        context.stroke(stem, with: .color(color), lineWidth: 1.2)

        for i in 0 ..< flagCount {
            let flagOffset = CGFloat(i) * 8
            drawFlag(context: context, stemX: stemX, tipY: tipY,
                     offset: flagOffset, up: up, color: color)
        }
    }
    
    private func drawFlag(context: GraphicsContext,
                          stemX: CGFloat, tipY: CGFloat,
                          offset: CGFloat,
                          up: Bool,
                          color: Color) {
        let startY = tipY + (up ? offset : -offset)
        let endY   = startY + (up ?  14 : -14)
        let cp1Y   = startY + (up ?   3 : -3)
        let cp2Y   = startY + (up ?  10 : -10)
        let endX   = stemX + 10

        var flag = Path()
        flag.move(to: CGPoint(x: stemX, y: startY))
        flag.addCurve(
            to:       CGPoint(x: endX,  y: endY),
            control1: CGPoint(x: stemX + 10, y: cp1Y),
            control2: CGPoint(x: endX,       y: cp2Y)
        )
        context.stroke(flag, with: .color(color), lineWidth: 1.5)
    }
    
    private func drawLedgerLines(context: GraphicsContext,
                                 x: CGFloat,
                                 staffPos: Int,
                                 treble: Bool,
                                 color: Color) {
        let hw: CGFloat = noteW + 4

        func ledger(at pos: Int) {
            let lineY = yFor(pos)
            var p = Path()
            p.move(to:    CGPoint(x: x - hw, y: lineY))
            p.addLine(to: CGPoint(x: x + hw, y: lineY))
            context.stroke(p, with: .color(color), lineWidth: 1.2)
        }

        var p = 0
        while staffPos <= p { ledger(at: p); p -= 2; if p < -20 { break } }
        p = 12
        while staffPos >= p { ledger(at: p); p += 2; if p > 28  { break } }
    }
}

// MARK: - StaffView Music Theory Helpers (Static)

extension StaffView {
    
    static func staffPos(for midiNote: Int) -> Int {
        let diatonic = [0, 0, 1, 1, 2, 3, 3, 4, 4, 5, 5, 6]
        let pc     = ((midiNote % 12) + 12) % 12
        let octave = (midiNote / 12) - 1
        return (octave - 4) * 7 + diatonic[pc]
    }

    static func isSharp(midiNote: Int) -> Bool {
        let sharps: Set<Int> = [1, 3, 6, 8, 10]
        return sharps.contains(((midiNote % 12) + 12) % 12)
    }
}

// MARK: - Preview

#Preview {
    let notes: [DetectedNote] = [
        // Measure 1: Notes with dots (6 beats total)
        DetectedNote(midiNote: 60, frequency: 261.6, startedAt: 0, endedAt: 1.5, confidence: 1),    // C4 dotted quarter (1.5 beats)
        DetectedNote(midiNote: 62, frequency: 293.7, startedAt: 1.5, endedAt: 2.25, confidence: 1), // D4 dotted eighth (0.75 beat)
        DetectedNote(midiNote: 64, frequency: 329.6, startedAt: 2.25, endedAt: 2.625, confidence: 1), // E4 dotted sixteenth (0.375 beat)
        DetectedNote(midiNote: 65, frequency: 349.2, startedAt: 2.625, endedAt: 4.625, confidence: 1), // F4 half (2 beats)
        DetectedNote(midiNote: 67, frequency: 392.0, startedAt: 4.625, endedAt: 5.375, confidence: 1), // G4 dotted eighth (0.75 beat)
        
        // Measure 2: Fast 16th notes (4 beats)
        DetectedNote(midiNote: 69, frequency: 440.0, startedAt: 6, endedAt: 6.25, confidence: 1),   // A4 sixteenth
        DetectedNote(midiNote: 71, frequency: 493.9, startedAt: 6.25, endedAt: 6.5, confidence: 1), // B4 sixteenth
        DetectedNote(midiNote: 72, frequency: 523.3, startedAt: 6.5, endedAt: 6.75, confidence: 1), // C5 sixteenth
        DetectedNote(midiNote: 74, frequency: 587.3, startedAt: 6.75, endedAt: 7.0, confidence: 1), // D5 sixteenth
        DetectedNote(midiNote: 76, frequency: 659.3, startedAt: 7, endedAt: 8.0, confidence: 1),    // E5 quarter
        DetectedNote(midiNote: 77, frequency: 698.5, startedAt: 8, endedAt: 10.0, confidence: 1),   // F5 half
        
        // Measure 3: Dotted half note (3 beats) + quarter (1 beat)
        DetectedNote(midiNote: 79, frequency: 784.0, startedAt: 10, endedAt: 13.0, confidence: 1),  // G5 dotted half (3 beats)
        DetectedNote(midiNote: 81, frequency: 880.0, startedAt: 13, endedAt: 14.0, confidence: 1),  // A5 quarter (1 beat)
        
        // Measure 4: Whole note with dot (6 beats) - will overflow to next line
        DetectedNote(midiNote: 72, frequency: 523.3, startedAt: 14, endedAt: 20.0, confidence: 1),  // C5 dotted whole (6 beats)
        
        // Line 2, Measure 1: Very fast 64th notes
        DetectedNote(midiNote: 60, frequency: 261.6, startedAt: 20, endedAt: 20.0625, confidence: 1),  // 64th notes
        DetectedNote(midiNote: 62, frequency: 293.7, startedAt: 20.0625, endedAt: 20.125, confidence: 1),
        DetectedNote(midiNote: 64, frequency: 329.6, startedAt: 20.125, endedAt: 20.1875, confidence: 1),
        DetectedNote(midiNote: 65, frequency: 349.2, startedAt: 20.1875, endedAt: 20.25, confidence: 1),
    ]
    VStack(spacing: 12) {
        Text("Complete Duration System with Dots - 4 measures per line")
            .font(.caption).foregroundStyle(.secondary)
        Text("Dotted notes, 16ths, 32nds, 64ths | Grouped by beats (not count)")
            .font(.caption2).foregroundStyle(.tertiary)
        StaffView(notes: notes, currentMIDINote: nil, bpm: 60)
            .frame(height: 600)
    }
    .padding()
    .frame(width: 900, height: 700)
}

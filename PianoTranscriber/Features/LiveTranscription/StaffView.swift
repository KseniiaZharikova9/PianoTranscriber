//
//  StaffView.swift
//  PianoTranscriber
//
//  Grand-staff renderer (treble + bass clef) with rhythmic note values.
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

    // MARK: - Layout

    private let lineSpacing: CGFloat = 13
    private var halfStep:    CGFloat  { lineSpacing / 2 }
    private let noteW:       CGFloat  = 9.0    // note head half-width
    private let noteH:       CGFloat  = 6.2    // note head half-height
    private let noteXStep:   CGFloat  = 48
    private let clefWidth:   CGFloat  = 52
    private let leftMargin:  CGFloat  = 10
    private let rightMargin: CGFloat  = 20
    private let viewHeight:  CGFloat  = 310

    /// Y of treble bottom line (E4).
    private let trebleBottomY: CGFloat = 100
    /// Y of bass bottom line (G2) = trebleBottomY + 7 × lineSpacing.
    private var bassBottomY: CGFloat   { trebleBottomY + 7 * lineSpacing }

    // Render all notes on the treble staff (single-staff mode).
    private let useBassStaff = false

    private let maxVisible = 16

    // MARK: - Body

    var body: some View {
        Canvas { context, size in
            drawStaffLines(context: context, size: size, bottomY: trebleBottomY)
            if useBassStaff {
                drawStaffLines(context: context, size: size, bottomY: bassBottomY)
                drawConnector(context: context, size: size)
            }
            drawTrebleClef(context: context)
            if useBassStaff {
                drawBassClef(context: context)
            }
            drawHistoricalNotes(context: context, size: size)
            if let midi = currentMIDINote {
                let x = size.width - rightMargin - noteXStep * 0.7
                drawNote(context: context, x: x, midiNote: midi,
                         value: .quarter, color: .blue)
            }
        }
        .frame(height: viewHeight)
        .background(.background.secondary)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Coordinate helper

    private func yFor(_ pos: Int) -> CGFloat {
        trebleBottomY - CGFloat(pos - 2) * halfStep
    }

    // MARK: - Staff infrastructure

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

    // MARK: - Note rendering

    private func drawHistoricalNotes(context: GraphicsContext, size: CGSize) {
        let recent = Array(notes.suffix(maxVisible))
        let startX = leftMargin + clefWidth + noteXStep
        let maxX   = size.width - rightMargin - noteXStep * 1.5

        for (i, note) in recent.enumerated() {
            let x = startX + CGFloat(i) * noteXStep
            guard x < maxX else { break }
            let value = note.noteValue(bpm: bpm)
            drawNote(context: context, x: x, midiNote: note.midiNote,
                     value: value, color: .primary)
        }
    }

    private func drawNote(context: GraphicsContext,
                          x: CGFloat,
                          midiNote: Int,
                          value: NoteValue,
                          color: Color) {
        let pos   = Self.staffPos(for: midiNote)
        let noteY = yFor(pos)
        let sharp = Self.isSharp(midiNote: midiNote)
        let treble = true

        // 1. Ledger lines (behind everything else)
        drawLedgerLines(context: context, x: x, staffPos: pos, treble: treble, color: color)

        // 2. Note head
        drawNoteHead(context: context, x: x, y: noteY, value: value, color: color)

        // 3. Stem + flags
        if value.hasStem {
            // Single-staff mode: always draw stems up for consistency.
            let stemUp = true
            drawStem(context: context, x: x, y: noteY, up: stemUp,
                     flagCount: value.flagCount, color: color)
        }

        // 4. Sharp accidental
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

    // MARK: - Note head

    private func drawNoteHead(context: GraphicsContext,
                               x: CGFloat, y: CGFloat,
                               value: NoteValue,
                               color: Color) {
        // Whole note is slightly wider than other heads.
        let w = value == .whole ? noteW * 1.2 : noteW
        let h = noteH
        let rect = CGRect(x: x - w, y: y - h / 2, width: w * 2, height: h)

        if value.isFilled {
            context.fill(Path(ellipseIn: rect), with: .color(color))
        } else {
            // Open head: filled with the window background to cover staff lines behind it.
            context.fill(Path(ellipseIn: rect),   with: .color(Color(NSColor.windowBackgroundColor)))
            context.stroke(Path(ellipseIn: rect), with: .color(color), lineWidth: 1.5)
        }
    }

    // MARK: - Stem + flags

    private func drawStem(context: GraphicsContext,
                          x: CGFloat, y: CGFloat,
                          up: Bool,
                          flagCount: Int,
                          color: Color) {
        let stemLen: CGFloat = lineSpacing * 3.5

        // Stem attaches to left or right edge of note head.
        let stemX  = up ? x + noteW - 0.5 : x - noteW + 0.5
        let tipY   = up ? y - stemLen : y + stemLen

        var stem = Path()
        stem.move(to:    CGPoint(x: stemX, y: y))
        stem.addLine(to: CGPoint(x: stemX, y: tipY))
        context.stroke(stem, with: .color(color), lineWidth: 1.2)

        // Flags
        for i in 0 ..< flagCount {
            let flagOffset = CGFloat(i) * 8
            drawFlag(context: context, stemX: stemX, tipY: tipY,
                     offset: flagOffset, up: up, color: color)
        }
    }

    /// Draws a single flag as a bezier curve from the stem tip.
    private func drawFlag(context: GraphicsContext,
                          stemX: CGFloat, tipY: CGFloat,
                          offset: CGFloat,
                          up: Bool,
                          color: Color) {
        // For stem-up flags curve down-right; for stem-down flags curve up-right.
        let startY = tipY + (up ? offset : -offset)
        let endY   = startY + (up ?  18 : -18)
        let cp1Y   = startY + (up ?   4 : -4)
        let cp2Y   = startY + (up ?  14 : -14)
        let endX   = stemX + 13

        var flag = Path()
        flag.move(to: CGPoint(x: stemX, y: startY))
        flag.addCurve(
            to:       CGPoint(x: endX,  y: endY),
            control1: CGPoint(x: stemX + 10, y: cp1Y),
            control2: CGPoint(x: endX,       y: cp2Y)
        )
        context.stroke(flag, with: .color(color), lineWidth: 1.5)
    }

    // MARK: - Ledger lines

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

    // MARK: - Music theory helpers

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
        DetectedNote(midiNote: 60, frequency: 261.6, startedAt: 0, endedAt: 4.1, confidence: 1),   // C4 whole
        DetectedNote(midiNote: 62, frequency: 293.7, startedAt: 4, endedAt: 6.1, confidence: 1),   // D4 half
        DetectedNote(midiNote: 64, frequency: 329.6, startedAt: 6, endedAt: 7.1, confidence: 1),   // E4 quarter
        DetectedNote(midiNote: 65, frequency: 349.2, startedAt: 7, endedAt: 7.6, confidence: 1),   // F4 eighth
        DetectedNote(midiNote: 67, frequency: 392.0, startedAt: 7.5, endedAt: 7.8, confidence: 1), // G4 sixteenth
        DetectedNote(midiNote: 47, frequency: 246.9, startedAt: 8, endedAt: 9.1, confidence: 1),   // B2 bass quarter
        DetectedNote(midiNote: 40, frequency: 164.8, startedAt: 9, endedAt: 11.1, confidence: 1),  // E2 bass half
        DetectedNote(midiNote: 66, frequency: 370.0, startedAt: 11, endedAt: 12.1, confidence: 1), // F#4 quarter
    ]
    VStack(spacing: 12) {
        Text("Whole · Half · Quarter · Eighth · 16th · Bass notes · ♯")
            .font(.caption).foregroundStyle(.secondary)
        StaffView(notes: notes, currentMIDINote: 69, bpm: 60)
    }
    .padding()
    .frame(width: 800)
}

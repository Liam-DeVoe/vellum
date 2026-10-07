import AppKit
import Testing

@testable import VellumCore
@testable import vellum

/// Caret movement where a soft wrap puts one offset at two visual positions: the
/// end of one row (upstream) and the start of the next (downstream). Arrow keys
/// visit both, the way TextEdit's do.
struct SoftWrapCaretTests {

    @Test @MainActor func moveLeftAtSoftWrapBoundaryFlipsToPreviousLineFirst() {
        // "aaa-bbbb" in a 6.5-column view wraps after the hyphen, so offset 4
        // is both end-of-line-1 and start-of-line-2.
        let view = LayoutFixture.editor(text: "aaa-bbbb", columns: 6.5)

        // Caret rendered at the start of line 2 (downstream): the first left
        // press flips to the end of line 1 without moving, the second crosses
        // the hyphen.
        view.setCaret(4, affinity: .downstream)
        view.execute(.moveLeft(extending: false))
        #expect(view.caret == 4)
        view.execute(.moveLeft(extending: false))
        #expect(view.caret == 3)

        // Arrowing left out of line 2 stops at the start of line 2, then at
        // the end of line 1 (the flip), then crosses the hyphen.
        view.setCaret(5, affinity: .downstream)
        view.execute(.moveLeft(extending: false))
        #expect(view.caret == 4)
        #expect(view.caretAffinity == .downstream)
        view.execute(.moveLeft(extending: false))
        #expect(view.caret == 4)
        #expect(view.caretAffinity == .upstream)
        view.execute(.moveLeft(extending: false))
        #expect(view.caret == 3)
    }

    @Test @MainActor func moveLeftAtHardNewlineDoesNotFlip() {
        let view = LayoutFixture.editor(text: "aaa\nbbb", columns: 6.5)
        view.setCaret(4, affinity: .downstream)
        view.execute(.moveLeft(extending: false))
        #expect(view.caret == 3)
    }

    @Test @MainActor func moveLeftWithinWrappedLineLandsAtItsStart() {
        // "aaaaaa" in a 4.5-column view wraps as "aaaa" / "aa"; offset 4 is
        // the soft-wrap boundary. Left from inside line 2 lands at the start
        // of line 2 (downstream), not at the end of line 1.
        let view = LayoutFixture.editor(text: "aaaaaa", columns: 4.5)
        view.setCaret(5, affinity: .downstream)
        view.execute(.moveLeft(extending: false))
        #expect(view.caret == 4)
        #expect(view.caretAffinity == .downstream)
    }

    @Test @MainActor func moveRightAtSoftWrapBoundaryFlipsToNextLineFirst() {
        // Caret rendered at the end of line 1 (upstream): the first right
        // press flips to the start of line 2 without moving, the second
        // crosses a character.
        let view = LayoutFixture.editor(text: "aaaaaa", columns: 4.5)
        view.setCaret(4, affinity: .upstream)
        view.execute(.moveRight(extending: false))
        #expect(view.caret == 4)
        #expect(view.caretAffinity == .downstream)
        view.execute(.moveRight(extending: false))
        #expect(view.caret == 5)
    }

    @Test @MainActor func softWrapBoundaryTraversalIsSymmetric() {
        // Crossing the boundary visits both visual positions in both
        // directions, and left/right sequences are exact inverses.
        let view = LayoutFixture.editor(text: "aaaaaa", columns: 4.5)
        view.setCaret(3, affinity: .downstream)

        view.execute(.moveRight(extending: false))
        #expect(view.caret == 4)
        #expect(view.caretAffinity == .upstream)  // end of line 1
        view.execute(.moveRight(extending: false))
        #expect(view.caret == 4)
        #expect(view.caretAffinity == .downstream)  // start of line 2
        view.execute(.moveRight(extending: false))
        #expect(view.caret == 5)

        view.execute(.moveLeft(extending: false))
        #expect(view.caret == 4)
        #expect(view.caretAffinity == .downstream)
        view.execute(.moveLeft(extending: false))
        #expect(view.caret == 4)
        #expect(view.caretAffinity == .upstream)
        view.execute(.moveLeft(extending: false))
        #expect(view.caret == 3)
    }

    @Test @MainActor func moveRightAtHardNewlineDoesNotStopAtLineEnd() {
        // A hard newline is one caret position per offset: right from before
        // the newline goes straight to the start of the next line.
        let view = LayoutFixture.editor(text: "aaa\nbbb", columns: 6.5)
        view.setCaret(3, affinity: .downstream)
        view.execute(.moveRight(extending: false))
        #expect(view.caret == 4)
        #expect(view.caretAffinity == .downstream)
    }

    @Test @MainActor func extendingSelectionDoesNotFlipAtBoundary() {
        // Shift-arrow always moves the head by a character; the boundary's
        // second visual position is skipped so every press changes the
        // selection.
        let view = LayoutFixture.editor(text: "aaaaaa", columns: 4.5)
        view.setCaret(4, affinity: .downstream)
        view.execute(.moveLeft(extending: true))
        #expect(view.selectionRange == NSRange(location: 3, length: 1))

        view.setCaret(4, affinity: .upstream)
        view.execute(.moveRight(extending: true))
        #expect(view.selectionRange == NSRange(location: 4, length: 1))
    }

    @Test @MainActor func plainArrowCollapsesSelectionToItsEdge() {
        let view = LayoutFixture.editor(text: "aaaaaa", columns: 4.5)
        view.setSelection(NSRange(location: 4, length: 1))
        view.execute(.moveLeft(extending: false))
        #expect(!view.hasSelection)
        #expect(view.caret == 4)

        view.setSelection(NSRange(location: 4, length: 1))
        view.execute(.moveRight(extending: false))
        #expect(!view.hasSelection)
        #expect(view.caret == 5)
    }

    @Test @MainActor func lineEndAndLineStartCommandsAtSoftWrap() {
        let view = LayoutFixture.editor(text: "aaaaaa", columns: 4.5)
        // ⌘→ on the wrapped line's first half ends at the boundary, rendered
        // at the end of line 1.
        view.setCaret(0, affinity: .downstream)
        view.execute(.moveToLineEnd(extending: false))
        #expect(view.caret == 4)
        #expect(view.caretAffinity == .upstream)
        // ⌘← from inside line 2 goes to the boundary, rendered at the start
        // of line 2.
        view.setCaret(5, affinity: .downstream)
        view.execute(.moveToLineStart(extending: false))
        #expect(view.caret == 4)
        #expect(view.caretAffinity == .downstream)
    }

    @Test @MainActor func lineEndCommandAtHardNewlineStopsBeforeNewline() {
        let view = LayoutFixture.editor(text: "aaa\nbbb", columns: 6.5)
        view.setCaret(0, affinity: .downstream)
        view.execute(.moveToLineEnd(extending: false))
        #expect(view.caret == 3)
        #expect(view.caretAffinity == .downstream)
    }

    @Test @MainActor func verticalMovementRespectsAffinityAtSoftWrap() {
        let view = LayoutFixture.editor(text: "aaaaaa", columns: 4.5)
        // Up from column 1 of line 2 goes to column 1 of line 1.
        view.setCaret(5, affinity: .downstream)
        view.execute(.moveUp(extending: false))
        #expect(view.caret == 1)
        // Down from the end of line 1 (upstream) goes past the end of the
        // shorter line 2.
        view.setCaret(4, affinity: .upstream)
        view.execute(.moveDown(extending: false))
        #expect(view.caret == 6)
    }

    @Test @MainActor func horizontalMovementClampsAtDocumentEdges() {
        let view = LayoutFixture.editor(text: "aaaaaa", columns: 4.5)
        view.setCaret(0, affinity: .downstream)
        view.execute(.moveLeft(extending: false))
        #expect(view.caret == 0)
        view.setCaret(6, affinity: .downstream)
        view.execute(.moveRight(extending: false))
        #expect(view.caret == 6)
    }

    // MARK: - Trailing whitespace that hangs past the wrap edge

    /// x of the caret at `offset`, having checked it is somewhere the view
    /// paints. Returns nil only after recording a failure.
    @MainActor
    private func visibleCaretX(
        _ view: EditorView,
        at offset: Int,
        affinity: Affinity = .downstream
    ) -> CGFloat? {
        view.setCaret(offset, affinity: affinity)
        guard let rect = view.caretRect else {
            Issue.record("no caret rect at offset \(offset)")
            return nil
        }
        #expect(rect.minX >= view.horizontalPadding)
        #expect(rect.maxX <= view.bounds.width)
        return rect.minX
    }

    @Test @MainActor func caretStaysVisibleThroughHangingTrailingSpaces() {
        // Ten spaces after a four-character word in a 6.5-column view. The wrap
        // point lands inside the run of spaces, so every space after it hangs
        // past the right edge of the container and the row's glyphs end up
        // about twice the container's width.
        let text = "abcd" + String(repeating: " ", count: 10)
        let view = LayoutFixture.editor(text: text, columns: 6.5)
        #expect(view.visualRowCount == 1)

        var previousX = -CGFloat.greatestFiniteMagnitude
        for offset in 0...text.utf16.count {
            guard let x = visibleCaretX(view, at: offset) else { return }
            #expect(x >= previousX)
            previousX = x
        }
        // Past the wrap edge the caret pins to the right margin, so the run of
        // spaces shares one x rather than walking off screen.
        #expect(visibleCaretX(view, at: 8) == visibleCaretX(view, at: 14))
    }

    @Test @MainActor func caretStaysVisibleAtWrapEndAfterHangingSpaces() {
        // "abcd    efgh" in a 6.5-column view breaks after the last space in
        // reach, so offset 7 sits in whitespace that hangs, and offset 8
        // upstream is the end of a row wider than the container.
        let view = LayoutFixture.editor(text: "abcd    efgh", columns: 6.5)
        #expect(view.visualRowCount == 2)

        for offset in 0...7 {
            _ = visibleCaretX(view, at: offset)
        }
        #expect(visibleCaretX(view, at: 8, affinity: .upstream) == visibleCaretX(view, at: 7))
        // The row below starts a fresh column run, so the same offset read
        // downstream is at the left margin.
        #expect(visibleCaretX(view, at: 8) == view.horizontalPadding)
    }

    @Test @MainActor func arrowKeysStepThroughHangingTrailingSpacesOneOffsetAtATime() {
        let text = "abcd" + String(repeating: " ", count: 10)
        let view = LayoutFixture.editor(text: text, columns: 6.5)

        view.setCaret(0, affinity: .downstream)
        for expected in 1...text.utf16.count {
            view.execute(.moveRight(extending: false))
            #expect(view.caret == expected)
            #expect(view.caretRect.map { $0.maxX <= view.bounds.width } == true)
        }
        for expected in stride(from: text.utf16.count - 1, through: 0, by: -1) {
            view.execute(.moveLeft(extending: false))
            #expect(view.caret == expected)
            #expect(view.caretRect.map { $0.maxX <= view.bounds.width } == true)
        }
    }

    @Test(arguments: LayoutFixture.hangingWhitespaceTexts, LayoutFixture.hangingWhitespaceColumns)
    @MainActor
    func caretStaysInsideTheContainerAtEveryOffsetAndWidth(text: String, columns: CGFloat) {
        let view = LayoutFixture.editor(text: text, columns: columns)
        let rightMargin = view.bounds.width - view.horizontalPadding

        var rowY = -CGFloat.greatestFiniteMagnitude
        var previousX = -CGFloat.greatestFiniteMagnitude
        for offset in 0...text.utf16.count {
            for affinity in [Affinity.upstream, .downstream] {
                view.setCaret(offset, affinity: affinity)
                guard let rect = view.caretRect else {
                    Issue.record("no caret rect at offset \(offset)")
                    return
                }
                #expect(rect.minX >= view.horizontalPadding)
                #expect(rect.minX <= rightMargin)
                #expect(rect.maxX <= view.bounds.width)

                guard affinity == .downstream else { continue }
                // Reading downstream walks the offsets in visual order, so x only
                // ever goes backwards where the caret has moved to the row below.
                if rect.minY != rowY { previousX = -CGFloat.greatestFiniteMagnitude }
                #expect(rect.minX >= previousX)
                rowY = rect.minY
                previousX = rect.minX
            }
        }
    }
}

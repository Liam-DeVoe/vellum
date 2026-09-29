//
//  vellumTests.swift
//  vellumTests
//
//  Created by Liam on 5/27/26.
//

import AppKit
import Testing

@testable import vellum

/// Documents where a wrap point can land inside a run of whitespace, leaving the
/// rest of the run hanging past the right margin.
private let hangingWhitespaceTexts = [
    "abcd" + String(repeating: " ", count: 10),
    "abcd    efgh",
    "abcd" + String(repeating: " ", count: 10) + "\nnext",
    // Tabs take the CoreText wrap path rather than the arithmetic one.
    "abcd" + String(repeating: "\t", count: 6),
]

/// Container widths in character columns, chosen to put the wrap point before,
/// inside and after the whitespace of each of those documents. The whole numbers
/// are worth having on their own. The arithmetic wrap path divides the width by
/// the character advance, so a width that is an exact multiple of it is where a
/// rounding error would surface.
private let hangingWhitespaceColumns: [CGFloat] = [3, 4, 5, 6, 6.5, 7, 10, 14, 20]

struct vellumTests {

    @Test func example() async throws {
        // Write your test here and use APIs like `#expect(...)` to check expected conditions.
    }

    /// Build an editor sized so `text` soft-wraps after `columns` characters.
    @MainActor
    private func makeEditor(text: String, columns: CGFloat) -> EditorView {
        let view = EditorView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        let advance = ("a" as NSString).size(withAttributes: [.font: view.font]).width
        let width = advance * columns + 2 * view.horizontalPadding
        view.setFrameSize(NSSize(width: width, height: 100))
        view.replaceCharacters(in: NSRange(location: 0, length: 0), with: text)
        return view
    }

    @Test @MainActor func moveLeftAtSoftWrapBoundaryFlipsToPreviousLineFirst() {
        // "aaa-bbbb" in a 6.5-column view wraps after the hyphen, so offset 4
        // is both end-of-line-1 and start-of-line-2.
        let view = makeEditor(text: "aaa-bbbb", columns: 6.5)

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
        let view = makeEditor(text: "aaa\nbbb", columns: 6.5)
        view.setCaret(4, affinity: .downstream)
        view.execute(.moveLeft(extending: false))
        #expect(view.caret == 3)
    }

    @Test @MainActor func moveLeftWithinWrappedLineLandsAtItsStart() {
        // "aaaaaa" in a 4.5-column view wraps as "aaaa" / "aa"; offset 4 is
        // the soft-wrap boundary. Left from inside line 2 lands at the start
        // of line 2 (downstream), not at the end of line 1.
        let view = makeEditor(text: "aaaaaa", columns: 4.5)
        view.setCaret(5, affinity: .downstream)
        view.execute(.moveLeft(extending: false))
        #expect(view.caret == 4)
        #expect(view.caretAffinity == .downstream)
    }

    @Test @MainActor func moveRightAtSoftWrapBoundaryFlipsToNextLineFirst() {
        // Caret rendered at the end of line 1 (upstream): the first right
        // press flips to the start of line 2 without moving, the second
        // crosses a character.
        let view = makeEditor(text: "aaaaaa", columns: 4.5)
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
        let view = makeEditor(text: "aaaaaa", columns: 4.5)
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
        let view = makeEditor(text: "aaa\nbbb", columns: 6.5)
        view.setCaret(3, affinity: .downstream)
        view.execute(.moveRight(extending: false))
        #expect(view.caret == 4)
        #expect(view.caretAffinity == .downstream)
    }

    @Test @MainActor func extendingSelectionDoesNotFlipAtBoundary() {
        // Shift-arrow always moves the head by a character; the boundary's
        // second visual position is skipped so every press changes the
        // selection.
        let view = makeEditor(text: "aaaaaa", columns: 4.5)
        view.setCaret(4, affinity: .downstream)
        view.execute(.moveLeft(extending: true))
        #expect(view.selectionRange == NSRange(location: 3, length: 1))

        view.setCaret(4, affinity: .upstream)
        view.execute(.moveRight(extending: true))
        #expect(view.selectionRange == NSRange(location: 4, length: 1))
    }

    @Test @MainActor func plainArrowCollapsesSelectionToItsEdge() {
        let view = makeEditor(text: "aaaaaa", columns: 4.5)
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
        let view = makeEditor(text: "aaaaaa", columns: 4.5)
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
        let view = makeEditor(text: "aaa\nbbb", columns: 6.5)
        view.setCaret(0, affinity: .downstream)
        view.execute(.moveToLineEnd(extending: false))
        #expect(view.caret == 3)
        #expect(view.caretAffinity == .downstream)
    }

    @Test @MainActor func verticalMovementRespectsAffinityAtSoftWrap() {
        let view = makeEditor(text: "aaaaaa", columns: 4.5)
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
        let view = makeEditor(text: "aaaaaa", columns: 4.5)
        view.setCaret(0, affinity: .downstream)
        view.execute(.moveLeft(extending: false))
        #expect(view.caret == 0)
        view.setCaret(6, affinity: .downstream)
        view.execute(.moveRight(extending: false))
        #expect(view.caret == 6)
    }

    @Test @MainActor func upstreamAffinityResolvesSoftWrapBoundaryOnly() {
        // "aaa-bbbb" wraps after the hyphen; offset 4 is the soft boundary.
        let soft = LayoutFixture.engine(text: "aaa-bbbb", columns: 6.5)
        #expect(soft.visualLineCount == 2)
        #expect(soft.visualLine(at: 0).endsInSoftWrap)
        #expect(!soft.visualLine(at: 1).endsInSoftWrap)
        #expect(soft.visualIndex(forCharIndex: 4, affinity: .downstream) == 1)
        #expect(soft.visualIndex(forCharIndex: 4, affinity: .upstream) == 0)

        // At a hard newline the same offset is unambiguous: upstream affinity
        // must be ignored, not render the caret on the previous line.
        let hard = LayoutFixture.engine(text: "aaa\nbbb", columns: 6.5)
        #expect(hard.visualLineCount == 2)
        #expect(!hard.visualLine(at: 0).endsInSoftWrap)
        #expect(hard.visualIndex(forCharIndex: 4, affinity: .downstream) == 1)
        #expect(hard.visualIndex(forCharIndex: 4, affinity: .upstream) == 1)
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
        let view = makeEditor(text: text, columns: 6.5)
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
        let view = makeEditor(text: "abcd    efgh", columns: 6.5)
        #expect(view.visualRowCount == 2)

        for offset in 0...7 {
            _ = visibleCaretX(view, at: offset)
        }
        #expect(visibleCaretX(view, at: 8, affinity: .upstream) == visibleCaretX(view, at: 7))
        // The row below starts a fresh column run, so the same offset read
        // downstream is at the left margin.
        #expect(visibleCaretX(view, at: 8) == view.horizontalPadding)
    }

    @Test @MainActor func caretStaysVisibleAtTheEndOfARowEndingInATab() {
        // A tab whose stop lands past the wrap edge. Tabs take the CoreText
        // wrap path rather than the arithmetic one, so this covers both.
        let text = "abcd" + String(repeating: "\t", count: 6)
        let view = makeEditor(text: text, columns: 6.5)
        for offset in 0...text.utf16.count {
            _ = visibleCaretX(view, at: offset, affinity: .downstream)
            _ = visibleCaretX(view, at: offset, affinity: .upstream)
        }
    }

    @Test @MainActor func arrowKeysStepThroughHangingTrailingSpacesOneOffsetAtATime() {
        let text = "abcd" + String(repeating: " ", count: 10)
        let view = makeEditor(text: text, columns: 6.5)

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

    @Test(arguments: hangingWhitespaceTexts, hangingWhitespaceColumns)
    @MainActor
    func rowGeometryStaysInsideTheTextContainer(text: String, columns: CGFloat) {
        let engine = LayoutFixture.engine(text: text, columns: columns)
        for v in 0..<engine.visualLineCount {
            let row = engine.visualLine(at: v)
            #expect(engine.width(ofRow: row) <= engine.wrapWidth)
            let rowEnd = row.range.location + row.range.length
            for offset in row.range.location...rowEnd {
                #expect(engine.xOffset(ofCharIndex: offset, inRow: row) <= engine.wrapWidth)
            }
        }
    }

    @Test(arguments: hangingWhitespaceTexts, hangingWhitespaceColumns)
    @MainActor
    func caretStaysInsideTheContainerAtEveryOffsetAndWidth(text: String, columns: CGFloat) {
        let view = makeEditor(text: text, columns: columns)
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

    // MARK: - Indent / outdent

    @Test @MainActor func indentCommandIndentsTheCaretLineWithNoSelection() {
        let ctx = LayoutFixture.editorInWindow(text: "alpha\nbeta\n")
        ctx.editor.setCaret(8)  // inside "beta"
        ctx.editor.execute(.indent)
        #expect(ctx.editor.text == "alpha\n\tbeta\n")
        #expect(ctx.editor.caret == 9)
    }

    @Test @MainActor func indentCommandAtColumnZeroCarriesTheCaretPastTheTab() {
        let ctx = LayoutFixture.editorInWindow(text: "alpha\nbeta\n")
        ctx.editor.setCaret(6)  // start of "beta"
        ctx.editor.execute(.indent)
        #expect(ctx.editor.text == "alpha\n\tbeta\n")
        #expect(ctx.editor.caret == 7)
    }

    @Test @MainActor func tabStillInsertsALiteralTabWithNoSelection() {
        let ctx = LayoutFixture.editorInWindow(text: "alpha")
        ctx.editor.setCaret(2)
        ctx.editor.execute(.indentOrInsertTab)
        #expect(ctx.editor.text == "al\tpha")
    }

    @Test @MainActor func indentAndOutdentCoverEveryLineTheSelectionTouches() {
        let ctx = LayoutFixture.editorInWindow(text: "one\ntwo\nthree\n")
        ctx.editor.setSelection(NSRange(location: 2, length: 6))  // "e\ntwo\nt"
        ctx.editor.execute(.indent)
        #expect(ctx.editor.text == "\tone\n\ttwo\n\tthree\n")
        ctx.editor.execute(.outdent)
        #expect(ctx.editor.text == "one\ntwo\nthree\n")
    }

    @Test @MainActor func outdentCommandStripsIndentationFromTheCaretLine() {
        let ctx = LayoutFixture.editorInWindow(text: "\talpha\n")
        ctx.editor.setCaret(3)
        ctx.editor.execute(.outdent)
        #expect(ctx.editor.text == "alpha\n")
        #expect(ctx.editor.caret == 2)
    }

    // MARK: - Key bindings

    private func keyEvent(
        _ characters: String,
        _ modifiers: NSEvent.ModifierFlags,
        keyCode: UInt16
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        )!
    }

    @Test @MainActor func commandBracketsIndentAndOutdent() {
        let bindings = KeyBindings()
        #expect(bindings.command(for: keyEvent("]", [.command], keyCode: 30)) == .indent)
        #expect(bindings.command(for: keyEvent("[", [.command], keyCode: 33)) == .outdent)
    }

    @Test @MainActor func commandReturnInsertsLineBelow() {
        let bindings = KeyBindings()
        #expect(bindings.command(for: keyEvent("\r", [.command], keyCode: 36)) == .insertLineBelow)
        #expect(bindings.command(for: keyEvent("\u{3}", [.command], keyCode: 76)) == .insertLineBelow)
    }

    @Test @MainActor func optionArrowsMatchPlainArrowsAndShiftVariantsAddCursors() {
        let bindings = KeyBindings()
        let up = "\u{F700}"
        let down = "\u{F701}"
        #expect(
            bindings.command(for: keyEvent(up, [.option], keyCode: 126))
                == .moveUp(extending: false)
        )
        #expect(
            bindings.command(for: keyEvent(down, [.option], keyCode: 125))
                == .moveDown(extending: false)
        )
        #expect(
            bindings.command(for: keyEvent(up, [.option, .shift], keyCode: 126))
                == .addCursorAbove
        )
        #expect(
            bindings.command(for: keyEvent(down, [.option, .shift], keyCode: 125))
                == .addCursorBelow
        )
        #expect(
            bindings.command(for: keyEvent("\u{1B}", [], keyCode: 53)) == .collapseCursors
        )
    }

    // MARK: - Font size

    @Test @MainActor func resetFontSizeReturnsToTheInitialPointSize() {
        let view = makeEditor(text: "", columns: 40)
        let initial = view.font.pointSize
        view.makeTextBigger(nil)
        view.makeTextBigger(nil)
        #expect(view.font.pointSize > initial)
        view.resetFontSize(nil)
        #expect(view.font.pointSize == initial)
    }

    // MARK: - Whitespace-only documents

    @Test func whitespaceOnlyCoversSpacesTabsAndLineTerminators() {
        #expect(TextStorage("").isWhitespaceOnly)
        #expect(TextStorage(" \t\n\r\n   ").isWhitespaceOnly)
        #expect(!TextStorage("   x\n").isWhitespaceOnly)
        // A no-break space is content, not indentation.
        #expect(!TextStorage("\u{00A0}").isWhitespaceOnly)
    }

    // MARK: - Closing a document

    /// The editor a window controller is driving. It is reachable only through
    /// the view hierarchy, which is also what lets a test dirty the document the
    /// way a keystroke would.
    @MainActor
    private func editor(of controller: EditorWindowController) -> EditorView {
        let views = controller.window?.contentView?.subviews ?? []
        let editors = views.compactMap { ($0 as? NSScrollView)?.documentView as? EditorView }
        guard let editor = editors.first else {
            fatalError("window controller has no editor")
        }
        return editor
    }

    @Test @MainActor func closingAnUntitledWhitespaceOnlyDocumentSkipsThePrompt() {
        let controller = EditorWindowController(untitledNumber: 1)
        let view = editor(of: controller)
        view.keyDown(with: keyEvent(" ", [], keyCode: 49))
        view.execute(.insertNewline)
        #expect(controller.isDirty)
        #expect(!controller.needsSaveReview)
    }

    @Test @MainActor func closingAnUntitledDocumentWithContentStillPrompts() {
        let controller = EditorWindowController(untitledNumber: 1)
        let view = editor(of: controller)
        view.keyDown(with: keyEvent("x", [], keyCode: 7))
        #expect(controller.needsSaveReview)
    }

    @Test @MainActor func closingAFileBackedWhitespaceOnlyDocumentStillPrompts() {
        let url = URL(fileURLWithPath: "/tmp/vellum-close-prompt-test.txt")
        let controller = EditorWindowController(fileURL: url, text: "")
        editor(of: controller).execute(.insertNewline)
        #expect(controller.needsSaveReview)
    }

    @Test @MainActor func anUneditedDocumentNeverPrompts() {
        #expect(!EditorWindowController(untitledNumber: 1).needsSaveReview)
    }

    // MARK: - Painting outside the viewport

    /// An editor showing a document several viewports tall.
    @MainActor
    private func scrollableEditor() -> LayoutFixture.Context {
        let text = (0..<400).map { "line \($0) xxxxxxxxxxxxxxxx" }.joined(separator: "\n")
        return LayoutFixture.editorInWindow(text: text)
    }

    /// Renders `rect` of `editor` the way AppKit renders a view offscreen, and
    /// reports whether anything landed on top of the background fill.
    @MainActor
    private func rendersContent(_ editor: EditorView, in rect: NSRect) throws -> Bool {
        let rep = try #require(editor.bitmapImageRepForCachingDisplay(in: rect))
        editor.cacheDisplay(in: rect, to: rep)
        let data = try #require(rep.bitmapData)
        let count = rep.bytesPerRow * rep.pixelsHigh
        for i in 0..<count where data[i] != data[0] { return true }
        return false
    }

    /// AppKit draws regions the viewport is about to reach and regions nobody is
    /// looking at, then caches the result. Skipping them leaves the document
    /// blank where the user scrolls next.
    @Test @MainActor func drawPaintsRowsBelowTheViewport() throws {
        let context = scrollableEditor()
        let editor = context.editor
        let viewport = editor.visibleRect
        // Without a viewport there would be nothing for a clamp to clamp to, and
        // the assertion below would hold however `draw` behaved.
        #expect(!viewport.isEmpty)

        let strip = NSRect(x: 0, y: viewport.maxY + 200, width: editor.bounds.width, height: 40)
        #expect(!viewport.intersects(strip))
        #expect(strip.maxY < editor.bounds.maxY)
        #expect(try rendersContent(editor, in: strip))
    }

    /// Rows inside the viewport are the case that always worked. Together with
    /// the blank-document test this pins down that the check above can fail.
    @Test @MainActor func drawPaintsRowsInsideTheViewport() throws {
        let editor = scrollableEditor().editor
        let strip = NSRect(x: 0, y: 0, width: editor.bounds.width, height: 40)
        #expect(try rendersContent(editor, in: strip))
    }

    @Test @MainActor func anEmptyDocumentRendersBlank() throws {
        let editor = LayoutFixture.editorInWindow(text: "").editor
        let strip = NSRect(x: 0, y: 0, width: editor.bounds.width, height: 40)
        #expect(!(try rendersContent(editor, in: strip)))
    }

    /// Coming back from being hidden behind another window, on another Space, or
    /// from Mission Control has to repaint: AppKit may have dropped the backing
    /// store while nobody could see the window.
    @Test @MainActor func becomingUnoccludedRepaints() {
        let context = scrollableEditor()
        let editor = context.editor
        editor.displayIfNeeded()
        #expect(!editor.needsDisplay)

        NotificationCenter.default.post(
            name: NSWindow.didChangeOcclusionStateNotification,
            object: context.window
        )
        #expect(editor.needsDisplay == context.window.occlusionState.contains(.visible))
    }

}

import AppKit
import Testing

@testable import vellum

/// Shift-click extension, ⌘⌫ on an empty line, and the selection undo leaves
/// behind. All three follow TextEdit.
struct EditingSemanticsTests {

    // MARK: - Helpers

    /// A point inside the row that renders `index`, in the editor's coordinates.
    @MainActor
    private func point(in view: EditorView, atCharIndex index: Int) -> CGPoint? {
        guard let rect = view.caretRect(atCharIndex: index) else {
            Issue.record("no caret rect at offset \(index)")
            return nil
        }
        return CGPoint(x: rect.midX, y: rect.midY)
    }

    @MainActor
    private func shiftClick(_ view: EditorView, atCharIndex index: Int) {
        guard let local = point(in: view, atCharIndex: index) else { return }
        let inWindow = view.convert(local, to: nil)
        guard
            let event = NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: inWindow,
                modifierFlags: [.shift],
                timestamp: 0,
                windowNumber: view.window?.windowNumber ?? 0,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
        else {
            Issue.record("could not synthesise a mouse event")
            return
        }
        view.mouseDown(with: event)
    }

    /// Rows the selection highlight actually paints on, by visual row index.
    @MainActor
    private func highlightedRows(_ view: EditorView) -> [Int] {
        let rows = 0..<view.visualRowCount
        return rows.filter { row in
            !view.rowRects(for: view.selectionRange, rows: row..<(row + 1)).isEmpty
        }
    }

    // MARK: - Shift-click over empty lines

    @Test @MainActor func shiftClickFromTheLastEmptyLineCoversTheEmptyLineAbove() {
        let ctx = LayoutFixture.editorInWindow(text: "aaaaa\n\n")
        let view = ctx.editor
        #expect(view.visualRowCount == 3)

        view.setCaret(7)
        shiftClick(view, atCharIndex: 6)
        #expect(view.selectionRange == NSRange(location: 6, length: 1))
        #expect(highlightedRows(view) == [1])

        shiftClick(view, atCharIndex: 0)
        #expect(view.selectionRange == NSRange(location: 0, length: 7))
        #expect(highlightedRows(view) == [0, 1])
    }

    @Test @MainActor func shiftClickExtendsFromTheSelectionAnchor() {
        let ctx = LayoutFixture.editorInWindow(text: "one two three")
        let view = ctx.editor
        view.setSelection(NSRange(location: 4, length: 3))  // anchor 4, head 7
        shiftClick(view, atCharIndex: 12)
        #expect(view.selectionRange == NSRange(location: 4, length: 8))
    }

    @Test @MainActor func selectingALineTerminatorFillsToTheRightMargin() {
        let ctx = LayoutFixture.editorInWindow(text: "aaaaa\nbb\n")
        let view = ctx.editor
        view.setSelection(NSRange(location: 0, length: 6))  // "aaaaa\n"
        let rects = view.rowRects(for: view.selectionRange, rows: 0..<1)
        #expect(rects.count == 1)
        #expect(rects.first.map { $0.maxX >= view.bounds.width - view.horizontalPadding } == true)
    }

    @Test @MainActor func selectionWithoutATerminatorHugsTheText() {
        let ctx = LayoutFixture.editorInWindow(text: "aaaaa\nbb\n")
        let view = ctx.editor
        view.setSelection(NSRange(location: 0, length: 5))  // "aaaaa"
        let rects = view.rowRects(for: view.selectionRange, rows: 0..<1)
        #expect(rects.count == 1)
        #expect(rects.first.map { $0.maxX < view.bounds.width / 2 } == true)
    }

    // MARK: - ⌘⌫ on an empty line

    @Test @MainActor func commandDeleteOnAnEmptyLineMergesWithTheLineAbove() {
        let ctx = LayoutFixture.editorInWindow(text: "alpha\n\nbeta")
        let view = ctx.editor
        view.setCaret(6)
        view.execute(.deleteToLineStart)
        #expect(view.text == "alpha\nbeta")
        #expect(view.caret == 5)
    }

    @Test @MainActor func commandDeleteOnALineWithTextStopsAtTheLineStart() {
        let ctx = LayoutFixture.editorInWindow(text: "alpha\nbeta")
        let view = ctx.editor
        view.setCaret(10)
        view.execute(.deleteToLineStart)
        #expect(view.text == "alpha\n")
        #expect(view.caret == 6)
    }

    @Test @MainActor func heldCommandDeleteStopsOnceTheLineIsEmpty() {
        let ctx = LayoutFixture.editorInWindow(text: "alpha\nbeta")
        let view = ctx.editor
        view.setCaret(10)
        view.execute(.deleteToLineStart, isRepeat: false)
        #expect(view.text == "alpha\n")
        // Autorepeat must not run on into the line above.
        for _ in 0..<5 { view.execute(.deleteToLineStart, isRepeat: true) }
        #expect(view.text == "alpha\n")
        // A fresh press does merge up.
        view.execute(.deleteToLineStart, isRepeat: false)
        #expect(view.text == "alpha")
    }

    @Test @MainActor func commandDeleteAtTheStartOfTheDocumentDoesNothing() {
        let ctx = LayoutFixture.editorInWindow(text: "\nalpha")
        let view = ctx.editor
        view.setCaret(0)
        view.execute(.deleteToLineStart)
        #expect(view.text == "\nalpha")
    }

    @Test @MainActor func keyDownPassesTheAutorepeatFlagThrough() {
        let ctx = LayoutFixture.editorInWindow(text: "alpha\n")
        let view = ctx.editor
        view.setCaret(6)
        view.keyDown(with: backspaceEvent(modifiers: [.command], isARepeat: true))
        #expect(view.text == "alpha\n")
        view.keyDown(with: backspaceEvent(modifiers: [.command], isARepeat: false))
        #expect(view.text == "alpha")
    }

    private func backspaceEvent(
        modifiers: NSEvent.ModifierFlags,
        isARepeat: Bool
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "\u{7F}",
            charactersIgnoringModifiers: "\u{7F}",
            isARepeat: isARepeat,
            keyCode: 51
        )!
    }

    // MARK: - Undo selects what it restored

    @Test @MainActor func undoOfTypingLeavesACaretAndNoSelection() {
        let ctx = LayoutFixture.editorInWindow(text: "abc")
        let view = ctx.editor
        view.setCaret(3)
        view.keyDown(with: characterEvent("d"))
        view.keyDown(with: characterEvent("e"))
        #expect(view.text == "abcde")

        view.undo(nil)
        #expect(view.text == "abc")
        #expect(!view.hasSelection)
        #expect(view.caret == 3)
    }

    @Test @MainActor func undoOfABackspaceSelectsTheRestoredCharacter() {
        let ctx = LayoutFixture.editorInWindow(text: "hello")
        let view = ctx.editor
        view.setCaret(5)
        view.execute(.deleteBackward)
        #expect(view.text == "hell")

        view.undo(nil)
        #expect(view.text == "hello")
        #expect(view.selectionRange == NSRange(location: 4, length: 1))
    }

    @Test @MainActor func undoOfACommandDeleteSelectsTheRestoredLine() {
        let ctx = LayoutFixture.editorInWindow(text: "alpha\nbeta")
        let view = ctx.editor
        view.setCaret(10)
        view.execute(.deleteToLineStart)
        #expect(view.text == "alpha\n")

        view.undo(nil)
        #expect(view.text == "alpha\nbeta")
        #expect(view.selectionRange == NSRange(location: 6, length: 4))
    }

    @Test @MainActor func redoOfTypingSelectsTheRetypedCharacter() {
        let ctx = LayoutFixture.editorInWindow(text: "abc")
        let view = ctx.editor
        view.setCaret(3)
        view.keyDown(with: characterEvent("d"))
        view.undo(nil)
        #expect(view.text == "abc")

        view.redo(nil)
        #expect(view.text == "abcd")
        #expect(view.selectionRange == NSRange(location: 3, length: 1))
    }

    @Test @MainActor func undoOfADeleteRestoresTheTextAndSelectsIt() {
        let ctx = LayoutFixture.editorInWindow(text: "hello world")
        let view = ctx.editor
        view.setSelection(NSRange(location: 6, length: 5))
        view.execute(.deleteBackward)
        #expect(view.text == "hello ")

        view.undo(nil)
        #expect(view.text == "hello world")
        #expect(view.selectionRange == NSRange(location: 6, length: 5))
    }

    @Test @MainActor func undoOfAPasteOverASelectionSelectsTheOriginalText() {
        let ctx = LayoutFixture.editorInWindow(text: "hello world")
        let view = ctx.editor
        view.setSelection(NSRange(location: 6, length: 5))
        view.replaceCharacters(in: view.selectionRange, with: "there")
        #expect(view.text == "hello there")

        view.undo(nil)
        #expect(view.text == "hello world")
        #expect(view.selectionRange == NSRange(location: 6, length: 5))
    }

    @Test @MainActor func redoOfADeleteLeavesACaretAtTheRemovalPoint() {
        let ctx = LayoutFixture.editorInWindow(text: "hello world")
        let view = ctx.editor
        view.setSelection(NSRange(location: 6, length: 5))
        view.execute(.deleteBackward)
        view.undo(nil)

        view.redo(nil)
        #expect(view.text == "hello ")
        #expect(!view.hasSelection)
        #expect(view.caret == 6)
    }

    @Test @MainActor func redoOfAReplacementSelectsTheReinsertedText() {
        let ctx = LayoutFixture.editorInWindow(text: "hello world")
        let view = ctx.editor
        view.setSelection(NSRange(location: 6, length: 5))
        view.replaceCharacters(in: view.selectionRange, with: "there")
        view.undo(nil)

        view.redo(nil)
        #expect(view.text == "hello there")
        #expect(view.selectionRange == NSRange(location: 6, length: 5))
    }

    @Test @MainActor func undoOfAnIndentSelectsTheRestoredSpan() {
        let ctx = LayoutFixture.editorInWindow(text: "one\ntwo\nthree\n")
        let view = ctx.editor
        view.setSelection(NSRange(location: 2, length: 6))  // "e\ntwo\nt"
        view.execute(.indent)
        #expect(view.text == "\tone\n\ttwo\n\tthree\n")

        view.undo(nil)
        #expect(view.text == "one\ntwo\nthree\n")
        #expect(view.selectionRange == NSRange(location: 0, length: 14))
    }

    private func characterEvent(_ characters: String) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: 0
        )!
    }
}

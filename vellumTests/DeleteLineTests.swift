import AppKit
import Testing

@testable import vellum

/// ⌘D deletes whole logical lines. TextEdit has no such command, so the
/// semantics follow VSCode's delete-line.
struct DeleteLineTests {

    private func carets(_ positions: [Int]) -> [NSRange] {
        positions.map { NSRange(location: $0, length: 0) }
    }

    @MainActor
    private func commandD() -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "d",
            charactersIgnoringModifiers: "d",
            isARepeat: false,
            keyCode: 2
        )!
    }

    // MARK: - One cursor

    @Test @MainActor func deletesTheCaretsLineAndKeepsTheColumn() {
        let ctx = LayoutFixture.editorInWindow(text: "alpha\nbeta\ngamma")
        let view = ctx.editor
        view.setCaret(2)
        view.execute(.deleteLine)
        #expect(view.text == "beta\ngamma")
        #expect(view.selectionRanges == carets([2]))
    }

    @Test @MainActor func columnClampsToTheLineThatSlidesUp() {
        let ctx = LayoutFixture.editorInWindow(text: "alpha\nb\ngamma")
        let view = ctx.editor
        view.setCaret(4)
        view.execute(.deleteLine)
        #expect(view.text == "b\ngamma")
        #expect(view.selectionRanges == carets([1]))
    }

    @Test @MainActor func deletingTheLastLineTakesTheTerminatorAboveIt() {
        let ctx = LayoutFixture.editorInWindow(text: "alpha\nbeta")
        let view = ctx.editor
        view.setCaret(8)
        view.execute(.deleteLine)
        #expect(view.text == "alpha")
        // Lands on the line above, at the column it had.
        #expect(view.selectionRanges == carets([2]))
    }

    @Test @MainActor func deletingTheOnlyLineEmptiesTheDocument() {
        let ctx = LayoutFixture.editorInWindow(text: "alpha")
        let view = ctx.editor
        view.setCaret(3)
        view.execute(.deleteLine)
        #expect(view.text == "")
        #expect(view.selectionRanges == carets([0]))
    }

    @Test @MainActor func emptyDocumentIsANoOp() {
        let ctx = LayoutFixture.editorInWindow(text: "")
        let view = ctx.editor
        view.execute(.deleteLine)
        #expect(view.text == "")
        #expect(view.selectionRanges == carets([0]))
        #expect(view.undoManager?.canUndo == false)
    }

    @Test @MainActor func aSelectionDeletesEveryLineItTouches() {
        let ctx = LayoutFixture.editorInWindow(text: "a\nb\nc\nd")
        let view = ctx.editor
        view.setSelections([NSRange(location: 1, length: 2)])
        view.execute(.deleteLine)
        #expect(view.text == "c\nd")
        #expect(view.selectionRanges == carets([1]))
    }

    @Test @MainActor func aSelectionEndingAtALineStartLeavesThatLineAlone() {
        let ctx = LayoutFixture.editorInWindow(text: "a\nb\nc")
        let view = ctx.editor
        // Shift-down from the top selects "a\n", ending at column 0 of "b".
        view.setSelections([NSRange(location: 0, length: 2)])
        view.execute(.deleteLine)
        #expect(view.text == "b\nc")
        #expect(view.selectionRanges == carets([0]))
    }

    @Test @MainActor func handlesCRLFTerminators() {
        let ctx = LayoutFixture.editorInWindow(text: "a\r\nb\r\nc")
        let view = ctx.editor
        view.setCaret(3)
        view.execute(.deleteLine)
        #expect(view.text == "a\r\nc")
        #expect(view.selectionRanges == carets([3]))

        view.setCaret(4)
        view.execute(.deleteLine)
        #expect(view.text == "a")
        #expect(view.selectionRanges == carets([1]))
    }

    // MARK: - Several cursors

    @Test @MainActor func twoCursorsOnOneLineDeleteItOnce() {
        let ctx = LayoutFixture.editorInWindow(text: "alpha\nbeta")
        let view = ctx.editor
        view.setSelections(carets([1, 3]))
        view.execute(.deleteLine)
        #expect(view.text == "beta")
        #expect(view.selectionRanges == carets([1, 3]))
    }

    @Test @MainActor func cursorsOnSeparateLinesDeleteEachOfThem() {
        let ctx = LayoutFixture.editorInWindow(text: "a1\nb2\nc3\nd4")
        let view = ctx.editor
        view.setSelections(carets([1, 7]))
        view.execute(.deleteLine)
        #expect(view.text == "b2\nd4")
        #expect(view.selectionRanges == carets([1, 4]))
    }

    @Test @MainActor func cursorsOnAdjacentLinesDeleteOneRun() {
        let ctx = LayoutFixture.editorInWindow(text: "a\nb\nc\nd")
        let view = ctx.editor
        view.setSelections(carets([0, 2]))
        view.execute(.deleteLine)
        #expect(view.text == "c\nd")
        // Both land on "c" at column 0 and merge into one caret.
        #expect(view.selectionRanges == carets([0]))
    }

    // MARK: - Undo and keyboard

    @Test @MainActor func undoRestoresTheLineAndSelectsIt() {
        let ctx = LayoutFixture.editorInWindow(text: "alpha\nbeta\ngamma")
        let view = ctx.editor
        view.setCaret(8)
        view.execute(.deleteLine)
        #expect(view.text == "alpha\ngamma")
        view.undo(nil)
        #expect(view.text == "alpha\nbeta\ngamma")
        #expect(view.selectionRange == NSRange(location: 6, length: 5))
    }

    @Test @MainActor func commandDIsBoundToDeleteLine() {
        let ctx = LayoutFixture.editorInWindow(text: "alpha\nbeta")
        let view = ctx.editor
        view.setCaret(0)
        view.keyDown(with: commandD())
        #expect(view.text == "beta")
    }
}

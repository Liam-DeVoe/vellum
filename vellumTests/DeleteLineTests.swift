import AppKit
import Testing

@testable import VellumCore
@testable import vellum

/// ⌘D deletes whole logical lines. TextEdit has no such command, so the
/// semantics follow VSCode's delete-line.
struct DeleteLineTests {

    // MARK: - Cut with nothing selected

    /// Cuts to a pasteboard of its own, and returns what landed on it.
    @MainActor private func cutLines(_ view: EditorView) -> String? {
        let pasteboard = NSPasteboard(name: .init("vellum-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        view.cutLines(to: pasteboard)
        return pasteboard.string(forType: .string)
    }

    @Test @MainActor func cuttingWithNothingSelectedCutsTheCaretsLine() {
        let ctx = LayoutFixture.editorInWindow(text: "alpha\nbeta\ngamma")
        let view = ctx.editor
        view.setCaret(8)
        #expect(cutLines(view) == "beta\n")
        #expect(view.text == "alpha\ngamma")
        #expect(view.selectionRanges == carets([8]))
        #expect(view.undoManager?.undoActionName == "Cut")
        view.undo(nil)
        #expect(view.text == "alpha\nbeta\ngamma")
    }

    @Test @MainActor func aCutLastLineStillEndsInALineBreak() {
        let ctx = LayoutFixture.editorInWindow(text: "alpha\nbeta")
        let view = ctx.editor
        view.setCaret(7)
        #expect(cutLines(view) == "beta\n")
        #expect(view.text == "alpha")
    }

    @Test @MainActor func severalCaretsCutEachOfTheirLinesOnce() {
        let ctx = LayoutFixture.editorInWindow(text: "one\ntwo\nthree\nfour")
        let view = ctx.editor
        view.setSelections([0, 1, 9].map { NSRange(location: $0, length: 0) })
        #expect(cutLines(view) == "one\nthree\n")
        #expect(view.text == "two\nfour")
    }

    @Test @MainActor func cuttingInAnEmptyDocumentLeavesThePasteboardAlone() {
        let ctx = LayoutFixture.editorInWindow(text: "")
        #expect(cutLines(ctx.editor) == nil)
        #expect(ctx.editor.undoManager?.canUndo == false)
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

    // MARK: - Undo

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
}

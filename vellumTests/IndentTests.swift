import AppKit
import Testing

@testable import VellumCore
@testable import vellum

/// ⌘] and ⌘[, and Tab, which indents a selection and otherwise types a tab. All
/// at a single cursor. Several cursors are
/// covered in `MultiCursorTests`, and the planning underneath in
/// `LineOperationsTests`.
struct IndentTests {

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

    @Test @MainActor func indentAndOutdentEachUndoInOneStep() {
        let context = LayoutFixture.editorInWindow(text: "one\ntwo\nthree\n")
        let view = context.editor
        view.setSelection(NSRange(location: 0, length: 9))

        view.execute(.indentOrInsertTab)
        #expect(view.text == "\tone\n\ttwo\n\tthree\n")
        // The selection has to follow the text it was on, shifted by the tabs
        // inserted ahead of each endpoint.
        #expect(view.selectionRange == NSRange(location: 0, length: 12))

        view.execute(.outdent)
        #expect(view.text == "one\ntwo\nthree\n")
        #expect(view.selectionRange == NSRange(location: 0, length: 9))

        // Indenting three lines is a single edit, so one undo reverses all of
        // it rather than one line at a time.
        view.undo(nil)
        #expect(view.text == "\tone\n\ttwo\n\tthree\n")
        view.undo(nil)
        #expect(view.text == "one\ntwo\nthree\n")
        #expect(!(view.undoManager?.canUndo ?? false))
    }
}

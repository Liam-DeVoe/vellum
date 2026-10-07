import AppKit
import Testing

@testable import VellumCore
@testable import vellum

/// The name the Edit menu gives Undo after each kind of edit.
struct UndoActionNameTests {

    /// The Undo name `edit` leaves on a fresh editor holding `text`.
    @MainActor
    private func undoName(text: String, _ edit: (EditorView) -> Void) -> String {
        let ctx = LayoutFixture.editorInWindow(text: text)
        edit(ctx.editor)
        // Closes a typing group the edit may have left open.
        ctx.editor.setCaret(ctx.editor.caret)
        return ctx.undoDelegate.manager.undoActionName
    }

    @Test @MainActor func typing() {
        let result = undoName(text: "") { $0.keyDown(with: keyEvent("x")) }
        #expect(result == "Typing")
    }

    @Test @MainActor func delete() {
        let result = undoName(text: "abc") {
            $0.setCaret(3)
            $0.execute(.deleteBackward)
        }
        #expect(result == "Delete")
    }

    @Test @MainActor func replace() {
        let result = undoName(text: "abc") {
            $0.setSelection(NSRange(location: 0, length: 2))
            $0.pasteText("z")
        }
        #expect(result == "Replace")
    }

    @Test @MainActor func indent() {
        let result = undoName(text: "a\nb") {
            $0.selectAll(nil)
            $0.execute(.indent)
        }
        #expect(result == "Indent")
    }

    @Test @MainActor func outdent() {
        let result = undoName(text: "\ta\n\tb") {
            $0.selectAll(nil)
            $0.execute(.outdent)
        }
        #expect(result == "Outdent")
    }

    @Test @MainActor func deleteLine() {
        let result = undoName(text: "a\nb") { $0.execute(.deleteLine) }
        #expect(result == "Delete Line")
    }

    @Test @MainActor func replaceAll() {
        let result = undoName(text: "a b a") {
            $0.setSearch(query: "a")
            $0.replaceAllMatches(with: "c")
        }
        #expect(result == "Replace All")
    }

    @Test @MainActor func replaceOneMatch() {
        let result = undoName(text: "a b a") {
            $0.setSearch(query: "a")
            $0.replaceCurrentMatch(with: "c")
        }
        #expect(result == "Replace")
    }
}

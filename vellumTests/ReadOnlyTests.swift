import AppKit
import Testing

@testable import VellumCore

/// `EditorView.isEditable`: the user can't change the text, but the host can.
struct ReadOnlyTests {

    @Test @MainActor func typingAndEditingCommandsDoNothing() {
        let context = LayoutFixture.editorInWindow(text: "abc")
        let editor = context.editor
        editor.isEditable = false
        editor.setSelection(NSRange(location: 1, length: 0))
        editor.keyDown(with: keyEvent("x"))
        editor.execute(.deleteBackward)
        editor.execute(.insertNewline)
        editor.execute(.deleteLine)
        #expect(editor.text == "abc")
    }

    @Test @MainActor func movingAndSelectingStillWork() {
        let editor = LayoutFixture.editor(text: "abc")
        editor.isEditable = false
        editor.execute(.moveRight(extending: true))
        #expect(editor.selectionRange == NSRange(location: 0, length: 1))
    }

    @Test @MainActor func undoDoesNothing() {
        let context = LayoutFixture.editorInWindow(text: "abc")
        let editor = context.editor
        editor.keyDown(with: keyEvent("x"))
        editor.isEditable = false
        editor.undo(nil)
        #expect(editor.text == "xabc")
        editor.isEditable = true
        editor.undo(nil)
        #expect(editor.text == "abc")
    }

    @Test @MainActor func replaceDoesNothing() {
        let editor = LayoutFixture.editor(text: "a a a")
        editor.setSearch(query: "a")
        editor.isEditable = false
        editor.replaceCurrentMatch(with: "b")
        editor.replaceAllMatches(with: "b")
        #expect(editor.text == "a a a")
    }

    @Test @MainActor func theHostCanStillChangeTheText() {
        let editor = LayoutFixture.editor(text: "abc")
        editor.isEditable = false
        editor.replaceCharacters(in: NSRange(location: 0, length: 1), with: "z")
        #expect(editor.text == "zbc")
        editor.loadText("new")
        #expect(editor.text == "new")
    }

    @Test @MainActor func cutPasteUndoAndRedoAreDisabledButCopyIsNot() {
        let editor = LayoutFixture.editor(text: "abc")
        editor.selectAll(nil)
        editor.isEditable = false
        func enabled(_ action: Selector) -> Bool {
            editor.validateUserInterfaceItem(NSMenuItem(title: "", action: action, keyEquivalent: ""))
        }
        #expect(enabled(#selector(EditorView.copy(_:))))
        #expect(!enabled(#selector(EditorView.cut(_:))))
        #expect(!enabled(#selector(EditorView.paste(_:))))
        #expect(!enabled(#selector(EditorView.undo(_:))))
        #expect(!enabled(#selector(EditorView.redo(_:))))
    }

    @Test @MainActor func theFindBarHidesReplace() {
        let pane = EditorPane(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        pane.editor.isEditable = false
        pane.performReplaceAction(nil)
        #expect(pane.isFindBarVisible)
        #expect(!pane.findBar.isReplaceVisible)
        #expect(!pane.findBar.allowsReplace)
        pane.editor.isEditable = true
        #expect(pane.findBar.allowsReplace)
    }
}

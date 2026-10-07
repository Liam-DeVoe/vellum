import AppKit
import Testing

@testable import VellumCore
@testable import vellum

/// Which command each key maps to. The last few go through `keyDown`, to check
/// the binding reaches the editor.
struct KeyBindingsTests {

    @Test @MainActor func commandBracketsIndentAndOutdent() {
        let bindings = KeyBindings()
        #expect(bindings.command(for: keyEvent("]", [.command], keyCode: 30)) == .indent)
        #expect(bindings.command(for: keyEvent("[", [.command], keyCode: 33)) == .outdent)
    }

    @Test @MainActor func commandReturnInsertsLineBelow() {
        let bindings = KeyBindings()
        #expect(bindings.command(for: keyEvent("\r", [.command], keyCode: 36)) == .insertLineBelow)
        #expect(
            bindings.command(for: keyEvent("\u{3}", [.command], keyCode: 76)) == .insertLineBelow
        )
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
    }

    // MARK: - Through the editor

    @Test @MainActor func escapeReachesTheEditorThroughTheKeymap() {
        let view = LayoutFixture.editorInWindow(text: "abc\ndef").editor
        view.setCaret(1)
        view.execute(.addCursorBelow)
        view.keyDown(with: keyEvent("\u{1B}", keyCode: 53))
        #expect(view.cursorCount == 1)
    }

    @Test @MainActor func commandDIsBoundToDeleteLine() {
        let ctx = LayoutFixture.editorInWindow(text: "alpha\nbeta")
        let view = ctx.editor
        view.setCaret(0)
        view.keyDown(with: keyEvent("d", [.command], keyCode: 2))
        #expect(view.text == "beta")
    }
}

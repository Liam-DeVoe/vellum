import AppKit
import Testing

@testable import vellum

/// Whether closing a window has to ask about unsaved changes. Following
/// TextEdit, a never-saved document holding only whitespace closes silently.
struct DocumentCloseTests {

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

    @Test @MainActor func untitledWhitespaceOnlyDocumentNeedsNoReview() {
        let controller = EditorWindowController(untitledNumber: 1)
        let view = editor(of: controller)
        view.keyDown(with: keyEvent(" ", keyCode: 49))
        view.execute(.insertNewline)
        #expect(controller.isDirty)
        #expect(!controller.needsSaveReview)
    }

    @Test @MainActor func untitledDocumentWithContentNeedsReview() {
        let controller = EditorWindowController(untitledNumber: 1)
        let view = editor(of: controller)
        view.keyDown(with: keyEvent("x", keyCode: 7))
        #expect(controller.needsSaveReview)
    }

    @Test @MainActor func fileBackedWhitespaceOnlyDocumentNeedsReview() {
        let url = URL(fileURLWithPath: "/tmp/vellum-close-prompt-test.txt")
        let controller = EditorWindowController(fileURL: url, text: "")
        editor(of: controller).execute(.insertNewline)
        #expect(controller.needsSaveReview)
    }

    @Test @MainActor func uneditedDocumentNeedsNoReview() {
        #expect(!EditorWindowController(untitledNumber: 1).needsSaveReview)
    }
}

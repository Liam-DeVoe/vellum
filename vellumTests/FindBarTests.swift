import AppKit
import Testing

@testable import VellumCore
@testable import vellum

/// The find bar inside a real window, whose pane is what sizes it.
struct FindBarTests {

    @MainActor
    private func pane(of controller: EditorWindowController) -> EditorPane {
        guard let pane = controller.window?.contentView as? EditorPane else {
            fatalError("window controller has no editor pane")
        }
        return pane
    }

    /// The bar's own Replace toggle, as opposed to ⌥⌘F, has to resize the bar:
    /// the replace row is laid out below the find row and is cut off otherwise.
    @Test @MainActor func theReplaceToggleResizesTheBar() {
        let controller = EditorWindowController(untitledNumber: 1)
        pane(of: controller).performFindAction(nil)
        let bar = pane(of: controller).findBar
        let oneRow = bar.frame.height

        // With the replace row hidden, the toggle is the only "Replace" button
        // on screen.
        let toggle = bar.subviews.compactMap { $0 as? NSButton }
            .first { $0.title == "Replace" && !$0.isHidden }
        toggle?.performClick(nil)
        #expect(bar.isReplaceVisible)
        #expect(bar.frame.height == 2 * oneRow)

        toggle?.performClick(nil)
        #expect(!bar.isReplaceVisible)
        #expect(bar.frame.height == oneRow)
    }
}

import AppKit
import Testing

@testable import vellum

/// The find bar inside a real window controller, which is what sizes it.
struct FindBarTests {

    @MainActor
    private func findBar(of controller: EditorWindowController) -> FindBar {
        let views = controller.window?.contentView?.subviews ?? []
        guard let bar = views.compactMap({ $0 as? FindBar }).first else {
            fatalError("window controller has no find bar")
        }
        return bar
    }

    /// The bar's own Replace toggle, as opposed to ⌥⌘F, has to resize the bar:
    /// the replace row is laid out below the find row and is cut off otherwise.
    @Test @MainActor func theReplaceToggleResizesTheBar() {
        let controller = EditorWindowController(untitledNumber: 1)
        controller.performFindAction(nil)
        let bar = findBar(of: controller)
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

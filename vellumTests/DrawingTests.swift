import AppKit
import Testing

@testable import VellumCore
@testable import vellum

/// What the editor paints, and when it repaints.
struct DrawingTests {

    // MARK: - Painting outside the viewport

    /// An editor showing a document several viewports tall.
    @MainActor
    private func scrollableEditor() -> LayoutFixture.Context {
        let text = (0..<400).map { "line \($0) xxxxxxxxxxxxxxxx" }.joined(separator: "\n")
        return LayoutFixture.editorInWindow(text: text)
    }

    /// AppKit draws regions the viewport is about to reach and regions nobody is
    /// looking at, then caches the result. Skipping them leaves the document
    /// blank where the user scrolls next.
    @Test @MainActor func drawPaintsRowsBelowTheViewport() throws {
        let context = scrollableEditor()
        let editor = context.editor
        let viewport = editor.visibleRect
        // Without a viewport there would be nothing for a clamp to clamp to, and
        // the assertion below would hold however `draw` behaved.
        #expect(!viewport.isEmpty)

        let strip = NSRect(x: 0, y: viewport.maxY + 200, width: editor.bounds.width, height: 40)
        #expect(!viewport.intersects(strip))
        #expect(strip.maxY < editor.bounds.maxY)
        #expect(try rendersContent(editor, in: strip))
    }

    /// Rows inside the viewport are the case that always worked. Together with
    /// the blank-document test this pins down that the check above can fail.
    @Test @MainActor func drawPaintsRowsInsideTheViewport() throws {
        let editor = scrollableEditor().editor
        let strip = NSRect(x: 0, y: 0, width: editor.bounds.width, height: 40)
        #expect(try rendersContent(editor, in: strip))
    }

    @Test @MainActor func anEmptyDocumentRendersBlank() throws {
        let editor = LayoutFixture.editorInWindow(text: "").editor
        let strip = NSRect(x: 0, y: 0, width: editor.bounds.width, height: 40)
        #expect(!(try rendersContent(editor, in: strip)))
    }

    // MARK: - Repainting after occlusion

    /// A window that reports whatever occlusion state a test gives it. A test
    /// window is never on screen, so its real state never includes `.visible`.
    private final class OcclusionWindow: NSWindow {
        var reportedOcclusionState: NSWindow.OcclusionState = []
        override var occlusionState: NSWindow.OcclusionState { reportedOcclusionState }
    }

    /// Coming back from being hidden behind another window, on another Space, or
    /// from Mission Control has to repaint: AppKit may have dropped the backing
    /// store while nobody could see the window.
    ///
    /// The editor is layer-backed, and in an offscreen window its `needsDisplay`
    /// reads false even right after being set, so this asks the layer instead.
    @Test @MainActor func becomingUnoccludedRepaints() throws {
        let window = OcclusionWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        let editor = LayoutFixture.editor(text: "alpha\nbeta")
        window.contentView = editor
        let layer = try #require(editor.layer)
        editor.displayIfNeeded()
        #expect(!layer.needsDisplay())

        // Becoming hidden is nothing to repaint for.
        NotificationCenter.default.post(
            name: NSWindow.didChangeOcclusionStateNotification,
            object: window
        )
        #expect(!layer.needsDisplay())

        window.reportedOcclusionState = .visible
        NotificationCenter.default.post(
            name: NSWindow.didChangeOcclusionStateNotification,
            object: window
        )
        #expect(layer.needsDisplay())
    }

    // MARK: - Font size

    @Test @MainActor func resetFontSizeReturnsToTheInitialPointSize() {
        let view = LayoutFixture.editor()
        let initial = view.font.pointSize
        view.makeTextBigger(nil)
        view.makeTextBigger(nil)
        #expect(view.font.pointSize > initial)
        view.resetFontSize(nil)
        #expect(view.font.pointSize == initial)
    }
}

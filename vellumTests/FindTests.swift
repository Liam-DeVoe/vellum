import AppKit
import Testing

@testable import VellumCore
@testable import vellum

/// Replace All through the editor. `SearchIndexTests` covers the match list
/// underneath, and `IncrementalConsistencyTests` checks it against a rescan
/// under random edits.
struct FindTests {

    @Test @MainActor func replaceAllRewritesEveryMatch() {
        let context = LayoutFixture.editorInWindow(
            text: "one fish two fish red fish blue fish"
        )
        let view = context.editor
        view.setSearch(query: "fish")
        view.replaceAllMatches(with: "cat")
        #expect(view.text == "one cat two cat red cat blue cat")
        #expect(view.searchMatches.isEmpty)

        // Replacing every match is one edit, so it undoes in one step.
        view.undo(nil)
        #expect(view.text == "one fish two fish red fish blue fish")
    }

    /// Replace All leaves the index to the incremental update, which has to
    /// find the matches the replacement itself introduced.
    @Test @MainActor func replaceAllWithTheQueryInsideTheReplacement() {
        let context = LayoutFixture.editorInWindow(text: "a-b a-b\na-b")
        let view = context.editor
        view.setSearch(query: "a")
        view.replaceAllMatches(with: "aXa")
        #expect(view.text == "aXa-b aXa-b\naXa-b")

        let rescanned = LayoutFixture.editor(text: view.text)
        rescanned.setSearch(query: "a")
        #expect(view.searchMatches == rescanned.searchMatches)
        #expect(view.searchMatches.count == 6)
        #expect(view.currentMatchIndex == 0)
    }
}

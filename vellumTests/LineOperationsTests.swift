import Foundation
import Testing

@testable import VellumCore
@testable import vellum

/// Planning for indent, outdent and delete line, without an editor. The
/// editor-level behaviour is covered in `IndentTests`, `MultiCursorTests`,
/// `DeleteLineTests` and `EditingSemanticsTests`.
struct LineOperationsTests {

    private func operations(_ text: String, _ ranges: [NSRange]) -> LineOperations {
        LineOperations(
            storage: TextStorage(text),
            selections: SelectionSet(ranges.map { Selection($0) })
        )
    }

    private func caret(_ position: Int) -> NSRange { NSRange(location: position, length: 0) }

    /// The document once `plan` has been applied.
    private func applying(_ plan: LineEditPlan, to text: String) -> String {
        let storage = TextStorage(text)
        for e in plan.edits.reversed() { _ = storage.replace(e.range, with: e.replacement) }
        return storage.string
    }

    @Test func runsSplitAtGaps() {
        #expect(LineOperations.runs(of: []) == [])
        #expect(LineOperations.runs(of: [0, 1, 2, 5, 7, 8]) == [0..<3, 5..<6, 7..<9])
    }

    @Test func aSelectionEndingAtALineStartCountsThatLineOnlyWhenAsked() {
        let ops = operations("ab\ncd\nef", [NSRange(location: 0, length: 3), caret(7)])
        #expect(ops.touchedLines() == [0, 1, 2])
        #expect(ops.touchedLines(countingLineStartedAtHigh: false) == [0, 2])
    }

    @Test func indentRewritesEachRunAsOneEdit() {
        let text = "a\nb\nc\nd"
        let plan = operations(text, [caret(0), caret(2), caret(6)]).indent()
        #expect(plan.edits.count == 2)
        #expect(applying(plan, to: text) == "\ta\n\tb\nc\n\td")
        // Carets at column 0 ride the new tab.
        #expect(plan.selections.ranges == [caret(1), caret(4), caret(9)])
    }

    @Test func indentKeepsASelectionsStartOutsideTheNewTab() {
        let text = "ab\ncd"
        let plan = operations(text, [NSRange(location: 0, length: 4)]).indent()
        #expect(applying(plan, to: text) == "\tab\n\tcd")
        #expect(plan.selections.ranges == [NSRange(location: 0, length: 6)])
    }

    @Test func outdentStripsATabOrUpToFourSpaces() {
        let text = "\ta\n      b\n  c\nd"
        let plan = operations(text, [NSRange(location: 0, length: (text as NSString).length)])
            .outdent()
        #expect(plan.map { applying($0, to: text) } == "a\n  b\nc\nd")
    }

    @Test func outdentWithNothingIndentedPlansNothing() {
        #expect(operations("a\nb", [caret(0), caret(2)]).outdent() == nil)
    }

    @Test func outdentSkipsRunsWithNothingToRemove() {
        let plan = operations("\ta\nb\n\nc\n  d", [caret(0), caret(5), caret(10)]).outdent()
        #expect(
            plan?.edits.map(\.range) == [
                NSRange(location: 0, length: 3), NSRange(location: 8, length: 3),
            ]
        )
    }

    /// Every caret position maps to where it was, less the indentation removed
    /// before it, with a caret inside removed indentation going to the line start.
    @Test func outdentMovesCaretsBackByWhatWasRemovedBeforeThem() {
        let text = "\ta\n   b\nc\n    \td\n  "
        let length = (text as NSString).length
        let storage = TextStorage(text)
        let everyLine = NSRange(location: 0, length: length)
        let plan = operations(text, [everyLine]).outdent()!
        let removals = [(0, 1), (3, 3), (10, 4), (17, 2)]
        for position in 0...length {
            var expected = position
            for (start, removed) in removals where start < position {
                expected -= min(removed, position - start)
            }
            // A caret on every line, so every line is outdented whichever
            // line `position` is on.
            let carets = ([0, 3, 8, 10, 17, position]).map { Selection.caret(at: $0) }
            let mapped = LineOperations(storage: storage, selections: SelectionSet(carets))
                .outdent()!
            #expect(mapped.selections.ranges.contains(caret(expected)), "caret at \(position)")
        }
        #expect(plan.selections.ranges == [NSRange(location: 0, length: length - 10)])
    }

    @Test func deleteLinesInAnEmptyDocumentPlansNothing() {
        #expect(operations("", [caret(0)]).deleteLines() == nil)
    }
}

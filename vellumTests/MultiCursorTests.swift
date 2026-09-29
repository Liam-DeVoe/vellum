import AppKit
import Testing

@testable import vellum

/// Multiple cursors, following VSCode wherever TextEdit has nothing to say.
struct MultiCursorTests {

    // MARK: - Helpers

    /// An editor in a window, optionally narrow enough to soft-wrap after
    /// `columns` characters. The window is what makes undo work — see
    /// `LayoutFixture`.
    @MainActor
    private func editor(_ text: String, columns: CGFloat? = nil) -> LayoutFixture.Context {
        let ctx = LayoutFixture.editorInWindow(text: text)
        if let columns {
            let advance = ("a" as NSString).size(withAttributes: [.font: ctx.editor.font]).width
            ctx.editor.setFrameSize(
                NSSize(
                    width: advance * columns + 2 * ctx.editor.horizontalPadding,
                    height: 300
                )
            )
        }
        return ctx
    }

    private func carets(_ positions: [Int]) -> [NSRange] {
        positions.map { NSRange(location: $0, length: 0) }
    }

    @MainActor
    private func characterEvent(_ characters: String) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: 0
        )!
    }

    @MainActor
    private func click(_ view: EditorView, atCharIndex index: Int) {
        guard let rect = view.caretRect(atCharIndex: index) else {
            Issue.record("no caret rect at offset \(index)")
            return
        }
        let inWindow = view.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
        guard
            let event = NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: inWindow,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: view.window?.windowNumber ?? 0,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
        else {
            Issue.record("could not synthesise a mouse event")
            return
        }
        view.mouseDown(with: event)
    }

    // MARK: - Add cursor above / below

    @Test @MainActor func addCursorBelowPutsACursorOnTheNextRow() {
        let view = editor("abc\ndef\nghi").editor
        view.setCaret(1)
        view.execute(.addCursorBelow)
        #expect(view.selectionRanges == carets([1, 5]))
        view.execute(.addCursorBelow)
        #expect(view.selectionRanges == carets([1, 5, 9]))
    }

    @Test @MainActor func addCursorAboveGrowsUpwards() {
        let view = editor("abc\ndef\nghi").editor
        view.setCaret(9)
        view.execute(.addCursorAbove)
        #expect(view.selectionRanges == carets([5, 9]))
        view.execute(.addCursorAbove)
        #expect(view.selectionRanges == carets([1, 5, 9]))
    }

    @Test @MainActor func addCursorAtTheEdgeOfTheDocumentAddsNothing() {
        let view = editor("abc\ndef").editor
        view.setCaret(1)
        view.execute(.addCursorAbove)
        #expect(view.cursorCount == 1)
        view.setCaret(5)
        view.execute(.addCursorBelow)
        #expect(view.cursorCount == 1)
    }

    /// A row too short to reach the column clamps to its end, but the column is
    /// remembered, so cursors added past it line up with the first one again.
    @Test @MainActor func addCursorBelowRemembersTheColumnAcrossAShortRow() {
        let view = editor("abcdef\nx\nabcdef").editor
        view.setCaret(4)
        view.execute(.addCursorBelow)
        #expect(view.selectionRanges == carets([4, 8]))
        view.execute(.addCursorBelow)
        #expect(view.selectionRanges == carets([4, 8, 13]))
    }

    @Test @MainActor func addCursorMovesByVisualRowNotLogicalLine() {
        // "aaaaaa" in a 4.5-column view wraps as "aaaa" / "aa": one logical
        // line, two rows.
        let view = editor("aaaaaa", columns: 4.5).editor
        #expect(view.visualRowCount == 2)
        view.setCaret(1)
        view.execute(.addCursorBelow)
        #expect(view.selectionRanges == carets([1, 5]))
    }

    @Test @MainActor func addingACursorWhereOneAlreadyIsMerges() {
        let view = editor("abc\ndef").editor
        view.setCaret(1)
        view.execute(.addCursorBelow)
        #expect(view.cursorCount == 2)
        // The lower cursor has no row below it, and the upper one's copy lands
        // on the lower one.
        view.execute(.addCursorBelow)
        #expect(view.selectionRanges == carets([1, 5]))
    }

    @Test @MainActor func addCursorBelowCarriesAWholeSelection() {
        let view = editor("abcd\nefgh").editor
        view.setSelection(NSRange(location: 1, length: 2))
        view.execute(.addCursorBelow)
        #expect(
            view.selectionRanges == [
                NSRange(location: 1, length: 2), NSRange(location: 6, length: 2),
            ]
        )
    }

    // MARK: - Collapsing

    @Test @MainActor func escapeCollapsesToTheCursorTheUserStartedFrom() {
        let view = editor("abc\ndef\nghi").editor
        view.setCaret(1)
        view.execute(.addCursorBelow)
        view.execute(.addCursorBelow)
        #expect(view.cursorCount == 3)
        view.execute(.collapseCursors)
        #expect(view.selectionRanges == carets([1]))
    }

    @Test @MainActor func escapeCollapsesUpwardsToTheOriginalCursorToo() {
        let view = editor("abc\ndef\nghi").editor
        view.setCaret(9)
        view.execute(.addCursorAbove)
        view.execute(.addCursorAbove)
        view.execute(.collapseCursors)
        #expect(view.selectionRanges == carets([9]))
    }

    @Test @MainActor func escapeReachesTheEditorThroughTheKeymap() {
        let view = editor("abc\ndef").editor
        view.setCaret(1)
        view.execute(.addCursorBelow)
        view.keyDown(with: characterEvent("\u{1B}"))
        #expect(view.cursorCount == 1)
    }

    @Test @MainActor func aPlainClickCollapsesToOneCursor() {
        let view = editor("abc\ndef\nghi").editor
        view.setCaret(1)
        view.execute(.addCursorBelow)
        view.execute(.addCursorBelow)
        click(view, atCharIndex: 6)
        #expect(view.selectionRanges == carets([6]))
    }

    // MARK: - Movement

    @Test @MainActor func everyCursorMoves() {
        let view = editor("abc\ndef").editor
        view.setSelections(carets([0, 4]))
        view.execute(.moveRight(extending: false))
        #expect(view.selectionRanges == carets([1, 5]))
        view.execute(.moveLeft(extending: false))
        #expect(view.selectionRanges == carets([0, 4]))
    }

    @Test @MainActor func everySelectionExtends() {
        let view = editor("abc\ndef").editor
        view.setSelections(carets([0, 4]))
        view.execute(.moveRight(extending: true))
        #expect(
            view.selectionRanges == [
                NSRange(location: 0, length: 1), NSRange(location: 4, length: 1),
            ]
        )
    }

    @Test @MainActor func cursorsThatRunIntoEachOtherMerge() {
        let view = editor("abc").editor
        view.setSelections(carets([0, 2]))
        view.execute(.moveLeft(extending: false))
        #expect(view.selectionRanges == carets([0, 1]))
        view.execute(.moveLeft(extending: false))
        #expect(view.selectionRanges == carets([0]))
    }

    @Test @MainActor func selectionsThatGrowUntilTheyTouchMerge() {
        let view = editor("abcd").editor
        view.setSelections(carets([0, 2]))
        view.execute(.moveRight(extending: true))
        #expect(view.cursorCount == 2)
        view.execute(.moveRight(extending: true))
        #expect(view.selectionRanges == [NSRange(location: 0, length: 4)])
    }

    @Test @MainActor func documentStartCollapsesEveryCursorIntoOne() {
        let view = editor("abc\ndef").editor
        view.setSelections(carets([1, 5]))
        view.execute(.moveToDocumentStart(extending: false))
        #expect(view.selectionRanges == carets([0]))
    }

    @Test @MainActor func verticalMovementKeepsEveryCursorsColumn() {
        let view = editor("abcdef\nghijkl\nmnopqr").editor
        view.setSelections(carets([2, 9]))
        view.execute(.moveDown(extending: false))
        #expect(view.selectionRanges == carets([9, 16]))
    }

    // MARK: - Typing and deleting

    @Test @MainActor func typingInsertsAtEveryCursor() {
        let view = editor("ab\nab").editor
        view.setSelections(carets([1, 4]))
        view.keyDown(with: characterEvent("X"))
        #expect(view.text == "aXb\naXb")
        #expect(view.selectionRanges == carets([2, 6]))
    }

    @Test @MainActor func newlineSplitsAtEveryCursor() {
        let view = editor("ab\nab").editor
        view.setSelections(carets([1, 4]))
        view.execute(.insertNewline)
        #expect(view.text == "a\nb\na\nb")
        #expect(view.selectionRanges == carets([2, 6]))
    }

    @Test @MainActor func lineBelowOpensAfterEachCursorsLineWhereverTheCursorSits() {
        let view = editor("abc\ndef\r\nghi").editor
        view.setSelections([
            NSRange(location: 1, length: 0),
            NSRange(location: 5, length: 2),
            NSRange(location: 10, length: 0),
        ])
        view.execute(.insertLineBelow)
        #expect(view.text == "abc\n\ndef\n\r\nghi\n")
        #expect(view.selectionRanges == carets([4, 9, 15]))
    }

    @Test @MainActor func typingOverSeveralSelectionsReplacesEachOfThem() {
        let view = editor("one two").editor
        view.setSelections([NSRange(location: 0, length: 3), NSRange(location: 4, length: 3)])
        view.keyDown(with: characterEvent("x"))
        #expect(view.text == "x x")
        #expect(view.selectionRanges == carets([1, 3]))
    }

    @Test @MainActor func deleteBackwardRunsAtEveryCursor() {
        let view = editor("ab\nab").editor
        view.setSelections(carets([1, 4]))
        view.execute(.deleteBackward)
        #expect(view.text == "b\nb")
        #expect(view.selectionRanges == carets([0, 2]))
    }

    /// A cursor with nothing to delete must not disappear from the set.
    @Test @MainActor func aCursorWithNothingToDeleteStaysPut() {
        let view = editor("abc").editor
        view.setSelections(carets([0, 2]))
        view.execute(.deleteBackward)
        #expect(view.text == "ac")
        #expect(view.selectionRanges == carets([0, 1]))
    }

    @Test @MainActor func deleteForwardRunsAtEveryCursor() {
        let view = editor("abc\nabc").editor
        view.setSelections(carets([0, 4]))
        view.execute(.deleteForward)
        #expect(view.text == "bc\nbc")
        #expect(view.selectionRanges == carets([0, 3]))
    }

    @Test @MainActor func wordDeleteRunsAtEveryCursor() {
        let view = editor("one two\nthree four").editor
        view.setSelections(carets([7, 18]))
        view.execute(.deleteBackwardByWord)
        #expect(view.text == "one \nthree ")
    }

    /// Two cursors on one line both clear back to its start, and the edits that
    /// produces overlap. They union rather than fighting over the same text.
    @Test @MainActor func commandDeleteAtTwoCursorsOnOneLineUnionsTheEdits() {
        let view = editor("alpha").editor
        view.setSelections(carets([2, 4]))
        view.execute(.deleteToLineStart)
        #expect(view.text == "a")
        #expect(view.selectionRanges == carets([0]))
    }

    @Test @MainActor func commandDeleteRunsOnEachCursorsOwnLine() {
        let view = editor("alpha\nbeta").editor
        view.setSelections(carets([3, 9]))
        view.execute(.deleteToLineStart)
        #expect(view.text == "ha\na")
        #expect(view.selectionRanges == carets([0, 3]))
    }

    // MARK: - Indent / outdent

    @Test @MainActor func tabIndentsEveryTouchedLineOnce() {
        let view = editor("one\ntwo\nthree\n").editor
        // Both cursors sit on the first line; it gets one tab, not two.
        view.setSelections([NSRange(location: 0, length: 1), NSRange(location: 2, length: 1)])
        view.execute(.indent)
        #expect(view.text == "\tone\ntwo\nthree\n")
    }

    @Test @MainActor func indentRunsOnEveryCursorsLineAndMovesEveryCursor() {
        let view = editor("one\ntwo\nthree\n").editor
        view.setSelections(carets([0, 8]))
        view.execute(.indent)
        #expect(view.text == "\tone\ntwo\n\tthree\n")
        #expect(view.selectionRanges == carets([1, 10]))
    }

    @Test @MainActor func indentAtSeparatedCursorsUndoesInOneStep() {
        let ctx = editor("one\ntwo\nthree\n")
        let view = ctx.editor
        view.setSelections(carets([0, 8]))
        view.execute(.indent)
        view.undo(nil)
        #expect(view.text == "one\ntwo\nthree\n")
        // Undo selects what it put back, one selection per rewritten run.
        #expect(
            view.selectionRanges == [
                NSRange(location: 0, length: 4), NSRange(location: 8, length: 6),
            ]
        )
        #expect(!(view.undoManager?.canUndo ?? false))
    }

    @Test @MainActor func outdentRunsOnEveryCursorsLine() {
        let view = editor("\tone\ntwo\n\tthree\n").editor
        view.setSelections(carets([1, 10]))
        view.execute(.outdent)
        #expect(view.text == "one\ntwo\nthree\n")
    }

    // MARK: - Clipboard

    @Test @MainActor func copyJoinsEverySelectionWithNewlines() {
        let view = editor("aa\nbb").editor
        view.setSelections([NSRange(location: 0, length: 2), NSRange(location: 3, length: 2)])
        #expect(view.selectedText == "aa\nbb")
    }

    @Test @MainActor func cutRemovesEverySelection() {
        let view = editor("aa\nbb").editor
        view.setSelections([NSRange(location: 0, length: 2), NSRange(location: 3, length: 2)])
        view.cut(nil)
        #expect(view.text == "\n")
        #expect(view.selectionRanges == carets([0, 1]))
    }

    @Test @MainActor func pasteOfOneLinePerCursorDistributesThem() {
        let view = editor("x\ny").editor
        view.setSelections(carets([0, 2]))
        view.pasteText("1\n2")
        #expect(view.text == "1x\n2y")
        #expect(view.selectionRanges == carets([1, 4]))
    }

    @Test @MainActor func pasteOfTheWrongNumberOfLinesGoesInWholeAtEveryCursor() {
        let view = editor("x\ny").editor
        view.setSelections(carets([0, 2]))
        view.pasteText("1\n2\n3")
        #expect(view.text == "1\n2\n3x\n1\n2\n3y")
    }

    @Test @MainActor func copyingFromSeveralCursorsPastesBackIntoThem() {
        let view = editor("aa\nbb").editor
        view.setSelections([NSRange(location: 0, length: 2), NSRange(location: 3, length: 2)])
        let copied = view.selectedText
        view.setSelections(carets([2, 5]))
        view.pasteText(copied)
        #expect(view.text == "aaaa\nbbbb")
    }

    @Test func pasteDistributionIsByLineCount() {
        #expect(EditorView.pasteDistribution(of: "a\nb", across: 2) == ["a", "b"])
        // The empty piece after a trailing terminator is not a line of its own.
        #expect(EditorView.pasteDistribution(of: "a\nb\n", across: 2) == ["a", "b"])
        #expect(EditorView.pasteDistribution(of: "a\r\nb", across: 2) == ["a", "b"])
        // Anything that doesn't divide evenly goes in whole at every cursor.
        #expect(EditorView.pasteDistribution(of: "a\nb\nc", across: 2).isEmpty)
        #expect(EditorView.pasteDistribution(of: "a", across: 2).isEmpty)
        // One cursor always takes the whole clipboard.
        #expect(EditorView.pasteDistribution(of: "a\nb", across: 1).isEmpty)
    }

    // MARK: - Undo

    @Test @MainActor func undoOfAMultiCursorEditRestoresEveryCursor() {
        let ctx = editor("ab\nab")
        let view = ctx.editor
        view.setSelections(carets([1, 4]))
        view.keyDown(with: characterEvent("X"))
        #expect(view.text == "aXb\naXb")

        view.undo(nil)
        #expect(view.text == "ab\nab")
        #expect(view.selectionRanges == carets([1, 4]))
    }

    @Test @MainActor func undoOfAMultiCursorDeleteSelectsWhatItRestored() {
        let ctx = editor("ab\nab")
        let view = ctx.editor
        view.setSelections(carets([1, 4]))
        view.execute(.deleteBackward)
        #expect(view.text == "b\nb")

        view.undo(nil)
        #expect(view.text == "ab\nab")
        #expect(
            view.selectionRanges == [
                NSRange(location: 0, length: 1), NSRange(location: 3, length: 1),
            ]
        )
    }

    @Test @MainActor func redoReappliesEveryEdit() {
        let ctx = editor("ab\nab")
        let view = ctx.editor
        view.setSelections(carets([1, 4]))
        view.keyDown(with: characterEvent("X"))
        view.undo(nil)

        view.redo(nil)
        #expect(view.text == "aXb\naXb")
        #expect(
            view.selectionRanges == [
                NSRange(location: 1, length: 1), NSRange(location: 5, length: 1),
            ]
        )
    }

    @Test @MainActor func typingAtSeveralCursorsCoalescesIntoOneUndoStep() {
        let ctx = editor("ab\nab")
        let view = ctx.editor
        view.setSelections(carets([1, 4]))
        view.keyDown(with: characterEvent("X"))
        view.keyDown(with: characterEvent("Y"))
        #expect(view.text == "aXYb\naXYb")

        view.undo(nil)
        #expect(view.text == "ab\nab")
        #expect(view.selectionRanges == carets([1, 4]))
    }

    // MARK: - Painting

    /// Pixels of `rect`, rendered the way AppKit renders a view offscreen.
    @MainActor
    private func pixels(_ view: EditorView, in rect: NSRect) throws -> Data {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: rect))
        view.cacheDisplay(in: rect, to: rep)
        let data = try #require(rep.bitmapData)
        return Data(bytes: data, count: rep.bytesPerRow * rep.pixelsHigh)
    }

    /// The highlight for a secondary cursor has to reach rows the primary never
    /// touches — the binary search over cursors must not skip it.
    @Test @MainActor func everySelectionPaintsItsOwnHighlight() throws {
        let ctx = editor("aaa\nbbb\nccc")
        let view = ctx.editor
        let lineHeight = try #require(view.caretRect(atCharIndex: 0)).height
        let lastRow = NSRect(x: 0, y: 2 * lineHeight, width: view.bounds.width, height: lineHeight)

        view.setSelections([NSRange(location: 0, length: 3)])
        let withoutSecondSelection = try pixels(view, in: lastRow)

        view.setSelections([NSRange(location: 0, length: 3), NSRange(location: 8, length: 3)])
        let withSecondSelection = try pixels(view, in: lastRow)

        #expect(withoutSecondSelection != withSecondSelection)
    }
}

/// The ordering, merging and primary-tracking rules the whole multi-cursor
/// feature rests on.
struct SelectionSetTests {

    private func caret(_ at: Int) -> Selection { .caret(at: at) }

    private func selection(_ anchor: Int, _ head: Int) -> Selection {
        Selection(anchor: anchor, head: head, affinity: .downstream, preferredX: nil)
    }

    @Test func cursorsComeBackSorted() {
        let set = SelectionSet([caret(7), caret(2), caret(5)])
        #expect(set.ranges.map(\.location) == [2, 5, 7])
    }

    @Test func cursorsAtTheSamePositionMerge() {
        #expect(SelectionSet([caret(3), caret(3)]).count == 1)
    }

    @Test func touchingSelectionsMerge() {
        let set = SelectionSet([selection(0, 2), selection(2, 4)])
        #expect(set.ranges == [NSRange(location: 0, length: 4)])
    }

    @Test func overlappingSelectionsMergeIntoTheirUnion() {
        let set = SelectionSet([selection(0, 5), selection(3, 9), selection(20, 21)])
        #expect(set.ranges == [NSRange(location: 0, length: 9), NSRange(location: 20, length: 1)])
    }

    @Test func aMergedSelectionKeepsTheDirectionOfItsPrimary() {
        // The primary runs backwards, so the merged cursor does too.
        let set = SelectionSet([selection(2, 6), selection(9, 4)], primary: 1)
        #expect(set.count == 1)
        #expect(set.primary.anchor == 9)
        #expect(set.primary.head == 2)
    }

    @Test func thePrimaryFollowsSortingAndMerging() {
        let set = SelectionSet([caret(9), caret(1), caret(5)], primary: 0)
        #expect(set.primary.head == 9)
        #expect(set.primaryIndex == 2)
        #expect(set.collapsedToPrimary().ranges == [NSRange(location: 9, length: 0)])
    }

    @Test func addingACursorLeavesThePrimaryAlone() {
        let set = SelectionSet(caret(5)).adding([caret(1)])
        #expect(set.count == 2)
        #expect(set.primary.head == 5)
    }

    @Test func intersectingFindsOnlyTheCursorsOnASpan() {
        let set = SelectionSet([caret(0), caret(10), caret(20), caret(30)])
        #expect(Array(set.indices(intersecting: NSRange(location: 9, length: 12))) == [1, 2])
        #expect(set.indices(intersecting: NSRange(location: 11, length: 2)).isEmpty)
        #expect(Array(set.indices(intersecting: NSRange(location: 0, length: 30))) == [0, 1, 2, 3])
    }

    @Test func anEmptySetFallsBackToACursorAtTheStart() {
        #expect(SelectionSet([]).ranges == [NSRange(location: 0, length: 0)])
    }
}

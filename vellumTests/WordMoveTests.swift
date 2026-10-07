import AppKit
import Testing

@testable import VellumCore
@testable import vellum

/// ⌥← and ⌥→, which follow VSCode so that they agree with ⌥⌫ and ⌥⌦ about what
/// a word is: a run of punctuation counts as one, and whitespace is never a
/// stopping point. Each case is written with `|` marking the caret before and
/// after the press.
struct WordMoveTests {

    private func left(_ marked: String, multicursor: Bool = false) -> String {
        move(marked, direction: -1, multicursor: multicursor)
    }

    private func right(_ marked: String) -> String {
        move(marked, direction: 1)
    }

    private func move(_ marked: String, direction: Int, multicursor: Bool = false) -> String {
        var units = Array(marked.utf16)
        let caret = units.firstIndex(of: 0x7C)!  // "|"
        units.remove(at: caret)
        let storage = TextStorage(String(decoding: units, as: UTF16.self))
        let target = wordBoundary(
            in: storage,
            from: caret,
            direction: direction,
            multicursor: multicursor
        )
        units.insert(0x7C, at: target)
        return String(decoding: units, as: UTF16.self)
    }

    // MARK: - Separators are their own word

    /// The case this exists for. TextEdit jumps from the end all the way to `[`.
    @Test func punctuationRunIsOneStop() {
        #expect(left("[False, ...|") == "[False, |...")
        #expect(right("[False, |...") == "[False, ...|")
    }

    @Test func wordRunStopsAtPunctuation() {
        #expect(left("foo.bar|") == "foo.|bar")
        #expect(right("|foo.bar") == "foo|.bar")
    }

    @Test func caretInsideAWordGoesToItsEdge() {
        #expect(left("foo b|ar") == "foo |bar")
        #expect(right("fo|o bar") == "foo| bar")
    }

    /// A lone separator glued to a word is stepped over, so `foo.bar` navigates
    /// like one word even though ⌥⌫ takes it apart piece by piece.
    @Test func loneSeparatorNextToAWordIsSkipped() {
        #expect(left("foo.|bar") == "|foo.bar")
        #expect(right("foo|.bar") == "foo.bar|")
        #expect(left("[False, |...") == "[|False, ...")
        #expect(right("|[False") == "[False|")
    }

    @Test func separatorNotGluedToAWordIsNotSkipped() {
        #expect(left("foo .|bar") == "foo |.bar")
        #expect(right("foo|. bar") == "foo.| bar")
        #expect(left("foo..|bar") == "foo|..bar")
        #expect(right("foo|..bar") == "foo..|bar")
    }

    /// With several cursors, VSCode drops the skip for ⌥← so that every cursor
    /// stops at the same kind of place.
    @Test func multicursorLeftDoesNotSkipLoneSeparators() {
        #expect(left("foo.|bar", multicursor: true) == "foo|.bar")
    }

    // MARK: - Whitespace

    @Test func whitespaceIsNeverAStop() {
        #expect(left("foo    |") == "|foo    ")
        #expect(right("|    foo") == "    foo|")
        #expect(left("foo    |bar") == "|foo    bar")
    }

    @Test func whitespaceOnlyLineGoesToItsEdge() {
        #expect(left("foo\n    |") == "foo\n|    ")
        #expect(right("|    \nfoo") == "    |\nfoo")
    }

    // MARK: - Line boundaries

    /// At a line edge the caret steps onto the neighboring line and keeps
    /// scanning, so it lands on that line's nearest word rather than its edge.
    @Test func lineEdgeMovesIntoTheNeighboringLine() {
        #expect(left("foo bar\n|baz") == "foo |bar\nbaz")
        #expect(right("foo|\nbar baz") == "foo\nbar| baz")
        #expect(left("foo bar\r\n|baz") == "foo |bar\r\nbaz")
        #expect(right("foo|\r\nbar baz") == "foo\r\nbar| baz")
    }

    @Test func emptyLineIsAStop() {
        #expect(right("foo|\n\nbar") == "foo\n|\nbar")
        #expect(left("foo\n\n|bar") == "foo\n|\nbar")
    }

    @Test func documentEdgesStayPut() {
        #expect(left("|foo") == "|foo")
        #expect(right("foo|") == "foo|")
        #expect(left("|") == "|")
    }

    // MARK: - Through the editor

    @Test @MainActor func editorMovesByWordAtEveryCursor() {
        let ctx = LayoutFixture.editorInWindow(text: "[False, ...\n[True, ...")
        ctx.editor.setSelections([
            NSRange(location: 11, length: 0),
            NSRange(location: 22, length: 0),
        ])
        ctx.editor.execute(.moveLeftByWord(extending: false))
        #expect(
            ctx.editor.selectionRanges == [
                NSRange(location: 8, length: 0), NSRange(location: 19, length: 0),
            ]
        )
        // Two cursors, so the comma is not skipped on the way to `False`.
        ctx.editor.execute(.moveLeftByWord(extending: false))
        #expect(
            ctx.editor.selectionRanges == [
                NSRange(location: 6, length: 0), NSRange(location: 17, length: 0),
            ]
        )
    }

    @Test @MainActor func editorExtendsSelectionByWord() {
        let ctx = LayoutFixture.editorInWindow(text: "foo.bar baz")
        ctx.editor.setCaret(11)
        ctx.editor.execute(.moveLeftByWord(extending: true))
        #expect(ctx.editor.selectedText == "baz")
        ctx.editor.execute(.moveLeftByWord(extending: true))
        #expect(ctx.editor.selectedText == "bar baz")
    }
}

import AppKit
import Testing

@testable import VellumCore
@testable import vellum

/// ⌥⌫ and ⌥⌦, which follow VSCode rather than TextEdit. TextEdit deletes back to
/// the start of the previous *word*, swallowing any punctuation on the way;
/// VSCode treats a run of punctuation as a word in its own right, deletes a run
/// of whitespace by itself, and won't reach past the start of the line.
struct WordDeleteTests {

    /// Deletes backward from `caret` and returns what's left, so a test can read
    /// as the sequence of presses the user makes.
    private func deleteBackward(_ text: String, at caret: Int) -> (String, Int) {
        apply(text, at: caret, direction: -1)
    }

    private func deleteForward(_ text: String, at caret: Int) -> (String, Int) {
        apply(text, at: caret, direction: 1)
    }

    private func apply(_ text: String, at caret: Int, direction: Int) -> (String, Int) {
        let storage = TextStorage(text)
        let range = deleteWordRange(in: storage, from: caret, direction: direction)
        var units = Array(text.utf16)
        units.removeSubrange(range.location..<(range.location + range.length))
        return (String(decoding: units, as: UTF16.self), range.location)
    }

    // MARK: - Separators are their own word

    /// The case this behavior exists for. TextEdit clears back to the `[`.
    @Test func punctuationRunDeletesOnItsOwn() {
        var (text, caret) = deleteBackward("[False, ...", at: 11)
        #expect(text == "[False, ")
        (text, caret) = deleteBackward(text, at: caret)
        #expect(text == "[False")
        (text, caret) = deleteBackward(text, at: caret)
        #expect(text == "[")
        (text, caret) = deleteBackward(text, at: caret)
        #expect(text == "")
        #expect(caret == 0)
    }

    @Test func wordRunStopsAtPunctuation() {
        let (text, _) = deleteBackward("foo.bar", at: 7)
        #expect(text == "foo.")
    }

    @Test func forwardTakesOneRunAtATime() {
        var (text, _) = deleteForward("...abc", at: 0)
        #expect(text == "abc")
        (text, _) = deleteForward("abc...", at: 0)
        #expect(text == "...")
    }

    // MARK: - Whitespace

    /// One space belongs to the word before it, the way it does in TextEdit.
    @Test func singleSpaceGoesWithTheWordBeforeIt() {
        let (text, caret) = deleteBackward("one two ", at: 8)
        #expect(text == "one ")
        #expect(caret == 4)
    }

    /// Two or more, and the whitespace goes by itself — which is what makes ⌥⌫
    /// at the head of an indented line clear the indent and stop.
    @Test func indentDeletesWithoutTouchingTheLineAbove() {
        let (text, caret) = deleteBackward("foo\n    x", at: 8)
        #expect(text == "foo\nx")
        #expect(caret == 4)
    }

    @Test func forwardDeletesARunOfWhitespaceOnItsOwn() {
        var (text, _) = deleteForward("x    y", at: 1)
        #expect(text == "xy")
        // A single space still goes with the word after it.
        (text, _) = deleteForward("x y", at: 1)
        #expect(text == "x")
    }

    // MARK: - Line boundaries

    @Test func backspaceAtColumnZeroTakesOnlyTheTerminator() {
        var (text, caret) = deleteBackward("foo\nbar", at: 4)
        #expect(text == "foobar")
        #expect(caret == 3)
        (text, caret) = deleteBackward("foo\r\nbar", at: 5)
        #expect(text == "foobar")
        #expect(caret == 3)
    }

    /// Even with a word sitting right before the terminator, the scan stops at
    /// the line start rather than carrying on into the line above.
    @Test func backspaceNeverReachesPastTheLineStart() {
        var (text, caret) = deleteBackward("foo\n bar", at: 8)
        #expect(text == "foo\n ")
        (text, caret) = deleteBackward(text, at: caret)
        #expect(text == "foo\n")
        (text, caret) = deleteBackward(text, at: caret)
        #expect(text == "foo")
        #expect(caret == 3)
    }

    @Test func backspaceAtTheStartOfTheDocumentDoesNothing() {
        let (text, _) = deleteBackward("foo", at: 0)
        #expect(text == "foo")
    }

    /// The one asymmetry VSCode has: forward delete at the end of a line joins
    /// the lines and takes the indent below with it.
    @Test func forwardDeleteAtEndOfLineTakesTheTerminatorAndTheIndent() {
        var (text, _) = deleteForward("foo\n    bar", at: 3)
        #expect(text == "foobar")
        (text, _) = deleteForward("foo\r\n    bar", at: 3)
        #expect(text == "foobar")
    }

    @Test func forwardDeleteAtTheEndOfTheDocumentDoesNothing() {
        let (text, _) = deleteForward("foo", at: 3)
        #expect(text == "foo")
    }

    // MARK: - Through the editor

    @Test @MainActor func editorDeletesByWordAtEveryCursor() {
        let ctx = LayoutFixture.editorInWindow(text: "[False, ...\n[True, ...")
        ctx.editor.setSelections([
            NSRange(location: 11, length: 0),
            NSRange(location: 22, length: 0),
        ])
        ctx.editor.execute(.deleteBackwardByWord)
        #expect(ctx.editor.text == "[False, \n[True, ")
    }
}

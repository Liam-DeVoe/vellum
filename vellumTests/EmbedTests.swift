import AppKit
import Testing

@testable import VellumCore

/// Lines the host draws with a view of its own (`EditorView.embeds`).
@MainActor
struct EmbedTests {

    /// "ab", then a three-line embed, then "cd".
    static let text = "ab\n:::t\n|x|\n:::\ncd"
    /// Lines 1 through 3, terminator included.
    static let embed = NSRange(location: 3, length: 13)
    static var location: Int { embed.location }
    static var end: Int { embed.end }

    /// An editor showing `text` with one embed over `range`.
    static func editor(
        text: String = text,
        range: NSRange = embed,
        columns: CGFloat? = nil
    ) -> (EditorView, NSView) {
        let editor = LayoutFixture.editor(text: text, columns: columns)
        let view = NSView()
        editor.embeds = [Embed(range: range, view: view)]
        return (editor, view)
    }

    // MARK: - Defaults

    @Test func anEditorHasNoEmbedsUntilTheHostSetsSome() {
        let editor = LayoutFixture.editor(text: Self.text)
        #expect(editor.embeds.isEmpty)
        #expect(editor.onEnterEmbed == nil)
        editor.setCaret(Self.location + 2)
        #expect(editor.caret == Self.location + 2)
    }

    @Test func embedsThatDontFitTheTextAreDropped() {
        let editor = LayoutFixture.editor(text: "ab\ncd")
        editor.embeds = [
            Embed(range: NSRange(location: 3, length: 10), view: NSView()),
            Embed(range: NSRange(location: 0, length: 0), view: NSView()),
        ]
        #expect(editor.embeds.isEmpty)
    }

    // MARK: - Layout

    @Test func linesInAnEmbedDontWrap() {
        let long = "ab\n:::t\n|" + String(repeating: "x", count: 40) + "|\n:::\ncd"
        let range = NSRange(location: 3, length: (long as NSString).length - 5)
        let editor = LayoutFixture.editor(text: long, columns: 10)
        #expect(editor.visualRowCount > 5)
        let view = NSView()
        editor.embeds = [Embed(range: range, view: view)]
        #expect(editor.visualRowCount == 5)
        editor.embeds = []
        #expect(editor.visualRowCount > 5)
    }

    @Test func theViewCoversTheEmbedsRowsAcrossTheWholeWidth() throws {
        let (editor, view) = Self.editor()
        #expect(view.superview === editor)
        let top = try #require(editor.caretRect(atCharIndex: Self.location))
        let row = top.height
        #expect(view.frame.minX == 0)
        #expect(view.frame.width == editor.bounds.width)
        #expect(view.frame.minY == top.minY)
        #expect(abs(view.frame.height - 3 * row) < 0.001)
    }

    @Test func theViewFollowsEditsAboveIt() throws {
        let (editor, view) = Self.editor()
        let before = view.frame.minY
        editor.replaceCharacters(in: NSRange(location: 0, length: 0), with: "new\n")
        editor.embeds = [Embed(range: NSRange(location: Self.location + 4, length: 13), view: view)]
        #expect(view.frame.minY > before)
    }

    // MARK: - Edits

    @Test func embedsMoveWithEditsBeforeThem() {
        let (editor, _) = Self.editor()
        editor.replaceCharacters(in: NSRange(location: 0, length: 0), with: "zz")
        #expect(editor.embeds.map(\.range) == [NSRange(location: Self.location + 2, length: 13)])
        editor.replaceCharacters(in: NSRange(location: editor.textLength, length: 0), with: "!")
        #expect(editor.embeds.map(\.range) == [NSRange(location: Self.location + 2, length: 13)])
    }

    @Test func anEditInsideAnEmbedDropsItButKeepsItsView() {
        let (editor, view) = Self.editor()
        editor.replaceCharacters(in: NSRange(location: Self.location + 1, length: 1), with: "Q")
        #expect(editor.embeds.isEmpty)
        #expect(view.superview === editor)
        editor.embeds = []
        #expect(view.superview == nil)
    }

    @Test func settingTheSameEmbedsAgainChangesNothing() {
        let (editor, view) = Self.editor()
        let subviews = editor.subviews.count
        var changes = 0
        editor.onSelectionChange = { changes += 1 }
        editor.embeds = [Embed(range: Self.embed, view: view)]
        #expect(editor.subviews.count == subviews)
        #expect(changes == 0)
        #expect(view.superview === editor)
    }

    @Test func replacingAViewSwapsTheSubview() {
        let (editor, old) = Self.editor()
        let new = NSView()
        editor.embeds = [Embed(range: Self.embed, view: new)]
        #expect(old.superview == nil)
        #expect(new.superview === editor)
    }

    @Test func loadingTextClearsEmbedsAndTheirViews() {
        let (editor, view) = Self.editor()
        editor.loadText("other")
        #expect(editor.embeds.isEmpty)
        #expect(view.superview == nil)
    }

    // MARK: - Carets

    @Test func aCaretMovingForwardIntoAnEmbedLandsAfterIt() {
        let (editor, _) = Self.editor()
        editor.setCaret(Self.location + 2)
        #expect(editor.caret == Self.end)
    }

    @Test func aCaretMovingBackIntoAnEmbedLandsBeforeIt() {
        let (editor, _) = Self.editor()
        editor.setCaret(editor.textLength)
        editor.setCaret(Self.location + 2)
        #expect(editor.caret == Self.location - 1)
    }

    @Test func theStartOfAnEmbedsFirstLineIsInsideIt() {
        let (editor, _) = Self.editor()
        editor.setCaret(Self.location)
        #expect(editor.caret == Self.end)
    }

    @Test func aEmbedAtTheEndWithoutALineBreakHasNoPlaceAfterIt() {
        let text = "ab\n:::t\n:::"
        let (editor, _) = Self.editor(text: text, range: NSRange(location: 3, length: 8))
        editor.setCaret(11)
        #expect(editor.caret == 2)
    }

    @Test func arrowingWithoutAHandlerJumpsTheEmbed() {
        let (editor, _) = Self.editor()
        editor.setCaret(1)
        editor.execute(.moveDown(extending: false))
        #expect(editor.caret >= Self.end)
    }

    // MARK: - Entering

    @Test func arrowingDownIntoAnEmbedHandsItToTheHost() {
        let (editor, view) = Self.editor()
        var entered: [(NSView, EmbedEdge, CGFloat?)] = []
        editor.onEnterEmbed = { entered.append(($0, $1, $2)) }
        editor.setCaret(1)
        editor.execute(.moveDown(extending: false))
        #expect(entered.count == 1)
        #expect(entered.first?.0 === view)
        #expect(entered.first?.1 == .top)
        #expect(entered.first?.2 != nil)
        #expect(editor.caret == 1)
    }

    @Test func arrowingUpIntoAnEmbedEntersFromTheBottom() {
        let (editor, _) = Self.editor()
        var edges: [EmbedEdge] = []
        editor.onEnterEmbed = { _, edge, _ in edges.append(edge) }
        editor.setCaret(Self.end + 1)
        editor.execute(.moveUp(extending: false))
        #expect(edges == [.bottom])
        #expect(editor.caret == Self.end + 1)
    }

    @Test func arrowingAcrossALineBreakIntoAnEmbedHasNoColumn() {
        let (editor, _) = Self.editor()
        var entered: [(EmbedEdge, CGFloat?)] = []
        editor.onEnterEmbed = { entered.append(($1, $2)) }
        editor.setCaret(Self.location - 1)
        editor.execute(.moveRight(extending: false))
        editor.setCaret(Self.end)
        editor.execute(.moveLeft(extending: false))
        #expect(entered.map(\.0) == [.top, .bottom])
        #expect(entered.allSatisfy { $0.1 == nil })
    }

    @Test func extendingASelectionIntoAnEmbedTakesInAllOfIt() {
        let (editor, _) = Self.editor()
        editor.onEnterEmbed = { _, _, _ in Issue.record("extending shouldn't enter") }
        editor.setCaret(Self.location - 1)
        editor.execute(.moveRight(extending: true))
        #expect(
            editor.selectionRange
                == NSRange(location: Self.location - 1, length: Self.end - Self.location + 1)
        )
    }

    // MARK: - Selections

    @Test func aSelectionReachingIntoAnEmbedCoversIt() {
        let (editor, _) = Self.editor()
        editor.setSelection(NSRange(location: 1, length: Self.location + 2 - 1))
        #expect(editor.selectionRange == NSRange(location: 1, length: Self.end - 1))
    }

    @Test func aSelectionStartingInsideAnEmbedCoversIt() {
        let (editor, _) = Self.editor()
        editor.setSelection(
            NSRange(location: Self.location + 2, length: Self.end + 1 - Self.location - 2)
        )
        #expect(
            editor.selectionRange
                == NSRange(location: Self.location, length: Self.end + 1 - Self.location)
        )
    }

    @Test func aSelectionNeverEndsRightBeforeAnEmbed() {
        let (editor, _) = Self.editor()
        editor.setCaret(editor.textLength)
        // Moving back: stops short of the line break.
        editor.setSelection(NSRange(location: 0, length: Self.location))
        #expect(editor.selectionRange == NSRange(location: 0, length: Self.location - 1))
    }

    // MARK: - Deleting

    @Test func deletingBackIntoAnEmbedSelectsItFirst() {
        let (editor, _) = Self.editor()
        editor.setCaret(Self.end)
        editor.execute(.deleteBackward)
        #expect(editor.text == Self.text)
        #expect(editor.selectionRange == Self.embed)
        editor.execute(.deleteBackward)
        #expect(editor.text == "ab\ncd")
    }

    @Test func deletingForwardIntoAnEmbedSelectsIt() {
        let (editor, _) = Self.editor()
        editor.setCaret(Self.location - 1)
        editor.execute(.deleteForward)
        #expect(editor.text == Self.text)
        #expect(editor.selectionRange == Self.embed)
    }

    @Test func deletingNextToAnEmbedStillWorks() {
        let (editor, _) = Self.editor()
        editor.setCaret(Self.location - 1)
        editor.execute(.deleteBackward)
        #expect(editor.text == "a\n:::t\n|x|\n:::\ncd")
        #expect(editor.embeds.map(\.range) == [NSRange(location: Self.location - 1, length: 13)])
    }

    @Test func severalCursorsDeleteAWholeEmbed() {
        let (editor, _) = Self.editor()
        editor.setSelections(carets([1, Self.end]))
        editor.execute(.deleteBackward)
        #expect(editor.text == "b\ncd")
    }

    // MARK: - Exiting

    @Test func exitingPutsTheCaretBesideTheEmbed() {
        let context = LayoutFixture.editorInWindow(text: Self.text)
        let editor = context.editor
        let view = NSView()
        editor.embeds = [Embed(range: Self.embed, view: view)]
        editor.exitEmbed(view, toward: .bottom)
        #expect(editor.caret == Self.end)
        #expect(context.window.firstResponder === editor)
        editor.exitEmbed(view, toward: .top)
        #expect(editor.caret == Self.location - 1)
    }

    @Test func exitingAtAColumnLandsOnIt() throws {
        let context = LayoutFixture.editorInWindow(text: "abcdef\n:::t\n:::\nxyz")
        let editor = context.editor
        let view = NSView()
        editor.embeds = [Embed(range: NSRange(location: 7, length: 9), view: view)]
        let x = try #require(editor.caretRect(atCharIndex: 2)).minX
        editor.exitEmbed(view, toward: .top, x: x)
        #expect(editor.caret == 2)
        editor.exitEmbed(view, toward: .bottom, x: x)
        #expect(editor.caret == 18)
    }

    @Test func exitingTheTopOfTheDocumentMakesALine() {
        let context = LayoutFixture.editorInWindow(text: ":::t\n:::\nab")
        let editor = context.editor
        let view = NSView()
        editor.embeds = [Embed(range: NSRange(location: 0, length: 9), view: view)]
        editor.exitEmbed(view, toward: .top)
        #expect(editor.text == "\n:::t\n:::\nab")
        #expect(editor.caret == 0)
        #expect(editor.embeds.map(\.range) == [NSRange(location: 1, length: 9)])
        editor.undo(nil)
        #expect(editor.text == ":::t\n:::\nab")
    }

    @Test func exitingTheBottomOfTheDocumentMakesALine() {
        let context = LayoutFixture.editorInWindow(text: "ab\n:::t\n:::")
        let editor = context.editor
        let view = NSView()
        editor.embeds = [Embed(range: NSRange(location: 3, length: 8), view: view)]
        editor.exitEmbed(view, toward: .bottom)
        #expect(editor.text == "ab\n:::t\n:::\n")
        #expect(editor.caret == editor.textLength)
    }

    // MARK: - Focus

    @Test func focusInAnEmbedKeepsTheEditorFromScrolling() {
        let context = LayoutFixture.editorInWindow(
            text: Self.text + String(repeating: "\nline", count: 200)
        )
        let editor = context.editor
        let view = FocusableView()
        editor.embeds = [Embed(range: Self.embed, view: view)]
        context.window.makeFirstResponder(view)
        let before = editor.visibleRect
        editor.setCaret(editor.textLength)
        #expect(editor.visibleRect == before)
    }

    // MARK: - Extra rows

    /// "ab", a one-line embed three rows taller than its line, then "cd".
    static let tallText = "ab\n![](x.png)\ncd"
    static let tall = NSRange(location: 3, length: 11)

    static func tallEditor(extraRows: Int = 3) -> (EditorView, NSView) {
        let editor = LayoutFixture.editor(text: tallText)
        let view = NSView()
        editor.embeds = [Embed(range: tall, view: view, extraRows: extraRows)]
        return (editor, view)
    }

    @Test func extraRowsMakeTheViewTallerAndMoveTheTextBelowDown() throws {
        let (editor, view) = Self.tallEditor()
        #expect(editor.visualRowCount == 6)
        #expect(view.frame.height == 4 * editor.rowHeight)
        let above = try #require(editor.caretRect(atCharIndex: 0))
        let below = try #require(editor.caretRect(atCharIndex: Self.tall.end))
        #expect(abs(below.minY - above.minY - 5 * editor.rowHeight) < 0.01)
        #expect(abs(view.frame.minY - above.minY - editor.rowHeight) < 1)
    }

    @Test func changingExtraRowsChangesTheLayout() {
        let (editor, view) = Self.tallEditor()
        editor.embeds = [Embed(range: Self.tall, view: view, extraRows: 1)]
        #expect(editor.visualRowCount == 4)
        #expect(view.frame.height == 2 * editor.rowHeight)
        editor.embeds = []
        #expect(editor.visualRowCount == 3)
    }

    @Test func extraRowsSurviveAResizeAndAnEditAbove() {
        let (editor, view) = Self.tallEditor()
        editor.setFrameSize(NSSize(width: editor.frame.width / 2, height: editor.frame.height))
        #expect(editor.visualRowCount == 6)
        editor.replaceCharacters(in: NSRange(location: 0, length: 0), with: "new\n")
        #expect(editor.visualRowCount == 7)
        #expect(editor.embeds.first?.range.location == Self.tall.location + 4)
        #expect(view.frame.height == 4 * editor.rowHeight)
    }

    @Test func anEditIntoATallEmbedGivesItsRowsBack() {
        let (editor, _) = Self.tallEditor()
        editor.replaceCharacters(in: NSRange(location: Self.tall.location + 1, length: 1), with: "")
        #expect(editor.embeds.isEmpty)
        #expect(editor.visualRowCount == 3)
    }

    @Test func arrowingIntoATallEmbedFromEitherSideHandsItToTheHost() {
        let (editor, _) = Self.tallEditor()
        var edges: [EmbedEdge] = []
        editor.onEnterEmbed = { _, edge, _ in edges.append(edge) }
        editor.setCaret(1)
        editor.execute(.moveDown(extending: false))
        editor.setCaret(Self.tall.end + 1)
        editor.execute(.moveUp(extending: false))
        #expect(edges == [.top, .bottom])
    }

    @Test func aTallEmbedAtTheEndOfTheTextKeepsItsRows() {
        let text = "ab\n![](x.png)"
        let editor = LayoutFixture.editor(text: text)
        let view = NSView()
        editor.embeds = [Embed(range: NSRange(location: 3, length: 10), view: view, extraRows: 2)]
        #expect(editor.visualRowCount == 4)
        #expect(view.frame.height == 3 * editor.rowHeight)
    }
}

private final class FocusableView: NSView {
    override var acceptsFirstResponder: Bool { true }
}

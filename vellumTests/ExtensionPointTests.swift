import AppKit
import Testing

@testable import VellumCore

/// The hooks VellumCore exposes so another app can embed the editor.
/// Each one defaults to leaving vellum's behaviour exactly as it was.
struct ExtensionPointTests {

    // MARK: - Theme

    @Test @MainActor func theDefaultThemeIsTheSystemColours() {
        let theme = LayoutFixture.editor().theme
        #expect(theme.background == .textBackgroundColor)
        #expect(theme.text == .textColor)
        #expect(theme.caret == .textInsertionPointColor)
        #expect(theme.selection == .selectedTextBackgroundColor)
        #expect(theme.inactiveSelection == .unemphasizedSelectedTextBackgroundColor)
    }

    @Test @MainActor func aThemeBackgroundIsWhatGetsPainted() throws {
        // In a window: rendering a windowless editor with cacheDisplay traps in
        // `visualRange(intersecting:)`, on master too.
        let context = LayoutFixture.editorInWindow(text: "")
        let editor = context.editor
        let rect = NSRect(x: 0, y: 0, width: 4, height: 4)
        let before = try pixels(editor, in: rect)

        var theme = EditorTheme.system
        theme.background = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        editor.theme = theme
        let rep = try #require(editor.bitmapImageRepForCachingDisplay(in: rect))
        editor.cacheDisplay(in: rect, to: rep)
        // The bitmap is in the display's colour space, so pure sRGB red comes
        // back only approximately.
        let color = try #require(rep.colorAt(x: 1, y: 1)?.usingColorSpace(.sRGB))
        #expect(color.redComponent > 0.8)
        #expect(color.greenComponent < 0.4)
        #expect(color.blueComponent < 0.4)
        #expect(try pixels(editor, in: rect) != before)
    }

    // MARK: - Insets

    @Test @MainActor func insetsMoveTheText() throws {
        let editor = LayoutFixture.editor(text: "abc")
        editor.textInsets = NSEdgeInsets(top: 28, left: 36, bottom: 28, right: 36)
        let rect = try #require(editor.caretRect(atCharIndex: 0))
        #expect(rect.minX == 36)
        #expect(rect.minY == 28)
    }

    @Test @MainActor func theRightInsetNarrowsTheWrapWidth() {
        let editor = LayoutFixture.editor(text: String(repeating: "a", count: 30), columns: 40)
        #expect(editor.visualRowCount == 1)
        var insets = editor.textInsets
        insets.right += editor.frame.width / 2
        editor.textInsets = insets
        #expect(editor.visualRowCount > 1)
    }

    // MARK: - Callbacks

    @Test @MainActor func selectionChangesAreReported() {
        let context = LayoutFixture.editorInWindow(text: "hello")
        let editor = context.editor
        var count = 0
        editor.onSelectionChange = { count += 1 }

        editor.setCaret(2)
        #expect(count == 1)

        let beforeEdit = count
        editor.execute(.insertNewline)
        #expect(count > beforeEdit)

        let beforeLoad = count
        editor.loadText("other")
        #expect(count > beforeLoad)
    }

    @Test @MainActor func anInterceptedCommandDoesNotRun() {
        let editor = LayoutFixture.editor(text: "abc")
        var seen: [EditorCommand] = []
        editor.commandInterceptor = { command in
            seen.append(command)
            return true
        }
        editor.keyDown(with: keyEvent("\u{F703}", keyCode: 124))  // →
        #expect(seen == [.moveRight(extending: false)])
        #expect(editor.caret == 0)
    }

    @Test @MainActor func aCommandTheInterceptorDeclinesRuns() {
        let editor = LayoutFixture.editor(text: "abc")
        editor.commandInterceptor = { _ in false }
        editor.keyDown(with: keyEvent("\u{F703}", keyCode: 124))
        #expect(editor.caret == 1)
    }

    @Test @MainActor func escapeWithOneCursorGoesToOnEscape() {
        let editor = LayoutFixture.editor(text: "abc")
        var escapes = 0
        editor.onEscape = {
            escapes += 1
            return true
        }
        editor.keyDown(with: keyEvent("\u{1B}", keyCode: 53))
        #expect(escapes == 1)
    }

    @Test @MainActor func escapeWithSeveralCursorsStillCollapsesThem() {
        let editor = LayoutFixture.editor(text: "abc\nabc")
        editor.setSelections(carets([1, 5]))
        var escapes = 0
        editor.onEscape = {
            escapes += 1
            return true
        }
        editor.keyDown(with: keyEvent("\u{1B}", keyCode: 53))
        #expect(escapes == 0)
        #expect(editor.cursorCount == 1)
    }

    @Test @MainActor func aCommandClickCanBeTakenOver() {
        let context = LayoutFixture.editorInWindow(text: "see [x](y.txt) here")
        let editor = context.editor
        var clicked: Int?
        editor.onCommandClick = { index in
            clicked = index
            return true
        }
        click(editor, atCharIndex: 8, modifiers: .command)
        #expect(clicked == 8)
        #expect(editor.caret == 0)
    }

    @Test @MainActor func aDeclinedCommandClickPlacesTheCaret() {
        let context = LayoutFixture.editorInWindow(text: "see [x](y.txt) here")
        let editor = context.editor
        editor.onCommandClick = { _ in false }
        click(editor, atCharIndex: 8, modifiers: .command)
        #expect(editor.caret == 8)
    }

    // MARK: - Line spacing

    @Test @MainActor func lineSpacingSpreadsRowsButNotTheCaret() throws {
        let editor = LayoutFixture.editor(text: "a\nb")
        let plainFirst = try #require(editor.caretRect(atCharIndex: 0))
        let plainSecond = try #require(editor.caretRect(atCharIndex: 2))

        editor.lineSpacing = 6
        let first = try #require(editor.caretRect(atCharIndex: 0))
        let second = try #require(editor.caretRect(atCharIndex: 2))

        #expect(second.minY - first.minY == plainSecond.minY - plainFirst.minY + 6)
        #expect(first.height == plainFirst.height)
        #expect(first.minY == plainFirst.minY + 3)
    }

    // MARK: - Pane

    @Test @MainActor func thePaneOwnsTheFindBar() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        let pane = EditorPane(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        window.contentView = pane
        #expect(!pane.isFindBarVisible)

        pane.performFindAction(nil)
        #expect(pane.isFindBarVisible)
        #expect(pane.scrollView.frame.height < pane.bounds.height)

        pane.hideFindBar()
        #expect(!pane.isFindBarVisible)
        #expect(pane.scrollView.frame.height == pane.bounds.height)
        #expect(window.firstResponder === pane.editor)
    }
}

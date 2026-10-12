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

    // MARK: - Decorations

    @Test @MainActor func decorationsPaintTheirRangeAndNothingElse() {
        let engine = LayoutFixture.engine(text: "see [x](y) here", columns: 80)
        engine.decorations = { _ in
            [LineDecoration(range: NSRange(location: 4, length: 6), color: .systemRed)]
        }
        #expect(
            colors(in: engine.ctLine(at: 0)) == [
                NSRange(location: 0, length: 4): engine.textColor,
                NSRange(location: 4, length: 6): .systemRed,
                NSRange(location: 10, length: 5): engine.textColor,
            ]
        )
    }

    @Test @MainActor func decorationsReachEveryRowOfAWrappedLine() {
        let engine = LayoutFixture.engine(text: "aaaa bbbb cccc", columns: 6.5)
        #expect(engine.visualLineCount == 3)
        var asked: [String] = []
        engine.decorations = { line in
            asked.append(line)
            return [LineDecoration(range: NSRange(location: 10, length: 4), color: .systemRed)]
        }
        #expect(colors(in: engine.ctLine(at: 2))[NSRange(location: 10, length: 4)] == .systemRed)
        // The whole logical line, not just the row.
        #expect(asked == ["aaaa bbbb cccc"])
    }

    @Test @MainActor func invalidatingDecorationsAsksAgain() {
        let engine = LayoutFixture.engine(text: "abc", columns: 80)
        var color = NSColor.systemRed
        engine.decorations = { _ in
            [LineDecoration(range: NSRange(location: 0, length: 3), color: color)]
        }
        #expect(colors(in: engine.ctLine(at: 0)).values.first == .systemRed)
        color = .systemBlue
        #expect(colors(in: engine.ctLine(at: 0)).values.first == .systemRed)
        engine.invalidateDecorations()
        #expect(colors(in: engine.ctLine(at: 0)).values.first == .systemBlue)
    }

    @Test @MainActor func decorationsPastTheLineAreClipped() {
        let engine = LayoutFixture.engine(text: "abc", columns: 80)
        engine.decorations = { _ in
            [LineDecoration(range: NSRange(location: 1, length: 50), color: .systemRed)]
        }
        #expect(colors(in: engine.ctLine(at: 0))[NSRange(location: 1, length: 2)] == .systemRed)
    }

    @Test @MainActor func hoverTrackingOnlyExistsWhileDecorationsAreSet() {
        let context = LayoutFixture.editorInWindow(text: "see [x](y.txt) here")
        let editor = context.editor
        let before = editor.trackingAreas.count
        editor.decorations = { _ in [] }
        #expect(editor.trackingAreas.count == before + 1)
        editor.decorations = nil
        #expect(editor.trackingAreas.count == before)
    }

    @Test @MainActor func clickableSpansAreFoundOnTheirOwnLine() {
        let editor = LayoutFixture.editor(text: "first\nsee [x](y) here")
        editor.decorations = { line in
            let r = (line as NSString).range(of: "[x](y)")
            return r.location == NSNotFound ? [] : [LineDecoration(range: r, isClickable: true)]
        }
        let start = 6 + 4
        #expect(!editor.isClickable(at: start - 1))
        #expect(editor.isClickable(at: start))
        #expect(editor.isClickable(at: start + 6))
        #expect(!editor.isClickable(at: start + 7))
        #expect(!editor.isClickable(at: 2))
    }

    @Test @MainActor func commandHoverOverAClickableSpanShowsAPointingHand() {
        let context = LayoutFixture.editorInWindow(text: "see [x](y.txt) here")
        let editor = context.editor
        var clickable = true
        editor.decorations = { _ in
            [LineDecoration(range: NSRange(location: 4, length: 10), isClickable: clickable)]
        }
        hover(editor, atCharIndex: 8, modifiers: .command)
        #expect(NSCursor.current == .pointingHand)

        clickable = false
        hover(editor, atCharIndex: 8, modifiers: .command)
        #expect(NSCursor.current == .iBeam)
    }

    @Test @MainActor func hoverWithoutCommandKeepsTheIBeam() {
        let context = LayoutFixture.editorInWindow(text: "see [x](y.txt) here")
        let editor = context.editor
        editor.decorations = { _ in
            [LineDecoration(range: NSRange(location: 4, length: 10), isClickable: true)]
        }
        NSCursor.iBeam.set()
        hover(editor, atCharIndex: 8, modifiers: [])
        #expect(NSCursor.current == .iBeam)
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

/// The foreground colour of each glyph run in `line`, by string range.
private func colors(in line: CTLine) -> [NSRange: NSColor] {
    var out: [NSRange: NSColor] = [:]
    for run in CTLineGetGlyphRuns(line) as! [CTRun] {  // swiftlint:disable:this force_cast
        let range = CTRunGetStringRange(run)
        let attributes = CTRunGetAttributes(run) as NSDictionary
        let color = attributes[NSAttributedString.Key.foregroundColor] as? NSColor
        out[NSRange(location: range.location, length: range.length)] = color
    }
    return out
}

/// Moves the mouse over the caret position for `index`.
@MainActor
private func hover(_ view: EditorView, atCharIndex index: Int, modifiers: NSEvent.ModifierFlags) {
    guard let rect = view.caretRect(atCharIndex: index) else {
        Issue.record("no caret rect at offset \(index)")
        return
    }
    let inWindow = view.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
    guard
        let event = NSEvent.mouseEvent(
            with: .mouseMoved,
            location: inWindow,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: view.window?.windowNumber ?? 0,
            context: nil,
            eventNumber: 0,
            clickCount: 0,
            pressure: 0
        )
    else {
        Issue.record("could not synthesise a mouse event")
        return
    }
    view.mouseMoved(with: event)
}

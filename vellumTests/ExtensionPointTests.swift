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

    @Test @MainActor func aCommandClickOnAClickableDecorationReportsItsRange() {
        let context = LayoutFixture.editorInWindow(text: "see [x](y.txt) here")
        let editor = context.editor
        let span = NSRange(location: 4, length: 10)
        editor.decorations = [
            TextDecoration(range: NSRange(location: 0, length: 3), color: .red),
            TextDecoration(range: span, isClickable: true),
        ]
        var clicked: [NSRange] = []
        editor.onDecorationClick = { clicked.append($0) }
        click(editor, atCharIndex: 8, modifiers: .command)
        #expect(clicked == [span])
        #expect(editor.caret == 0)

        // Anywhere else, including unclickable decorations and clicks without ⌘,
        // is an ordinary click.
        click(editor, atCharIndex: 1, modifiers: .command)
        #expect(editor.caret == 1)
        click(editor, atCharIndex: 17, modifiers: .command)
        #expect(editor.caret == 17)
        click(editor, atCharIndex: 8)
        #expect(editor.caret == 8)
        #expect(clicked == [span])
    }

    // MARK: - Decorations

    @Test @MainActor func decorationsPaintTheirRangeAndNothingElse() {
        let engine = LayoutFixture.engine(text: "first\nsee [x](y) here", columns: 80)
        engine.decorations = DecorationSet([
            TextDecoration(range: NSRange(location: 6 + 4, length: 6), color: .systemRed)
        ])
        #expect(colors(in: engine.ctLine(at: 0)) == [NSRange(location: 0, length: 5): engine.textColor])
        #expect(
            colors(in: engine.ctLine(at: 1)) == [
                NSRange(location: 0, length: 4): engine.textColor,
                NSRange(location: 4, length: 6): .systemRed,
                NSRange(location: 10, length: 5): engine.textColor,
            ]
        )
    }

    @Test @MainActor func decorationsReachEveryRowOfAWrappedLine() {
        let engine = LayoutFixture.engine(text: "aaaa bbbb cccc", columns: 6.5)
        #expect(engine.visualLineCount == 3)
        engine.decorations = DecorationSet([
            TextDecoration(range: NSRange(location: 10, length: 4), color: .systemRed)
        ])
        #expect(colors(in: engine.ctLine(at: 2))[NSRange(location: 10, length: 4)] == .systemRed)
    }

    @Test @MainActor func aDecorationCanCrossLines() {
        let engine = LayoutFixture.engine(text: "abc\ndef", columns: 80)
        engine.decorations = DecorationSet([
            TextDecoration(range: NSRange(location: 1, length: 4), color: .systemRed)
        ])
        #expect(colors(in: engine.ctLine(at: 0))[NSRange(location: 1, length: 2)] == .systemRed)
        #expect(colors(in: engine.ctLine(at: 1))[NSRange(location: 0, length: 1)] == .systemRed)
    }

    @Test @MainActor func settingDecorationsRebuildsTheRowsTheyChanged() {
        let engine = LayoutFixture.engine(text: "abc\ndef", columns: 80)
        let red = TextDecoration(range: NSRange(location: 0, length: 3), color: .systemRed)
        engine.decorations = DecorationSet([red])
        let second = engine.ctLine(at: 1)
        #expect(colors(in: engine.ctLine(at: 0)).values.first == .systemRed)
        var blue = red
        blue.color = .systemBlue
        engine.decorations = DecorationSet([blue])
        #expect(colors(in: engine.ctLine(at: 0)).values.first == .systemBlue)
        // The untouched line kept its cached row.
        #expect(engine.ctLine(at: 1) === second)
    }

    @Test @MainActor func laterStartingSpansPaintOverEarlierOnes() {
        let engine = LayoutFixture.engine(text: "abcdef", columns: 80)
        engine.decorations = DecorationSet([
            TextDecoration(range: NSRange(location: 2, length: 2), color: .systemBlue),
            TextDecoration(range: NSRange(location: 0, length: 6), color: .systemRed),
        ])
        #expect(colors(in: engine.ctLine(at: 0))[NSRange(location: 2, length: 2)] == .systemBlue)
    }

    @Test func editsMoveDecorationsWithTheirText() {
        func spans(_ s: DecorationSet) -> [NSRange] { s.spans.map(\.range) }
        let before = NSRange(location: 0, length: 3)
        let inside = NSRange(location: 5, length: 4)
        let after = NSRange(location: 12, length: 2)
        var set = DecorationSet([after, inside, before].map { TextDecoration(range: $0) })
        #expect(spans(set) == [before, inside, after])

        // Typing inside a span drops it, and moves the spans after it.
        set.applyEdit(NSRange(location: 6, length: 0), newLength: 2)
        #expect(spans(set) == [before, NSRange(location: 14, length: 2)])
        // Text inserted at an edge isn't part of the span.
        set.applyEdit(NSRange(location: 3, length: 0), newLength: 1)
        #expect(spans(set) == [before, NSRange(location: 15, length: 2)])
        set.applyEdit(NSRange(location: 15, length: 0), newLength: 1)
        #expect(spans(set) == [before, NSRange(location: 16, length: 2)])
        // Deleting across a span drops it.
        set.applyEdit(NSRange(location: 2, length: 4), newLength: 0)
        #expect(spans(set) == [NSRange(location: 12, length: 2)])
    }

    @Test func spansTouchingFindsLongSpansStartingFarBack() {
        let set = DecorationSet([
            TextDecoration(range: NSRange(location: 0, length: 100)),
            TextDecoration(range: NSRange(location: 10, length: 2)),
            TextDecoration(range: NSRange(location: 50, length: 2)),
        ])
        #expect(set.spans(touching: NSRange(location: 52, length: 0)).map(\.range.location) == [0, 50])
        #expect(set.spans(touching: NSRange(location: 101, length: 5)).isEmpty)
    }

    @Test @MainActor func anEditKeepsDecorationsOnTheirText() {
        let editor = LayoutFixture.editor(text: "see [x](y) here")
        editor.decorations = [TextDecoration(range: NSRange(location: 4, length: 6), isClickable: true)]
        editor.replaceCharacters(in: NSRange(location: 0, length: 0), with: "I ")
        #expect(editor.decorations.map(\.range) == [NSRange(location: 6, length: 6)])
        editor.loadText("other")
        #expect(editor.decorations.isEmpty)
    }

    @Test @MainActor func insertingLinesBeforeADecorationKeepsItOnItsText() {
        let editor = LayoutFixture.editor(text: "see [x](y) here")
        editor.decorations = [TextDecoration(range: NSRange(location: 4, length: 6), isClickable: true)]
        editor.replaceCharacters(in: NSRange(location: 0, length: 0), with: "a\nb\nc\n")
        #expect(editor.decorations.map(\.range) == [NSRange(location: 10, length: 6)])
    }

    @Test @MainActor func hoverTrackingOnlyExistsWhileADecorationIsClickable() {
        let context = LayoutFixture.editorInWindow(text: "see [x](y.txt) here")
        let editor = context.editor
        let before = editor.trackingAreas.count
        editor.decorations = [TextDecoration(range: NSRange(location: 0, length: 3), color: .red)]
        #expect(editor.trackingAreas.count == before)
        editor.decorations = [TextDecoration(range: NSRange(location: 4, length: 10), isClickable: true)]
        #expect(editor.trackingAreas.count == before + 1)
        editor.replaceCharacters(in: NSRange(location: 5, length: 0), with: "z")
        #expect(editor.trackingAreas.count == before)
        editor.decorations = [TextDecoration(range: NSRange(location: 4, length: 11), isClickable: true)]
        editor.decorations = []
        #expect(editor.trackingAreas.count == before)
    }

    @Test @MainActor func clickableSpansAreFoundByDocumentOffset() {
        let editor = LayoutFixture.editor(text: "first\nsee [x](y) here")
        let start = 6 + 4
        editor.decorations = [
            TextDecoration(range: NSRange(location: start, length: 6), isClickable: true)
        ]
        #expect(!editor.isClickable(at: start - 1))
        #expect(editor.isClickable(at: start))
        #expect(editor.isClickable(at: start + 5))
        #expect(!editor.isClickable(at: start + 6))
        #expect(!editor.isClickable(at: 2))
    }

    @Test @MainActor func commandHoverOverAClickableSpanShowsAPointingHand() {
        let context = LayoutFixture.editorInWindow(text: "see [x](y.txt) here")
        let editor = context.editor
        let span = NSRange(location: 4, length: 10)
        editor.decorations = [
            TextDecoration(range: span, isClickable: true),
            TextDecoration(range: NSRange(location: 15, length: 4), isClickable: true),
        ]
        hover(editor, atCharIndex: 8, modifiers: .command)
        #expect(NSCursor.current == .pointingHand)

        editor.decorations = [
            TextDecoration(range: span),
            TextDecoration(range: NSRange(location: 15, length: 4), isClickable: true),
        ]
        hover(editor, atCharIndex: 8, modifiers: .command)
        #expect(NSCursor.current == .iBeam)
    }

    /// The caret position nearest a point past the last character is the end of
    /// the document, which is also where a span ending the text ends.
    @Test @MainActor func commandHoverPastTheTextFindsNoSpan() {
        let context = LayoutFixture.editorInWindow(text: "first\nsee #tag")
        let editor = context.editor
        editor.decorations = [
            TextDecoration(range: NSRange(location: 10, length: 4), isClickable: true)
        ]
        hover(editor, atCharIndex: 12, modifiers: .command)
        #expect(editor.hoveredDecorationRange != nil)
        hover(editor, atCharIndex: 14, offsetBy: CGPoint(x: 100, y: 0), modifiers: .command)
        #expect(editor.hoveredDecorationRange == nil)
        hover(editor, atCharIndex: 12, offsetBy: CGPoint(x: 0, y: 100), modifiers: .command)
        #expect(editor.hoveredDecorationRange == nil)
    }

    @Test @MainActor func hoverWithoutCommandKeepsTheIBeam() {
        let context = LayoutFixture.editorInWindow(text: "see [x](y.txt) here")
        let editor = context.editor
        editor.decorations = [
            TextDecoration(range: NSRange(location: 4, length: 10), isClickable: true)
        ]
        NSCursor.iBeam.set()
        hover(editor, atCharIndex: 8, modifiers: [])
        #expect(NSCursor.current == .iBeam)
    }

    @Test @MainActor func commandHoverReportsTheSpanUntilCommandIsReleasedOrTheTextChanges() {
        let context = LayoutFixture.editorInWindow(text: "first\nsee [x](y.txt) here")
        let editor = context.editor
        let span = NSRange(location: 6 + 4, length: 10)
        editor.decorations = [TextDecoration(range: span, isClickable: true)]
        var reported: [NSRange?] = []
        editor.onHoveredDecorationChange = { reported.append($0) }

        hover(editor, atCharIndex: 14, modifiers: .command)
        #expect(editor.hoveredDecorationRange == span)
        hover(editor, atCharIndex: 15, modifiers: .command)
        hover(editor, atCharIndex: 15, modifiers: [])
        #expect(editor.hoveredDecorationRange == nil)
        #expect(reported == [span, nil])

        hover(editor, atCharIndex: 14, modifiers: .command)
        editor.replaceCharacters(in: NSRange(location: 0, length: 0), with: "a")
        #expect(editor.hoveredDecorationRange == nil)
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

/// Moves the mouse over the caret position for `index`, moved by `offset`.
@MainActor
private func hover(
    _ view: EditorView,
    atCharIndex index: Int,
    offsetBy offset: CGPoint = .zero,
    modifiers: NSEvent.ModifierFlags
) {
    guard let rect = view.caretRect(atCharIndex: index) else {
        Issue.record("no caret rect at offset \(index)")
        return
    }
    let inWindow = view.convert(CGPoint(x: rect.midX + offset.x, y: rect.midY + offset.y), to: nil)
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

/// Every user-invokable editor action. The keymap maps key chords to one of
/// these; `EditorView.execute(_:)` dispatches. Adding a new action is a matter
/// of adding a case here, a binding (if it should be keyboard-triggerable),
/// and a branch in `execute`.
public enum EditorCommand: Hashable {
    // Caret motion. `extending == true` is the shift-arrow flavor: anchor
    // stays put, head moves.
    case moveLeft(extending: Bool)
    case moveRight(extending: Bool)
    case moveUp(extending: Bool)
    case moveDown(extending: Bool)
    case moveLeftByWord(extending: Bool)
    case moveRightByWord(extending: Bool)
    case moveToLineStart(extending: Bool)
    case moveToLineEnd(extending: Bool)
    case moveToDocumentStart(extending: Bool)
    case moveToDocumentEnd(extending: Bool)
    case movePageUp(extending: Bool)
    case movePageDown(extending: Bool)

    // Insertion.
    case insertNewline
    /// ⌘↩. Opens a new line below each cursor's line, wherever on it the cursor sits.
    case insertLineBelow
    case insertTab
    /// Tab key. Indents the selection if one is active, else inserts a literal tab.
    case indentOrInsertTab
    /// ⌘]. Always indents the lines the selection touches, even for a bare caret.
    case indent
    case outdent

    // Deletion.
    case deleteBackward
    case deleteForward
    case deleteBackwardByWord
    case deleteForwardByWord
    case deleteToLineStart
    case deleteLine

    // Find (also reachable via menu).
    case findNext
    case findPrevious

    // Multiple cursors.
    /// ⌥⇧↑ / ⌥⇧↓. Puts another cursor on the row above / below.
    case addCursorAbove
    case addCursorBelow
    /// Escape. Throws away every cursor but the one the user started from.
    case collapseCursors
}

extension EditorCommand {
    /// Whether the command changes the text, so a read-only editor ignores it.
    var editsText: Bool {
        switch self {
        case .insertNewline, .insertLineBelow, .insertTab, .indentOrInsertTab, .indent,
            .outdent, .deleteBackward, .deleteForward, .deleteBackwardByWord,
            .deleteForwardByWord, .deleteToLineStart, .deleteLine:
            return true
        case .moveLeft, .moveRight, .moveUp, .moveDown, .moveLeftByWord, .moveRightByWord,
            .moveToLineStart, .moveToLineEnd, .moveToDocumentStart, .moveToDocumentEnd,
            .movePageUp, .movePageDown, .findNext, .findPrevious, .addCursorAbove,
            .addCursorBelow, .collapseCursors:
            return false
        }
    }
}

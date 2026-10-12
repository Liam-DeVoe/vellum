import AppKit

/// A span of one line that the embedding app wants drawn or treated differently,
/// such as a link. Supplied through `EditorView.decorations`.
public struct LineDecoration: Equatable {
    /// UTF-16 offsets into the line's text, not the document.
    public var range: NSRange
    /// Painted over `theme.text`. Nil leaves the colour alone.
    public var color: NSColor?
    /// Shows a pointing hand while ⌘ is held over the span, as the hint that a
    /// ⌘-click there (`onCommandClick`) does something.
    public var isClickable: Bool

    public init(range: NSRange, color: NSColor? = nil, isClickable: Bool = false) {
        self.range = range
        self.color = color
        self.isClickable = isClickable
    }

    /// Whether a caret at line offset `offset` touches the span, counting both ends,
    /// so a click on either half of its first or last character is inside.
    func touches(_ offset: Int) -> Bool {
        range.location <= offset && offset <= range.location + range.length
    }
}

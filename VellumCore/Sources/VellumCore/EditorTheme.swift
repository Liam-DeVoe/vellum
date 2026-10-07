import AppKit

/// Every colour `EditorView` paints with.
///
/// `.system` is vellum's look: the system's own dynamic colours, so it follows
/// light and dark mode. An app with a fixed palette supplies its own.
public struct EditorTheme {
    public var background: NSColor
    public var text: NSColor
    public var caret: NSColor
    /// Selection fill while the window is key.
    public var selection: NSColor
    /// Selection fill while it isn't.
    public var inactiveSelection: NSColor
    public var findMatch: NSColor
    public var currentFindMatch: NSColor

    public init(
        background: NSColor,
        text: NSColor,
        caret: NSColor,
        selection: NSColor,
        inactiveSelection: NSColor,
        findMatch: NSColor,
        currentFindMatch: NSColor
    ) {
        self.background = background
        self.text = text
        self.caret = caret
        self.selection = selection
        self.inactiveSelection = inactiveSelection
        self.findMatch = findMatch
        self.currentFindMatch = currentFindMatch
    }

    public static let system = EditorTheme(
        background: .textBackgroundColor,
        text: .textColor,
        caret: .textInsertionPointColor,
        selection: .selectedTextBackgroundColor,
        inactiveSelection: .unemphasizedSelectedTextBackgroundColor,
        findMatch: NSColor.systemYellow.withAlphaComponent(0.35),
        currentFindMatch: NSColor.systemOrange.withAlphaComponent(0.55)
    )
}

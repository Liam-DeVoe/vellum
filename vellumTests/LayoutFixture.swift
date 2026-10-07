import AppKit

@testable import VellumCore
@testable import vellum

/// Builds layout engines and editors sized in character columns rather than
/// points, so tests can say "wrap after 6.5 characters" instead of computing
/// widths by hand.
///
/// Engines use `font` below, while editors use their own default font, so a
/// column count means a different width for each. Don't compare the two.
enum LayoutFixture {

    static let font = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)

    static func width(columns: CGFloat) -> CGFloat {
        ("a" as NSString).size(withAttributes: [.font: font]).width * columns
    }

    /// Documents where a wrap point can land inside a run of whitespace, leaving
    /// the rest of the run hanging past the right margin.
    static let hangingWhitespaceTexts = [
        "abcd" + String(repeating: " ", count: 10),
        "abcd    efgh",
        "abcd" + String(repeating: " ", count: 10) + "\nnext",
        // Tabs take the CoreText wrap path rather than the arithmetic one.
        "abcd" + String(repeating: "\t", count: 6),
    ]

    /// Container widths in character columns, chosen to put the wrap point
    /// before, inside and after the whitespace of each of those documents. The
    /// whole numbers are worth having on their own. The arithmetic wrap path
    /// divides the width by the character advance, so a width that is an exact
    /// multiple of it is where a rounding error would surface.
    static let hangingWhitespaceColumns: [CGFloat] = [3, 4, 5, 6, 6.5, 7, 10, 14, 20]

    @MainActor
    static func engine(storage: TextStorage, columns: CGFloat) -> TextLayoutEngine {
        TextLayoutEngine(storage: storage, font: font, wrapWidth: width(columns: columns))
    }

    @MainActor
    static func engine(text: String, columns: CGFloat) -> TextLayoutEngine {
        engine(storage: TextStorage(text), columns: columns)
    }

    /// Narrows `editor` so its text soft-wraps after `columns` characters of the
    /// editor's own font.
    @MainActor
    private static func fit(_ editor: EditorView, columns: CGFloat) {
        let advance = ("a" as NSString).size(withAttributes: [.font: editor.font]).width
        editor.setFrameSize(
            NSSize(
                width: advance * columns + 2 * editor.horizontalPadding,
                height: editor.frame.height
            )
        )
    }

    /// An editor with no window, for tests that never undo.
    @MainActor
    static func editor(text: String = "", columns: CGFloat? = nil) -> EditorView {
        let editor = EditorView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        if let columns { fit(editor, columns: columns) }
        editor.loadText(text)
        return editor
    }

    /// Supplies an undo manager that groups only where the editor says to.
    ///
    /// By default `UndoManager` also opens a group per run loop iteration, and a
    /// test never gets one, so every action a test performs would land in a
    /// single group and one undo would revert all of them. Pumping the run loop
    /// to force the group closed is worse: tests run concurrently, so it closes
    /// groups belonging to whichever other test is mid-flight.
    final class ExplicitUndoDelegate: NSObject, NSWindowDelegate {
        let manager = UndoManager()
        override init() {
            super.init()
            manager.groupsByEvent = false
        }
        func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { manager }
    }

    /// An editor inside a real window, because `NSView.undoManager` resolves
    /// through the responder chain.
    ///
    /// Hold on to the whole result for the duration of a test: the window owns
    /// the editor and the delegate owns the undo manager, and `NSWindow.delegate`
    /// is weak.
    struct Context {
        let editor: EditorView
        let window: NSWindow
        let undoDelegate: ExplicitUndoDelegate
    }

    @MainActor
    static func editorInWindow(text: String = "", columns: CGFloat? = nil) -> Context {
        let frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        let delegate = ExplicitUndoDelegate()
        window.delegate = delegate
        let scroll = NSScrollView(frame: frame)
        let editor = EditorView(frame: frame)
        scroll.documentView = editor
        window.contentView = scroll
        if let columns { fit(editor, columns: columns) }
        editor.loadText(text)
        return Context(editor: editor, window: window, undoDelegate: delegate)
    }
}

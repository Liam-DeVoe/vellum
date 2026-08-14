import AppKit

@testable import vellum

/// Builds layout engines sized in character columns rather than points, so tests
/// can say "wrap after 6.5 characters" instead of computing widths by hand.
enum LayoutFixture {

    static let font = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)

    static func width(columns: CGFloat) -> CGFloat {
        ("a" as NSString).size(withAttributes: [.font: font]).width * columns
    }

    @MainActor
    static func engine(storage: TextStorage, columns: CGFloat) -> TextLayoutEngine {
        TextLayoutEngine(storage: storage, font: font, wrapWidth: width(columns: columns))
    }

    @MainActor
    static func engine(text: String, columns: CGFloat) -> TextLayoutEngine {
        engine(storage: TextStorage(text), columns: columns)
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
    static func editorInWindow(text: String = "") -> Context {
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
        editor.loadText(text)
        return Context(editor: editor, window: window, undoDelegate: delegate)
    }
}

import AppKit
import XCTest

@testable import vellum

/// CPU cost of realistic editing workloads on a large document, measured with
/// `XCTCPUMetric`. Where `just bench` times individual operations, these
/// measure whole activities — a typing burst, a scrolling session, a
/// find-as-you-type interaction — including the repaint after every event, so
/// the numbers approximate what a user pays in battery for each.
///
/// XCTest rather than Swift Testing, unlike the rest of this target, because
/// only XCTest has a measurement API. There are no baselines checked in; the
/// tests always pass and just report numbers. Run via `just perf` so nothing
/// else competes for CPU in the same process.
final class EditorPerformanceTests: XCTestCase {

    /// Three iterations instead of XCTest's default five: these workloads are
    /// hundreds of events each, so per-iteration noise is already averaged out.
    private var options: XCTMeasureOptions {
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        return options
    }

    /// ~25k prose paragraphs (~50k logical lines, ~4 MB), most of which
    /// soft-wrap. Deterministic so runs are comparable across machines and
    /// commits.
    private static let corpus: String = {
        var state: UInt64 = 0x5EED_F00D
        func random(_ upperBound: Int) -> Int {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Int((z ^ (z >> 31)) % UInt64(upperBound))
        }
        let words = [
            "quick", "brown", "fox", "jumps", "over", "lazy", "dog", "vellum", "editor",
            "buffer", "caret", "glyph", "kerning", "ligature", "wrap", "layout", "index",
        ]
        var text = ""
        text.reserveCapacity(4_500_000)
        for _ in 0..<25_000 {
            for _ in 0..<(12 + random(28)) {
                text += words[random(words.count)]
                text += " "
            }
            text += "\n\n"
        }
        return text
    }()

    /// An editor in a window with a document-sized viewport, plus an offscreen
    /// context to paint into — the same shape as the `just bench` harness.
    ///
    /// The window supplies its default undo manager, with per-event grouping
    /// like the real app's. The fixture's `ExplicitUndoDelegate` would crash
    /// here: with `groupsByEvent = false`, a non-coalescable edit (Return)
    /// registers undo with no group open and `NSUndoManager` throws.
    @MainActor
    private final class Workbench {
        static let viewport = NSSize(width: 900, height: 700)

        let window: NSWindow
        let scroll: NSScrollView
        let editor: EditorView
        private let context: NSGraphicsContext

        init(text: String) {
            let frame = NSRect(origin: .zero, size: Self.viewport)
            window = NSWindow(
                contentRect: frame,
                styleMask: [.titled, .resizable],
                backing: .buffered,
                defer: false
            )
            scroll = NSScrollView(frame: frame)
            scroll.hasVerticalScroller = true
            editor = EditorView(frame: frame)
            scroll.documentView = editor
            window.contentView = scroll
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(Self.viewport.width),
                pixelsHigh: Int(Self.viewport.height),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )!
            context = NSGraphicsContext(bitmapImageRep: bitmap)!
            editor.loadText(text)
        }

        /// Paints the current viewport the same way AppKit would.
        func repaint() {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            editor.draw(editor.visibleRect)
            NSGraphicsContext.restoreGraphicsState()
        }

        func scrollTo(y: CGFloat) {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
        }

        /// Sends a key event through `keyDown`, the same path a real keystroke
        /// takes (binding lookup, then printable insertion).
        func type(_ character: String) {
            let event = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: character,
                charactersIgnoringModifiers: character,
                isARepeat: false,
                keyCode: 0
            )!
            editor.keyDown(with: event)
        }
    }

    /// A typing burst: keystroke → edit → relayout → repaint per character,
    /// mid-document, where every keystroke also shifts half the line index.
    @MainActor
    func testTypingProse() {
        let bench = Workbench(text: Self.corpus)
        bench.editor.setCaret(bench.editor.textLength / 2)
        let keys = "the quick brown fox jumps over the lazy dog\r".map(String.init)
        measure(metrics: [XCTCPUMetric()], options: options) {
            for key in keys {
                bench.type(key)
                bench.repaint()
            }
        }
    }

    /// A scrolling session: 60 wheel steps with a repaint each. The offset
    /// carries across iterations so every step lands on rows never laid out
    /// before, like a user scrolling through new content.
    @MainActor
    func testScrollingThroughDocument() {
        let bench = Workbench(text: Self.corpus)
        var y: CGFloat = 0
        measure(metrics: [XCTCPUMetric()], options: options) {
            for _ in 0..<60 {
                y += 150
                bench.scrollTo(y: y)
                bench.repaint()
            }
        }
    }

    /// Find-as-you-type: each character of the query rescans the whole
    /// document, then stepping through matches scrolls and repaints.
    @MainActor
    func testFindAsYouType() {
        let bench = Workbench(text: Self.corpus)
        measure(metrics: [XCTCPUMetric()], options: options) {
            for prefix in ["v", "ve", "vel", "vell", "vellu", "vellum"] {
                bench.editor.setSearch(query: prefix)
                bench.repaint()
            }
            for _ in 0..<5 {
                bench.editor.findNext()
                bench.repaint()
            }
            bench.editor.clearSearch()
            bench.repaint()
        }
    }

    /// Typing while a search with thousands of matches is live: the incremental
    /// match update per keystroke, plus repainting the highlights.
    @MainActor
    func testTypingWithActiveSearch() {
        let bench = Workbench(text: Self.corpus)
        bench.editor.setSearch(query: "vellum")
        bench.editor.setCaret(bench.editor.textLength / 2)
        let keys = "the quick brown fox jumps over the lazy dog\r".map(String.init)
        measure(metrics: [XCTCPUMetric()], options: options) {
            for key in keys {
                bench.type(key)
                bench.repaint()
            }
        }
    }
}

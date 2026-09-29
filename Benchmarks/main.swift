import AppKit
import CoreText

// Performance harness for the editor core. Compiled against the app's own
// sources by `just bench`, so it can never drift from what ships.
//
//   just bench                 default corpora, up to 100k lines
//   just bench --huge          adds a 1,000,000 line corpus
//   just bench --file <path>   benchmarks a real file instead
//
// Everything here should be flat in document size. A number that grows with the
// corpus is the bug this harness exists to catch.

// MARK: - Measurement

let viewportWidth: CGFloat = 900
let viewportHeight: CGFloat = 700

func milliseconds(_ seconds: Double) -> String {
    String(format: "%8.3f ms", seconds * 1000)
}

/// Runs `body` `iterations` times and reports the fastest.
@discardableResult
func measure(_ label: String, iterations: Int = 5, _ body: () -> Void) -> Double {
    var best = Double.greatestFiniteMagnitude
    for _ in 0..<iterations {
        autoreleasepool {
            let start = CFAbsoluteTimeGetCurrent()
            body()
            best = min(best, CFAbsoluteTimeGetCurrent() - start)
        }
    }
    report(label, milliseconds(best))
    return best
}

func report(_ label: String, _ value: String) {
    let padded = label.padding(toLength: max(label.count, 46), withPad: " ", startingAt: 0)
    print("  \(padded) \(value)")
    fflush(stdout)
}

func residentMegabytes() -> Double {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? Double(info.resident_size) / 1024 / 1024 : -1
}

// MARK: - Corpus

/// Deterministic, so runs are comparable across machines and commits. Mirrors
/// `SplitMix64` in vellumTests/TestSupport.swift, which this can't import.
struct SplitMix64 {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func int(_ upperBound: Int) -> Int { Int(next() % UInt64(upperBound)) }
}

let wordList = [
    "quick", "brown", "fox", "jumps", "over", "lazy", "dog", "vellum", "editor",
    "buffer", "caret", "glyph", "kerning", "ligature", "wrap", "layout", "index",
]

/// Short identifier-like lines. None of them wrap, so this is the shape that
/// stresses row count rather than wrapping.
func shortLineCorpus(lines: Int) -> String {
    var rng = SplitMix64(state: 0x1234_5678)
    var out = ""
    out.reserveCapacity(lines * 12)
    for _ in 0..<lines {
        let word = wordList[rng.int(wordList.count)]
        out += word
        out += String(rng.int(100_000))
        out += "\n"
    }
    return out
}

/// Long prose lines that soft-wrap several times each, which is what exercises
/// the visual/logical line mapping.
func wrappedLineCorpus(lines: Int) -> String {
    var rng = SplitMix64(state: 0x8765_4321)
    var out = ""
    out.reserveCapacity(lines * 200)
    for _ in 0..<lines {
        var line = ""
        for _ in 0..<(24 + rng.int(24)) {
            line += wordList[rng.int(wordList.count)]
            line += " "
        }
        out += line
        out += "\n"
    }
    return out
}

// MARK: - Harness

let application = NSApplication.shared
application.setActivationPolicy(.accessory)

let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: Int(viewportWidth),
    pixelsHigh: Int(viewportHeight),
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!
let offscreenContext = NSGraphicsContext(bitmapImageRep: bitmap)!

final class Harness {
    let window: NSWindow
    let scroll: NSScrollView
    let editor: EditorView

    init() {
        let frame = NSRect(x: 0, y: 0, width: viewportWidth, height: viewportHeight)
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
    }

    /// Paints the current viewport the same way AppKit would.
    func repaint() {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = offscreenContext
        editor.draw(editor.visibleRect)
        NSGraphicsContext.restoreGraphicsState()
    }

    func scrollTo(fraction: CGFloat) {
        let maxY = max(0, editor.frame.height - viewportHeight)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: maxY * fraction))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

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

func runSuite(name: String, text: String) {
    // UTF-16 units rather than Characters, which pay for grapheme breaking
    // across the whole corpus.
    let units = text.utf16
    let lineCount = units.reduce(into: 0) { count, unit in if unit == 0x0A { count += 1 } }
    print("\n=== \(name): \(lineCount) lines, \(units.count) UTF-16 units ===")

    let harness = Harness()
    let before = residentMegabytes()

    measure("open document", iterations: 1) {
        harness.editor.loadText(text)
        _ = harness.editor.intrinsicContentSize
    }
    report("resident memory added", String(format: "%.1f MB", residentMegabytes() - before))
    report("visual rows", "\(harness.editor.visualRowCount)")
    report("document height", String(format: "%.0f pt", harness.editor.frame.height))

    harness.scrollTo(fraction: 0.5)
    measure("repaint viewport") { harness.repaint() }

    harness.editor.setCaret(harness.editor.textLength / 2)
    measure("type a character (edit + repaint)") {
        harness.type("x")
        harness.repaint()
    }

    harness.editor.setCaret(harness.editor.textLength / 2)
    measure("press return (edit + repaint)", iterations: 3) {
        harness.type("\r")
        harness.repaint()
    }

    // Multiple cursors. A keystroke is allowed to cost more the more cursors
    // there are; what must not show up here is a cost that grows with the
    // document, which is what a rescan or a full relayout per cursor would look
    // like.
    harness.editor.setCaret(harness.editor.textLength / 2)
    measure("add 50 cursors", iterations: 3) {
        for _ in 0..<49 { harness.editor.execute(.addCursorBelow) }
        harness.editor.execute(.collapseCursors)
    }
    for _ in 0..<49 { harness.editor.execute(.addCursorBelow) }
    report("cursors", "\(harness.editor.cursorCount)")
    measure("type a character at 50 cursors (edit + repaint)") {
        harness.type("x")
        harness.repaint()
    }
    measure("arrow down with 50 cursors", iterations: 20) {
        harness.editor.execute(.moveDown(extending: false))
    }
    harness.editor.execute(.moveRight(extending: true))
    measure("repaint with 50 selections") { harness.repaint() }
    harness.editor.execute(.collapseCursors)

    measure("arrow down", iterations: 20) {
        harness.editor.execute(.moveDown(extending: false))
    }
    measure("page down", iterations: 20) {
        harness.editor.execute(.movePageDown(extending: false))
    }
    measure("jump to end of document", iterations: 10) {
        harness.editor.execute(.moveToDocumentEnd(extending: false))
    }

    // Line operations. Their cost should follow the lines touched, never the
    // lines in the document.
    harness.editor.setCaret(harness.editor.textLength / 2)
    for _ in 0..<49 { harness.editor.execute(.addCursorBelow) }
    measure("indent at 50 cursors (edit + repaint)") {
        harness.editor.execute(.indent)
        harness.repaint()
    }
    measure("outdent at 50 cursors (edit + repaint)") {
        harness.editor.execute(.outdent)
        harness.repaint()
    }
    measure("delete line at 50 cursors (edit + repaint)", iterations: 3) {
        harness.editor.execute(.deleteLine)
        harness.repaint()
    }
    harness.editor.execute(.collapseCursors)

    harness.editor.setCaret(harness.editor.textLength / 2)
    for _ in 0..<1000 { harness.editor.execute(.moveDown(extending: true)) }
    measure("indent 1,000 selected rows (edit + repaint)") {
        harness.editor.execute(.indent)
        harness.repaint()
    }
    measure("outdent 1,000 selected rows (edit + repaint)") {
        harness.editor.execute(.outdent)
        harness.repaint()
    }

    measure("select all", iterations: 10) { harness.editor.selectAll(nil) }
    measure("repaint with whole document selected") { harness.repaint() }
    harness.editor.setCaret(0)

    measure("search for a common letter", iterations: 1) {
        harness.editor.setSearch(query: "e")
    }
    report("matches", "\(harness.editor.searchMatches.count)")
    harness.scrollTo(fraction: 0.5)
    measure("repaint with matches highlighted") { harness.repaint() }
    harness.editor.setCaret(harness.editor.textLength / 2)
    measure("type a character while searching") {
        harness.type("x")
        harness.repaint()
    }
    harness.editor.clearSearch()

    harness.scrollTo(fraction: 1.0)
    measure("repaint at end of document") { harness.repaint() }

    measure("resize editor width (re-wrap)", iterations: 3) {
        harness.editor.setFrameSize(
            NSSize(width: viewportWidth - 120, height: harness.editor.frame.height)
        )
        harness.editor.setFrameSize(
            NSSize(width: viewportWidth, height: harness.editor.frame.height)
        )
    }
}

// MARK: - Entry point

func fail(_ message: String, status: Int32) -> Never {
    FileHandle.standardError.write("\(message)\n".data(using: .utf8)!)
    exit(status)
}

let arguments = Array(CommandLine.arguments.dropFirst())
var includeHuge = false
var explicitFile: String?

var index = 0
while index < arguments.count {
    switch arguments[index] {
    case "--huge":
        includeHuge = true
    case "--file":
        index += 1
        guard index < arguments.count else { fail("--file needs a path", status: 2) }
        explicitFile = arguments[index]
    default:
        fail("unknown argument: \(arguments[index])", status: 2)
    }
    index += 1
}

if let path = explicitFile {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
        fail("could not read \(path)", status: 1)
    }
    runSuite(name: (path as NSString).lastPathComponent, text: text)
} else {
    for lines in [10_000, 100_000] {
        runSuite(name: "short lines, no wrapping", text: shortLineCorpus(lines: lines))
    }
    for lines in [2_000, 20_000] {
        runSuite(name: "long lines, heavy wrapping", text: wrappedLineCorpus(lines: lines))
    }
    if includeHuge {
        runSuite(name: "short lines, no wrapping", text: shortLineCorpus(lines: 1_000_000))
        runSuite(name: "long lines, heavy wrapping", text: wrappedLineCorpus(lines: 200_000))
    }
}

import AppKit

/// A span of the text that the embedding app wants drawn or treated differently,
/// such as a link. Supplied through `EditorView.decorations`.
public struct TextDecoration: Hashable {
    /// UTF-16 offsets into the document. May cross lines.
    public var range: NSRange
    /// Painted over `theme.text`. Nil leaves the colour alone.
    public var color: NSColor?
    /// Shows a pointing hand while ⌘ is held over the span, as the hint that a
    /// ⌘-click there (`onDecorationClick`) does something.
    public var isClickable: Bool

    public init(range: NSRange, color: NSColor? = nil, isClickable: Bool = false) {
        self.range = range
        self.color = color
        self.isClickable = isClickable
    }

    /// Whether a caret at `offset` touches the span, counting both ends, so a
    /// click on either half of its first or last character is inside.
    func touches(_ offset: Int) -> Bool {
        range.location <= offset && offset <= range.end
    }
}

/// The decorations, sorted by where they start, so finding the ones on a line
/// costs a binary search and not a pass over all of them.
struct DecorationSet {
    /// Sorted by `range.location`. Spans starting at the same offset keep the
    /// host's order.
    private(set) var spans: [TextDecoration] = []
    /// No span is longer than this, so a span touching an offset starts at most
    /// this far before it. Only ever an upper bound: edits that shrink or drop
    /// the longest span leave it alone.
    private var maxLength = 0
    private(set) var hasClickable = false

    init(_ spans: [TextDecoration] = []) {
        self.spans = spans.enumerated()
            .sorted { ($0.element.range.location, $0.offset) < ($1.element.range.location, $1.offset) }
            .map(\.element)
        maxLength = spans.map(\.range.length).max() ?? 0
        hasClickable = spans.contains { $0.isClickable }
    }

    /// The spans that overlap or touch `range`, in order.
    func spans(touching range: NSRange) -> [TextDecoration] {
        let earliest = range.location - maxLength
        var lo = 0
        var hi = spans.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if spans[mid].range.location < earliest { lo = mid + 1 } else { hi = mid }
        }
        var end = lo
        while end < spans.count, spans[end].range.location <= range.end { end += 1 }
        return spans[lo..<end].filter { $0.range.end >= range.location }
    }

    /// Keeps the spans with their text across an edit that replaced `range` with
    /// `newLength` units. Spans after the edit move with their text, and spans
    /// the edit lands inside are dropped. Text inserted at a span's edge isn't
    /// part of it.
    mutating func applyEdit(_ range: NSRange, newLength: Int) {
        guard !spans.isEmpty else { return }
        let delta = newLength - range.length
        spans = spans.compactMap { span in
            if span.range.end <= range.location { return span }
            if span.range.location >= range.end {
                var moved = span
                moved.range.location += delta
                return moved
            }
            return nil
        }
        hasClickable = spans.contains { $0.isClickable }
    }
}

import AppKit

/// Whole lines of the text that the host draws with a view of its own, such as a
/// table. Supplied through `EditorView.embeds`.
///
/// `range` starts at the start of a line and ends just past a line terminator, or
/// at the end of the text. The editor doesn't draw or wrap those lines, and its
/// caret never stops inside them. `view` is placed over the lines, across the
/// editor's full width (insets included), one row per line.
///
/// `extraRows` makes the view taller than its lines, for content like an image
/// whose text is one line. The rows are added below the last line, and the text
/// after the embed moves down by as many.
public struct Embed {
    public var range: NSRange
    public var view: NSView
    public var extraRows: Int

    public init(range: NSRange, view: NSView, extraRows: Int = 0) {
        self.range = range
        self.view = view
        self.extraRows = max(0, extraRows)
    }
}

/// Which side of an embed the caret crosses into or out of it from.
public enum EmbedEdge: Sendable {
    case top
    case bottom
}

/// What an embed contributes to the layout.
struct EmbedShape: Hashable {
    let range: NSRange
    let extraRows: Int
}

/// The embeds, sorted by where they start, so the embed holding an offset is a
/// binary search away.
struct EmbedSet {
    /// Sorted by `range.location`, non-empty and pairwise disjoint.
    private(set) var all: [Embed] = []

    /// Sorts `embeds` and drops any that are empty, reach past `length`, or
    /// overlap one already kept.
    init(_ embeds: [Embed] = [], length: Int = .max) {
        var kept: [Embed] = []
        for embed in embeds.sorted(by: { $0.range.location < $1.range.location }) {
            let r = embed.range
            guard r.location >= 0, r.length > 0, r.end <= length else { continue }
            if let last = kept.last, last.range.end > r.location { continue }
            kept.append(embed)
        }
        all = kept
    }

    var isEmpty: Bool { all.isEmpty }
    var ranges: [NSRange] { all.map(\.range) }

    /// Same ranges and heights with the same views, in the same order.
    func isIdentical(to other: EmbedSet) -> Bool {
        all.count == other.all.count
            && zip(all, other.all).allSatisfy {
                $0.range == $1.range && $0.view === $1.view && $0.extraRows == $1.extraRows
            }
    }

    /// Each embed's range and extra rows, which is all the layout depends on.
    var shapes: [EmbedShape] { all.map { EmbedShape(range: $0.range, extraRows: $0.extraRows) } }

    /// The index of the embed whose range contains `offset`.
    func index(containing offset: Int) -> Int? {
        var lo = 0
        var hi = all.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if all[mid].range.end <= offset { lo = mid + 1 } else { hi = mid }
        }
        guard lo < all.count, all[lo].range.location <= offset else { return nil }
        return lo
    }

    /// The index of the first embed starting at or after `offset`.
    func firstIndex(startingAtOrAfter offset: Int) -> Int {
        var lo = 0
        var hi = all.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if all[mid].range.location < offset { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    func index(of view: NSView) -> Int? { all.firstIndex { $0.view === view } }

    /// Keeps the embeds with their text across an edit that replaced `range`
    /// with `newLength` units. Embeds after the edit move, an insertion at a
    /// embed's start moves it too, and embeds the edit reaches into are dropped.
    mutating func applyEdit(_ range: NSRange, newLength: Int) {
        guard !all.isEmpty else { return }
        let delta = newLength - range.length
        all = all.compactMap { embed in
            if embed.range.end <= range.location { return embed }
            if embed.range.location >= range.end {
                var moved = embed
                moved.range.location += delta
                return moved
            }
            return nil
        }
    }
}

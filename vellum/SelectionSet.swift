import Foundation

/// The editor's cursors: a primary plus any number of secondaries.
///
/// This is where the multi-cursor invariants live, the way `Selection` holds the
/// invariants of a single cursor. Whatever an operation produces — the same
/// cursors moved, a new cursor added, cursors that have run into each other —
/// goes back through `init`, which sorts by position and merges anything
/// overlapping or touching. Everything downstream relies on that order: batched
/// edits apply back to front so no offset is invalidated before it is used, and
/// the paint path binary-searches for the cursors on a row.
struct SelectionSet: Equatable {

    /// Sorted by position, pairwise disjoint, never empty.
    private(set) var all: [Selection]

    /// Which of `all` is the primary: the cursor Escape collapses to, the one
    /// that owns the scroll position, and the one the single-cursor accessors
    /// report. Adding cursors never moves it, so the cursor the user started
    /// from is the one that survives.
    private(set) var primaryIndex: Int

    init(_ selection: Selection) {
        all = [selection]
        primaryIndex = 0
    }

    init(_ selections: [Selection], primary: Int = 0) {
        // A document always has a cursor. An empty set would be a bug upstream,
        // and losing the user's document over it would be a worse one.
        guard !selections.isEmpty else {
            all = [.zero]
            primaryIndex = 0
            return
        }
        (all, primaryIndex) = Self.normalized(selections, primary: primary)
    }

    // MARK: - Reading

    var primary: Selection { all[primaryIndex] }
    var count: Int { all.count }
    var isMultiple: Bool { all.count > 1 }

    /// True when any cursor has a non-empty selection.
    var hasRange: Bool { all.contains { !$0.isCaret } }

    var ranges: [NSRange] { all.map(\.range) }

    // MARK: - Deriving

    /// Runs `transform` on every cursor and re-establishes the invariants. This
    /// is how every movement command is expressed.
    func mapped(_ transform: (Selection) -> Selection) -> SelectionSet {
        SelectionSet(all.map(transform), primary: primaryIndex)
    }

    /// Adds cursors. Any that land on an existing one merge into it, so adding a
    /// cursor where there already is one is a no-op rather than a duplicate.
    func adding(_ selections: [Selection]) -> SelectionSet {
        guard !selections.isEmpty else { return self }
        return SelectionSet(all + selections, primary: primaryIndex)
    }

    func collapsedToPrimary() -> SelectionSet {
        isMultiple ? SelectionSet(primary) : self
    }

    func clamped(to length: Int) -> SelectionSet {
        SelectionSet(all.map { $0.clamped(to: length) }, primary: primaryIndex)
    }

    /// Cursors that could touch `span`, as a range of indices into `all`.
    ///
    /// The list is sorted, so this is a binary search rather than a filter —
    /// the difference between painting a screenful and walking every cursor in
    /// the document.
    func indices(intersecting span: NSRange) -> Range<Int> {
        let lo = span.location
        let hi = span.location + span.length
        var a = 0
        var b = all.count
        while a < b {
            let mid = (a + b) / 2
            if all[mid].high < lo { a = mid + 1 } else { b = mid }
        }
        var end = a
        while end < all.count && all[end].low <= hi { end += 1 }
        return a..<end
    }

    // MARK: - Invariants

    /// Sorts by position and merges cursors that overlap or touch.
    ///
    /// A merged cursor spans the whole group and keeps the direction, affinity
    /// and remembered column of the primary if the group contains it, and of its
    /// leftmost member otherwise.
    private static func normalized(
        _ input: [Selection],
        primary: Int
    ) -> ([Selection], Int) {
        if input.count == 1 { return (input, 0) }
        let primary = max(0, min(input.count - 1, primary))

        var order = Array(input.indices)
        order.sort { a, b in
            let x = input[a]
            let y = input[b]
            if x.low != y.low { return x.low < y.low }
            if x.high != y.high { return x.high < y.high }
            return a < b
        }

        var result: [Selection] = []
        result.reserveCapacity(order.count)
        var primaryOut = 0
        var i = 0
        while i < order.count {
            let low = input[order[i]].low
            var high = input[order[i]].high
            var representative = input[order[i]]
            var groupHasPrimary = order[i] == primary
            var j = i + 1
            while j < order.count && input[order[j]].low <= high {
                if order[j] == primary {
                    representative = input[order[j]]
                    groupHasPrimary = true
                }
                high = max(high, input[order[j]].high)
                j += 1
            }
            var merged = representative
            if representative.anchor > representative.head {
                merged.anchor = high
                merged.head = low
            } else {
                merged.anchor = low
                merged.head = high
            }
            if groupHasPrimary { primaryOut = result.count }
            result.append(merged)
            i = j
        }
        return (result, primaryOut)
    }
}

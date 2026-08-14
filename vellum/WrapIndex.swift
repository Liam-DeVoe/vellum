import Foundation

/// Maps between logical lines (separated by newlines in the text) and visual
/// lines (rows on screen). They differ only where soft wrap splits one logical
/// line across several rows.
///
/// Both directions of the mapping are needed constantly — drawing turns a row
/// number into text, and the caret turns an offset into a row — so both are
/// kept to O(log n) with a Fenwick tree over the per-line segment counts.
///
/// The tree is only built when something actually wraps. A document whose lines
/// all fit is the overwhelmingly common case and gets an identity mapping with
/// no bookkeeping at all.
final class WrapIndex {

    /// Number of visual rows each logical line occupies. Always at least 1.
    private var counts: [Int32]

    /// Segment starts for wrapped lines, as offsets relative to the start of the
    /// logical line and excluding the implicit 0. Sparse: unwrapped lines are
    /// absent. Relative rather than absolute so an edit elsewhere in the
    /// document doesn't invalidate them.
    private var breaks: [Int: [Int]] = [:]

    private var wrappedLineCount = 0
    private var tree: [Int] = []
    private var treeIsStale = true

    /// True when every logical line occupies exactly one row, so visual and
    /// logical indices are interchangeable.
    var isIdentity: Bool { wrappedLineCount == 0 }

    init(lineCount: Int) {
        counts = [Int32](repeating: 1, count: max(1, lineCount))
    }

    var lineCount: Int { counts.count }

    var totalVisualLines: Int {
        if isIdentity { return counts.count }
        ensureTree()
        return prefixSum(counts.count)
    }

    // MARK: - Per-line segments

    func segmentCount(ofLine line: Int) -> Int { Int(counts[line]) }

    /// Segment starts for `line`, relative to the line's own start. Always
    /// begins with 0.
    func segmentStarts(ofLine line: Int) -> [Int] {
        guard counts[line] > 1, let extra = breaks[line] else { return [0] }
        return [0] + extra
    }

    /// Records how `line` wraps. `relativeStarts` excludes the implicit leading 0.
    func setSegments(ofLine line: Int, relativeStarts: [Int]) {
        let newCount = Int32(relativeStarts.count + 1)
        let oldCount = counts[line]
        guard newCount != oldCount || (newCount > 1 && breaks[line] != relativeStarts) else {
            return
        }

        if oldCount > 1 && newCount == 1 { wrappedLineCount -= 1 }
        if oldCount == 1 && newCount > 1 { wrappedLineCount += 1 }

        counts[line] = newCount
        if newCount > 1 { breaks[line] = relativeStarts } else { breaks.removeValue(forKey: line) }

        if newCount != oldCount && !treeIsStale && !tree.isEmpty {
            treeAdd(line, Int(newCount - oldCount))
        }
    }

    // MARK: - Structural edits

    /// Keeps the index parallel with the storage's line array after an edit
    /// replaced `removing` lines at `first` with `inserting` fresh ones.
    ///
    /// The caller must re-measure the inserted lines immediately afterwards.
    /// Until it does they are recorded as unwrapped, which is why an edit that
    /// leaves the line count alone can skip this entirely — the re-measure
    /// updates those lines and the tree incrementally, and typing a character
    /// stays O(log n) even in a wrapped document.
    func spliceLines(at first: Int, removing: Int, inserting: Int) {
        guard removing != inserting else { return }

        for line in first..<(first + removing) where counts[line] != 1 {
            wrappedLineCount -= 1
            breaks.removeValue(forKey: line)
        }
        counts.replaceSubrange(
            first..<(first + removing),
            with: [Int32](repeating: 1, count: inserting)
        )

        // Line numbers past the splice shifted, so their break lists have to move
        // with them. Rare enough (it needs both a wrapped document and a change
        // in line count) that rebuilding the sparse map is fine.
        let shift = inserting - removing
        if shift != 0 && !breaks.isEmpty {
            var moved: [Int: [Int]] = [:]
            moved.reserveCapacity(breaks.count)
            for (line, value) in breaks {
                moved[line >= first ? line + shift : line] = value
            }
            breaks = moved
        }
        treeIsStale = true
    }

    /// Drops all wrap information, e.g. after a width or font change.
    func resetAllUnwrapped(lineCount: Int) {
        counts = [Int32](repeating: 1, count: max(1, lineCount))
        breaks.removeAll(keepingCapacity: true)
        wrappedLineCount = 0
        treeIsStale = true
    }

    // MARK: - Mapping

    /// Visual row on which logical `line` begins.
    func firstVisualLine(ofLine line: Int) -> Int {
        if isIdentity { return line }
        ensureTree()
        return prefixSum(line)
    }

    /// The logical line and segment shown on visual row `visual`.
    func locate(visual: Int) -> (line: Int, segment: Int) {
        if isIdentity {
            let line = max(0, min(counts.count - 1, visual))
            return (line, 0)
        }
        ensureTree()
        let total = prefixSum(counts.count)
        let target = max(0, min(total - 1, visual))
        var pos = 0
        var remaining = target
        var step = 1
        while step << 1 <= counts.count { step <<= 1 }
        while step > 0 {
            let next = pos + step
            if next <= counts.count && tree[next] <= remaining {
                pos = next
                remaining -= tree[next]
            }
            step >>= 1
        }
        let line = max(0, min(counts.count - 1, pos))
        return (line, remaining)
    }

    // MARK: - Fenwick tree

    private func ensureTree() {
        guard treeIsStale else { return }
        var t = [Int](repeating: 0, count: counts.count + 1)
        for i in 0..<counts.count { t[i + 1] = Int(counts[i]) }
        if !counts.isEmpty {
            for i in 1...counts.count {
                let parent = i + (i & -i)
                if parent <= counts.count { t[parent] += t[i] }
            }
        }
        tree = t
        treeIsStale = false
    }

    /// Sum of `counts[0..<count]`.
    private func prefixSum(_ count: Int) -> Int {
        var sum = 0
        var i = count
        while i > 0 {
            sum += tree[i]
            i -= i & -i
        }
        return sum
    }

    private func treeAdd(_ line: Int, _ delta: Int) {
        var i = line + 1
        while i <= counts.count {
            tree[i] += delta
            i += i & -i
        }
    }
}

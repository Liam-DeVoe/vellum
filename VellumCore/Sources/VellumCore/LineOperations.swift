import Foundation

/// What a line command does: the edits, and where the cursors go once they
/// have been applied.
struct LineEditPlan {
    let edits: [Edit]
    /// In the coordinates the document has after `edits`.
    let selections: SelectionSet
}

/// Plans the commands that work on whole logical lines: indent, outdent and
/// delete line. Planning only reads the document; `EditorView` applies the
/// result as one undo step.
///
/// Each run of consecutive touched lines becomes a single edit rather than one
/// edit per line. That keeps indenting a large selection proportional to the
/// selection instead of to the selection times the document. Cursors far apart
/// produce separate runs rather than one edit spanning everything between them.
struct LineOperations {
    let storage: TextStorage
    let selections: SelectionSet

    // MARK: - Indent / outdent

    /// Adds a tab to the start of every logical line a cursor touches,
    /// including a bare caret's own line.
    func indent() -> LineEditPlan {
        var lineStarts: [Int] = []
        var edits: [Edit] = []
        for run in Self.runs(of: touchedLines()) {
            var rewritten = ""
            for line in run {
                let r = storage.lineRange(line)
                lineStarts.append(r.location)
                rewritten += "\t"
                rewritten += storage.substring(r)
            }
            edits.append(Edit(range: span(ofLines: run), replacement: rewritten))
        }

        // A caret at column 0 rides the tab inserted in front of it. A selection
        // instead keeps its start, so the new indentation ends up inside the
        // selection and repeated indents stay reversible.
        let caretRidesIndent = !selections.hasRange
        return plan(edits) { position in
            // One tab went in at each line start before `position`.
            let tabsBefore = Self.count(
                lineStarts,
                below: caretRidesIndent ? position + 1 : position
            )
            return position + tabsBefore
        }
    }

    /// Removes one level of indentation — a tab, or up to four spaces — from
    /// every logical line a cursor touches. Nil when no such line is indented.
    func outdent() -> LineEditPlan? {
        // Sorted by start, one per line that loses indentation.
        var removalStarts: [Int] = []
        var removalLengths: [Int] = []
        var edits: [Edit] = []
        for run in Self.runs(of: touchedLines()) {
            let drops = run.map { leadingIndentLength(ofLine: $0) }
            guard drops.contains(where: { $0 > 0 }) else { continue }
            var rewritten = ""
            for (line, drop) in zip(run, drops) {
                let r = storage.lineRange(line)
                if drop > 0 {
                    removalStarts.append(r.location)
                    removalLengths.append(drop)
                }
                rewritten += storage.substring(
                    NSRange(location: r.location + drop, length: r.length - drop)
                )
            }
            edits.append(Edit(range: span(ofLines: run), replacement: rewritten))
        }
        guard !edits.isEmpty else { return nil }

        // Removals sit one per line, so every removal before the last one
        // starting below `position` lies wholly below it. Only that last one
        // can be partial, when `position` is inside the indentation it removes.
        var removedBefore = [0]
        for length in removalLengths { removedBefore.append(removedBefore.last! + length) }
        return plan(edits) { position in
            let k = Self.count(removalStarts, below: position)
            guard k > 0 else { return position }
            let partial = min(removalLengths[k - 1], position - removalStarts[k - 1])
            return max(0, position - removedBefore[k - 1] - partial)
        }
    }

    /// Length of the indentation `outdent` strips from `line`.
    private func leadingIndentLength(ofLine line: Int) -> Int {
        let r = storage.lineRange(line)
        guard r.length > 0 else { return 0 }
        switch storage.character(at: r.location) {
        case 0x09:
            return 1
        case 0x20:
            var length = 1
            while length < 4 && length < r.length
                && storage.character(at: r.location + length) == 0x20
            {
                length += 1
            }
            return length
        default:
            return 0
        }
    }

    /// Maps every cursor through edits that only insert or remove indentation.
    private func plan(_ edits: [Edit], mapPosition: (Int) -> Int) -> LineEditPlan {
        let newLength = edits.reduce(storage.length) {
            $0 + $1.replacement.utf16.count - $1.range.length
        }
        let mapped = selections.mapped { cursor in
            var out = cursor
            out.anchor = max(0, min(newLength, mapPosition(cursor.anchor)))
            out.head = max(0, min(newLength, mapPosition(cursor.head)))
            out.affinity = .downstream
            out.preferredX = nil
            return out
        }
        return LineEditPlan(edits: edits, selections: mapped)
    }

    // MARK: - Delete line

    /// ⌘D. Deletes every logical line a cursor touches, terminator included.
    /// TextEdit has no such command, so this follows VSCode: a run that reaches
    /// the last line takes the terminator above it too, so the document does
    /// not end up with a blank line it never had, and each cursor becomes a
    /// caret on the line that slid into the gap (the line above, for a run at
    /// the end), keeping its column where it fits. Nil when there is nothing to
    /// delete, which only happens in an empty document.
    func deleteLines() -> LineEditPlan? {
        let lineCount = storage.lineCount
        var edits: [Edit] = []
        // Where each deleted run's cursors end up, in post-edit coordinates.
        struct Landing {
            let lines: Range<Int>
            let start: Int
            let contentLength: Int
        }
        var landings: [Landing] = []
        var deletedSoFar = 0
        for run in Self.runs(of: touchedLines(countingLineStartedAtHigh: false)) {
            var range = span(ofLines: run)
            var start = 0
            var contentLength = 0
            if run.upperBound < lineCount {
                start = range.location - deletedSoFar
                contentLength = storage.contentRange(ofLine: run.upperBound).length
            } else if run.lowerBound > 0 {
                let above = run.lowerBound - 1
                let terminator = storage.terminatorLength(ofLine: above)
                range = NSRange(
                    location: range.location - terminator,
                    length: range.length + terminator
                )
                start = storage.lineStarts[above] - deletedSoFar
                contentLength = storage.contentRange(ofLine: above).length
            }
            landings.append(Landing(lines: run, start: start, contentLength: contentLength))
            deletedSoFar += range.length
            edits.append(Edit(range: range, replacement: ""))
        }
        guard deletedSoFar > 0 else { return nil }

        // Cursors are sorted and never overlap, so the lines their `low` ends
        // sit on are sorted too, and one pass over the runs finds each cursor's
        // landing. The column comes from the head, which for a selection ending
        // at a line start is column zero of the line that slides into the gap.
        var carets: [Selection] = []
        var landing = 0
        for cursor in selections.all {
            let lowLine = storage.lineIndex(containing: cursor.low)
            while !landings[landing].lines.contains(lowLine) { landing += 1 }
            let column =
                cursor.head - storage.lineStarts[storage.lineIndex(containing: cursor.head)]
            let target = landings[landing].start + min(column, landings[landing].contentLength)
            carets.append(.caret(at: target))
        }
        return LineEditPlan(
            edits: edits,
            selections: SelectionSet(carets, primary: selections.primaryIndex)
        )
    }

    /// The text of every logical line a cursor touches, each ending in a line
    /// break, including a last line that has none in the document. It's what a
    /// cut with nothing selected puts on the clipboard, so pasting it gives
    /// whole lines back.
    func touchedLinesText() -> String {
        guard storage.length > 0 else { return "" }
        return Self.runs(of: touchedLines()).map { run in
            let text = storage.substring(span(ofLines: run))
            return text.hasSuffix("\n") || text.hasSuffix("\r") ? text : text + "\n"
        }.joined()
    }

    // MARK: - Lines and runs

    /// Every logical line any cursor touches, sorted, each listed once. Cursors
    /// are already sorted and disjoint, so this is a single pass.
    ///
    /// A selection that ends exactly at a line start (shift-down selects whole
    /// lines that way) counts that line only when `countingLineStartedAtHigh`.
    func touchedLines(countingLineStartedAtHigh: Bool = true) -> [Int] {
        var lines: [Int] = []
        for cursor in selections.all {
            let first = storage.lineIndex(containing: cursor.low)
            var last = storage.lineIndex(containing: cursor.high)
            if !countingLineStartedAtHigh && last > first && storage.lineStarts[last] == cursor.high
            {
                last -= 1
            }
            for line in first...last where lines.last != line { lines.append(line) }
        }
        return lines
    }

    /// Splits sorted line numbers into runs of consecutive lines.
    static func runs(of lines: [Int]) -> [Range<Int>] {
        var runs: [Range<Int>] = []
        var i = 0
        while i < lines.count {
            var j = i + 1
            while j < lines.count && lines[j] == lines[j - 1] + 1 { j += 1 }
            runs.append(lines[i]..<(lines[j - 1] + 1))
            i = j
        }
        return runs
    }

    /// The text of `lines`, terminators included.
    private func span(ofLines lines: Range<Int>) -> NSRange {
        let start = storage.lineStarts[lines.lowerBound]
        let end = storage.lineRange(lines.upperBound - 1).end
        return NSRange(location: start, length: end - start)
    }

    /// How many of `sorted` are less than `value`.
    private static func count(_ sorted: [Int], below value: Int) -> Int {
        var lo = 0
        var hi = sorted.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if sorted[mid] < value { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}

import Foundation

/// Caret affinity at a soft-wrap boundary. The same UTF-16 offset can sit at the
/// end of one visual line and the start of the next; affinity says which.
enum Affinity {
    case upstream  // visually at the end of the previous line
    case downstream  // visually at the start of the next line (default)
}

private let wordCharSet = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_"))

private func isWordChar(_ c: unichar) -> Bool {
    guard let scalar = Unicode.Scalar(c) else { return false }
    return wordCharSet.contains(scalar)
}

private func isWhitespace(_ c: unichar) -> Bool {
    guard let scalar = Unicode.Scalar(c) else { return false }
    return CharacterSet.whitespacesAndNewlines.contains(scalar)
}

/// The three kinds of character word-wise editing tells apart.
enum CharClass {
    case word  // alphanumeric or _
    case whitespace
    case separator  // punctuation, and anything else that isn't the other two
}

private func charClass(_ c: unichar) -> CharClass {
    if isWordChar(c) { return .word }
    if isWhitespace(c) { return .whitespace }
    return .separator
}

// MARK: - Words as VSCode sees them

/// ⌥←/→ and ⌥⌫/⌥⌦ follow VSCode rather than TextEdit, and this is VSCode's
/// notion of a word: a maximal run of word characters, or a maximal run of
/// separators, on one line. Whitespace belongs to no word. TextEdit instead
/// skips separators as if they were whitespace, so in `[False, ...|` it jumps
/// or deletes all the way back to the `[`, where VSCode stops after the comma.
private struct WordRun {
    var start: Int
    var end: Int
    var cls: CharClass
    /// Class of the character just past the run, on the side the scan came
    /// from: the left neighbor for a backward scan, the right neighbor for a
    /// forward one. `.whitespace` at the edge of the line.
    var beyond: CharClass

    /// A single separator glued to a word on its far side, like the dot in
    /// `foo.bar`. Movement steps over these; deletion does not.
    var isLoneSeparatorNextToWord: Bool {
        cls == .separator && end - start == 1 && beyond == .word
    }
}

/// The nearest word ending at or before `index` on the line, or nil if only
/// whitespace lies between `index` and the line start. The run is extended in
/// both directions, so if `index` is inside a word the run reaches past it.
private func previousWordRun(
    in text: TextStorage,
    before index: Int,
    lineStart: Int,
    contentEnd: Int
) -> WordRun? {
    var i = min(index, contentEnd)
    while i > lineStart && isWhitespace(text.character(at: i - 1)) { i -= 1 }
    guard i > lineStart else { return nil }
    let cls = charClass(text.character(at: i - 1))
    var start = i
    while start > lineStart && charClass(text.character(at: start - 1)) == cls { start -= 1 }
    var end = i
    while end < contentEnd && charClass(text.character(at: end)) == cls { end += 1 }
    let beyond = start > lineStart ? charClass(text.character(at: start - 1)) : .whitespace
    return WordRun(start: start, end: end, cls: cls, beyond: beyond)
}

/// The nearest word starting at or after `index` on the line, or nil if only
/// whitespace lies between `index` and the end of the line's text. As with
/// `previousWordRun`, the run may reach back before `index`.
private func nextWordRun(
    in text: TextStorage,
    from index: Int,
    lineStart: Int,
    contentEnd: Int
) -> WordRun? {
    var i = max(index, lineStart)
    while i < contentEnd && isWhitespace(text.character(at: i)) { i += 1 }
    guard i < contentEnd else { return nil }
    let cls = charClass(text.character(at: i))
    var start = i
    while start > lineStart && charClass(text.character(at: start - 1)) == cls { start -= 1 }
    var end = i
    while end < contentEnd && charClass(text.character(at: end)) == cls { end += 1 }
    let beyond = end < contentEnd ? charClass(text.character(at: end)) : .whitespace
    return WordRun(start: start, end: end, cls: cls, beyond: beyond)
}

/// End of a logical line's text, with its terminator excluded.
private func lineContentEnd(in text: TextStorage, line: Int) -> Int {
    let range = text.lineRange(line)
    var end = range.location + range.length
    if end > range.location && text.character(at: end - 1) == 0x0A { end -= 1 }
    if end > range.location && text.character(at: end - 1) == 0x0D { end -= 1 }
    return end
}

// MARK: - Movement and deletion

/// Where ⌥→ (direction +1) or ⌥← (direction -1) puts a caret at `index`.
/// VSCode's `cursorWordEndRight` and `cursorWordLeft`.
///
/// ⌥← lands at the start of the previous word and ⌥→ at the end of the next
/// one, with words as `WordRun` defines them. So ⌥← from `[False, ...|` stops
/// at `[False, |...`, and ⌥⌫ from the same spot deletes exactly what that
/// jump crosses. A caret already at the line edge first steps onto the
/// neighboring line and scans from there: ⌥← at column 0 lands on the previous
/// line's last word start, not merely at its end.
///
/// Movement and deletion part ways in two places, both VSCode's choices:
///
/// - A lone separator glued to a word is stepped over, so ⌥← from `foo.|bar`
///   lands at `|foo.bar` where ⌥⌫ takes only the dot. VSCode drops that rule
///   for ⌥← when several cursors are active, so they all stop at the same kind
///   of place; `multicursor` carries that.
/// - Movement never stops inside whitespace. ⌥← from `foo    |` lands at
///   `|foo`, while ⌥⌫ clears just the spaces (see `deleteWordRange`).
func wordBoundary(in text: TextStorage, from index: Int, direction: Int, multicursor: Bool = false)
    -> Int
{
    var caret = max(0, min(text.length, index))
    var line = text.lineIndex(containing: caret)

    if direction < 0 {
        if caret == text.lineRange(line).location {
            guard line > 0 else { return caret }
            line -= 1
            caret = lineContentEnd(in: text, line: line)
        }
        let lineStart = text.lineRange(line).location
        let contentEnd = lineContentEnd(in: text, line: line)
        var run = previousWordRun(
            in: text,
            before: caret,
            lineStart: lineStart,
            contentEnd: contentEnd
        )
        if !multicursor, let r = run, r.isLoneSeparatorNextToWord {
            run = previousWordRun(
                in: text,
                before: r.start,
                lineStart: lineStart,
                contentEnd: contentEnd
            )
        }
        return run?.start ?? lineStart
    }

    if caret >= lineContentEnd(in: text, line: line) {
        guard line + 1 < text.lineCount else { return caret }
        line += 1
        caret = text.lineRange(line).location
    }
    let lineStart = text.lineRange(line).location
    let contentEnd = lineContentEnd(in: text, line: line)
    var run = nextWordRun(in: text, from: caret, lineStart: lineStart, contentEnd: contentEnd)
    if let r = run, r.isLoneSeparatorNextToWord {
        run = nextWordRun(in: text, from: r.end, lineStart: lineStart, contentEnd: contentEnd)
    }
    return run?.end ?? contentEnd
}

/// What ⌥⌫ (direction -1) or ⌥⌦ (direction +1) removes at `index`. VSCode's
/// `deleteWordLeft` and `deleteWordRight`.
///
/// Mostly the span `wordBoundary` would jump, with two differences:
///
/// - A run of two or more whitespace characters is deleted by itself, which is
///   what makes ⌥⌫ at the head of an indented line clear the indent instead of
///   the line above it. A single space still goes with the word beside it.
/// - The scan never crosses a line start, so ⌥⌫ at column 0 joins the two lines
///   and stops there. ⌥⌦ at the end of a line is the one place a delete spans a
///   terminator: it takes the terminator plus the next line's indent, which is
///   the asymmetry VSCode has.
func deleteWordRange(in text: TextStorage, from index: Int, direction: Int) -> NSRange {
    let n = text.length
    let caret = max(0, min(n, index))
    let line = text.lineIndex(containing: caret)
    let lineStart = text.lineRange(line).location
    let contentEnd = lineContentEnd(in: text, line: line)

    if direction < 0 {
        guard caret > lineStart else {
            // Column 0: take just the terminator above, joining the two lines.
            guard caret > 0 else { return NSRange(location: caret, length: 0) }
            var start = caret - 1
            if text.character(at: start) == 0x0A, start > 0, text.character(at: start - 1) == 0x0D {
                start -= 1
            }
            return NSRange(location: start, length: caret - start)
        }
        var start = min(caret, contentEnd)
        while start > lineStart && isWhitespace(text.character(at: start - 1)) { start -= 1 }
        if caret - start < 2 {
            start =
                previousWordRun(
                    in: text,
                    before: caret,
                    lineStart: lineStart,
                    contentEnd: contentEnd
                )?.start
                ?? lineStart
        }
        return NSRange(location: start, length: caret - start)
    }

    guard caret < contentEnd else {
        // End of line: the terminator, plus whatever indents the line below.
        guard caret < n else { return NSRange(location: caret, length: 0) }
        var end = caret
        if text.character(at: end) == 0x0D {
            end += 1
            if end < n && text.character(at: end) == 0x0A { end += 1 }
        } else {
            end += 1
        }
        let stop = lineContentEnd(in: text, line: text.lineIndex(containing: end))
        while end < stop && isWhitespace(text.character(at: end)) { end += 1 }
        return NSRange(location: caret, length: end - caret)
    }

    var end = caret
    while end < contentEnd && isWhitespace(text.character(at: end)) { end += 1 }
    if end - caret < 2 {
        end =
            nextWordRun(in: text, from: caret, lineStart: lineStart, contentEnd: contentEnd)?.end
            ?? contentEnd
    }
    return NSRange(location: caret, length: end - caret)
}

// MARK: - Double-click

/// Range of the word at or adjacent to `index`. Used for double-click selection.
/// Falls back to the run of non-whitespace non-word characters (e.g. a string of
/// punctuation) or a single character when `index` doesn't sit near a word.
func wordRange(in text: TextStorage, at index: Int) -> NSRange {
    let n = text.length
    guard n > 0 else { return NSRange(location: 0, length: 0) }
    let i = max(0, min(n, index))

    func classAt(_ off: Int) -> CharClass? {
        guard off >= 0, off < n else { return nil }
        return charClass(text.character(at: off))
    }

    // Pick a class that's "at" this index: prefer the char to the right of the
    // caret; if that's out of range, fall back to the char on the left.
    guard let cls = classAt(i) ?? classAt(i - 1) else { return NSRange(location: i, length: 0) }

    var start = i
    while start > 0 && classAt(start - 1) == cls { start -= 1 }
    var end = i
    while end < n && classAt(end) == cls { end += 1 }
    return NSRange(location: start, length: end - start)
}

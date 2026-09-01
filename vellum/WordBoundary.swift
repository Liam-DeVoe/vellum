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

/// Where the caret should land when the user presses Option+→ (direction=+1) or
/// Option+← (direction=-1) at `index`. Mac semantics: skip any leading non-word
/// characters in the direction of motion, then jump over the run of word
/// characters.
func wordBoundary(in text: TextStorage, from index: Int, direction: Int) -> Int {
    let n = text.length
    if direction > 0 {
        var i = index
        while i < n && !isWordChar(text.character(at: i)) { i += 1 }
        while i < n && isWordChar(text.character(at: i)) { i += 1 }
        return i
    } else {
        var i = index
        while i > 0 && !isWordChar(text.character(at: i - 1)) { i -= 1 }
        while i > 0 && isWordChar(text.character(at: i - 1)) { i -= 1 }
        return i
    }
}

/// What Option+Delete removes at `index`, for direction -1 (⌥⌫) and +1 (⌥⌦).
///
/// Deletion follows VSCode, not TextEdit, and so differs from `wordBoundary`
/// in three ways:
///
/// - A run of separators is a word of its own. In `[False, ...|`, ⌥⌫ takes the
///   `...` and stops; TextEdit takes everything back to the `[`.
/// - A run of two or more whitespace characters is deleted by itself. That is
///   what makes ⌥⌫ at the head of an indented line clear the indent instead of
///   the line above it. A single space still goes with the word before it.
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
        if caret - start >= 2 { return NSRange(location: start, length: caret - start) }
        if start > lineStart {
            let cls = charClass(text.character(at: start - 1))
            while start > lineStart, charClass(text.character(at: start - 1)) == cls {
                start -= 1
            }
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
    if end - caret >= 2 { return NSRange(location: caret, length: end - caret) }
    if end < contentEnd {
        let cls = charClass(text.character(at: end))
        while end < contentEnd && charClass(text.character(at: end)) == cls { end += 1 }
    }
    return NSRange(location: caret, length: end - caret)
}

/// End of a logical line's text, with its terminator excluded.
private func lineContentEnd(in text: TextStorage, line: Int) -> Int {
    let range = text.lineRange(line)
    var end = range.location + range.length
    if end > range.location && text.character(at: end - 1) == 0x0A { end -= 1 }
    if end > range.location && text.character(at: end - 1) == 0x0D { end -= 1 }
    return end
}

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

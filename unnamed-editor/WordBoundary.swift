import Foundation

/// Caret affinity at a soft-wrap boundary. The same UTF-16 offset can sit at the
/// end of one visual line and the start of the next; affinity says which.
enum Affinity {
    case upstream  // visually at the end of the previous line
    case downstream  // visually at the start of the next line (default)
}

private let wordCharSet: CharacterSet = CharacterSet.alphanumerics.union(
    CharacterSet(charactersIn: "_")
)

private func isWordChar(_ c: unichar) -> Bool {
    guard let scalar = Unicode.Scalar(c) else { return false }
    return wordCharSet.contains(scalar)
}

/// Where the caret should land when the user presses Option+→ (direction=+1) or
/// Option+← (direction=-1) at `index`. Mac semantics: skip any leading non-word
/// characters in the direction of motion, then jump over the run of word
/// characters.
func wordBoundary(in text: NSString, from index: Int, direction: Int) -> Int {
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

/// Range of the word at or adjacent to `index`. Used for double-click selection.
/// Falls back to the run of non-whitespace non-word characters (e.g. a string of
/// punctuation) or a single character when `index` doesn't sit near a word.
func wordRange(in text: NSString, at index: Int) -> NSRange {
    let n = text.length
    guard n > 0 else { return NSRange(location: 0, length: 0) }
    let i = max(0, min(n, index))

    func charClass(_ off: Int) -> Int {
        // 0 = out of range, 1 = word char, 2 = whitespace, 3 = other (punctuation)
        guard off >= 0, off < n else { return 0 }
        let c = text.character(at: off)
        if isWordChar(c) { return 1 }
        if let s = Unicode.Scalar(c), CharacterSet.whitespacesAndNewlines.contains(s) { return 2 }
        return 3
    }

    // Pick a class that's "at" this index: prefer the char to the right of the
    // caret; if that's out of range, fall back to the char on the left.
    let cls = charClass(i) != 0 ? charClass(i) : charClass(i - 1)
    if cls == 0 { return NSRange(location: i, length: 0) }

    var start = i
    while start > 0 && charClass(start - 1) == cls { start -= 1 }
    var end = i
    while end < n && charClass(end) == cls { end += 1 }
    return NSRange(location: start, length: end - start)
}

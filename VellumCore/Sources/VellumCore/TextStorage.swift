import Foundation

/// The document's text, held as a flat UTF-16 buffer alongside an index of where
/// every logical line starts.
///
/// Two reasons this isn't a `String`:
///
/// 1. Every offset in the editor is a UTF-16 index, but Swift strings are UTF-8
///    internally. Bridging with `text as NSString` and reading `character(at:)`
///    has to convert between the two, and that conversion is linear in the
///    document as soon as the text contains a single non-ASCII character. An
///    array subscript is a constant-time load either way.
/// 2. Finding the line containing an offset should be a binary search, not a
///    scan, which means line starts have to be kept up to date as the text
///    changes rather than recomputed on demand.
///
/// A line "start" is an offset just past a terminator, so `lineStarts` always
/// begins with 0. A document ending in a terminator gets a final zero-length
/// line, which is what lets the caret sit on the empty row below the last row
/// of text.
final class TextStorage {

    private(set) var units: [UInt16] = []
    private(set) var lineStarts: [Int] = [0]
    private var nonASCIIUnits = 0

    var length: Int { units.count }
    var lineCount: Int { lineStarts.count }

    /// Whether every unit is plain ASCII. O(1) — the count is maintained by the
    /// same passes that already touch the edited text. Search-query refinement
    /// checks this: case-insensitive matching folds one-to-one over ASCII, but
    /// not in general ("ss" matches "ß"), and refinement is only sound when it
    /// does.
    var isASCIIOnly: Bool { nonASCIIUnits == 0 }

    init(_ string: String = "") { replaceAll(with: string) }

    // MARK: - Reading

    @inline(__always) func character(at index: Int) -> UInt16 { units[index] }

    /// Whole-document string. Linear, so this is for saving and clipboard work,
    /// not for anything on an editing or drawing path.
    var string: String { String(decoding: units, as: UTF16.self) }

    /// Runs `body` with an `NSString` view over the buffer, for Foundation APIs
    /// like substring search. No copy is made, so the view must not escape.
    func withNSString<R>(_ body: (NSString) -> R) -> R {
        units.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress, !buf.isEmpty else { return body("" as NSString) }
            let cf = CFStringCreateWithCharactersNoCopy(nil, base, buf.count, kCFAllocatorNull)!
            return body(cf as NSString)
        }
    }

    /// True when the document holds nothing but spaces, tabs and line
    /// terminators. Scans the whole buffer, so it belongs at moments like closing
    /// a window, never on an editing or drawing path.
    var isWhitespaceOnly: Bool {
        units.allSatisfy { $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }
    }

    func substring(_ range: NSRange) -> String {
        let lo = max(0, min(units.count, range.location))
        let hi = max(lo, min(units.count, range.end))
        return String(decoding: units[lo..<hi], as: UTF16.self)
    }

    /// Range of logical line `index`, including its terminator if it has one.
    func lineRange(_ index: Int) -> NSRange {
        let start = lineStarts[index]
        let end = index + 1 < lineStarts.count ? lineStarts[index + 1] : units.count
        return NSRange(location: start, length: end - start)
    }

    /// Length of the terminator ending logical line `index`: 2 for CRLF, 1 for a
    /// lone LF or CR, and 0 for the last line, which never has one.
    func terminatorLength(ofLine index: Int) -> Int {
        terminatorLength(ofLineRange: lineRange(index))
    }

    /// Range of logical line `index` without its terminator.
    func contentRange(ofLine index: Int) -> NSRange {
        let range = lineRange(index)
        return NSRange(
            location: range.location,
            length: range.length - terminatorLength(ofLineRange: range)
        )
    }

    private func terminatorLength(ofLineRange range: NSRange) -> Int {
        guard range.length > 0 else { return 0 }
        switch units[range.end - 1] {
        case 0x0A: return range.length > 1 && units[range.end - 2] == 0x0D ? 2 : 1
        case 0x0D: return 1
        default: return 0
        }
    }

    /// Start of the character before `offset`, which must be positive. Steps back
    /// two units when the unit before `offset` is a low surrogate, without
    /// checking that a high surrogate precedes it.
    func index(before offset: Int) -> Int {
        let previous = offset - 1
        return previous > 0 && UTF16.isTrailSurrogate(units[previous]) ? previous - 1 : previous
    }

    /// End of the character starting at `offset`, which must be less than
    /// `length`. Steps forward two units when the unit at `offset` is a high
    /// surrogate, without checking that a low surrogate follows.
    func index(after offset: Int) -> Int {
        offset + 1 < units.count && UTF16.isLeadSurrogate(units[offset]) ? offset + 2 : offset + 1
    }

    /// Logical line containing `offset`. An offset sitting exactly on a line
    /// start belongs to the line it starts, and `length` belongs to the last line.
    func lineIndex(containing offset: Int) -> Int {
        let target = max(0, min(units.count, offset))
        var lo = 0
        var hi = lineStarts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lineStarts[mid] <= target { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    // MARK: - Writing

    /// Replaces `range` with `replacement` and repairs the line index.
    /// Returns the range of logical lines whose content changed, so callers can
    /// invalidate exactly that much of their own derived state.
    @discardableResult
    func replace(_ range: NSRange, with replacement: [UInt16]) -> ReplaceResult {
        let oldEnd = range.end
        let delta = replacement.count - range.length

        // Rescan a window of one whole line either side of the edit. The margin
        // matters because a terminator can be created or destroyed across the
        // seam: inserting "\n" directly after an existing "\r" turns two line
        // breaks into the single break "\r\n".
        let firstTouched = lineIndex(containing: range.location)
        let lastTouched = lineIndex(containing: oldEnd)
        let windowFirstLine = max(0, firstTouched - 1)
        let windowLastLine = min(lineCount - 1, lastTouched + 1)

        let windowStart = lineStarts[windowFirstLine]
        let oldWindowEnd =
            windowLastLine + 1 < lineStarts.count ? lineStarts[windowLastLine + 1] : units.count

        units.withUnsafeBufferPointer { buf in
            for k in range.location..<oldEnd where buf[k] >= 0x80 { nonASCIIUnits -= 1 }
        }
        for unit in replacement where unit >= 0x80 { nonASCIIUnits += 1 }

        units.replaceSubrange(range.location..<oldEnd, with: replacement)

        let newWindowEnd = oldWindowEnd + delta
        let reachesDocumentEnd = windowLastLine + 1 >= lineStarts.count

        var rescanned: [Int] = []
        var i = windowStart
        while i < newWindowEnd {
            let c = units[i]
            i += 1
            if c == 0x0A {
                if i < newWindowEnd || reachesDocumentEnd { rescanned.append(i) }
            } else if c == 0x0D {
                if i < units.count && units[i] == 0x0A { i += 1 }
                if i < newWindowEnd || reachesDocumentEnd { rescanned.append(i) }
            }
        }

        // Everything past the window keeps its relative position.
        if delta != 0 {
            lineStarts.withUnsafeMutableBufferPointer { buf in
                for k in (windowLastLine + 1)..<buf.count { buf[k] += delta }
            }
        }
        lineStarts.replaceSubrange((windowFirstLine + 1)..<(windowLastLine + 1), with: rescanned)

        return ReplaceResult(
            firstLine: windowFirstLine,
            oldLineCount: windowLastLine - windowFirstLine + 1,
            newLineCount: rescanned.count + 1,
            offsetDelta: delta
        )
    }

    func replace(_ range: NSRange, with replacement: String) -> ReplaceResult {
        replace(range, with: Array(replacement.utf16))
    }

    func replaceAll(with string: String) {
        units = Array(string.utf16)
        rebuildLineIndex()
    }

    /// Describes which logical lines an edit rewrote. `oldLineCount` lines
    /// starting at `firstLine` became `newLineCount` lines, and every offset
    /// after them moved by `offsetDelta`.
    struct ReplaceResult {
        let firstLine: Int
        let oldLineCount: Int
        let newLineCount: Int
        let offsetDelta: Int

        var lineCountChanged: Bool { oldLineCount != newLineCount }
    }

    private func rebuildLineIndex() {
        var starts: [Int] = [0]
        starts.reserveCapacity(units.count / 32 + 16)
        var nonASCII = 0
        units.withUnsafeBufferPointer { buf in
            var i = 0
            while i < buf.count {
                let c = buf[i]
                i += 1
                if c >= 0x80 {
                    nonASCII += 1
                } else if c == 0x0A {
                    starts.append(i)
                } else if c == 0x0D {
                    if i < buf.count && buf[i] == 0x0A { i += 1 }
                    starts.append(i)
                }
            }
        }
        lineStarts = starts
        nonASCIIUnits = nonASCII
    }
}

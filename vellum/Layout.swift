import AppKit
import CoreText

/// One visual line in the laid-out document.
/// Coordinates are in the editor view's flipped space (y grows downward).
struct LayoutLine {
    let line: CTLine
    /// UTF-16 range of source text this line covers. For a hard-wrapped line,
    /// `range.length` includes the trailing newline character.
    let range: NSRange
    /// True when this line was broken by width rather than a hard newline, so
    /// the offset at its end is a soft-wrap boundary: the same offset is also
    /// the start of the next line, and only affinity distinguishes the two.
    let endsInSoftWrap: Bool
    let baselineY: CGFloat
    let ascent: CGFloat
    let descent: CGFloat
    let leading: CGFloat

    var topY: CGFloat { baselineY - ascent }
    var bottomY: CGFloat { baselineY + descent + leading }
    var height: CGFloat { ascent + descent + leading }
}

struct TextLayout {
    let lines: [LayoutLine]
    let totalHeight: CGFloat
    let lineHeight: CGFloat

    /// Index of the line that visually contains `charIndex`. At a soft-wrap
    /// boundary the same character index lives at both `end-of-K` and
    /// `start-of-K+1`; `affinity` resolves the ambiguity.
    func lineIndex(forCharIndex charIndex: Int, affinity: Affinity = .downstream) -> Int {
        for (i, line) in lines.enumerated() {
            let end = line.range.location + line.range.length
            if charIndex < end {
                // Upstream affinity at a soft-wrap boundary: the previous line
                // soft-wrapped at exactly this position, so the caret should
                // render at its end rather than at our start. At a hard line
                // start (or anywhere else unambiguous) affinity is ignored.
                if affinity == .upstream, i > 0, charIndex == line.range.location,
                    lines[i - 1].endsInSoftWrap
                {
                    return i - 1
                }
                return i
            }
            if i == lines.count - 1 && charIndex == end { return i }
        }
        return max(0, lines.count - 1)
    }

    func lineIndex(forY y: CGFloat) -> Int {
        guard let first = lines.first else { return 0 }
        if y < first.topY { return 0 }
        for (i, line) in lines.enumerated() { if y < line.bottomY { return i } }
        return max(0, lines.count - 1)
    }
}

/// Lay out `text` for the given width using Core Text. Uses uniform line height
/// derived from the font (works well for monospace; revisit if we ever support
/// mixed-size runs).
func layoutText(
    _ text: String,
    font: NSFont,
    width: CGFloat,
    topInset: CGFloat,
    bottomInset: CGFloat,
    tabWidthInSpaces: Int = 4
) -> TextLayout {
    // Core Text's default tab stops sit at 28pt — ~3.33 character widths in a
    // 14pt monospace font, which is neither a whole number of characters nor
    // what most editors do. Replace them with a single repeating tab interval
    // sized to `tabWidthInSpaces` space advances so a tab is exactly N columns.
    let spaceWidth = (" " as NSString).size(withAttributes: [.font: font]).width
    let paragraph = NSMutableParagraphStyle()
    paragraph.tabStops = []
    paragraph.defaultTabInterval = CGFloat(max(1, tabWidthInSpaces)) * spaceWidth
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font, .foregroundColor: NSColor.textColor, .paragraphStyle: paragraph,
    ]
    let attributed = NSAttributedString(string: text, attributes: attrs)
    let ns = text as NSString
    let length = ns.length

    let ascent = font.ascender
    let descent = -font.descender
    let leading = font.leading
    let lineHeight = ascent + descent + leading
    let firstBaseline = topInset + ascent

    var lines: [LayoutLine] = []

    func appendLine(_ ctLine: CTLine, range: NSRange, endsInSoftWrap: Bool = false) {
        let baselineY = firstBaseline + CGFloat(lines.count) * lineHeight
        lines.append(
            LayoutLine(
                line: ctLine,
                range: range,
                endsInSoftWrap: endsInSoftWrap,
                baselineY: baselineY,
                ascent: ascent,
                descent: descent,
                leading: leading
            )
        )
    }

    if length == 0 {
        let empty = CTLineCreateWithAttributedString(attributed)
        appendLine(empty, range: NSRange(location: 0, length: 0))
        return TextLayout(
            lines: lines,
            totalHeight: topInset + lineHeight + bottomInset,
            lineHeight: lineHeight
        )
    }

    let typesetter = CTTypesetterCreateWithAttributedString(attributed)
    var start = 0
    while start < length {
        let count = CTTypesetterSuggestLineBreak(typesetter, start, Double(width))
        // SuggestLineBreak always advances at least one character.
        guard count > 0 else { break }
        let ctLine = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
        let last = ns.character(at: start + count - 1)
        let endsInHardBreak = last == 0x0A || last == 0x0D
        appendLine(
            ctLine,
            range: NSRange(location: start, length: count),
            endsInSoftWrap: start + count < length && !endsInHardBreak
        )
        start += count
    }

    // If the document ends with a hard newline, the caret at end-of-doc lives
    // on a fresh empty line below the last laid-out one.
    let lastChar = ns.character(at: length - 1)
    if lastChar == 0x0A || lastChar == 0x0D {
        let empty = CTLineCreateWithAttributedString(
            NSAttributedString(string: "", attributes: attrs)
        )
        appendLine(empty, range: NSRange(location: length, length: 0))
    }

    let totalHeight = topInset + CGFloat(lines.count) * lineHeight + bottomInset
    return TextLayout(lines: lines, totalHeight: totalHeight, lineHeight: lineHeight)
}

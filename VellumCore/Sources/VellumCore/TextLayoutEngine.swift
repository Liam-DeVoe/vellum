import AppKit
import CoreText

/// One row of text on screen.
///
/// `range` covers the terminator on a logical line's last segment, matching how
/// selection fills to the end of a line. `contentRange` is the part that
/// actually has glyphs, and is what the row's `CTLine` is built from.
struct VisualLine {
    let visualIndex: Int
    let logicalLine: Int
    let segment: Int
    let range: NSRange
    let contentRange: NSRange
    let endsInSoftWrap: Bool
    let topY: CGFloat
    let baselineY: CGFloat
    let height: CGFloat

    var contentEnd: Int { contentRange.end }

    /// Affinity for a caret at `offset` on this row. The end of a row that
    /// soft-wraps is the same offset as the start of the next row, and only
    /// upstream keeps the caret here.
    func affinity(at offset: Int) -> Affinity {
        endsInSoftWrap && offset == contentEnd ? .upstream : .downstream
    }
}

/// Turns the document into rows on demand.
///
/// The whole point is that nothing here is proportional to document size on a
/// per-frame or per-keystroke basis. Wrap positions are held for every logical
/// line, but computing them normally costs a scan rather than a typesetting
/// pass, and `CTLine` objects — by far the expensive part — are built only for
/// rows someone actually asks about, then cached.
final class TextLayoutEngine {

    let storage: TextStorage
    private let wrap: WrapIndex

    var font: NSFont {
        didSet {
            guard font != oldValue else { return }
            refreshFontMetrics()
            remeasureAll()
        }
    }

    var tabWidthInSpaces: Int {
        didSet {
            guard tabWidthInSpaces != oldValue else { return }
            refreshFontMetrics()
            remeasureAll()
        }
    }

    /// Width available for text. Lines longer than this soft-wrap.
    var wrapWidth: CGFloat {
        didSet {
            guard wrapWidth != oldValue else { return }
            remeasureAll()
        }
    }

    var topInset: CGFloat
    var bottomInset: CGFloat

    /// Points added to every row's height, half above the text and half below.
    /// Rows stay uniform, so geometry is still division rather than a search.
    var extraLineSpacing: CGFloat = 0 {
        didSet {
            guard extraLineSpacing != oldValue else { return }
            refreshFontMetrics()
        }
    }

    /// Colour the rows are drawn in. Changing it rebuilds only the cached rows;
    /// wrapping doesn't depend on colour.
    var textColor: NSColor = .textColor {
        didSet {
            refreshFontMetrics()
            ctLineCache.removeAll(keepingCapacity: true)
            memoTypesetterLine = -1
            memoTypesetter = nil
        }
    }

    /// Styled spans of the document. Decorations don't affect wrapping, so
    /// setting them rebuilds only the cached rows of lines whose spans changed.
    /// Edits move them through `applyEdit(_:replacing:)`, not this setter.
    var decorations: DecorationSet {
        get { decorationStore }
        set {
            let changed = Set(decorationStore.spans).symmetricDifference(newValue.spans)
            decorationStore = newValue
            for span in changed { invalidateRows(touching: span.range) }
        }
    }

    /// Where `decorations` lives. `applyEdit` mutates this directly: a mutating
    /// call through `decorations` would run its setter, which looks up rows
    /// while the storage has the edit and the wrap table doesn't yet, and with
    /// more lines than the wrap table knows the row range comes out inverted.
    private var decorationStore = DecorationSet()

    /// Lines the host draws itself. Their lines never soft-wrap, so an embed's
    /// rows are its lines plus its `extraRows`, which are recorded as empty wrap
    /// segments after its last line: every row stays the same height, and the
    /// rows below move down through the wrap table like any other wrap. Edits
    /// move embeds through `applyEdit(_:replacing:)`.
    var embeds: EmbedSet {
        get { embedStore }
        set {
            let changed = Set(embedStore.shapes).symmetricDifference(newValue.shapes)
            embedStore = newValue
            guard !changed.isEmpty else { return }
            for shape in changed { remeasureLines(touching: shape.range) }
            invalidateCTLineCache()
        }
    }

    /// The rows embed `index` covers, extra rows included.
    func rows(ofEmbed index: Int) -> Range<Int> {
        let range = embedStore.all[index].range
        let firstLine = storage.lineIndex(containing: range.location)
        let lastLine = storage.lineIndex(containing: max(range.location, range.end - 1))
        let first = wrap.firstVisualLine(ofLine: firstLine)
        let end = wrap.firstVisualLine(ofLine: lastLine) + wrap.segmentCount(ofLine: lastLine)
        return first..<max(first, end)
    }

    /// The extra rows `line` carries: those of the embed it is the last line of.
    private func extraRows(afterLine line: Int) -> Int {
        guard !embedStore.isEmpty,
            let i = embedStore.index(containing: storage.lineStarts[line])
        else { return 0 }
        let embed = embedStore.all[i]
        guard embed.extraRows > 0,
            storage.lineIndex(containing: max(embed.range.location, embed.range.end - 1)) == line
        else { return 0 }
        return embed.extraRows
    }

    /// Where `embeds` lives, for the same reason as `decorationStore`.
    private var embedStore = EmbedSet()

    /// Whether `line` starts inside an embed.
    func isEmbedLine(_ line: Int) -> Bool {
        !embedStore.isEmpty && embedStore.index(containing: storage.lineStarts[line]) != nil
    }

    private func remeasureLines(touching range: NSRange) {
        let length = storage.length
        let first = storage.lineIndex(containing: min(range.location, length))
        let last = storage.lineIndex(containing: min(max(range.location, range.end - 1), length))
        for line in first...max(first, last) { measure(line: line) }
    }

    /// Drops the cached rows of every line `range` touches.
    private func invalidateRows(touching range: NSRange) {
        let first = storage.lineIndex(containing: min(range.location, storage.length))
        let last = storage.lineIndex(containing: min(range.end, storage.length))
        let firstVisual = wrap.firstVisualLine(ofLine: first)
        let endVisual =
            last + 1 < storage.lineCount
            ? wrap.firstVisualLine(ofLine: last + 1) : wrap.totalVisualLines
        for v in firstVisual..<endVisual { ctLineCache.removeValue(forKey: v) }
        if (first...last).contains(memoTypesetterLine) {
            memoTypesetterLine = -1
            memoTypesetter = nil
        }
    }

    private(set) var lineHeight: CGFloat = 0
    private var ascent: CGFloat = 0

    private var attributes: [NSAttributedString.Key: Any] = [:]

    /// Exact per-character advance, when the font is fixed-pitch and every
    /// printable ASCII glyph really is the same width. Lets an all-ASCII line's
    /// width be a multiplication instead of a typesetting pass.
    private var uniformASCIIAdvance: CGFloat?
    /// Upper bound on the advance of any single UTF-16 unit, used to prove a
    /// line fits without measuring it.
    private var maxAdvance: CGFloat = 0

    private var ctLineCache: [Int: CTLine] = [:]
    /// Wrapped lines need a typesetter shared across their segments. Rows are
    /// drawn in order, so remembering just the last one is enough.
    private var memoTypesetterLine: Int = -1
    private var memoTypesetter: CTTypesetter?

    init(
        storage: TextStorage,
        font: NSFont,
        wrapWidth: CGFloat,
        tabWidthInSpaces: Int = 4,
        topInset: CGFloat = 0,
        bottomInset: CGFloat = 0
    ) {
        self.storage = storage
        self.font = font
        self.wrapWidth = wrapWidth
        self.tabWidthInSpaces = tabWidthInSpaces
        self.topInset = topInset
        self.bottomInset = bottomInset
        self.wrap = WrapIndex(lineCount: storage.lineCount)
        refreshFontMetrics()
        remeasureAll()
    }

    // MARK: - Document geometry

    var visualLineCount: Int { wrap.totalVisualLines }

    var totalHeight: CGFloat {
        topInset + CGFloat(visualLineCount) * lineHeight + bottomInset
    }

    /// Rows intersecting `rect`. Constant time — uniform line height means this
    /// is division, not a search.
    func visualRange(intersecting rect: CGRect) -> Range<Int> {
        let count = visualLineCount
        guard count > 0, lineHeight > 0 else { return 0..<0 }
        let first = Int(floor((rect.minY - topInset) / lineHeight))
        let last = Int(ceil((rect.maxY - topInset) / lineHeight))
        let lo = max(0, min(count, first))
        let hi = max(lo, min(count, last + 1))
        return lo..<hi
    }

    func visualIndex(forY y: CGFloat) -> Int {
        let count = visualLineCount
        guard count > 0, lineHeight > 0 else { return 0 }
        let raw = Int(floor((y - topInset) / lineHeight))
        return max(0, min(count - 1, raw))
    }

    // MARK: - Row lookup

    func visualLine(at index: Int) -> VisualLine {
        let count = max(1, visualLineCount)
        let v = max(0, min(count - 1, index))
        let (line, segment) = wrap.locate(visual: v)
        let lineRange = storage.lineRange(line)
        let content = storage.contentRange(ofLine: line)
        let starts = wrap.segmentStarts(ofLine: line)
        let segmentCount = starts.count

        let relStart = starts[segment]
        let isLastSegment = segment == segmentCount - 1
        let relContentEnd = isLastSegment ? content.length : starts[segment + 1]
        let relRangeEnd = isLastSegment ? lineRange.length : starts[segment + 1]

        let top = topInset + CGFloat(v) * lineHeight
        return VisualLine(
            visualIndex: v,
            logicalLine: line,
            segment: segment,
            range: NSRange(
                location: lineRange.location + relStart,
                length: max(0, relRangeEnd - relStart)
            ),
            contentRange: NSRange(
                location: lineRange.location + relStart,
                length: max(0, relContentEnd - relStart)
            ),
            endsInSoftWrap: !isLastSegment,
            topY: top,
            baselineY: top + ascent,
            height: lineHeight
        )
    }

    /// Row showing `charIndex`. At a soft-wrap boundary one offset sits at both
    /// the end of a row and the start of the next, and `affinity` picks.
    func visualIndex(forCharIndex charIndex: Int, affinity: Affinity = .downstream) -> Int {
        let clamped = max(0, min(storage.length, charIndex))
        let line = storage.lineIndex(containing: clamped)
        let relative = clamped - storage.lineStarts[line]
        let starts = wrap.segmentStarts(ofLine: line)

        var segment = starts.count - 1
        while segment > 0 && starts[segment] > relative { segment -= 1 }
        if affinity == .upstream && segment > 0 && starts[segment] == relative { segment -= 1 }

        return wrap.firstVisualLine(ofLine: line) + segment
    }

    /// True when `offset` is the start of a row that continues the row above it,
    /// rather than the start of a fresh logical line.
    func isSoftWrapBoundary(_ offset: Int) -> Bool {
        let clamped = max(0, min(storage.length, offset))
        let line = storage.lineIndex(containing: clamped)
        guard wrap.segmentCount(ofLine: line) > 1 else { return false }
        let relative = clamped - storage.lineStarts[line]
        guard relative > 0 else { return false }
        return wrap.segmentStarts(ofLine: line).contains(relative)
    }

    // MARK: - Text geometry within a row

    /// String indices inside the returned `CTLine` are relative to the start of
    /// the row's **logical line**, not the row: wrapped rows are cut from a
    /// typesetter over the whole line, which keeps line-relative indices.
    /// Convert to and from document offsets via `storage.lineStarts[row.logicalLine]`.
    func ctLine(at visualIndex: Int) -> CTLine {
        if let cached = ctLineCache[visualIndex] { return cached }
        let row = visualLine(at: visualIndex)
        let built = buildCTLine(for: row)
        // Scrolling a long way would otherwise let this grow without bound.
        if ctLineCache.count > 512 { ctLineCache.removeAll(keepingCapacity: true) }
        ctLineCache[visualIndex] = built
        return built
    }

    /// Horizontal offset of `charIndex` within its row, in row-local coordinates.
    /// Offsets outside the row clamp to its ends, and the result never leaves the
    /// text container — see `containerX`.
    func xOffset(ofCharIndex charIndex: Int, inRow row: VisualLine) -> CGFloat {
        let lineStart = storage.lineStarts[row.logicalLine]
        let clamped = max(row.contentRange.location, min(row.contentEnd, charIndex))
        return containerX(
            CTLineGetOffsetForStringIndex(
                ctLine(at: row.visualIndex),
                clamped - lineStart,
                nil
            )
        )
    }

    /// Row-local x of a caret at `charIndex`. An upstream caret at the end of the
    /// row sits after the row's full width rather than at the offset's own x.
    func caretX(ofCharIndex charIndex: Int, affinity: Affinity, inRow row: VisualLine) -> CGFloat {
        if affinity == .upstream && charIndex == row.contentEnd { return width(ofRow: row) }
        return xOffset(ofCharIndex: charIndex, inRow: row)
    }

    /// Width of the glyphs on a row, as far as the container is concerned — see
    /// `containerX`.
    func width(ofRow row: VisualLine) -> CGFloat {
        containerX(CGFloat(CTLineGetTypographicBounds(ctLine(at: row.visualIndex), nil, nil, nil)))
    }

    /// Holds a row-local x inside the text container.
    ///
    /// A row's glyphs can run well past `wrapWidth`. A break goes after the last
    /// space in reach, and whitespace beyond that hangs instead of opening a row
    /// of its own, so a row of trailing spaces can be several times the width of
    /// the container. Nothing scrolls horizontally, so an x past the margin is an
    /// x the view never paints. Collapsing the overhang onto the margin matches
    /// TextEdit, where the hanging run shares one caret position and the arrow
    /// keys still walk it one offset at a time.
    private func containerX(_ x: CGFloat) -> CGFloat { min(x, wrapWidth) }

    /// Character offset nearest `x` on a row, clamped to the row's own range.
    func charIndex(atX x: CGFloat, inRow row: VisualLine) -> Int {
        let lineStart = storage.lineStarts[row.logicalLine]
        let raw = CTLineGetStringIndexForPosition(
            ctLine(at: row.visualIndex),
            CGPoint(x: x, y: 0)
        )
        if raw == kCFNotFound { return row.contentEnd }
        return max(row.contentRange.location, min(row.contentEnd, lineStart + raw))
    }

    // MARK: - Change notification

    /// Re-derives layout for just the lines an edit touched. `range` is what the
    /// edit replaced, in the text before it, which moves the decorations along.
    func applyEdit(_ result: TextStorage.ReplaceResult, replacing range: NSRange) {
        // Before measuring: measuring memoizes a typesetter that rows reuse.
        let newLength = range.length + result.offsetDelta
        decorationStore.applyEdit(range, newLength: newLength)
        // An embed the edit reaches into is dropped, and its extra rows go with
        // it. Its last line can lie past the lines the edit touched.
        let orphanedRowsEnd = embedStore.all
            .filter { $0.extraRows > 0 && $0.range.end > range.location && $0.range.location < range.end }
            .map { max(range.location + newLength, $0.range.end + result.offsetDelta) }
            .max()
        embedStore.applyEdit(range, newLength: newLength)
        let rowsBefore = wrap.totalVisualLines
        let firstVisual = wrap.firstVisualLine(ofLine: result.firstLine)
        wrap.spliceLines(
            at: result.firstLine,
            removing: result.oldLineCount,
            inserting: result.newLineCount
        )
        for line in result.firstLine..<(result.firstLine + result.newLineCount) {
            measure(line: line)
        }
        if let orphanedRowsEnd {
            measure(line: storage.lineIndex(containing: min(storage.length, max(0, orphanedRowsEnd - 1))))
        }

        // When the edit kept the total row count, every row outside the edited
        // lines kept both its visual index and its text, so only the edited
        // lines' rows need their CTLines dropped. Dropping the whole cache here
        // made rebuilding the viewport's rows the dominant cost of a keystroke.
        let rowsAfter = wrap.totalVisualLines
        guard rowsAfter == rowsBefore else {
            invalidateCTLineCache()
            return
        }
        let firstUntouchedLine = result.firstLine + result.newLineCount
        let endVisual =
            firstUntouchedLine < storage.lineCount
            ? wrap.firstVisualLine(ofLine: firstUntouchedLine) : rowsAfter
        for v in firstVisual..<endVisual { ctLineCache.removeValue(forKey: v) }
        // The memoized typesetter indexes a logical line: stale if that line was
        // edited, and stale by renumbering if the edit changed the line count.
        if memoTypesetterLine >= result.firstLine {
            memoTypesetterLine = -1
            memoTypesetter = nil
        }
    }

    /// Full reset, for a newly loaded document.
    func reloaded() {
        remeasureAll()
    }

    private func invalidateCTLineCache() {
        ctLineCache.removeAll(keepingCapacity: true)
        memoTypesetterLine = -1
        memoTypesetter = nil
    }

    // MARK: - Wrap measurement

    private func remeasureAll() {
        wrap.resetAllUnwrapped(lineCount: storage.lineCount)
        invalidateCTLineCache()
        guard wrapWidth > 0 else { return }
        for line in 0..<storage.lineCount { measure(line: line) }
    }

    private func measure(line: Int) {
        guard wrapWidth > 0 else { return }
        let content = storage.contentRange(ofLine: line)
        if isEmbedLine(line) {
            // Extra rows start where the line's text ends, so the line's own row
            // keeps all of its text and offsets in it still map to that row.
            wrap.setSegments(
                ofLine: line,
                relativeStarts: [Int](repeating: content.length, count: extraRows(afterLine: line))
            )
            return
        }
        guard content.length > 0 else {
            wrap.setSegments(ofLine: line, relativeStarts: [])
            return
        }
        if let advance = uniformASCIIAdvance, isPlainASCII(content) {
            if CGFloat(content.length) * advance <= wrapWidth {
                wrap.setSegments(ofLine: line, relativeStarts: [])
            } else {
                wrap.setSegments(
                    ofLine: line,
                    relativeStarts: arithmeticBreaks(content, advance: advance)
                )
            }
            return
        }
        if CGFloat(content.length) * maxAdvance <= wrapWidth {
            wrap.setSegments(ofLine: line, relativeStarts: [])
            return
        }
        wrap.setSegments(ofLine: line, relativeStarts: typesetBreaks(content))
    }

    /// Wrap positions for a fixed-pitch line of plain ASCII, worked out by
    /// arithmetic instead of typesetting.
    ///
    /// Every glyph on such a line is the same width, so the column a row can
    /// reach is a division. Breaks go after the last space or hyphen within
    /// reach and mid-word when there isn't one, and trailing spaces hang past
    /// the margin rather than opening the next row. Typesetting each line
    /// instead costs around 40µs, which is the difference between opening a
    /// large wrapped document instantly and waiting most of a second for it.
    private func arithmeticBreaks(_ content: NSRange, advance: CGFloat) -> [Int] {
        // The epsilon keeps a width that is an exact multiple of the advance
        // from landing just under the integer and wrapping a column early.
        let columns = max(1, Int(wrapWidth / advance + 1e-9))
        guard content.length > columns else { return [] }

        var starts: [Int] = []
        storage.units.withUnsafeBufferPointer { buf in
            let base = content.location
            let end = content.end
            var rowStart = base
            while end - rowStart > columns {
                let limit = rowStart + columns
                var chosen = -1
                var i = limit
                while i > rowStart {
                    let c = buf[i - 1]
                    if c == 0x20 || c == 0x2D {
                        chosen = i
                        break
                    }
                    i -= 1
                }
                if chosen < 0 { chosen = limit }
                while chosen < end && buf[chosen] == 0x20 { chosen += 1 }
                if chosen >= end { break }
                starts.append(chosen - base)
                rowStart = chosen
            }
        }
        return starts
    }

    /// Wrap positions from CoreText, for lines that can't be ruled out cheaply.
    private func typesetBreaks(_ content: NSRange) -> [Int] {
        let text = storage.substring(content)
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        let length = (text as NSString).length
        var starts: [Int] = []
        var position = 0
        while position < length {
            let count = CTTypesetterSuggestLineBreak(typesetter, position, Double(wrapWidth))
            guard count > 0 else { break }
            position += count
            if position < length { starts.append(position) }
        }
        return starts
    }

    private func isPlainASCII(_ range: NSRange) -> Bool {
        var simple = true
        storage.units.withUnsafeBufferPointer { buf in
            var i = range.location
            let end = range.end
            while i < end {
                let c = buf[i]
                // Tabs advance to a stop rather than by a fixed amount, so they
                // don't get the multiplication shortcut.
                if c < 0x20 || c > 0x7E {
                    simple = false
                    return
                }
                i += 1
            }
        }
        return simple
    }

    // MARK: - CTLine construction

    private func buildCTLine(for row: VisualLine) -> CTLine {
        let lineStart = storage.lineStarts[row.logicalLine]
        if wrap.segmentCount(ofLine: row.logicalLine) == 1 {
            let text = storage.substring(row.contentRange)
            return CTLineCreateWithAttributedString(decorated(text, at: row.contentRange.location))
        }
        let typesetter = typesetter(forLogicalLine: row.logicalLine)
        return CTTypesetterCreateLine(
            typesetter,
            CFRange(
                location: row.contentRange.location - lineStart,
                length: row.contentRange.length
            )
        )
    }

    private func typesetter(forLogicalLine line: Int) -> CTTypesetter {
        if memoTypesetterLine == line, let existing = memoTypesetter { return existing }
        let content = storage.contentRange(ofLine: line)
        let text = storage.substring(content)
        let created = CTTypesetterCreateWithAttributedString(decorated(text, at: content.location))
        memoTypesetterLine = line
        memoTypesetter = created
        return created
    }

    /// A logical line's text, starting at document offset `start`, with the base
    /// attributes and any `decorations`. Where coloured spans overlap, the one
    /// starting later wins.
    private func decorated(_ text: String, at start: Int) -> NSAttributedString {
        let length = (text as NSString).length
        let line = NSRange(location: start, length: length)
        let spans = decorations.spans(touching: line)
        guard !spans.isEmpty else {
            return NSAttributedString(string: text, attributes: attributes)
        }
        let out = NSMutableAttributedString(string: text, attributes: attributes)
        for span in spans {
            var range = NSIntersectionRange(span.range, line)
            guard range.length > 0, let color = span.color else { continue }
            range.location -= start
            out.addAttribute(.foregroundColor, value: color, range: range)
        }
        return out
    }

    // MARK: - Font metrics

    private func refreshFontMetrics() {
        ascent = font.ascender + extraLineSpacing / 2
        lineHeight = font.ascender - font.descender + font.leading + extraLineSpacing

        // Core Text's default tab stops sit at 28pt — ~3.33 character widths in a
        // 14pt monospace font, which is neither a whole number of characters nor
        // what most editors do. Replace them with a single repeating tab interval
        // sized to `tabWidthInSpaces` space advances so a tab is exactly N columns.
        let spaceWidth = (" " as NSString).size(withAttributes: [.font: font]).width
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = []
        paragraph.defaultTabInterval = CGFloat(max(1, tabWidthInSpaces)) * spaceWidth
        attributes = [
            .font: font, .foregroundColor: textColor, .paragraphStyle: paragraph,
        ]

        let ctFont = font as CTFont
        var characters = Array(UniChar(0x20)...UniChar(0x7E))
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        var advances = [CGSize](repeating: .zero, count: characters.count)
        let mapped = CTFontGetGlyphsForCharacters(
            ctFont,
            &characters,
            &glyphs,
            characters.count
        )
        CTFontGetAdvancesForGlyphs(ctFont, .horizontal, &glyphs, &advances, glyphs.count)

        let asciiMax = advances.map(\.width).max() ?? 0
        // Only trust a single advance when the font claims fixed pitch and every
        // printable ASCII glyph agrees. Anything else could kern.
        let asciiUniform =
            mapped && font.isFixedPitch
            && advances.allSatisfy { abs($0.width - advances[0].width) < 0.001 }
        uniformASCIIAdvance = asciiUniform ? advances[0].width : nil
        maxAdvance = max(asciiMax, font.maximumAdvancement.width, paragraph.defaultTabInterval)
    }
}
